--Electric rear axle of an all-wheel-drive hybrid: a motor of its own at the back, no shaft to the engine in front.
--The e-CVT (ecvtGearbox.lua) decides how much of the pedal and of the electric braking goes here and pays for it out
--of the shared battery. Without an e-CVT the motor turns along without doing anything.
local electric = require("ecvt/electric")

local M = {}
M.outputPorts = {[1] = true}
--not an engine for the rest of the game: rev counter, ignition and sounds belong to the one in front
M.deviceCategories = {rearDrive = true}
M.requiredExternalInertiaOutputs = {1}

local abs, min, max = math.abs, math.min, math.max
local rpmToAV = 0.104719755

local function velocityUpdate(device, dt)
end

local function torqueUpdate(device, dt)
  local av = device.outputAV1
  local wanted = 0
  local motor = device.motor
  if motor and device.powered then
    --the drive part is cut by the traction control, the braking part by the slip control on ice
    wanted = device.driveTorque * device.driveFactor + device.dragTorque * (device.dragTorque * av < 0 and device.regenFactor or 1)
    local strongest = device.maxTorque * motor.derate
    wanted = min(max(wanted, -strongest), strongest)
    if wanted * av >= 0 then
      local limit = electric.torqueForPower(motor, av, min(device.maxPower * 1.1, device.dischargeLimit))
      wanted = min(max(wanted, -limit), limit)
    else
      local limit = min(device.maxPower, device.chargeLimit) / max(abs(av), 5)
      wanted = min(max(wanted, -limit), limit)
    end
  end
  local step = device.torqueSlew * dt
  device.torque = device.torque + min(max(wanted - device.torque, -step), step)

  local power = 0
  if motor and (device.powered or device.torque ~= 0) then
    local heat, inverter = electric.motorLoss(motor, device.torque, av, device.powered)
    power = device.torque * av + heat + inverter
    device.heat = device.heat + heat * dt
  end
  device.electricPower = power

  local friction = (device.friction * min(max(av, -1), 1) + device.dynamicFriction * av) * device.wearFrictionCoef * device.damageFrictionCoef
  device.outputTorque1 = device.torque - friction
end

--Sized for the vehicle once it stands on its wheels: a mainstream hybrid has about 40 kW and 120 Nm at the back.
local function size(device, tonnes, radius, strength)
  local ratio = max(abs(device.cumulativeGearRatio or 1), 1)
  strength = strength or 1
  device.maxTorque = device.jbeamData.maxTorque or tonnes * 1000 * radius * 2.4 * strength / ratio
  device.maxPower = (device.jbeamData.maxPower or 27.5 * tonnes ^ 0.8 * strength) * 1000
  device.torqueSlew = device.maxTorque * 6
  device.motor = electric.newMotor(device.maxPower, device.maxTorque, (device.jbeamData.maxRPM or 17000) * rpmToAV)
end

local function calculateInertia(device)
  local child = device.children and device.children[1]
  device.cumulativeInertia = child and child.cumulativeInertia or 0.1
  device.invCumulativeInertia = 1 / max(device.cumulativeInertia, 1e-6)
  device.cumulativeGearRatio = child and child.cumulativeGearRatio or 1
  device.maxCumulativeGearRatio = child and child.maxCumulativeGearRatio or 1
end

local function applyDeformGroupDamage(device, damageAmount)
  device.damageFrictionCoef = device.damageFrictionCoef + linearScale(damageAmount, 0, 0.01, 0, 0.1)
end

local function setPartCondition(device, subSystem, odometer, integrity, visual)
  device.wearFrictionCoef = linearScale(odometer, 30000000, 1000000000, 1, 2)
  local state = integrity
  if type(integrity) == "number" then
    state = {damageFrictionCoef = linearScale(integrity, 1, 0, 1, 50)}
  end
  device.damageFrictionCoef = state.damageFrictionCoef or 1
end

local function getPartCondition(device)
  return linearScale(device.damageFrictionCoef, 1, 50, 1, 0), {damageFrictionCoef = device.damageFrictionCoef}
end

local function resetState(device)
  device.outputAV1, device.inputAV, device.outputTorque1 = 0, 0, 0
  device.torque, device.driveTorque, device.dragTorque = 0, 0, 0
  device.driveFactor, device.regenFactor = 1, 1
  device.dischargeLimit, device.chargeLimit = 0, 0
  device.electricPower, device.heat = 0, 0
  device.powered = false
  device.isBroken = false
  device.damageFrictionCoef, device.wearFrictionCoef = 1, 1
  if device.motor then
    device.motor.temperature, device.motor.derate = electric.ambient(), 1
  end
end

local function new(jbeamData)
  local device = {
    deviceCategories = shallowcopy(M.deviceCategories),
    requiredExternalInertiaOutputs = shallowcopy(M.requiredExternalInertiaOutputs),
    outputPorts = shallowcopy(M.outputPorts),
    name = jbeamData.name,
    type = jbeamData.type,
    inputName = jbeamData.inputName,
    inputIndex = jbeamData.inputIndex,
    jbeamData = jbeamData,
    gearRatio = 1,
    cumulativeGearRatio = 1,
    maxCumulativeGearRatio = 1,
    cumulativeInertia = 1,
    invCumulativeInertia = 1,
    isPhysicallyDisconnected = true,
    isPropulsed = true,
    friction = jbeamData.friction or 0.5,
    dynamicFriction = jbeamData.dynamicFriction or 0.0005,
    torqueSlew = 1000,
    maxTorque = 0,
    maxPower = 0,
    velocityUpdate = velocityUpdate,
    torqueUpdate = torqueUpdate,
    validate = function()
      return true
    end,
    calculateInertia = calculateInertia,
    applyDeformGroupDamage = applyDeformGroupDamage,
    setPartCondition = setPartCondition,
    getPartCondition = getPartCondition,
    setMode = nop,
    size = size
  }
  device.reset = resetState
  resetState(device)
  return device
end

M.new = new

return M
