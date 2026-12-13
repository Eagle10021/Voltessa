--Single-speed reduction gear of the electric conversions.
--A shaft that picks its own ratio for the wanted top speed, whatever axle and tires are fitted.
local shaft = require("powertrain/shaft")
local hybridLights = require("ecvt/lights")

local M = {}
M.outputPorts = shallowcopy(shaft.outputPorts)
M.deviceCategories = shallowcopy(shaft.deviceCategories)
M.requiredExternalInertiaOutputs = shallowcopy(shaft.requiredExternalInertiaOutputs or {})

local abs = math.abs
local max = math.max
local rpmToAV = 0.104719755
local avToRPM = 9.549296596425384

local function chooseRatio(device)
  local child = device.children and device.children[1]
  local axle = child and abs(child.cumulativeGearRatio) or 1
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

local function updateData(device, dt)
  local motor = device.parent
  local battery = energyStorage.getStorage(device.batteryName)
  local power = (motor.outputTorque1 or 0) * (motor.outputAV1 or 0)
  --losses add to the power drawn and reduce the power recovered
  local electric = power > 0 and power / 0.95 or power * 0.95
  local speed = electrics.values.wheelspeed or 0
  device.distance = device.distance + abs(speed) * dt
  if electric < 0 then
    device.recovered = device.recovered - electric * dt
  end
  device.used = device.used + electric * dt

  local ready = (electrics.values.ignitionLevel or 0) > 1
  local charge = battery and (battery.energyCapacity or 0) > 1 and battery.storedEnergy / battery.energyCapacity or 0
  device.peakPower = max(device.peakPower, abs(power) * 0.001)
  hybridLights.update(device.lights, dt, ready, electric * 0.001, device.peakPower, charge, (motor.outputAV1 or 0) * avToRPM)

  device.streamTimer = (device.streamTimer or 0) + dt
  if device.streamTimer > 0.06 and streams.willSend("ecvtData") then
    device.streamTimer = 0
    local stored = battery and battery.storedEnergy or 0
    local capacity = battery and battery.energyCapacity or 1
    gui.send(
      "ecvtData",
      {
        electric = true,
        ready = (electrics.values.ignitionLevel or 0) > 1,
        mode = electrics.values.gear or "P",
        mg2Power = electric * 0.001,
        ringRPM = (motor.outputAV1 or 0) * avToRPM,
        batteryPower = electric * 0.001,
        wheelPower = power * 0.001,
        charge = max(capacity, 1) > 1 and stored / capacity or 0,
        stored = stored / 3600000,
        consumption = device.distance > 500 and device.used / 36 / device.distance or 0,
        recovered = device.recovered / 3600,
        distance = device.distance,
        speed = speed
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

  device.topSpeed = jbeamData.topSpeed or 50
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
