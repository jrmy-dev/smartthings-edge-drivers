-- Smoke test of src/connection.lua against a fake Dyson broker on 127.0.0.1, with the runtime's
-- cosock over luasocket (lua5.3-socket). Hub-only cosock channels are stubbed.
-- Usage (from the driver directory): lua5.3 tests/connection_smoke.lua <mode> <port>
-- Modes: ok, badpw (CONNACK 5), silent (no answer to STATE-SET), drop (broker closes once).

local libs = assert(os.getenv("ST_LUA_LIBS"), "ST_LUA_LIBS must be set")
package.path = table.concat({ "src/?.lua", libs .. "/?.lua", package.path }, ";")
for _, name in ipairs({ "capability", "environment_update", "device_lifecycle", "driver_lifecycle" }) do
  package.preload["cosock.socket." .. name] = function() return {} end
end
package.preload["cosock.timer"] = function() return {} end

local cosock = require "cosock"
local json = require "st.json"
local connection = require "connection"
local dyson = require "dyson"
local mqtt = require "mqtt"
local socket = cosock.socket

local mode, port = arg[1], math.tointeger(tonumber(arg[2]))
assert(mode and port, "usage: connection_smoke.lua <mode> <port>")

local function fixture(name)
  local file = assert(io.open("tests/fixtures/" .. name, "rb"))
  local text = file:read("a")
  file:close()
  return json.encode(json.decode(text).payload)
end

local received, statuses, events, logged = {}, {}, {}, {}
local accepted = 0

