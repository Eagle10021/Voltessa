--Keeps hybrid and electric vehicles alike on every screen in BeamMP.
--The owner sends one short text with gear, engine state, charge and electric braking; copies on other computers follow it.
--Without BeamMP nothing happens here.
local M = {}
M.type = "auxiliary"
M.defaultOrder = 600 --after the pedals and gears are worked out

local floor, abs = math.floor, math.abs

--selector positions as the shift logic numbers them
local gearIndices = {R = -1, N = 0, P = 1, D = 2, S = 3, ["2"] = 4, ["1"] = 5}
--values that change all the time and are worked out on each computer anyway
local privateValues = {"ecvtCharge", "ecvtElectric", "ecvtBatteryPower", "ecvtEnginePower", "ecvtMotorPower", "ecvtRegen", "ecvtEngineThrottle", "ecvtRegenFactor",
  "evMotorTemp", "evBatteryTemp", "evAuxPower",
  "hxBar1", "hxBar2", "hxBar3", "hxBar4", "hxBar5", "hxCore", "hxFlow", "hxSpin"}

local gearbox, battery
local isHybrid = false
local beat, beatTimer = 0, 0
local shiftTimer = 0
local received
local excluded = false

local function exclude()
  local sync = rawget(_G, "MPElectricsVE")
  if sync and sync.excludeElectric then
    for i = 1, #privateValues do
      sync.excludeElectric(privateValues[i])
    end
    excluded = true
  end
end

local function send(dt)
  --the last character changes every few seconds, so players who join later get the state as well
  beatTimer = beatTimer + dt
  if beatTimer > 5 then
    beatTimer = 0
    beat = 1 - beat
  end
  local charge = battery and battery.energyCapacity > 0 and battery.storedEnergy / battery.energyCapacity or 0
  local regen = isHybrid and (gearbox.regenRequest or 0) / math.max(gearbox.maxRegenTorque or 1, 1) or 0
  electrics.values.ecvtSync = string.format("%s|%d|%d|%d|%d", electrics.values.gear or "N", isHybrid and gearbox.engineOn and 1 or 0, floor(charge * 100 + 0.5), floor(regen * 10 + 0.5), beat)
end

local function follow(dt)
  local text = electrics.values.ecvtSync
  if type(text) == "string" and text ~= received then
    local gear, engineOn, charge, regen = text:match("^([^|]*)|(%d)|(%d+)|(%d+)|")
    if gear then
      received = text
      M.gear = gear
      M.charge = tonumber(charge) / 100
      if isHybrid then
        gearbox.netEngineOn = engineOn == "1"
        gearbox.netRegen = tonumber(regen) / 10
      end
      if battery and battery.energyCapacity > 0 and abs(battery.storedEnergy / battery.energyCapacity - M.charge) > 0.015 then
        battery:setStoredEnergy(battery.energyCapacity * M.charge)
      end
    end
  end

  --the pedals arrive already sorted into throttle and brake, the arcade logic would swap them again
  local main = controller.mainController
  if electrics.values.gearboxMode == "arcade" and main.setGearboxMode then
    main.setGearboxMode("realistic")
  end
  shiftTimer = math.max(shiftTimer - dt, 0)
  local index = M.gear and gearIndices[M.gear]
  if index and electrics.values.gear ~= M.gear and shiftTimer <= 0 then
    shiftTimer = 0.3
    main.shiftToGearIndex(index)
  end
end

local function updateGFX(dt)
  if not v.mpVehicleType then
    return
  end
  if not excluded then
    exclude()
  end
  if v.mpVehicleType == "R" then
    follow(dt)
  else
    if received then
      --the vehicle changed hands and belongs to this computer now
      received, M.gear = nil, nil
      gearbox.netEngineOn, gearbox.netRegen = nil, nil
    end
    send(dt)
  end
end

--MG1 cranks the engine, so the starter and ignition of the copy must not work against the e-CVT
local function guardEngine(engine)
  for _, name in ipairs({"activateStarter", "cutIgnition", "setIgnition"}) do
    local original = engine[name]
    if original then
      engine[name] = function(...)
        if v.mpVehicleType ~= "R" then
          return original(...)
        end
      end
    end
  end
end

local function reset()
  received = nil
  shiftTimer = 0
end

local function init()
end

local function initLastStage()
  gearbox = powertrain.getDevice("gearbox")
  isHybrid = gearbox ~= nil and gearbox.type == "ecvtGearbox"
  gearbox = gearbox or {}
  battery = nil
  for _, storage in pairs(energyStorage.getStorages()) do
    if storage.type == "electricBattery" then
      battery = storage
    end
  end
  --BeamMP leaves out every value that a device names in a field like this
  for i = 1, #privateValues do
    gearbox["private" .. i .. "ElectricsName"] = privateValues[i]
  end
  if isHybrid then
    guardEngine(powertrain.getDevice("mainEngine"))
  end
end

M.init = init
M.initLastStage = initLastStage
M.reset = reset
M.updateGFX = updateGFX

return M
