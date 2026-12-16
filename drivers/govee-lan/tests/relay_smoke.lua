-- Smoke test of src/relay.lua against a fake relay (TCP on 127.0.0.1), with the runtime's cosock
-- over luasocket. Hub-only cosock channels are stubbed.
-- Usage (from the driver directory): lua5.3 tests/relay_smoke.lua <ok|codes|unauthorized|down|garbage|encode|invalid|hang> <port>

local libs = assert(os.getenv("ST_LUA_LIBS"), "ST_LUA_LIBS must be set")
package.path = table.concat({ "src/?.lua", "tests/?.lua", libs .. "/?.lua", package.path }, ";")
for _, name in ipairs({ "capability", "environment_update", "device_lifecycle", "driver_lifecycle" }) do
  package.preload["cosock.socket." .. name] = function() return {} end
end
package.preload["cosock.timer"] = function() return {} end

local cosock = require "cosock"
local relay = require "relay"
local h = require "helpers"
local socket = cosock.socket

local mode, port = arg[1], math.tointeger(tonumber(arg[2]))
assert(mode and port, "usage: relay_smoke.lua <mode> <port>")

local DEVICE = "3C:E1:00:00:00:00:00:01"
local STATUS_BODY = '{"on":true,"brightness":50,"color":{"r":1,"g":2,"b":3},"color_temp_k":0}'
local LIST_BODY = '[{"device":"' .. DEVICE .. '","sku":"H6008","ip":"192.168.1.50","last_seen":"2026-11-13T10:00:00Z"}]'

local paths = {}
local status_codes = { 504, 404, 503 }
local status_calls = 0

-- Returns the HTTP code and body the fake sends for a path.
local function answer(path)
  if mode == "garbage" then return 200, "not json" end
  if mode == "invalid" then
    if path == "/bridge/govee/devices" then
      return 200, '[{"device":7,"sku":"H6008"},{"sku":"H6008"},{"device":"A","sku":"H6008","ip":"1.2.3.4"},{"device":"B","ip":5}]'
    end
    if path:find("missing_on", 1, true) then return 200, '{"brightness":50,"color":{"r":1,"g":2,"b":3},"color_temp_k":0}' end
    if path:find("bright", 1, true) then return 200, '{"on":true,"brightness":101,"color":{"r":1,"g":2,"b":3},"color_temp_k":0}' end
    if path:find("color", 1, true) then return 200, '{"on":true,"brightness":50,"color":{"r":256,"g":2,"b":3},"color_temp_k":0}' end
    return 200, '{"on":true,"brightness":50,"color":{"r":1,"g":2,"b":3},"color_temp_k":-1}'
  end
  if path == "/bridge/govee/devices" then
    if mode == "codes" then return 404, "" end
    return 200, LIST_BODY
  end
  if mode == "codes" then
    status_calls = status_calls + 1
    return status_codes[status_calls], ""
  end
  return 200, STATUS_BODY
end

