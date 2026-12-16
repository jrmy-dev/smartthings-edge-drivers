-- Dyson HJ10 protocol mapping (docs/protocols/dyson-hj10.md) on decoded JSON tables.
-- Pure: no json, no socket, no SmartThings library, so it runs under plain Lua 5.3 in tests.

local M = {}

M.REQUEST_STATE = "REQUEST-CURRENT-STATE"
M.REQUEST_SENSORS = "REQUEST-PRODUCT-ENVIRONMENT-CURRENT-SENSOR-DATA"
M.REQUEST_FAULTS = "REQUEST-CURRENT-FAULTS"

M.FAN_MODES = { "off", "auto", "sleep", "low", "medium", "high" }
M.AIR_QUALITY_VALUES = {
  "unknown", "good", "moderate", "slightlyUnhealthy", "unhealthy", "veryUnhealthy", "hazardous",
}

-- A filter at or below this life (%) is reported as to be replaced.
local FILTER_REPLACE_AT = 10

-- US EPA 2024 PM2.5 breakpoints (µg/m³), upper bound of each category.
local AIR_QUALITY_BREAKPOINTS = {
  { 9.0, "good" },
  { 35.4, "moderate" },
  { 55.4, "slightlyUnhealthy" },
  { 125.4, "unhealthy" },
  { 225.4, "veryUnhealthy" },
}

-- Speed written for each manual fan mode.
local MODE_SPEEDS = { low = "0003", medium = "0006", high = "0009" }

function M.topics(product_type, serial)
  local root = product_type .. "/" .. serial
  return {
    current = root .. "/status/current",
    faults = root .. "/status/faults",
    command = root .. "/command",
  }
end

function M.request(msg, now_iso)
  return { msg = msg, time = now_iso }
end

function M.state_set(data, now_iso)
  return { msg = "STATE-SET", time = now_iso, ["mode-reason"] = "LAPP", data = data }
end

function M.new_model()
  return { product = {}, env = {}, faults = {} }
end

-- Folds one decoded message into the model. Returns "state", "env", "faults", or nil when the
-- message changes nothing the driver shows.
function M.apply(model, message)
  if type(message) ~= "table" then return nil end
  local msg = message.msg
  if msg == "CURRENT-STATE" or msg == "STATE-CHANGE" then
    local state = message["product-state"]
    if type(state) ~= "table" then return nil end
    local changed = false
    for key, value in pairs(state) do
      -- STATE-CHANGE carries [previous, current] pairs; the device also sends some where every
      -- pair is equal, which change nothing.
      if type(value) == "table" then value = value[2] end
      if type(value) == "string" and model.product[key] ~= value then
        model.product[key] = value
        changed = true
      end
    end
    if msg == "STATE-CHANGE" and not changed then return nil end
    return "state"
  elseif msg == "ENVIRONMENTAL-CURRENT-SENSOR-DATA" then
    local data = message.data
    if type(data) ~= "table" then return nil end
    for key, value in pairs(data) do
      if type(value) == "string" then model.env[key] = value end
    end
    return "env"
  elseif msg == "CURRENT-FAULTS" then
    model.faults = {}
    for _, group in ipairs({ "product-errors", "product-warnings", "module-errors", "module-warnings" }) do
      if type(message[group]) == "table" then
        for key, value in pairs(message[group]) do model.faults[key] = value end
      end
    end
    return "faults"
  end
  return nil
end

-- "0003" -> 3; nil for "AUTO", "INV", "OFF" or a missing key.
local function number_of(value)
  if type(value) ~= "string" or not value:match("^%d+$") then return nil end
  return math.tointeger(tonumber(value))
end

local function percent_of(value)
  local n = number_of(value)
  if n == nil then return nil end
  return math.min(n, 100)
end

local function fan_mode(p)
  if p.fpwr == "OFF" then return "off" end
  if p.nmod == "ON" then return "sleep" end
  if p.auto == "ON" then return "auto" end
  local speed = number_of(p.fnsp)
  if speed == nil then return nil end
  if speed <= 3 then return "low" end
  if speed <= 7 then return "medium" end
  return "high"
end

