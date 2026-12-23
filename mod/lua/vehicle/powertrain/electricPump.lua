--Hydraulic pump with its own electric motor, for vehicles whose engine stops while they drive: power steering, tipper,
--mixer and the like keep their pressure. Works exactly like the stock pump, only the input speed comes from the motor.
local hydraulicPump = require("powertrain/hydraulicPump")

local M = {}
M.outputPorts = shallowcopy(hydraulicPump.outputPorts or {})
M.deviceCategories = shallowcopy(hydraulicPump.deviceCategories or {})
M.requiredExternalInertiaOutputs = shallowcopy(hydraulicPump.requiredExternalInertiaOutputs or {})

local min, max = math.min, math.max

local function new(jbeamData)
  local device = hydraulicPump.new(jbeamData)
  local baseSounds, baseReset = device.initSounds, device.reset
  local motor = {shaftAV = 0}
  local runAV = (jbeamData.motorRPM or 1500) * 0.104719755
  local pump

  local function velocityUpdate(d, dt)
    local target = (electrics.values.ignitionLevel or 0) > 1 and runAV or 0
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

  if baseSounds then
    device.initSounds = function(d, data)
      local parent = d.parent
      d.parent = parent or {}
      baseSounds(d, data)
      d.parent = parent
    end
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
