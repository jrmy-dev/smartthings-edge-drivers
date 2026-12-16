-- One cosock task per purifier owns its MQTT session (docs/protocols/dyson-hj10.md):
-- connect, subscribe, poll, forward commands, and reconnect with backoff. Callers talk to it
-- through a channel only.

local cosock = require "cosock"
local json = require "st.json"
local log = require "log"

local dyson = require "dyson"
local mqtt = require "mqtt"

local socket = cosock.socket

local M = {}

local PORT = 1883
local CONNECT_TIMEOUT_S = 10
local KEEPALIVE_S = 60
local PING_INTERVAL_S = 30
local PING_TIMEOUT_S = 20
local SENSORS_INTERVAL_S = 60
local STATE_INTERVAL_S = 300
-- A command not followed by a STATE-CHANGE by then triggers a state request.
local CONFIRM_TIMEOUT_S = 5
local BACKOFF_MIN_S = 5
local BACKOFF_MAX_S = 300

-- Thrown inside a session when the connection is stopped; never logged as an error.
local STOPPED = setmetatable({}, { __tostring = function() return "stopped" end })

local function trimmed(value)
  if type(value) ~= "string" then return nil end
  value = value:match("^%s*(.-)%s*$")
  if value == "" then return nil end
  return value
end

-- The connection settings from the device preferences, or nil and the names of the missing or
-- invalid ones. The password is never part of the error.
function M.config_of(device)
  local prefs = device.preferences or {}
  local config = {
    ip = trimmed(prefs.ipAddress),
    serial = trimmed(prefs.serial),
    password = trimmed(prefs.localPassword),
    product_type = trimmed(prefs.productType) or "897",
  }
  local missing = {}
  -- A host name would need a DNS lookup, which blocks the whole driver: IPv4 only.
  if not (config.ip and config.ip:match("^%d+%.%d+%.%d+%.%d+$")) then missing[#missing + 1] = "ipAddress" end
  if not config.serial then missing[#missing + 1] = "serial" end
  if not config.password then missing[#missing + 1] = "localPassword" end
  if #missing > 0 then return nil, missing end
  return config
end

function M.same_config(a, b)
  if a == nil or b == nil then return a == b end
  return a.ip == b.ip and a.serial == b.serial and a.password == b.password
    and a.product_type == b.product_type
end

-- Connection attempts by this driver, for unique client ids.
local attempts = 0

local function now() return socket.gettime() end

local function iso_now() return os.date("!%Y-%m-%dT%H:%M:%SZ") end

local function fail(message) error(message, 0) end

local function send(s, bytes)
  local ok, err = s.sock:send(bytes)
  if not ok then fail("send failed: " .. tostring(err)) end
end

local function next_packet_id(s)
  s.packet_id = s.packet_id % 0xFFFF + 1
  return s.packet_id
end

local function publish_json(s, message)
  log.debug("dyson: " .. s.name .. ": sent " .. message.msg)
  send(s, mqtt.publish(s.topics.command, json.encode(message), 1, next_packet_id(s)))
end

local function request_all(s)
  local time = iso_now()
  publish_json(s, dyson.request(dyson.REQUEST_STATE, time))
  publish_json(s, dyson.request(dyson.REQUEST_SENSORS, time))
  publish_json(s, dyson.request(dyson.REQUEST_FAULTS, time))
end

local function receive(s, count)
  local data, err = s.sock:receive(count)
  if not data then fail("connection lost: " .. tostring(err)) end
  return data
end

-- Reads one whole packet into the buffer once the socket is readable. Exact-size receives:
-- cosock returns the partial data of a timed-out receive twice, so partial reads are avoided.
local function read_packet(s)
  local header = receive(s, 1)
  repeat
    local byte = receive(s, 1)
    header = header .. byte
  until byte:byte() & 0x80 == 0 or #header == 5
  local length, _, err = mqtt.decode_remaining_length(header, 2)
  if not length then fail("malformed packet: " .. tostring(err)) end
  s.buffer = s.buffer .. header .. (length > 0 and receive(s, length) or "")
end

local function buffered(s)
  if s.no_dirty then return false end
  local ok, dirty = pcall(s.sock.dirty, s.sock)
  if not ok then
    s.no_dirty = true
    return false
  end
  return dirty
end

-- Waits at most `timeout` seconds for a packet or a channel message. Appends the packet to the
-- buffer; returns the channel message if one arrived.
local function wait(s, timeout)
  local ready, _, err = socket.select({ s.sock, s.rx }, nil, math.max(timeout, 0))
  if s.conn.stopped then error(STOPPED, 0) end
  if err and err ~= "timeout" then fail("select failed: " .. tostring(err)) end
  local message
  for _, r in ipairs(ready or {}) do
    if r == s.sock then
      read_packet(s)
      -- Packets already buffered by luasocket would not wake select again. The hub's native
      -- socket has no `dirty` method (calling it raises), so it is probed once per socket.
      while buffered(s) do read_packet(s) end
    elseif r == s.rx then
      message = s.rx:receive()
      if message and message.kind == "stop" then error(STOPPED, 0) end
    end
  end
  return message
end

local function handle_publish(s, p)
  if p.qos == 1 and p.packet_id then send(s, mqtt.puback(p.packet_id)) end
  local ok, message = pcall(json.decode, p.payload)
  if not ok or type(message) ~= "table" then
    log.warn("dyson: " .. s.name .. ": ignoring a message that is not JSON on " .. p.topic)
    return
  end
  log.debug("dyson: " .. s.name .. ": received " .. tostring(message.msg))
  local kind = dyson.apply(s.conn.model, message)
  -- The full state, and the first change after a command, are emitted even when unchanged, so
  -- the app drops a requested value the purifier did not take.
  local force = message.msg == "CURRENT-STATE"
  if message.msg == "STATE-CHANGE" then
    s.confirm_at = nil
    if s.command_pending then
      s.command_pending = false
      force, kind = true, "state"
    end
  end
  if kind then
    local hok, herr = pcall(s.handlers.on_update, kind, s.conn.model, force)
    if not hok then log.error("dyson: " .. s.name .. ": update handler failed: " .. tostring(herr)) end
  end
end

local function dispatch(s, p)
  if p.type == "publish" then
    handle_publish(s, p)
  elseif p.type == "pingresp" then
    s.ping_deadline = nil
  end
end

local function drain(s, wanted)
  while true do
    local p, rest, err = mqtt.parse(s.buffer)
    if err then fail("malformed packet: " .. err) end
    if not p then return nil end
    s.buffer = rest
    if wanted and wanted(p) then return p end
    dispatch(s, p)
  end
end

-- Waits for a packet matching `wanted`, handling the others; commands that arrive meanwhile are
-- kept for when the session is up.
local function wait_for(s, what, wanted)
  local deadline = now() + CONNECT_TIMEOUT_S
  while true do
    local p = drain(s, wanted)
    if p then return p end
    if now() >= deadline then fail("no " .. what .. " within " .. CONNECT_TIMEOUT_S .. " s") end
    local message = wait(s, deadline - now())
    if message then s.backlog[#s.backlog + 1] = message end
  end
end

local function handle_message(s, message)
  if message.kind == "set" then
    publish_json(s, dyson.state_set(message.data, iso_now()))
    s.confirm_at = now() + CONFIRM_TIMEOUT_S
    s.command_pending = true
  elseif message.kind == "refresh" then
    request_all(s)
  end
end

local function earliest(...)
  local result
  for _, t in pairs({ ... }) do
    if result == nil or t < result then result = t end
  end
  return result
end

local function session(s)
  local cfg = s.conn.config
  s.sock = socket.tcp()
  s.sock:settimeout(CONNECT_TIMEOUT_S)
  local port = cfg.port or PORT
  local ok, err = s.sock:connect(cfg.ip, port)
  if not ok then fail("cannot connect to " .. cfg.ip .. ":" .. port .. ": " .. tostring(err)) end

  -- A fresh client id per attempt: the broker resets a reconnect that reuses one. The counter
  -- separates attempts within the same second; at most 23 characters.
  attempts = attempts % 100000 + 1
  send(s, mqtt.connect({
    client_id = string.format("st-dyson-%d-%d", os.time() % 100000000, attempts),
    username = cfg.serial,
    password = cfg.password,
    keepalive = KEEPALIVE_S,
  }))
  local connack = wait_for(s, "CONNACK", function(p) return p.type == "connack" end)
  if connack.return_code == 4 or connack.return_code == 5 then
    fail("refused: wrong serial or local password")
  elseif connack.return_code ~= 0 then
    fail("refused with code " .. tostring(connack.return_code))
  end

  -- One by one: the broker refuses wildcards.
  for _, topic in ipairs({ s.topics.current, s.topics.faults }) do
    local id = next_packet_id(s)
    send(s, mqtt.subscribe(id, topic, 1))
    local suback = wait_for(s, "SUBACK", function(p) return p.type == "suback" and p.packet_id == id end)
    if suback.failed then fail("subscription refused for " .. topic) end
  end

  log.info("dyson: " .. s.name .. ": connected to " .. cfg.ip)
  s.online = true
  s.handlers.on_status(true)
  request_all(s)
  for _, message in ipairs(s.backlog) do handle_message(s, message) end
  s.backlog = {}

  local t = now()
  local next_ping, next_sensors, next_state = t + PING_INTERVAL_S, t + SENSORS_INTERVAL_S, t + STATE_INTERVAL_S
  while true do
    local message = wait(s, earliest(next_ping, next_sensors, next_state, s.ping_deadline, s.confirm_at) - now())
    drain(s)
    if message then handle_message(s, message) end

    t = now()
    if s.ping_deadline and t >= s.ping_deadline then fail("no PINGRESP within " .. PING_TIMEOUT_S .. " s") end
    if t >= next_ping then
      send(s, mqtt.pingreq())
      s.ping_deadline = s.ping_deadline or t + PING_TIMEOUT_S
      next_ping = t + PING_INTERVAL_S
    end
    if t >= next_sensors then
      publish_json(s, dyson.request(dyson.REQUEST_SENSORS, iso_now()))
      next_sensors = t + SENSORS_INTERVAL_S
    end
    if t >= next_state or (s.confirm_at and t >= s.confirm_at) then
      publish_json(s, dyson.request(dyson.REQUEST_STATE, iso_now()))
      next_state = t + STATE_INTERVAL_S
      s.confirm_at = nil
    end
  end
end

local function close(s, polite)
  if not s.sock then return end
  if polite then pcall(s.sock.send, s.sock, mqtt.disconnect()) end
  pcall(s.sock.close, s.sock)
  s.sock = nil
end

-- Waits `delay` seconds unless stopped; commands meanwhile are dropped, the device is offline.
local function backoff_wait(conn, rx, name, delay)
  local deadline = now() + delay
  while not conn.stopped do
    local remaining = deadline - now()
    if remaining <= 0 then return end
    local ready = socket.select({ rx }, nil, remaining)
    if ready and ready[1] then
      local message = rx:receive()
      if message and message.kind == "set" then
        log.warn("dyson: " .. name .. ": offline, command dropped")
      end
    end
  end
end

local function run(conn, rx)
  local name = conn.name
  local delay = BACKOFF_MIN_S
  while not conn.stopped do
    local s = {
      conn = conn, rx = rx, name = name, handlers = conn.handlers, buffer = "", packet_id = 0,
      backlog = {}, topics = dyson.topics(conn.config.product_type, conn.config.serial),
    }
    local ok, err = pcall(session, s)
    close(s, conn.stopped)
    if conn.stopped then break end
    if s.online then delay = BACKOFF_MIN_S end
    log.warn(string.format("dyson: %s: %s; retrying in %d s", name, tostring(ok and "session ended" or err), delay))
    pcall(conn.handlers.on_status, false)
    backoff_wait(conn, rx, name, delay)
    delay = math.min(delay * 2, BACKOFF_MAX_S)
  end
  log.info("dyson: " .. name .. ": connection stopped")
end

-- handlers.on_status(online) and handlers.on_update(kind, model, force) are called from the task.
-- config.port is for tests only; the purifier listens on 1883.
function M.start(name, config, handlers)
  local tx, rx = cosock.channel.new()
  local conn = { name = name, config = config, handlers = handlers, tx = tx, stopped = false,
    model = dyson.new_model() }
  cosock.spawn(function() run(conn, rx) end, "dyson " .. name)
  return conn
end

function M.send_command(conn, data)
  conn.tx:send({ kind = "set", data = data })
end

function M.refresh(conn)
  conn.tx:send({ kind = "refresh" })
end

-- Stops the task at its next wake-up; the channel message makes that immediate.
function M.stop(conn)
  conn.stopped = true
  conn.tx:send({ kind = "stop" })
end

return M
