--Warning sounds of quiet cars at low speed: a hum outside when driving forward, a pulsing two-tone hum outside in
--reverse, and the soft repeating chime some makers play in the cabin while reverse is selected.
local M = {}
M.type = "auxiliary"

local abs, min, max = math.abs, math.min, math.max

local REVERSE = {R = true}
local SILENT = {P = true, N = true}

local forward, reverse, chime
local state = "off"
local chiming = false
local fade = 0
local maxSpeed, forwardVolume, reverseVolume, chimeVolume = 7, 0.3, 0.6, 0

local function stop()
  for _, sound in ipairs({forward, reverse, chime}) do
    obj:stopSFX(sound)
  end
  state, chiming, fade = "off", false, 0
end

local function updateGFX(dt)
  if not forward then
    return
  end
  local values = electrics.values
  local gear = values.gear
  local speed = abs(values.wheelspeed or 0)
  local wanted = "off"
  if (values.ignitionLevel or 0) > 1 and type(gear) == "string" and gear ~= "" and not SILENT[gear] then
    wanted = REVERSE[gear] and "reverse" or speed < maxSpeed + 1 and "forward" or "off"
  end

  if wanted ~= state then
    if state == "forward" then
      obj:stopSFX(forward)
    elseif state == "reverse" then
      obj:stopSFX(reverse)
    end
    if wanted == "forward" then
      obj:playSFX(forward)
    elseif wanted == "reverse" then
      obj:playSFX(reverse)
    end
    state, fade = wanted, 0
  end

  fade = min(fade + dt * 5, 1)
  if state == "forward" then
    obj:setVolumePitchCT(forward, forwardVolume, 1, min(speed / maxSpeed, 1), 0)
  elseif state == "reverse" then
    --rises a little with speed, so a moving car is told from a waiting one
    obj:setVolumePitchCT(reverse, reverseVolume * fade * (0.75 + 0.25 * min(speed / 3, 1)), 1 + 0.12 * min(speed / 6, 1), 0, 0)
  end

  --only the person in this car hears the chime
  local wantChime = state == "reverse" and chimeVolume > 0 and playerInfo.anyPlayerSeated == true
  if wantChime ~= chiming then
    chiming = wantChime
    if chiming then
      obj:playSFX(chime)
    else
      obj:stopSFX(chime)
    end
  end
  if chiming then
    obj:setVolumePitchCT(chime, chimeVolume, 1, 0, 0)
  end
end

local function initSounds(jbeamData)
  local refs = v.data.refNodes and v.data.refNodes[0] or {}
  local cabin = refs.ref or 0
  maxSpeed = jbeamData.warningMaxSpeed or 7
  forwardVolume = jbeamData.warningVolume or 0.3
  reverseVolume = min(max(tonumber(jbeamData.reverseVolume) or 60, 0), 100) / 100
  chimeVolume = (tonumber(jbeamData.reverseChime) or 0) > 0.5 and 0.35 or 0
  forward = obj:createSFXSource2("event:>Engine>Pedestrian Warning>Version_02", "AudioDefaultLoop3D", "voltessaForward", cabin, 0)
  reverse = obj:createSFXSource("art/sound/voltessa/reverse_hum.wav", "AudioDefaultLoop3D", "voltessaReverse", refs.back or cabin)
  chime = obj:createSFXSource("art/sound/voltessa/reverse_chime.wav", "AudioDefaultLoop3D", "voltessaChime", cabin)
  state, chiming = "off", false
end

M.init = function() end
M.initSounds = initSounds
M.reset = function()
  if forward then
    stop()
  end
end
M.updateGFX = updateGFX

return M
