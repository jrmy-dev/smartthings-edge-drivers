-- Assertions and fixture loading shared by the test suites.

local json = require "dkjson"

local M = {}

M.FIXTURES = "tests/fixtures/"

local function show(value)
  if type(value) == "string" then return string.format("%q", value) end
  if type(value) ~= "table" then return tostring(value) end
  local keys = {}
  for key in pairs(value) do keys[#keys + 1] = key end
  table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
  local parts = {}
  for _, key in ipairs(keys) do parts[#parts + 1] = tostring(key) .. "=" .. show(value[key]) end
  return "{" .. table.concat(parts, ", ") .. "}"
end

local function same(a, b)
  if type(a) ~= "table" or type(b) ~= "table" then return a == b end
  for key, value in pairs(a) do
    if not same(value, b[key]) then return false end
  end
  for key in pairs(b) do
    if a[key] == nil then return false end
  end
  return true
end

function M.eq(actual, expected, what)
  if not same(actual, expected) then
    error(string.format("%s: expected %s, got %s", what or "value", show(expected), show(actual)), 2)
  end
end

function M.truthy(value, what)
  if not value then error((what or "value") .. ": expected a true value", 2) end
end

function M.hex(bytes)
  return (bytes:gsub(".", function(c) return string.format("%02x", c:byte()) end))
end

local function read(name)
  local file = assert(io.open(M.FIXTURES .. name, "rb"))
  local text = file:read("a")
  file:close()
  return text
end

-- The recorded MQTT payload of a single-message fixture.
function M.fixture_payload(name)
  local entry = assert(json.decode(read(name)))
  return entry.payload
end

-- Every received payload of a log, in order.
function M.log_payloads(name)
  local payloads = {}
  for line in read(name):gmatch("[^\n]+") do
    local entry = assert(json.decode(line))
    if entry.kind == "rx" then payloads[#payloads + 1] = entry.payload end
  end
  return payloads
end

function M.log_names()
  return {
    "log-listen-20261103-121659.jsonl", "log-listen-20261103-121749.jsonl",
    "log-listen-20261103-122307.jsonl", "log-listen-20261103-122537.jsonl",
    "log-listen-20261103-123132.jsonl", "log-listen-20261103-123422.jsonl",
    "log-listen-20261103-125555.jsonl", "log-set-speed-20261103-122421.jsonl",
  }
end

return M