local function serve(conn)
  conn:settimeout(2)
  local request_line = conn:receive("*l")
  local token
  while true do
    local line = conn:receive("*l")
    if not line or line == "" then break end
    local name, value = line:match("^([^:]+):%s*(.-)%s*$")
    if name and name:lower() == "x-oikia-bridge-token" then token = value end
  end
  local path = request_line and request_line:match("^GET (%S+) HTTP")
  local code, body = 401, ""
  if path and token == "t" then
    paths[#paths + 1] = path
    code, body = answer(path)
  end
  conn:send(string.format("HTTP/1.1 %d X\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s", code, #body, body))
  conn:close()
end

if mode == "hang" then
  -- Accepts the connection and never answers.
  local server = assert(socket.tcp())
  pcall(server.setoption, server, "reuseaddr", true)
  assert(server:bind("127.0.0.1", port))
  assert(server:listen(8))
  cosock.spawn(function()
    local held = {}
    while true do
      local conn = server:accept()
      if not conn then break end
      held[#held + 1] = conn
    end
  end, "fake-relay")
elseif mode ~= "down" then
  local server = assert(socket.tcp())
  pcall(server.setoption, server, "reuseaddr", true)
  assert(server:bind("127.0.0.1", port))
  assert(server:listen(8))
  cosock.spawn(function()
    while true do
      local conn = server:accept()
      if not conn then break end
      pcall(serve, conn)
    end
  end, "fake-relay")
end

local function fail(what, err)
  print("FAIL relay_smoke " .. mode .. ": " .. what .. (err and (": " .. tostring(err)) or ""))
  os.exit(1)
end

local function expect(label, value, result, reason, want_result, want_reason)
  h.eq(result, want_result, label .. " result")
  h.eq(reason, want_reason, label .. " reason")
  return value
end

cosock.spawn(function()
  local ok, err = pcall(function()
    h.eq(relay.configured(), false, "not configured at first")
    relay.configure({ host = " 127.0.0.1 ", port = tostring(port), token = mode == "unauthorized" and "x" or "t" })
    h.eq(relay.configured(), true, "configured")

    if mode == "ok" then
      local list, result, reason = relay.fetch_devices()
      expect("devices", list, result, reason, "ok", nil)
      h.eq(#list, 1, "one device")
      h.eq(list[1].device, DEVICE, "device id")
      local status
      status, result, reason = relay.fetch_status(DEVICE)
      expect("status", status, result, reason, "ok", nil)
      h.eq(status.brightness, 50, "brightness")
      h.eq(paths[2], "/bridge/govee/devices/" .. DEVICE .. "/status", "status path")
    elseif mode == "codes" then
      local status, result, reason = relay.fetch_status(DEVICE)
      h.eq(status, nil, "504 no status")
      expect("504", nil, result, reason, "no_answer", "HTTP 504")
      status, result, reason = relay.fetch_status(DEVICE)
      expect("404", status, result, reason, "unknown_device", "HTTP 404")
      status, result, reason = relay.fetch_status(DEVICE)
      expect("503", status, result, reason, "unreachable", "HTTP 503")
      local list
      list, result, reason = relay.fetch_devices()
      h.eq(list, nil, "404 no list")
      expect("devices 404", nil, result, reason, "unreachable", "no Govee route on the relay")
    elseif mode == "unauthorized" then
      local list, result, reason = relay.fetch_devices()
      h.eq(list, nil, "401 no list")
      expect("401", nil, result, reason, "unreachable", "HTTP 401")
    elseif mode == "down" then
      local started = os.time()
      local list, result, reason = relay.fetch_devices()
      h.eq(list, nil, "down no list")
      h.eq(result, "unreachable", "down result")
      h.truthy(reason, "down reason")
      h.truthy(os.time() - started <= 5, "down returns within 5 s")
    elseif mode == "encode" then
      local id = "a b/c"
      local status, result, reason = relay.fetch_status(id)
      h.eq(status.on, true, "encoded status")
      expect("encode", status, result, reason, "ok", nil)
      h.eq(paths[1], "/bridge/govee/devices/a%20b%2Fc/status", "encoded path")
    elseif mode == "invalid" then
      local list, result, reason = relay.fetch_devices()
      expect("devices", list, result, reason, "ok", nil)
      h.eq(#list, 1, "malformed entries dropped")
      h.eq(list[1].device, "A", "kept entry")
      for _, id in ipairs({ "missing_on", "bright", "color", "kelvin" }) do
        local status
        status, result, reason = relay.fetch_status(id)
        h.eq(status, nil, id .. " no status")
        expect(id, nil, result, reason, "unreachable", "invalid answer")
      end
    elseif mode == "hang" then
      local started = os.time()
      local status, result, reason = relay.fetch_status(DEVICE)
      h.eq(status, nil, "hang no status")
      h.eq(result, "unreachable", "hang result")
      h.truthy(reason, "hang reason")
      h.truthy(os.time() - started <= 6, "hang returns within the timeout")
    elseif mode == "garbage" then
      local list, result, reason = relay.fetch_devices()
      h.eq(list, nil, "garbage no list")
      expect("garbage devices", nil, result, reason, "unreachable", "invalid answer")
      local status
      status, result, reason = relay.fetch_status(DEVICE)
      h.eq(status, nil, "garbage no status")
      expect("garbage status", nil, result, reason, "unreachable", "invalid answer")
    else
      error("unknown mode " .. mode)
    end
  end)
  if not ok then fail("assertion", err) end
  print("ok")
  os.exit(0)
end, "driver")

cosock.run()
