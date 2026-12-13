-- Mixes hybrid and electric vehicles into the AI traffic.
-- Registers with the traffic system like the police does, so the rest of the traffic stays as the player set it up.

local M = {}

local FILE = "settings/voltessa.json"
-- raised when this file changes, so that the menu page replaces an older running copy
local VERSION = 1
-- the traffic system leaves room for this share of special vehicles
local MAX_SHARE = 0.4
local DEFAULTS = {share = 0.25}

-- how common each model is; mostly newer cars, with a rare converted classic
local MODELS = {
  vivace = 6, sunburst2 = 6, etk800 = 5, lansdale = 4, pickup = 4, bastion = 3, midsize = 3,
  etkc = 2, van = 2, roamer = 2, covet = 1.5, etki = 1, fullsize = 1, citybus = 1, legran = 0.7, pessima = 0.7,
  bx = 0.5, wendover = 0.5, hopper = 0.5, midtruck = 0.5, md_series = 0.5, sbr = 0.3, scintilla = 0.2, miramar = 0.2,
  autobello = 0.2, pigeon = 0.2, wigeon = 0.1, barstow = 0.1, moonhawk = 0.1, bluebuck = 0.1,
}
-- regular hybrids outsell plug-ins by far
local CONFIGS = {hybrid_ecvt = 45, electric = 40, plugin_hybrid = 15}

local stored

local function load()
  if not stored then
    stored = jsonReadFile(FILE) or {}
    if type(stored.share) ~= "number" then
      stored.share = DEFAULTS.share
    end
    stored.share = clamp(stored.share, 0, MAX_SHARE)
  end
  return stored
end

local function pick(weights)
  local total = 0
  for _, weight in pairs(weights) do
    total = total + weight
  end
  local spot = math.random() * total
  for _, key in ipairs(tableKeysSorted(weights)) do
    spot = spot - weights[key]
    if spot <= 0 then
      return key
    end
  end
end

-- the remainder is left to chance, so a small share still shows up now and then
local function desiredCount(amount)
  local exact = amount * load().share
  local count = math.floor(exact)
  if math.random() < exact - count then
    count = count + 1
  end
  return count
end

local function buildGroup(count)
  local group, models = {}, shallowcopy(MODELS)
  for _ = 1, count * 4 do
    if #group >= count or not next(models) then
      break
    end
    local model = pick(models)
    local data = core_vehicles.getModel(model)
    local configs = {}
    for key, weight in pairs(CONFIGS) do
      if data and data.configs and data.configs[key] then
        configs[key] = weight
      end
    end
    if next(configs) then
      table.insert(group, {model = model, config = pick(configs)})
      -- the same model twice in a row is unlikely
      models[model] = models[model] * 0.1
    else
      models[model] = nil
    end
  end
  return group
end

local function onTrafficSpecialVehiclesProviders()
  gameplay_traffic.registerSpecialVehicleProvider({
    name = "voltessa",
    priority = 1, -- police and taxis choose first
    minTotalAmount = 2,
    getDesiredCount = desiredCount,
    buildGroup = buildGroup,
  })
end

local function uiState()
  return {share = load().share, maxShare = MAX_SHARE}
end

local function uiSet(share)
  if type(share) == "number" then
    load().share = clamp(share, 0, MAX_SHARE)
    jsonWriteFile(FILE, stored, true)
  end
  return uiState()
end

local function onExtensionUnloaded()
  if gameplay_traffic and gameplay_traffic.unregisterSpecialVehicleProvider then
    gameplay_traffic.unregisterSpecialVehicleProvider("voltessa")
  end
end

M.VERSION = VERSION
M.onTrafficSpecialVehiclesProviders = onTrafficSpecialVehiclesProviders
M.onExtensionUnloaded = onExtensionUnloaded
M.uiState = uiState
M.uiSet = uiSet

return M
