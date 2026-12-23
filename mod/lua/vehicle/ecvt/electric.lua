--Losses and temperatures of the electric drive: motors, inverters, battery and the accessories that run off the battery.
--Shared by the electric reduction gear (EVs) and the e-CVT (hybrids).
--
--Motor losses, as fractions of the motor's rated power:
--  copper (winding resistance) grows with the square of the torque, and with the winding temperature
--  iron (eddy currents, hysteresis) and windage grow with speed
--  inverter conduction and switching grow with the current, so roughly with the torque, plus a small standby part
--Tuned to a modern permanent-magnet drive unit: about 96 % at highway cruise, 94-95 % at full power,
--about 60 % at full torque near walking pace, and 0 % at a stall (all the power becomes heat).
--
--Battery: internal resistance turns P^2 * R / V^2 into heat, 5 % at the pack's full power at 25 C. Cold cells have a far
--higher resistance (about 4x at 0 C), so a cold pack loses more and is limited in power, and in charging (regen) most.
--
--Temperatures: one node for the motor windings and one for the battery, each with a heat capacity, a cooling path to the
--air and (battery of an EV or plug-in) active cooling and heating that costs battery power.
local M = {}

local abs, min, max, exp = math.abs, math.min, math.max, math.exp

local COPPER = 0.032         --copper loss at full torque, share of rated power
local INVERTER = 0.014       --inverter loss at full current
local STANDBY = 0.0006       --inverter and gate drive standby
local IRON = 0.008           --iron loss at the highest motor speed
local WINDAGE = 0.003        --bearing and air losses at the highest motor speed
local COPPER_ALPHA = 0.00393 --resistance rise of copper per kelvin

--the outside air from the map, 20 C where the game gives none
function M.ambient()
  if obj and obj.getEnvTemperature then
    local kelvin = obj:getEnvTemperature()
    if type(kelvin) == "number" and kelvin > 150 then
      return kelvin - 273.15
    end
  end
  return 20
end

--A motor: rated (peak) power in W, its highest torque in Nm and highest speed in rad/s, all at the same shaft.
function M.newMotor(power, torque, speed, temperature)
  power = max(power or 0, 1000)
  local m = {
    power = power,
    maxTorque = max(torque or 0, 1),
    maxAV = max(speed or 0, 10),
    --windings, laminations and housing near them; a 260 kW unit warms its windings from 60 to 150 C in about four minutes
    --of full torque at a crawl and cools with a time constant of about eight minutes
    capacity = max(0.06 * power, 3000),
    conductance = max(0.00013 * power, 8),
    temperature = temperature or M.ambient(),
    derate = 1
  }
  return m
end

local function copperFactor(m)
  --resistance at the winding temperature compared with 75 C, where the loss figures apply
  return (1 + COPPER_ALPHA * (m.temperature - 25)) / (1 + COPPER_ALPHA * 50)
end

--Heat in the motor and loss in the inverter, in W, for a shaft torque and speed. Both add to the battery draw when
--driving and come off what reaches the battery when generating.
function M.motorLoss(m, torque, av, energised)
  local x = min(abs(torque) / m.maxTorque, 1.5)
  local s = min(abs(av) / m.maxAV, 1.2)
  local heat = m.power * (COPPER * x * x * copperFactor(m) + IRON * s ^ 1.5 + WINDAGE * s * s)
  local inverter = m.power * (INVERTER * x + ((energised or x > 0) and STANDBY or 0))
  return heat, inverter
end

--Highest torque the motor can give at this speed from a given electrical power, losses included.
--Solves  T * w + loss(T) = P  for T; loss is copper (quadratic) and inverter (linear) plus the speed part.
function M.torqueForPower(m, av, power)
  local w = abs(av)
  local s = min(w / m.maxAV, 1.2)
  local a = COPPER * copperFactor(m) * m.power / (m.maxTorque * m.maxTorque)
  local b = w + INVERTER * m.power / m.maxTorque
  local rest = power - m.power * (IRON * s ^ 1.5 + WINDAGE * s * s + STANDBY)
  if rest <= 0 then
    return 0
  end
  return (-b + math.sqrt(b * b + 4 * a * rest)) / (2 * a)
end

--Torque the motor may use when it is hot: full up to 145 C, half at 175 C. Real drive units limit their current in the
--same way to protect the winding insulation and the magnets.
local function motorDerate(t)
  return min(max(1 - (t - 145) / 60, 0.5), 1)
end

--heat in J since the last step, cooled while the coolant pump runs (ready), much less with it off
function M.stepMotor(m, heat, dt, ambient, ready)
  local g = m.conductance * (ready and 1 or 0.25)
  m.temperature = m.temperature + (heat - g * (m.temperature - ambient) * dt) / m.capacity
  m.derate = motorDerate(m.temperature)
end

