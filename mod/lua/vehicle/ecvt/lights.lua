--Drives the lights and the visible rotor of the drive units.
local M = {}

local abs = math.abs
local min = math.min
local max = math.max
local barNames = {"hxBar1", "hxBar2", "hxBar3", "hxBar4", "hxBar5"}

--power in kW, positive while driving; charge 0..1; motorRPM signed
local function update(state, dt, ready, power, fullPower, charge, motorRPM)
  local values = electrics.values
  state.time = ((state.time or 0) + dt) % 1
  state.smooth = (state.smooth or 0) + (power - (state.smooth or 0)) * min(dt * 8, 1)
  local load = state.smooth / max(fullPower, 1)

  --0 is off, up to 0.5 the blue drive pattern, above that the green recovery pattern
  --every change swaps a material, so the pattern holds on until the power is clearly gone or reversed
  local last = state.flow or 0
  local flow = 0
  if ready then
    if load > (last == 0.4 and 0.004 or 0.015) then
      flow = 0.4
    elseif load < (last == 1 and -0.004 or -0.015) then
      flow = 1
    end
  end
  state.flow = flow
  values.hxFlow = flow
  state.hot = abs(load) > (state.hot and 0.18 or 0.3)
  values.hxCore = ready and (state.hot and 1 or 0.4) or 0

  --five charge bars: the next one blinks while charging, the last one turns red when nearly empty
  local filled = min(max(charge, 0), 1) * 5
  for i = 1, 5 do
    local value = 0
    if ready then
      if filled >= i - 0.5 or i == 1 and filled > 0.05 then
        value = 0.4
      end
      if flow == 1 and value == 0 and filled >= i - 1.5 and state.time < 0.5 then
        value = 0.4
      end
      if i == 1 and charge < 0.12 and flow ~= 1 then
        value = state.time < 0.5 and 1 or 0
      end
    end
    values[barNames[i]] = value
  end

  --slowed down so the bars stay readable instead of flickering at full speed
  local rpm = motorRPM or 0
  state.angle = ((state.angle or 0) + 1500 * rpm / (abs(rpm) + 2500) * dt) % 360
  values.hxSpin = state.angle
end

M.update = update
return M
