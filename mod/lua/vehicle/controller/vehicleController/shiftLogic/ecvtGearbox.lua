-- Gear selector, pedal and brake blending for the power-split e-CVT.

local M = {}

local max = math.max
local min = math.min
local abs = math.abs

local avToRPM = 9.549296596425384

local gearbox, engine, sharedFunctions, gearboxLogic, gearboxAvailableLogic

M.gearboxHandling = nil
M.timer = nil
M.timerConstants = nil
M.inputValues = nil
M.shiftPreventionData = nil
M.shiftBehavior = nil
M.smoothedValues = nil

M.currentGearIndex = 0
M.maxGearIndex = 1
M.minGearIndex = 1
M.throttle = 0
M.brake = 0
M.clutchRatio = 1
M.shiftingAggression = 0
M.isArcadeSwitched = false
M.isSportModeActive = false
M.smoothedAvgAVInput = 0
M.rpm = 0
M.idleRPM = 0
M.maxRPM = 0
M.engineThrottle = 0
M.engineLoad = 0
M.engineTorque = 0
M.flywheelTorque = 0
M.gearboxTorque = 0
M.ignition = true
M.isEngineRunning = 0
M.oilTemp = 0
M.waterTemp = 0
M.checkEngine = false
M.energyStorages = {}

local deviceModes = {P = "park", R = "reverse", N = "neutral", D = "drive", S = "drive"}
local gearIndices = {P = 0, R = -1, N = 0, D = 1, S = 2}
local hShifterModes = {[-1] = "R", [0] = "N", "P", "D", "S"}

local modes = {}
local modeLookup = {}
local modeIndex = 1
local mode = "P"

local brakes = {maxTorque = 0, wheels = {}}
local regenSmoother

local function getGearName()
  return mode
end

local function getGearPosition()
  return #modes > 1 and (modeIndex - 1) / (#modes - 1) or 0, modeIndex
end

local function applyMode(newMode)
  if not modeLookup[newMode] then
    return false
  end
  mode = newMode
  modeIndex = modeLookup[newMode]
  gearbox:setMode(deviceModes[mode])
  gearbox.sportMode = mode == "S"
  M.isSportModeActive = mode == "S"
  return true
end