-- Captures the driver's log lines to check that the password never appears.
local log = require "log"
for _, level in ipairs({ "debug", "info", "warn", "error" }) do
  local original = log[level]
  log[level] = function(message, ...)
    logged[#logged + 1] = tostring(message)
    return original(message, ...)
  end
end

local function read_raw(client)
  local first = client:receive(1)
  if not first then return nil end
  local length_bytes = ""
  repeat
    local byte = assert(client:receive(1))
    length_bytes = length_bytes .. byte
  until byte:byte() & 0x80 == 0
  local length = mqtt.decode_remaining_length(length_bytes, 1)
  return first .. length_bytes .. (length > 0 and assert(client:receive(length)) or "")
end

local function serve(client)
  client:settimeout(60)
  local state = { fpwr = "ON", auto = "ON", fnsp = "AUTO", nmod = "OFF" }
  while true do
    local raw = read_raw(client)
    if not raw then break end
    local kind = raw:byte(1) >> 4
    if kind == 1 then
      received[#received + 1] = "CONNECT"
      local refused = mode == "badpw" or not raw:find("secret", 1, true)
      client:send("\x20\x02\x00" .. (refused and "\x05" or "\x00"))
      if refused then break end
    elseif kind == 8 then
      -- Short topics: a one-byte remaining length, so the body starts at byte 3.
      local id, topic = string.unpack(">I2s2", raw, 3)
      received[#received + 1] = "SUBSCRIBE " .. topic
      client:send("\x90\x03" .. string.pack(">I2", id) .. "\x01")
    elseif kind == 3 then
      local p = mqtt.parse(raw)
      client:send(mqtt.puback(p.packet_id))
      local msg = json.decode(p.payload)
      received[#received + 1] = msg.msg
      if msg.msg == dyson.REQUEST_STATE then
        client:send(mqtt.publish("897/SER/status/current", fixture("current_state.json"), 0))
      elseif msg.msg == dyson.REQUEST_SENSORS then
        -- Two packets in one write: both must be read without another select wake-up.
        local sensors = fixture("environmental_current_sensor_data.json")
        client:send(mqtt.publish("897/SER/status/current", sensors, 1, 99)
          .. mqtt.publish("897/SER/status/current", sensors, 0))
      elseif msg.msg == dyson.REQUEST_FAULTS and mode == "drop" and accepted == 1 then
        break
      elseif msg.msg == "STATE-SET" and mode ~= "silent" then
        local pairs_ = {}
        for key, value in pairs(state) do pairs_[key] = { value, msg.data[key] or value } end
        client:send(mqtt.publish("897/SER/status/current",
          json.encode({ msg = "STATE-CHANGE", ["product-state"] = pairs_ }), 0))
      end
    elseif kind == 4 then
      received[#received + 1] = "PUBACK"
    elseif kind == 12 then
      client:send("\xd0\x00")
    elseif kind == 14 then
      received[#received + 1] = "DISCONNECT"
      break
    end
  end
  client:close()
end

local server = assert(socket.bind("127.0.0.1", port))
cosock.spawn(function()
  while true do
    local client = assert(server:accept())
    accepted = accepted + 1
    cosock.spawn(function() serve(client) end, "client")
  end
end, "broker")

local function count(list, value)
  local n = 0
  for _, item in ipairs(list) do if item == value then n = n + 1 end end
  return n
end

local function check(condition, what)
  if not condition then
    print(string.format("FAIL connection_smoke %s: %s", mode, what))
    print("  received: " .. table.concat(received, ", "))
    print("  events: " .. table.concat(events, ", "))
    os.exit(1)
  end
end

cosock.spawn(function()
  local conn = connection.start("test", {
    ip = "127.0.0.1", port = port, serial = "SER", password = "secret", product_type = "897",
  }, {
    on_status = function(online) statuses[#statuses + 1] = tostring(online) end,
    on_update = function(kind, model, force)
      local v = dyson.values(model)
      events[#events + 1] = string.format("%s:%s/%s/%s%s", kind, tostring(v.fan_mode),
        tostring(v.percent), tostring(v.fine_dust), force and "!" or "")
    end,
  })
  socket.sleep(1)
  connection.send_command(conn, { fpwr = "ON", auto = "OFF", fnsp = "0006" })
  socket.sleep(mode == "ok" and 1 or 7)
  connection.stop(conn)
  socket.sleep(0.5)

  for _, line in ipairs(logged) do check(not line:find("secret", 1, true), "password logged") end
  local joined_events = table.concat(events, " ")
  if mode == "ok" then
    check(table.concat(received, ",", 1, 6) == "CONNECT,SUBSCRIBE 897/SER/status/current,"
      .. "SUBSCRIBE 897/SER/status/faults,REQUEST-CURRENT-STATE,"
      .. "REQUEST-PRODUCT-ENVIRONMENT-CURRENT-SENSOR-DATA,REQUEST-CURRENT-FAULTS", "handshake order")
    check(count(received, "PUBACK") == 1 and count(received, "STATE-SET") == 1, "PUBACK and STATE-SET")
    check(received[#received] == "DISCONNECT", "DISCONNECT on stop")
    check(table.concat(statuses, ",") == "true", "online once")
    check(joined_events:find("state:auto/nil/nil!", 1, true), "CURRENT-STATE forced")
    check(select(2, joined_events:gsub("env:", "")) == 2, "both buffered sensor packets read")
    check(joined_events:find("state:medium/60/3!", 1, true), "STATE-CHANGE after a command forced")
  elseif mode == "badpw" then
    check(count(received, "CONNECT") == 2, "retried after 5 s")
    check(table.concat(statuses, ",") == "false,false", "offline")
    local refused = false
    for _, line in ipairs(logged) do
      if line:find("refused: wrong serial or local password", 1, true) then refused = true end
    end
    check(refused, "refusal logged")
  elseif mode == "silent" then
    check(count(received, "REQUEST-CURRENT-STATE") == 2, "state requested 5 s after the command")
  elseif mode == "drop" then
    check(count(received, "CONNECT") == 2 and count(received, "REQUEST-CURRENT-STATE") == 2,
      "reconnected and resynced")
    check(table.concat(statuses, ",") == "true,false,true", "offline then online")
  end
  print("ok connection_smoke " .. mode)
  os.exit(0)
end, "driver")

cosock.run()
