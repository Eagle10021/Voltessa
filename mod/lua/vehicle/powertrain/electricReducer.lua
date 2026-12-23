--Single-speed reduction gear of the electric conversions.
--A shaft that picks its own ratio for the wanted top speed, whatever axle and tires are fitted.
local shaft = require("powertrain/shaft")
local hybridLights = require("ecvt/lights")
local electric = require("ecvt/electric")
local dragPack = require("ecvt/dragPack")

local M = {}
M.outputPorts = shallowcopy(shaft.outputPorts)
M.deviceCategories = shallowcopy(shaft.deviceCategories)
M.requiredExternalInertiaOutputs = shallowcopy(shaft.requiredExternalInertiaOutputs or {})

local abs = math.abs
local max = math.max
local min = math.min
local floor = math.floor
local rpmToAV = 0.104719755
local avToRPM = 9.549296596425384

--Ratio from this gear down to one wheel, with every range box in high range and along the primary output of a transfer
--case. The live cumulative ratio would change with the selected range and 2WD/4WD mode: picking the ratio from it would
--cancel low range and make the drive modes differ.
local function nominalAxleRatio(device)
  local first = device.children and device.children[1]
  local ratio, rangeShift, node, guard = 1, 1, first, 0
  while node and guard < 32 do
    guard = guard + 1
    local step = abs(node.gearRatio or 1)
    if node.type == "rangeBox" and node.gearRatios then
      local high = math.huge
      for _, r in pairs(node.gearRatios) do
        if r > 0 then
          high = math.min(high, r)
        end
      end
      high = high < math.huge and high or 1
      rangeShift = rangeShift * high / (step > 0 and step or 1)
      step = high
    end
    ratio = ratio * (step > 0 and step or 1)
    local children = node.children
    node = children and (children[node.primaryOutputID or 1] or children[1])
  end
  if abs(ratio - 1) < 1e-6 and first and first.cumulativeGearRatio then
    --no gear found on the way (a tree without ratios on its devices): the live figure, range boxes in high
    return abs(first.cumulativeGearRatio) * rangeShift
  end
  return ratio
end

local function chooseRatio(device)
  local axle = nominalAxleRatio(device)
  local radius, count = 0, 0
  for _, wheel in pairs(wheels.wheels or {}) do
    if wheel.radius and wheel.radius > 0 then
      radius = radius + wheel.radius
      count = count + 1
    end
  end
  radius = count > 0 and radius / count or 0.32
  local motorAV = (device.parent and device.parent.maxRPM or 14000) * rpmToAV
  return max(motorAV * radius / device.topSpeed / max(axle, 0.1), 0.3)
end

--motor, battery and their temperatures, made when the vehicle first runs
local function setup(device)
  local motor = device.parent
  local battery = energyStorage.getStorage(device.batteryName)
  if not (motor and battery and (battery.energyCapacity or 0) > 0) then
    return false
  end
  --the motor's own efficiency figure would count the losses a second time: they are worked out here
  for k in pairs(motor.electricalEfficiencyTable or {}) do
    motor.electricalEfficiencyTable[k] = 1
  end
  local mass = 0
  for _, node in pairs(v and v.data and v.data.nodes or {}) do
    mass = mass + (tonumber(node.nodeWeight) or 0)
  end
  device.size = electric.size(mass > 200 and mass / 1000 or 1.6)
  local ambient = electric.ambient()
  --the game gives the peak in horsepower
  local peak = (motor.maxPower or 130) * 745.7
  device.motor = electric.newMotor(peak, motor.maxTorque or 300, (motor.maxRPM or 14000) * rpmToAV, ambient)
  --the pack starts conditioned or at the outside temperature, by the game's preheated start option
  device.pack = electric.newBattery(battery.energyCapacity / 3600000, peak * 1.15, "ev", min(max(ambient, 10), 35))
  electric.conditioner(device.pack, v.data[device.batteryName])
  electric.startConditioned(device.pack, ambient)
  device.baseRegenTorque = motor.maxWantedRegenTorque
  dragPack.setup(device, battery)
  return true
end