--A battery: capacity in kWh, its normal highest power in W. kind "ev" (liquid cooled and heated, EVs and plug-ins) or
--"hybrid" (air cooled by a fan, no heater).
function M.newBattery(kWh, power, kind, temperature)
  local b = {
    kWh = kWh,
    power = max(power or 0, 5000),
    kind = kind or "ev",
    --cells about 5 kJ per kelvin and kWh; small hybrid packs have casing, fan duct and electronics on top
    capacity = kWh * 5000 + (kind == "hybrid" and 25000 or 0),
    --insulated pack to the outside air
    conductance = kind == "hybrid" and 6 + kWh * 2 or kWh * 0.2,
    temperature = temperature or M.ambient(),
    dischargeDerate = 1,
    chargeDerate = 1,
    thermalPower = 0
  }
  if b.kind == "hybrid" then
    --the fan pulls cabin air through the pack, a small heater mat warms it in the cold
    b.coolingPower = max(600, kWh * 450)
    b.heatingPower = max(500, kWh * 350)
  else
    --chiller on the refrigerant circuit and a coolant heater
    b.coolingPower = max(kWh * 160, 4000)
    b.heatingPower = max(kWh * 100, 2500)
  end
  --battery conditioner: on, cools above and heats below these temperatures (C); changed by M.conditioner
  b.conditionerOn = true
  b.coolAbove = 30
  b.heatBelow = 10
  b.conditioning = nil
  return b
end

--Settings of the battery conditioner from the battery's jbeam section (Tuning sliders): conditioner 0 or 1,
--coolAbove and heatBelow in C.
function M.conditioner(b, data)
  if not b or type(data) ~= "table" then return end
  if data.conditioner ~= nil then b.conditionerOn = tonumber(data.conditioner) ~= 0 and data.conditioner ~= false end
  b.coolAbove = min(max(tonumber(data.coolAbove) or b.coolAbove, 15), 50)
  b.heatBelow = min(max(tonumber(data.heatBelow) or b.heatBelow, -20), b.coolAbove - 5)
end

--Temperature of the pack at spawn. With the game's "start with preheated engines" option the conditioner has
--already brought it into its range (as if plugged in before the drive), otherwise it is at the outside temperature
--like a car that has stood parked.
function M.startConditioned(b, ambient)
  if not b then return end
  local preheated = settings and settings.getValue and settings.getValue("startThermalsPreHeated")
  if preheated and b.conditionerOn then
    local low, high = b.heatBelow + 8, b.coolAbove - 8
    if low > high then low, high = (low + high) / 2, (low + high) / 2 end
    b.temperature = min(max(ambient, low), high)
  else
    b.temperature = ambient
  end
end

--resistance compared with 25 C: doubles about every 12 K colder
function M.resistance(b)
  return min(max(2 ^ ((25 - b.temperature) / 12), 0.75), 6)
end

--heat in W inside the cells for a power at the terminals
function M.batteryLoss(b, power)
  return power * power * 0.05 / b.power * M.resistance(b)
end

--Power the pack can give and take at its temperature, as a share of normal.
--Hot: limited from 50 C, 40 % at 62 C. Cold: full from 10 C, 35 % at -20 C; charging (regen) is the most sensitive,
--40 % at 0 C and 5 % at -10 C, as lithium plating would follow.
local function batteryDerate(b)
  local t = b.temperature
  local hot = min(max(1 - (t - 50) / 20, 0.4), 1)
  local coldOut = min(max(0.35 + 0.65 * (t + 20) / 30, 0.35), 1)
  local coldIn = min(max((t + 10) / 25, 0.05), 1)
  b.dischargeDerate = min(hot, coldOut)
  b.chargeDerate = min(hot, coldIn)
end

--Battery temperature step with its own heat (J) and the thermal management. Returns the electrical power in W that
--the cooling and heating use, which the caller adds to the battery draw.
function M.stepBattery(b, heat, dt, ambient, ready)
  local t = b.temperature
  local used = 0
  local q = -b.conductance * (t - ambient)
  b.conditioning = nil
  if ready and b.conditionerOn then
    if t > b.coolAbove then
      --cooling ramps up from its set point and is at full power 3 K above it
      local cool = b.coolingPower * min((t - b.coolAbove) / 3, 1)
      q = q - cool
      used = b.kind == "hybrid" and 40 + cool * 0.05 or cool / 2.5
      b.conditioning = "cooling"
    elseif t < b.heatBelow and b.heatingPower > 0 then
      local warm = b.heatingPower * min((b.heatBelow - t) / 4, 1)
      q = q + warm
      used = warm
      b.conditioning = "heating"
    end
  end
  b.temperature = t + (heat + q * dt) / b.capacity
  b.thermalPower = used
  batteryDerate(b)
  return used
end

--Everything else that runs off the battery while the car is ready: control units, pumps, fans, 12 V loads (DC-DC) and
--the cabin. Heating counts only where no engine heat is there to use. size is 1 for a 1.4 t car.
function M.accessoryPower(ambient, size, heating)
  local base = 250 * size
  local hvac = 0
  if heating and ambient < 18 then
    --heat pump and heater together, about 1.1 kW at 0 C for a car
    hvac = (18 - ambient) * 60 * size
  elseif ambient > 22 then
    --air conditioning
    hvac = (300 + (ambient - 22) * 50) * size
  end
  return base + min(hvac, 4500 * size)
end

function M.size(tonnes)
  return max(tonnes or 1.4, 0.4) ^ 0.8 / 1.31
end

return M
