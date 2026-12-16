-- The govee-lan driver's client of the optional state relay (docs/protocols/govee-lan.md): the
-- light list and the state of one light. Every call returns a value or nil, an outcome from govee.outcome and a short reason.
-- Never logs the token.

local cosock = require "cosock"
local http = cosock.asyncify "socket.http"
local ltn12 = require "ltn12"
local json = require "st.json"
local govee = require "govee"

local M = {}

-- The reference relay waits 2 s for the lights, so 4 s covers its answer without stalling the driver.
http.TIMEOUT = 4

local settings = { host = "", port = 8421, token = "" }

function M.configure(new)
  settings = {
    host = type(new.host) == "string" and new.host:match("^%s*(.-)%s*$") or "",
    port = tonumber(new.port) or 8421,
    token = type(new.token) == "string" and new.token or "",
  }
end

function M.configured()
  return settings.host ~= "" and settings.token ~= ""
end

-- Returns the body and the HTTP code, or nil, nil and a reason when there was no HTTP answer.
local function request(path)
  if not M.configured() then return nil, nil, "bridge preferences not set" end
  local chunks = {}
  local ok, result, code = pcall(http.request, {
    url = string.format("http://%s:%d%s", settings.host, settings.port, path),
    method = "GET",
    headers = { ["X-Oikia-Bridge-Token"] = settings.token },
    sink = ltn12.sink.table(chunks),
  })
  if not ok then return nil, nil, tostring(result) end
  if result == nil then return nil, nil, tostring(code) end
  if type(code) ~= "number" then return nil, nil, "no HTTP status" end
  return table.concat(chunks), code
end

-- Shared by both calls: `valid` tells whether a decoded 200 body has the expected shape.
local function get(path, valid)
  local body, code, err = request(path)
  if not body then return nil, govee.outcome(nil), err end
  local result = govee.outcome(code)
  if result ~= "ok" then return nil, result, "HTTP " .. code end
  local ok, decoded = pcall(json.decode, body)
  if not ok or not valid(decoded) then return nil, "unreachable", "invalid answer" end
  return decoded, "ok"
end

local function in_range(v, low, high)
  return type(v) == "number" and v >= low and (high == nil or v <= high)
end

local function valid_status(v)
  if type(v) ~= "table" or type(v.on) ~= "boolean" then return false end
  local c = v.color
  return in_range(v.brightness, 0, 100) and in_range(v.color_temp_k, 0)
    and type(c) == "table" and in_range(c.r, 0, 255) and in_range(c.g, 0, 255) and in_range(c.b, 0, 255)
end

function M.fetch_devices()
  local list, result, reason = get("/bridge/govee/devices", function(v) return type(v) == "table" end)
  -- A relay may serve other routes and not this one.
  if result == "unknown_device" then return nil, "unreachable", "no Govee route on the relay" end
  if not list then return nil, result, reason end
  local kept = {}
  for _, entry in ipairs(list) do
    if type(entry) == "table" and type(entry.device) == "string"
        and (entry.sku == nil or type(entry.sku) == "string")
        and (entry.ip == nil or type(entry.ip) == "string") then
      kept[#kept + 1] = entry
    end
  end
  return kept, "ok"
end

function M.fetch_status(device_id)
  local encoded = tostring(device_id):gsub("[^A-Za-z0-9:_%-]", function(c)
    return string.format("%%%02X", c:byte())
  end)
  return get("/bridge/govee/devices/" .. encoded .. "/status", valid_status)
end

return M