local function updateData(device, dt)
  local motor = device.parent
  local battery = energyStorage.getStorage(device.batteryName)
  if not device.motor and not setup(device) then
    return
  end
  local ready = (electrics.values.ignitionLevel or 0) > 1
  local av = motor.outputAV1 or 0
  local torque = motor.outputTorque1 or 0
  local power = torque * av

  --the motor takes its mechanical work from the battery itself; everything lost on the way comes off here
  device.ambientTimer = (device.ambientTimer or 1) + dt
  if device.ambientTimer >= 1 then
    device.ambientTimer = 0
    device.ambient = electric.ambient()
  end
  local ambient = device.ambient
  local heat, inverter = electric.motorLoss(device.motor, torque, av, ready)
  local accessories = ready and electric.accessoryPower(ambient, device.size, true) or 0
  local terminal = power + heat + inverter + accessories + device.pack.thermalPower
  local cells = electric.batteryLoss(device.pack, terminal)
  local extra = heat + inverter + accessories + device.pack.thermalPower + cells
  if battery then
    battery.storedEnergy = max(battery.storedEnergy - extra * dt, 0)
  end
  local electricPower = terminal + cells
  electric.stepMotor(device.motor, heat * dt, dt, ambient, ready)
  electric.stepBattery(device.pack, cells * dt, dt, ambient, ready)
  --overdriven drag cells never hold back when hot
  if device.drag then
    device.pack.dischargeDerate = 1
  end

  --a hot motor, or a pack that is too hot or too cold, gives less
  local pack = device.pack
  local limit = device.motor.derate
  if pack.dischargeDerate < 1 and abs(av) > 1 then
    local allowed = pack.power * pack.dischargeDerate - accessories - pack.thermalPower
    local curve = motor.torqueCurve and motor.torqueCurve[floor(abs(av) * avToRPM)] or device.motor.maxTorque
    limit = min(limit, electric.torqueForPower(device.motor, av, allowed) / max(curve, 1))
  end
  motor.torqueCoef = min(max(limit, 0.05), 1)
  if device.drag then
    --a burning drag pack gives nothing
    local left = dragPack.update(device, dt, abs(terminal) / max(pack.power / 0.55, 1))
    if left <= 0 then motor.torqueCoef = 0 end
  end
  --launch mode (controller/ecvt/launch.lua): a light preload against the brakes while it winds up, then extra torque;
  --the stock motor caps torqueCoef at 1, so the extra goes through its output torque state, which is put back afterwards
  if device.launchHold then
    motor.torqueCoef = min(motor.torqueCoef, 0.15)
  end
  local boost = device.launchBoost or 0
  if boost > 0 then
    if not device.launchBase then
      device.launchBase = motor.outputTorqueState
    end
    device.launchApplied = device.launchBase * (1 + boost)
    motor.outputTorqueState = device.launchApplied
  elseif device.launchBase then
    --damage in the meantime wins over the stored value
    if motor.outputTorqueState == device.launchApplied then
      motor.outputTorqueState = device.launchBase
    end
    device.launchBase, device.launchApplied = nil, nil
  end
  if device.baseRegenTorque then
    motor.maxWantedRegenTorque = device.baseRegenTorque * pack.chargeDerate
  end
  device.limited = motor.torqueCoef < 0.98 and (device.motor.derate < 0.98 and "motor" or "battery") or (pack.chargeDerate < 0.6 and "regen" or nil)

  local speed = electrics.values.wheelspeed or 0
  device.distance = device.distance + abs(speed) * dt
  if electricPower < 0 then
    device.recovered = device.recovered - electricPower * dt
  end
  device.used = device.used + electricPower * dt
  device.losses = heat + inverter + cells
  device.accessories = accessories + pack.thermalPower
  electrics.values.evMotorTemp = device.motor.temperature
  electrics.values.evBatteryTemp = pack.temperature
  electrics.values.evAuxPower = device.accessories * 0.001

  local charge = battery and (battery.energyCapacity or 0) > 1 and battery.storedEnergy / battery.energyCapacity or 0
  device.peakPower = max(device.peakPower, abs(power) * 0.001)
  hybridLights.update(device.lights, dt, ready, electricPower * 0.001, device.peakPower, charge, av * avToRPM)

  device.streamTimer = (device.streamTimer or 0) + dt
  if device.streamTimer > 0.06 and streams.willSend("ecvtData") then
    device.streamTimer = 0
    local stored = battery and battery.storedEnergy or 0
    local capacity = battery and battery.energyCapacity or 1
    gui.send(
      "ecvtData",
      {
        electric = true,
        ready = ready,
        mode = electrics.values.gear or "P",
        mg2Power = (power + heat + inverter) * 0.001,
        ringRPM = av * avToRPM,
        batteryPower = electricPower * 0.001,
        wheelPower = power * 0.001,
        charge = max(capacity, 1) > 1 and stored / capacity or 0,
        stored = stored / 3600000,
        consumption = device.distance > 500 and device.used / 36 / device.distance or 0,
        recovered = device.recovered / 3600,
        distance = device.distance,
        speed = speed,
        losses = device.losses * 0.001,
        accessories = device.accessories * 0.001,
        motorTemp = device.motor.temperature,
        batteryTemp = pack.temperature,
        conditioning = pack.conditioning,
        conditionPower = pack.thermalPower * 0.001,
        ambient = ambient,
        limited = device.limited
      }
    )
  end
end

local function new(jbeamData)
  local device = shaft.new(jbeamData)
  local baseInertia, baseReset, baseGFX = device.calculateInertia, device.reset, device.updateGFX

  --the vehicle controller expects these from anything called "gearbox"
  device.gearCount = 1
  device.minGearIndex = 1
  device.maxGearIndex = 1
  device.gearIndex = 1
  device.setLock = nop

  device.topSpeed = max(tonumber(jbeamData.topSpeed) or 50, 5)
  device.batteryName = jbeamData.batteryName or "mainBattery"
  device.distance, device.recovered, device.used = 0, 0, 0
  device.lights, device.peakPower = {}, 40

  device.calculateInertia = function(d)
    --jbeamData.gearRatio is no use here: the powertrain sets it to 1 when the part leaves it out
    d.gearRatio = jbeamData.fixedRatio or chooseRatio(d)
    baseInertia(d)
  end
  device.reset = function(d, data)
    d.distance, d.recovered, d.used = 0, 0, 0
    --a reset vehicle starts cool again
    d.motor, d.pack = nil, nil
    baseReset(d, data)
  end
  device.updateGFX = function(d, dt)
    if baseGFX then
      baseGFX(d, dt)
    end
    updateData(d, dt)
  end
  return device
end

M.new = new

return M