local function air_quality(fine_dust)
  if fine_dust == nil then return "unknown" end
  for _, breakpoint in ipairs(AIR_QUALITY_BREAKPOINTS) do
    if fine_dust <= breakpoint[1] then return breakpoint[2] end
  end
  return "hazardous"
end

local function filter_status(life)
  if life == nil then return nil end
  return life <= FILTER_REPLACE_AT and "replace" or "normal"
end

-- The SmartThings view of the model. A nil field is unknown and not emitted.
function M.values(model)
  local p, env = model.product, model.env
  local v = {}
  if p.fpwr ~= nil then v.switch = p.fpwr == "ON" and "on" or "off" end
  v.fan_mode = fan_mode(p)
  -- Power off keeps the last speed shown: the switch is the power truth, and a 0 % would stay
  -- on screen after the purifier comes back on in auto (no speed reported).
  local speed = p.fpwr ~= "OFF" and number_of(p.fnsp)
  if speed then v.percent = math.min(speed * 10, 100) end
  v.fine_dust = number_of(env.p25r) or number_of(env.pm25)
  v.dust = number_of(env.p10r) or number_of(env.pm10)
  v.air_quality = air_quality(v.fine_dust)
  v.hepa_life = percent_of(p.hflr)
  v.carbon_life = percent_of(p.cflr)
  v.hepa_status = filter_status(v.hepa_life)
  v.carbon_status = filter_status(v.carbon_life)
  return v
end

local STATE_KEYS = {
  "switch", "fan_mode", "percent", "hepa_life", "hepa_status", "carbon_life", "carbon_status",
}

-- The values to emit for a message kind, as a list of {key, value}; records them in `emitted`
-- (key -> last emitted value). `force` emits unchanged state values again (dust stays gated).
-- PM2.5 is also emitted whenever the air quality category changes, so the two always agree.
function M.to_emit(kind, values, emitted, force)
  local out = {}
  local function put(key)
    if values[key] == nil then return end
    out[#out + 1] = { key, values[key] }
    emitted[key] = values[key]
  end
  if kind == "state" then
    for _, key in ipairs(STATE_KEYS) do
      local value = values[key]
      if value ~= nil and (force or M.significant("value", emitted[key], value)) then put(key) end
    end
  elseif kind == "env" then
    local quality_changed = M.significant("value", emitted.air_quality, values.air_quality)
    if M.significant("dust", emitted.fine_dust, values.fine_dust)
        or (quality_changed and values.fine_dust ~= nil) then
      put("fine_dust")
    end
    if M.significant("dust", emitted.dust, values.dust) then put("dust") end
    if quality_changed then put("air_quality") end
  end
  return out
end

-- The STATE-SET data for a SmartThings command, or nil and an error for invalid input.
function M.command(name, arg)
  if name == "on" then return { fpwr = "ON" } end
  if name == "off" then return { fpwr = "OFF" } end
  if name == "setAirPurifierFanMode" then
    if arg == "off" then return { fpwr = "OFF" } end
    if arg == "auto" then return { fpwr = "ON", auto = "ON", nmod = "OFF" } end
    if arg == "sleep" then return { fpwr = "ON", nmod = "ON" } end
    local speed = MODE_SPEEDS[arg]
    if speed then return { fpwr = "ON", auto = "OFF", nmod = "OFF", fnsp = speed } end
    return nil, "unsupported fan mode " .. tostring(arg)
  end
  if name == "setPercent" then
    if type(arg) ~= "number" or arg ~= arg or arg < 0 or arg > 100 then
      return nil, "percent out of range: " .. tostring(arg)
    end
    if arg == 0 then return { fpwr = "OFF" } end
    local speed = math.max(1, math.min(10, math.ceil(arg / 10)))
    return { fpwr = "ON", auto = "OFF", fnsp = string.format("%04d", speed) }
  end
  return nil, "unsupported command " .. tostring(name)
end

-- Whether a new value is worth an event. Dust levels drift by a unit or two between readings;
-- everything else is emitted on any change.
function M.significant(kind, last, new)
  if new == nil then return false end
  if last == nil then return true end
  if kind == "dust" then
    return math.abs(new - last) >= math.max(2, last * 0.1)
  end
  return new ~= last
end

return M