local function shiftUp()
  applyMode(modes[min(modeIndex + 1, #modes)])
end

local function shiftDown()
  applyMode(modes[max(modeIndex - 1, 1)])
end

local function shiftToGearIndex(index)
  if not applyMode(hShifterModes[index] or "N") then
    applyMode("N")
  end
end

local function gearboxBehaviorChanged(behavior)
  gearboxLogic = gearboxAvailableLogic[behavior]
  M.updateGearboxGFX = gearboxLogic.inGear
  M.shiftUp = gearboxLogic.shiftUp
  M.shiftDown = gearboxLogic.shiftDown
  M.shiftToGearIndex = gearboxLogic.shiftToGearIndex
end

local function frictionTorque(pedal)
  local total = 0
  for _, wd in ipairs(brakes.wheels) do
    local split = wd.brakeInputSplit or 1
    total = total + (wd.brakeTorque or 0) * (min(pedal, split) + max(pedal - split, 0) * (wd.brakeSplitCoef or 1))
  end
  return total
end

--inverse of frictionTorque, the function only ever rises
local function pedalForTorque(torque, highest)
  local low, high = 0, highest
  for _ = 1, 14 do
    local middle = (low + high) * 0.5
    if frictionTorque(middle) < torque then
      low = middle
    else
      high = middle
    end
  end
  return high
end

--electrics flags are either booleans or 0 / 1
local function isActive(value)
  return value == true or (type(value) == "number" and value > 0)
end

--the brake pedal is electric first and stays so up to a full stop, harder braking asks MG2 for more; the pads only take what MG2 can not
local function blendBrakes(dt)
  local values = electrics.values
  if gearbox.netRegen then
    --another player's vehicle: its brake pedal arrives without the electric part, which is sent on its own
    gearbox.regenRequest = min(gearbox.netRegen * gearbox.maxRegenTorque, gearbox.regenCapacity)
    values.ecvtRegen = gearbox.regenRequest
    return
  end
  local request = 0
  local demand = M.brake > 0 and frictionTorque(M.brake) or 0
  local allowed = M.throttle <= 0 and not isActive(values.escActive) and not isActive(values.abs) and not isActive(values.absActive) and (values.parkingbrake or 0) < 0.1
  if demand > 0 and allowed then
    request = min(demand / max(gearbox.finalRatio or 1, 0.1), gearbox.regenCapacity)
  end
  if not allowed then
    regenSmoother:set(0)
  end
  request = min(regenSmoother:get(request, dt), gearbox.regenCapacity)
  gearbox.regenRequest = request

  local pedal = M.brake
  if request > 0 and demand > 0 then
    --a trace of pad pressure stays on so the brake lights and the hand-over work
    M.brake = max(pedalForTorque(max(demand - request * gearbox.finalRatio, 0), pedal), min(pedal, 0.02))
  end
  values.ecvtRegen = request
end

local function updateExposedData()
  M.rpm = engine.outputAV1 * avToRPM
  M.smoothedAvgAVInput = sharedFunctions.updateAvgAVSingleDevice("gearbox")
  M.waterTemp = engine.thermals and (engine.thermals.coolantTemperature or engine.thermals.oilTemperature) or 0
  M.oilTemp = engine.thermals and engine.thermals.oilTemperature or 0
  M.checkEngine = engine.isDisabled or false
  M.ignition = electrics.values.ignitionLevel > 1
  M.engineThrottle = gearbox.engineThrottle or 0
  M.engineLoad = engine.isDisabled and 0 or engine.instantEngineLoad or 0
  M.running = M.ignition
  M.engineTorque = engine.combustionTorque or 0
  M.flywheelTorque = engine.outputTorque1 or 0
  M.gearboxTorque = gearbox.outputTorque1 or 0
  --a stopped engine is normal here, "running" means the car is ready to drive
  M.isEngineRunning = M.ignition and 1 or 0
  M.shiftingAggression = M.smoothedValues.drivingAggression
  M.currentGearIndex = gearIndices[mode]
end

local function updateInGearArcade(dt)
  M.throttle = M.inputValues.throttle
  M.brake = M.inputValues.brake
  M.isArcadeSwitched = false

  local gearIndex = gearIndices[mode]
  local avgAV = M.smoothedValues.avgAV
  if (gearIndex < 0 and avgAV <= 0.8) or (gearIndex <= 0 and avgAV < -1) then
    M.throttle, M.brake = M.brake, M.throttle
    M.isArcadeSwitched = true
  end

  if M.timer.neutralSelectionDelayTimer <= 0 then
    if mode ~= "P" and abs(avgAV) < M.gearboxHandling.arcadeAutoBrakeAVThreshold and M.throttle <= 0 then
      M.brake = max(M.brake, M.gearboxHandling.arcadeAutoBrakeAmount)
    end
    if M.smoothedValues.throttleInput > 0 and M.inputValues.throttle > 0 and M.smoothedValues.brakeInput <= 0 and avgAV > -1 and gearIndex < 1 then
      M.timer.neutralSelectionDelayTimer = M.timerConstants.neutralSelectionDelay
      applyMode("D")
    elseif M.smoothedValues.brakeInput > 0.1 and M.inputValues.brake > 0 and M.smoothedValues.throttleInput <= 0 and avgAV <= 0.15 and gearIndex > -1 then
      M.timer.neutralSelectionDelayTimer = M.timerConstants.neutralSelectionDelay
      applyMode("R")
    end
    if electrics.values.ignitionLevel ~= 2 and mode ~= "P" then
      M.timer.neutralSelectionDelayTimer = M.timerConstants.neutralSelectionDelay
      applyMode("P")
    end
  end

  gearbox.creepEnabled = false
  blendBrakes(dt)
  updateExposedData()
end

local function updateInGear(dt)
  M.throttle = M.inputValues.throttle
  M.brake = M.inputValues.brake
  M.isArcadeSwitched = false
  gearbox.creepEnabled = M.brake <= 0.02 and (electrics.values.parkingbrake or 0) < 0.1
  blendBrakes(dt)
  updateExposedData()
end

local function sendTorqueData()
  if engine then
    engine:sendTorqueData()
  end
end

local function init(jbeamData, sharedFunctionTable)
  sharedFunctions = sharedFunctionTable
  engine = powertrain.getDevice("mainEngine")
  gearbox = powertrain.getDevice("gearbox")

  M.currentGearIndex = 0
  M.throttle = 0
  M.brake = 0
  M.clutchRatio = 1
  M.isArcadeSwitched = false
  M.isEngineRunning = 1
  M.smoothedAvgAVInput = 0
  M.maxRPM = engine.maxRPM
  M.idleRPM = engine.idleRPM
  M.maxGearIndex = 1
  M.minGearIndex = 1
  M.energyStorages = sharedFunctions.getEnergyStorages({engine})

  gearboxAvailableLogic = {
    arcade = {
      inGear = updateInGearArcade,
      shiftUp = sharedFunctions.warnCannotShiftSequential,
      shiftDown = sharedFunctions.warnCannotShiftSequential,
      shiftToGearIndex = sharedFunctions.switchToRealisticBehavior
    },
    realistic = {
      inGear = updateInGear,
      shiftUp = shiftUp,
      shiftDown = shiftDown,
      shiftToGearIndex = shiftToGearIndex
    }
  }

  modes = {}
  modeLookup = {}
  for letter in (jbeamData.automaticModes or "PRNDS"):gmatch(".") do
    if deviceModes[letter] then
      table.insert(modes, letter)
      modeLookup[letter] = #modes
    end
  end

  brakes.wheels = {}
  for _, wd in pairs(wheels.wheels) do
    table.insert(brakes.wheels, wd)
  end
  --rises gently so the hand-over can not be felt, drops quickly
  regenSmoother = newTemporalSmoothing(1200, 500)

  local start = jbeamData.defaultAutomaticMode or "N"
  applyMode(modeLookup[start] and start or modes[1])
end

local function getState()
  return {grb_mde = mode}
end

local function setState(data)
  if data.grb_mde then
    applyMode(data.grb_mde)
  end
end

M.init = init
M.gearboxBehaviorChanged = gearboxBehaviorChanged
M.shiftUp = shiftUp
M.shiftDown = shiftDown
M.shiftToGearIndex = shiftToGearIndex
M.updateGearboxGFX = nop
M.getGearName = getGearName
M.getGearPosition = getGearPosition
M.sendTorqueData = sendTorqueData
M.getState = getState
M.setState = setState

return M
