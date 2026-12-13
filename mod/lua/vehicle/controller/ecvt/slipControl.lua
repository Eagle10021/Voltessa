--ABS and traction control for hybrid and electric vehicles.
--Fits ABS to wheels that have none, adds traction control where the vehicle has no system of its own, and keeps
--electric braking from dragging the driven wheels to a stop on ice, where the pads and their ABS are hardly used.
local M = {}
M.type = "auxiliary"
M.defaultOrder = 70 --after the stability systems, before the pedals are read

local min, max, abs = math.min, math.max, math.abs

local driven = {}
local drives = {}
local motors = {}
local ownTraction = false
local enabled = true
local factor, integral = 1, 0
local regenFactor = 1
local braking = false
local activeTimer = 0
local pulse, pulseTimer = 0, 0
local regenCut = false

local function approach(value, target, step)
  return value + min(max(target - value, -step), step)
end

local function setFactor(value)
  for i = 1, #drives do
    drives[i].throttleFactor = value
  end
end

local function release()
  factor, integral, braking = 1, 0, false
  for i = 1, #driven do
    driven[i].torque, driven[i].integral = 0, 0
  end
  setFactor(1)
end

local function wheelSpeed(wd)
  return abs(wd.angularVelocity or 0) * (wd.dynamicRadius or wd.radius)
end

local function updateTraction(dt, speed, throttle)
  --some slip is needed to pull at all, more so on loose ground
  local allowed = 1 + 0.12 * speed
  local worst, least = 0, math.huge
  for i = 1, #driven do
    local wheel = driven[i]
    local excess = wheel.wd.isBroken and 0 or max(wheelSpeed(wheel.wd) - speed - allowed, 0)
    wheel.excess = excess
    worst = max(worst, excess)
    if not wheel.wd.isBroken then
      least = min(least, excess)
    end
  end
  if least == math.huge then
    least = 0
  end

  if throttle < 0.02 or worst == 0 and factor >= 1 and not braking then
    if factor < 1 or braking then
      release()
    end
    return
  end

  --a single spinning wheel is braked, which sends the torque to the other side of the differential
  local brakeFade = min(max((25 - speed) / 10, 0), 1)
  braking = false
  for i = 1, #driven do
    local wheel = driven[i]
    local extra = wheel.excess - least
    if extra > 0 then
      wheel.integral = min(wheel.integral + extra * 0.5 * dt, 0.5)
    else
      wheel.integral = max(wheel.integral - 0.5 * dt, 0)
    end
    local wanted = min(extra * 0.12 + wheel.integral, 0.6) * brakeFade * (wheel.wd.brakeTorque or 0)
    wheel.torque = approach(wheel.torque, wanted, (wheel.wd.brakeTorque or 0) * 6 * dt)
    braking = braking or wheel.torque > 1
  end

  --wheels that all spin need less power
  local error = 0.8 * least + 0.2 * worst
  if error > 0 then
    integral = min(integral + error * 0.6 * dt, 0.9)
  else
    integral = max(integral - 0.5 * dt, 0)
  end
  factor = max(1 - error * 0.25 - integral, 0.08)
  setFactor(factor)
  if factor < 0.95 or braking then
    activeTimer = 0.25
  end
end

local function updateFixedStep(dt)
  local values = electrics.values
  local speed = obj:getGroundSpeed()
  local throttle = values.throttle or 0

  if ownTraction and enabled then
    updateTraction(dt, speed, throttle)
  end

  --electric braking: the slowest driven wheel tells whether the tires still follow the road
  local slowest = math.huge
  if throttle < 0.02 and speed > 2 then
    for i = 1, #driven do
      if not driven[i].wd.isBroken then
        slowest = min(slowest, wheelSpeed(driven[i].wd))
      end
    end
  end
  local lag = slowest < math.huge and speed - slowest - (0.6 + 0.1 * speed) or 0
  regenFactor = approach(regenFactor, lag > 0 and 0.05 or 1, (lag > 0 and 12 or 1.5) * dt)
  values.ecvtRegenFactor = regenFactor
  for i = 1, #motors do
    local motor = motors[i]
    if motor.device.maxWantedRegenTorque then
      motor.device.maxWantedRegenTorque = motor.regen * regenFactor
    end
  end
end

--runs between the brake pedal and the brakes on every physics step
local function updateWheelsIntermediate(dt)
  if not braking then
    return
  end
  for i = 1, #driven do
    local wd = driven[i].wd
    wd.desiredBrakingTorque = max(wd.desiredBrakingTorque or 0, driven[i].torque)
  end
end

local function updateGFX(dt)
  local values = electrics.values
  --hands the brake pedal over to the pads, which have ABS
  if regenFactor < 0.9 then
    values.escActive = 1
    regenCut = true
  elseif regenCut then
    regenCut = false
    values.escActive = false
  elseif values.escActive == 0 then
    --the number counts as true in the electric drive logic and would keep electric braking off
    values.escActive = false
  end
  if not ownTraction then
    return
  end
  activeTimer = max(activeTimer - dt, 0)
  pulseTimer = pulseTimer + dt
  if pulseTimer > 0.1 then
    pulseTimer = 0
    pulse = 1 - pulse
  end
  values.tcsActive = activeTimer > 0
  values.tcs = not enabled and 1 or activeTimer > 0 and pulse or 0
end

local function updateButton()
  if ownTraction and extensions.ui_simplePowertrainControl then
    extensions.ui_simplePowertrainControl.setButton("ecvtTraction", "Traction Control", "powertrain_esc", enabled and "98FB00" or "AA3939", nil, "controller.getControllerSafe('slipControl').toggle()")
  end
end

local function toggle()
  enabled = not enabled
  release()
  updateButton()
  guihooks.message("Traction control " .. (enabled and "on" or "off"), 4, "vehicle.esc.mode")
end

local function reset()
  regenFactor, activeTimer, regenCut = 1, 0, false
  release()
end

local function init(jbeamData)
  enabled = not (jbeamData and jbeamData.startsOff)
end

local function initLastStage()
  driven, drives, motors = {}, {}, {}
  for _, wd in pairs(wheels.wheelRotators) do
    if wd.isPropulsed then
      table.insert(driven, {wd = wd, torque = 0, integral = 0, excess = 0})
    end
  end
  for _, device in pairs(powertrain.getDevices()) do
    if device.type == "combustionEngine" or device.type == "electricMotor" then
      table.insert(drives, device)
    end
    if device.type == "electricMotor" and device.maxWantedRegenTorque then
      table.insert(motors, {device = device, regen = device.maxWantedRegenTorque})
    end
  end
  local existing = controller.getController("esc") or controller.getController("tractionControl")
  ownTraction = existing == nil and #driven > 0
  if ownTraction then
    electrics.values.hasTCS = true
    --the stability control key of the game looks for a controller called esc
    M.hasCustomName = false
    controller.registerRelocatedController("esc", M.name)
  end

  local added = false
  for _, wd in pairs(wheels.wheelRotators) do
    if not wd.hasABS and (wd.brakeTorque or 0) > 0 then
      wd.hasABS = true
      added = true
    end
  end
  if added then
    --picks the brake functions again and follows the ABS setting of the game
    wheels.resetABSBehavior()
  end
  updateButton()
end

M.init = init
M.initLastStage = initLastStage
M.reset = reset
M.updateGFX = updateGFX
M.updateFixedStep = updateFixedStep
M.updateWheelsIntermediate = updateWheelsIntermediate
M.toggle = toggle
M.toggleESCMode = toggle
M.nextESCMode = toggle
M.previousESCMode = toggle
M.updateSimpleControlButtons = updateButton

return M
