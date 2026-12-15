--Launch mode for hybrid and electric vehicles.
--Standing still in drive with the brake and the accelerator both fully pressed winds the drive up: the motor
--preloads the driveline against the brakes, a hybrid's engine revs and charges, and a charge builds over about
--2.5 seconds. Letting go of the brake with the accelerator still down releases it as extra motor torque and
--battery power for a few seconds. Only a person's driving arms it, the AI never does.
local M = {}
M.type = "auxiliary"
M.defaultOrder = 75 --after slipControl, before the pedals are read

local min, max, abs = math.min, math.max, math.abs

local WIND_TIME = 2.5 --seconds to a full charge
local MAX_BOOST = 0.6 --extra motor torque at a full charge, as a share of the normal figure
local HOLD_PEDAL = 0.9
local MIN_CHARGE = 0.25
local COOLDOWN = 4

local drives = {}
local state = "idle"
local charge = 0
local level, timer, length = 0, 0, 0
local announced = false

local function setDrives(hold, boost)
  for i = 1, #drives do
    drives[i].launchHold = hold
    drives[i].launchBoost = boost
  end
end

local function inDrive()
  local gear = electrics.values.gear
  return gear ~= nil and gear ~= "P" and gear ~= "R" and gear ~= "N" and gear ~= 0
end

local function byPerson()
  local mode = ai and ai.mode or "disabled"
  return mode == "disabled"
end

local function updateGFX(dt)
  if #drives == 0 then
    return
  end
  local values = electrics.values
  local throttle = values.throttle_input or 0
  local brake = values.brake_input or 0
  local speed = abs(values.wheelspeed or 0)
  local ready = (values.ignitionLevel or 0) > 1 and inDrive() and byPerson()

  if state == "idle" then
    charge = max(charge - dt, 0)
    if ready and speed < 0.5 and throttle >= HOLD_PEDAL and brake >= HOLD_PEDAL then
      state, announced = "winding", false
    end
  elseif state == "winding" then
    local before = charge
    charge = min(charge + dt / WIND_TIME, 1)
    if charge < 1 and math.floor(charge * 5) > math.floor(before * 5) then
      guihooks.message(string.format("Launch: winding up %d %%", math.floor(charge * 100 + 0.5)), 1, "voltessa.launch")
    end
    if charge >= 1 and not announced then
      announced = true
      guihooks.message("Launch ready: let go of the brake", 2, "voltessa.launch")
    end
    if not ready or speed > 2 or throttle < 0.5 then
      state = "idle"
    elseif brake < 0.3 then
      if charge >= MIN_CHARGE then
        state = "boost"
        level = MAX_BOOST * charge
        length = 2 + 2.5 * charge
        timer = 0
        guihooks.message("Launch", 1.5, "voltessa.launch")
      else
        state = "idle"
      end
    end
  elseif state == "boost" then
    timer = timer + dt
    charge = 0
    if throttle < 0.4 or timer >= length or speed > 45 or not ready then
      state, timer = "cool", 0
    end
  elseif state == "cool" then
    timer = timer + dt
    if timer >= COOLDOWN then
      state = "idle"
    end
  end

  local boost = 0
  if state == "boost" then
    --full strength, then eases off over the last 0.6 seconds
    boost = level * min(max((length - timer) / 0.6, 0), 1)
  end
  setDrives(state == "winding", boost)
  values.launchCharge = charge
  values.launchBoost = boost
  values.launchActive = state == "winding" or state == "boost"
end

local function reset()
  state, charge, level, timer, announced = "idle", 0, 0, 0, false
  setDrives(false, 0)
end

local function initLastStage()
  drives = {}
  for _, device in pairs(powertrain.getDevices()) do
    if device.type == "ecvtGearbox" or device.type == "electricReducer" then
      table.insert(drives, device)
    end
  end
  reset()
end

M.init = function() end
M.initLastStage = initLastStage
M.reset = reset
M.updateGFX = updateGFX

return M
