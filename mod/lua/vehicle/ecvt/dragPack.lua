--Drag pack: overdriven cells for the strip. They heat much faster than a road pack, never hold back when hot, and can
--go into thermal runaway: from 50 C each second carries a rising chance (about 3 % at 60 C, 11 % at 70 C, 25 % at 80 C),
--and a full-power pull can find a weak cell at any temperature (0.4 % a second). A runaway vents smoke for a few
--seconds, then the pack burns and the motor loses its power. A vehicle reset puts in fresh cells.
local M = {}

local min, max, random = math.min, math.max, math.random

local SMOKE_TIME = 3

--true when the battery part is a drag pack; also collects the pack's flammable nodes
function M.setup(device, battery)
  local data = v and v.data and v.data[device.batteryName]
  if not (data and data.dragCells) then
    device.drag = nil
    return
  end
  local cells = {}
  for _, node in pairs(v.data.nodes or {}) do
    if node.dragCell then
      cells[#cells + 1] = node.cid
    end
  end
  device.drag = {cells = cells, risk = 0, runaway = nil, warned = false}
  local pack = device.pack
  --thin cells with little mass and cooling: rated for well under the motor's power, so a pull heats them fast
  pack.power = pack.power * 0.55
  pack.capacity = pack.capacity * 0.4
  pack.coolingPower = pack.coolingPower * 0.5
end

local function message(text)
  guihooks.message(text, 6, "voltessaDragPack", "warning")
end

local function ignite(drag, temperature)
  if not fire then
    return
  end
  if #drag.cells == 0 then
    if not temperature then
      fire.igniteRandomNode()
    end
    return
  end
  for _, cid in ipairs(drag.cells) do
    local node = fire.flammableNodes and fire.flammableNodes[cid]
    fire.igniteNode(cid, temperature and node and temperature(node) or nil)
  end
end

--called every graphics step after the pack temperature; draw is the share of the pack's power in use (0 to 1+).
--Returns the torque share left (0 once the pack burns).
function M.update(device, dt, draw)
  local drag = device.drag
  if not drag then
    return 1
  end
  local pack = device.pack
  if drag.runaway then
    drag.runaway = drag.runaway + dt
    if not drag.burning and drag.runaway >= SMOKE_TIME then
      drag.burning = true
      ignite(drag)
      message("Drag pack fire! Get out of the car.")
    end
    return 0
  end

  local t = pack.temperature
  if t > 45 and not drag.warned then
    drag.warned = true
    message(string.format("Drag pack at %d C: let it cool before the next run", t))
  elseif t < 40 then
    drag.warned = false
  end
  local chance = (t > 50 and 0.25 * min((t - 50) / 30, 1.5) ^ 2 or 0) + (draw > 0.9 and 0.004 or 0)
  if chance > 0 and random() < chance * dt then
    drag.runaway = 0
    --venting: the cells smoke before they light
    ignite(drag, function(node) return (node.smokePoint + node.flashPoint) / 2 end)
    message("Drag pack thermal runaway: cells venting!")
    return 0
  end
  return 1
end

return M
