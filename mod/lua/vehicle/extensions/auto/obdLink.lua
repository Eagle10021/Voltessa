--Sends engine, battery and damage data of the driven vehicle to the OBD2 helper on this computer.
local M = {}

local socketLib = require("socket.socket")
local udp
local PORT = 47185
local PERIOD = 0.05
local avToRPM = 9.549296596425384

local timer, damageTimer = 0, 0
local engines, motors, tanks, batteries, hybrid = {}, {}, {}, {}, nil
local faults = {}
local static = {}
local data = {}

--damage of the game that a real engine computer would notice
local watched = {
  engine = {
    "coolantOverheating", "oilOverheating", "oilLevelCritical", "starvedOfOil", "radiatorLeak", "headGasketDamaged", "pistonRingsDamaged",
    "rodBearingsDamaged", "cylinderWallsMelted", "blockMelted", "turbochargerDamaged", "superchargerDamaged", "inductionSystemDamaged", "exhaustBroken",
    "mildOverrevDamage", "catastrophicOverrevDamage", "mildOverTorqueDamage", "catastrophicOverTorqueDamage", "engineReducedTorque", "engineHydrolocked", "engineLockedUp"
  },
  gearbox = {"synchroWear"}
}

local function number(value, digits)
  if type(value) == "boolean" then
    return value and 1 or 0
  end
  if type(value) ~= "number" or value ~= value or value == math.huge or value == -math.huge then
    return nil
  end
  local scale = 10 ^ (digits or 2)
  return math.floor(value * scale + 0.5) / scale
end

local function scan()
  engines, motors, tanks, batteries, hybrid = {}, {}, {}, {}, nil
  for _, device in pairs(powertrain.getDevices()) do
    if device.type == "combustionEngine" then
      table.insert(engines, device)
    elseif device.type == "electricMotor" then
      table.insert(motors, device)
    elseif device.type == "ecvtGearbox" then
      hybrid = device
    end
  end
  for _, storage in pairs(energyStorage.getStorages()) do
    if storage.type == "fuelTank" then
      table.insert(tanks, storage)
    elseif storage.type == "electricBattery" then
      table.insert(batteries, storage)
    end
  end
  local engine = engines[1]
  static = {
    model = v.data.model or tostring(v.data.vehicleDirectory or ""):match("vehicles/([^/]+)") or "vehicle",
    name = v.data.information and type(v.data.information.name) == "string" and v.data.information.name or nil,
    config = v.config and tostring(v.config.partConfigFilename or "") or "",
    fuel = engine and engine.requiredEnergyType or nil,
    maxTorque = engine and number(engine.maxTorque, 1) or nil,
    kind = hybrid and "hybrid" or engine and (#motors > 0 and "hybrid" or "engine") or #motors > 0 and "electric" or "none"
  }
end

local function readFaults()
  faults = {}
  for group, names in pairs(watched) do
    for _, name in ipairs(names) do
      local value = damageTracker.getDamage(group, name)
      if value and value ~= 0 then
        table.insert(faults, name)
      end
    end
  end
end

local function send()
  local e = electrics.values
  local d = data
  table.clear(d)
  for k, value in pairs(static) do
    d[k] = value
  end
  d.speed = number(e.wheelspeed, 3)
  d.ignition = number(e.ignitionLevel)
  d.running = number(e.engineRunning)
  d.pedal = number(e.throttle, 3)
  d.throttle = number(e.engineThrottle, 3)
  d.brake = number(e.brake, 3)
  d.gear = e.gear ~= nil and tostring(e.gear) or nil
  d.idle = number(e.idlerpm, 0)
  d.maxrpm = number(e.maxrpm, 0)
  d.water = number(e.watertemp, 1)
  d.oil = number(e.oiltemp, 1)
  d.boost = number(e.turboBoost or e.superchargerBoost, 2)
  d.odometer = number(e.odometer, 0)
  d.ambient = number(obj:getEnvTemperature() - 273.15, 1)
  d.baro = number(obj:getEnvPressure() / 1000, 2)
  d.gx = number((sensors.gx2 or 0) / 9.81, 3)
  d.gy = number((sensors.gy2 or 0) / 9.81, 3)

  local engine = engines[1]
  if engine then
    d.rpm = number(math.max(engine.outputAV1 or 0, 0) * avToRPM, 0)
    d.load = number(engine.instantEngineLoad, 3)
    d.torque = number(engine.combustionTorque, 1)
    d.enginePower = number((engine.combustionTorque or 0) * (engine.outputAV1 or 0) / 1000, 2)
  end

  local litres, capacity, kilograms = 0, 0, 0
  for _, tank in ipairs(tanks) do
    litres = litres + (tank.remainingVolume or 0)
    capacity = capacity + (tank.capacity or 0)
    kilograms = kilograms + (tank.storedEnergy or 0) / (tank.energyDensity or 1)
  end
  if capacity > 0 then
    d.fuelLitres, d.fuelCapacity, d.fuelKg = number(litres, 5), number(capacity, 1), number(kilograms, 7)
  end

  local stored, full = 0, 0
  for _, battery in ipairs(batteries) do
    stored = stored + (battery.storedEnergy or 0)
    full = full + (battery.energyCapacity or 0)
  end
  if full > 0 then
    d.charge, d.batteryKWh, d.batteryCapacity = number(stored / full, 5), number(stored / 3600000, 5), number(full / 3600000, 2)
  end

  if hybrid then
    d.mg1RPM = number((hybrid.mg1AV or 0) * avToRPM, 0)
    d.mg2RPM = number((hybrid.outputAV1 or 0) * avToRPM, 0)
    d.mg1Power = number(-(hybrid.mg1Electric or 0) / 1000, 2)
    d.mg2Power = number((hybrid.mg2Electric or 0) / 1000, 2)
    d.batteryPower = number((hybrid.batteryPower or 0) / 1000, 2)
    d.engineOn = number(hybrid.engineOn)
  elseif #motors > 0 then
    local power, torque = 0, 0
    for _, motor in ipairs(motors) do
      power = power + (motor.outputTorque1 or 0) * (motor.outputAV1 or 0)
      torque = torque + (motor.outputTorque1 or 0)
    end
    d.mg2RPM = number((motors[1].outputAV1 or 0) * avToRPM, 0)
    d.mg2Power = number(power / 1000, 2)
    d.mg2Torque = number(torque, 1)
  end
  --drive unit and battery temperatures and accessory power from the e-CVT or the electric reduction gear
  d.batteryTemp = number(e.evBatteryTemp, 1)
  d.motorTemp = number(e.evMotorTemp, 1)
  d.auxPower = number(e.evAuxPower, 2)
  d.faults = table.concat(faults, ",")
  udp:sendto(jsonEncode(d), "127.0.0.1", PORT)
end

local function updateGFX(dt)
  if not playerInfo.firstPlayerSeated then
    return
  end
  timer = timer + dt
  if timer < PERIOD then
    return
  end
  damageTimer = damageTimer + timer
  timer = 0
  if damageTimer > 0.5 then
    damageTimer = 0
    readFaults()
  end
  send()
end

local function onInit()
  udp = udp or socketLib.udp()
  scan()
end

local function onReset()
  faults = {}
end

M.onInit = onInit
M.onReset = onReset
M.onExtensionLoaded = onInit
M.updateGFX = updateGFX

return M
