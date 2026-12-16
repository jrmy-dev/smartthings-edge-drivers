-- Minimal MQTT 3.1.1 codec (docs/protocols/dyson-hj10.md): only what the Dyson broker needs.
-- Pure: no socket, no SmartThings library, so it runs under plain Lua 5.3 in tests.

local M = {}

local MAX_REMAINING = 268435455

M.CONNACK = 2
M.PUBLISH = 3
M.PUBACK = 4
M.SUBACK = 9
M.PINGRESP = 13

function M.encode_remaining_length(n)
  assert(math.type(n) == "integer" and n >= 0 and n <= MAX_REMAINING, "remaining length out of range")
  local out = {}
  repeat
    local digit = n % 128
    n = n // 128
    if n > 0 then digit = digit | 0x80 end
    out[#out + 1] = string.char(digit)
  until n == 0
  return table.concat(out)
end

-- Returns the length and the position after it, nil when more bytes are needed, or
-- nil, nil, err when the encoding is longer than the four bytes MQTT allows.
function M.decode_remaining_length(buffer, pos)
  local value, multiplier = 0, 1
  for i = 0, 3 do
    local byte = buffer:byte(pos + i)
    if not byte then return nil end
    value = value + (byte & 0x7F) * multiplier
    if byte & 0x80 == 0 then return value, pos + i + 1 end
    multiplier = multiplier * 128
  end
  return nil, nil, "malformed remaining length"
end

local function packet(first_byte, body)
  return string.char(first_byte) .. M.encode_remaining_length(#body) .. body
end

-- opts: client_id, username, password, keepalive (seconds). Always a clean session.
function M.connect(opts)
  local flags = 0x02
  local payload = string.pack(">s2", opts.client_id)
  if opts.username then
    flags = flags | 0x80
    payload = payload .. string.pack(">s2", opts.username)
  end
  if opts.password then
    flags = flags | 0x40
    payload = payload .. string.pack(">s2", opts.password)
  end
  local header = string.pack(">s2BBI2", "MQTT", 4, flags, opts.keepalive or 60)
  return packet(0x10, header .. payload)
end

function M.subscribe(packet_id, topic, qos)
  return packet(0x82, string.pack(">I2s2B", packet_id, topic, qos or 1))
end

-- packet_id is required for QoS 1 and ignored for QoS 0.
function M.publish(topic, payload, qos, packet_id)
  qos = qos or 0
  local body = string.pack(">s2", topic)
  if qos > 0 then body = body .. string.pack(">I2", assert(packet_id, "QoS 1 needs a packet id")) end
  return packet(0x30 | (qos << 1), body .. payload)
end

function M.puback(packet_id)
  return packet(0x40, string.pack(">I2", packet_id))
end

function M.pingreq()
  return "\xC0\x00"
end

function M.disconnect()
  return "\xE0\x00"
end

local function decode(kind, flags, body)
  if kind == M.CONNACK then
    if #body < 2 then return nil, "short CONNACK" end
    local ack, code = string.unpack("BB", body)
    return { type = "connack", session_present = ack & 1 == 1, return_code = code }
  elseif kind == M.SUBACK then
    if #body < 3 then return nil, "short SUBACK" end
    local id = string.unpack(">I2", body)
    local granted, failed = {}, false
    for i = 3, #body do
      local code = body:byte(i)
      granted[#granted + 1] = code
      if code == 0x80 then failed = true end
    end
    return { type = "suback", packet_id = id, granted = granted, failed = failed }
  elseif kind == M.PUBLISH then
    local qos = (flags >> 1) & 0x03
    if #body < 2 then return nil, "short PUBLISH" end
    local topic_len = string.unpack(">I2", body)
    if #body < 2 + topic_len then return nil, "short PUBLISH topic" end
    local topic = body:sub(3, 2 + topic_len)
    local pos = 3 + topic_len
    local id
    if qos > 0 then
      if #body < pos + 1 then return nil, "short PUBLISH packet id" end
      id = string.unpack(">I2", body, pos)
      pos = pos + 2
    end
    return {
      type = "publish", topic = topic, payload = body:sub(pos), qos = qos, packet_id = id,
      retain = flags & 1 == 1, dup = flags & 8 == 8,
    }
  elseif kind == M.PUBACK then
    if #body < 2 then return nil, "short PUBACK" end
    return { type = "puback", packet_id = (string.unpack(">I2", body)) }
  elseif kind == M.PINGRESP then
    return { type = "pingresp" }
  end
  return { type = "other", code = kind }
end

-- Incremental parser: returns the first complete packet and the rest of the buffer, or nil and
-- the unchanged buffer when more bytes are needed, or nil, buffer, err on a malformed packet.
function M.parse(buffer)
  if #buffer < 2 then return nil, buffer end
  local length, pos, err = M.decode_remaining_length(buffer, 2)
  if err then return nil, buffer, err end
  if not length or #buffer < pos + length - 1 then return nil, buffer end
  local first = buffer:byte(1)
  local result, derr = decode(first >> 4, first & 0x0F, buffer:sub(pos, pos + length - 1))
  if not result then return nil, buffer, derr end
  return result, buffer:sub(pos + length)
end

return M
