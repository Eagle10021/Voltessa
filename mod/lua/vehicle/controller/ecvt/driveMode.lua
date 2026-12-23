--Drive modes of the hybrids, as real plug-ins have them.
--  auto   : electric until the battery is low, the engine joins when the pedal is floored
--  ev     : electric only, the engine stays off whatever the pedal does, until the battery is low
--  hold   : keeps the present charge for later, driving as a regular hybrid
--  charge : the engine also fills the battery while driving, up to 80 %
--Brake mode B slows the car harder when the accelerator is let go and works in every hybrid.
local M = {}
M.type = "auxiliary"

local ORDER = {"auto", "ev", "hold", "charge"}
local TITLES = {auto = "Auto", ev = "EV", hold = "Hold", charge = "Charge"}
local TEXTS = {
  auto = "Auto: electric first, engine when needed",
  ev = "EV mode: electric only",
  hold = "Hold: keeps the charge for later",
  charge = "Charge: the engine fills the battery to 80 %"
}

local gearbox
local registered = false

local function say(text)
  guihooks.message(text, 3, "voltessa.driveMode")
end

local function set(mode)
  if not gearbox or not TITLES[mode] then
    return
  end
  if not gearbox.plugIn then
    say("Drive modes need the plug-in battery")
    return
  end
  gearbox.driveMode = mode
  --hold takes the charge of the moment it is chosen
  gearbox.heldCharge = nil
  if mode == "ev" and gearbox.depleted then
    say("Battery too low for EV mode, the engine helps until it is charged")
  else
    say(TEXTS[mode])
  end
end

local function next()
  local at = 1
  for i = 1, #ORDER do
    if gearbox and gearbox.driveMode == ORDER[i] then
      at = i
    end
  end
  set(ORDER[at % #ORDER + 1])
end

local function toggleElectric()
  set(gearbox and gearbox.driveMode == "ev" and "auto" or "ev")
end

local function toggleBrakeMode()
  if gearbox then
    gearbox.brakeMode = not gearbox.brakeMode
    say(gearbox.brakeMode and "B: strong braking when lifting off" or "B off: normal lift-off")
  end
end

local function registerMenu()
  if registered or not core_quickAccess or not gearbox then
    return
  end
  registered = true
  core_quickAccess.addEntry(
    {
      level = "/root/playerVehicle/vehicleFeatures/",
      generator = function(entries)
        if not gearbox then
          return
        end
        if gearbox.plugIn then
          table.insert(
            entries,
            {title = "Hybrid: " .. TITLES[gearbox.driveMode], icon = "charge", priority = 41, uniqueID = "voltessaDriveMode", onSelect = function()
              next()
              return {"reload"}
            end}
          )
        end
        table.insert(
          entries,
          {title = "Brake mode B: " .. (gearbox.brakeMode and "on" or "off"), icon = "charging", priority = 42, uniqueID = "voltessaBrakeMode", onSelect = function()
            toggleBrakeMode()
            return {"reload"}
          end}
        )
      end
    }
  )
end

local function initLastStage()
  local device = powertrain.getDevice("gearbox")
  gearbox = device and device.type == "ecvtGearbox" and device or nil
  registerMenu()
end

M.init = function() end
M.initLastStage = initLastStage
M.set = set
M.next = next
M.toggleElectric = toggleElectric
M.toggleBrakeMode = toggleBrakeMode

return M
