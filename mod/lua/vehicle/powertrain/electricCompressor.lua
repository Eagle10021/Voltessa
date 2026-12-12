--Air compressor with its own electric motor, for vehicles whose engine stops or is missing.
--Pumps exactly like the stock compressor, the input speed comes from the motor instead of the engine.
local compressor = require("powertrain/compressor")

local M = {}
M.outputPorts = shallowcopy(compressor.outputPorts)
M.deviceCategories = {pneumaticPowerSource = true, torqueConsumer = true}
M.requiredExternalInertiaOutputs = shallowcopy(compressor.requiredExternalInertiaOutputs or {})

local min = math.min
local max = math.max

local function new(jbeamData)
  local device = compressor.new(jbeamData)
  local baseRegister, baseSounds, baseReset = device.registerStorage, device.initSounds, device.reset
  local pump

  device.isPropulsed = false
  --stands in for the engine shaft the pump normally sits on
  local motor = {shaftAV = 0}
  local runAV = (jbeamData.motorRPM or 1500) * 0.104719755

  local function velocityUpdate(d, dt)
    --the controls stay powered with the key out, so the tank never runs low while parked
    local target = d.engaged and runAV or 0
    motor.shaftAV = motor.shaftAV + min(max(target - motor.shaftAV, -300 * dt), 300 * dt)
    local parent, name = d.parent, d.parentOutputAVName
    d.parent, d.parentOutputAVName = motor, "shaftAV"
    pump(d, dt)
    d.parent, d.parentOutputAVName = parent, name
  end

  local function hook(d)
    if d.velocityUpdate ~= velocityUpdate then
      pump = d.velocityUpdate
      d.velocityUpdate = velocityUpdate
    end
  end

  --a new or reset vehicle starts with a full tank, no warning horn and no locked spring brakes
  device.registerStorage = function(d, storageName)
    baseRegister(d, storageName)
    local tank = d.pressureTank
    if tank and tank.capacity and tank.invCapacity then
      local full = ((d.deloadStartPressure + d.deloadEndPressure) * 0.5 + powertrain.currentEnvPressure) * tank.capacity
      if tank.storedEnergy < full then
        tank.storedEnergy = full
        tank.currentPressure = full * tank.invCapacity
        tank.supplyPressure = tank.currentPressure
      end
    end
  end

  device.initSounds = function(d, data)
    local parent = d.parent
    d.parent = parent or {}
    baseSounds(d, data)
    d.parent = parent
  end

  device.reset = function(d, data)
    motor.shaftAV = 0
    baseReset(d, data)
    hook(d)
  end

  hook(device)
  return device
end

M.new = new

return M
