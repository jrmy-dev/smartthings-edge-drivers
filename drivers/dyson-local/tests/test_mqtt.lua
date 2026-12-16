local mqtt = require "mqtt"
local h = require "helpers"

local tests = {}
local function test(name, fn) tests[#tests + 1] = { name, fn } end

test("remaining length round trips at every encoding boundary", function()
  local cases = {
    [0] = "00", [127] = "7f", [128] = "8001", [16383] = "ff7f", [16384] = "808001",
    [2097151] = "ffff7f",
  }
  for n, hex in pairs(cases) do
    local bytes = mqtt.encode_remaining_length(n)
    h.eq(h.hex(bytes), hex, "encode " .. n)
    local value, pos = mqtt.decode_remaining_length(bytes, 1)
    h.eq(value, n, "decode " .. n)
    h.eq(pos, #bytes + 1, "position after " .. n)
  end
end)

test("remaining length decoding waits for bytes and rejects five-byte lengths", function()
  h.eq(mqtt.decode_remaining_length("\x80", 1), nil, "incomplete")
  local value, pos, err = mqtt.decode_remaining_length("\xff\xff\xff\xff\x01", 1)
  h.eq({ value, pos, err }, { nil, nil, "malformed remaining length" }, "five bytes")
end)

test("CONNECT bytes for a known input", function()
  local bytes = mqtt.connect({
    client_id = "st-dyson-1", username = "SERIAL-REDACTED", password = "pw", keepalive = 60,
  })
  h.eq(h.hex(bytes), "102b" .. "00044d51545404c2003c" .. "000a73742d6479736f6e2d31"
    .. "000f53455249414c2d5245444143544544" .. "00027077", "CONNECT")
end)

test("SUBSCRIBE, PUBACK, PINGREQ and DISCONNECT bytes", function()
  h.eq(h.hex(mqtt.subscribe(1, "a/b", 1)), "82080001" .. "0003612f62" .. "01", "SUBSCRIBE")
  h.eq(h.hex(mqtt.puback(258)), "40020102", "PUBACK")
  h.eq(h.hex(mqtt.pingreq()), "c000", "PINGREQ")
  h.eq(h.hex(mqtt.disconnect()), "e000", "DISCONNECT")
end)

test("CONNACK return codes", function()
  local p, rest = mqtt.parse("\x20\x02\x00\x00")
  h.eq({ p.type, p.return_code, p.session_present, rest }, { "connack", 0, false, "" }, "accepted")
  p = mqtt.parse("\x20\x02\x00\x05")
  h.eq(p.return_code, 5, "not authorised")
end)

test("SUBACK success and failure", function()
  local p = mqtt.parse("\x90\x03\x00\x01\x01")
  h.eq({ p.type, p.packet_id, p.granted, p.failed }, { "suback", 1, { 1 }, false }, "granted QoS 1")
  p = mqtt.parse("\x90\x03\x00\x02\x80")
  h.eq({ p.packet_id, p.granted, p.failed }, { 2, { 0x80 }, true }, "refused")
end)

test("PUBACK and PINGRESP parse", function()
  local p = mqtt.parse("\x40\x02\x01\x02")
  h.eq({ p.type, p.packet_id }, { "puback", 258 }, "PUBACK")
  p = mqtt.parse("\xd0\x00")
  h.eq(p.type, "pingresp", "PINGRESP")
end)

test("PUBLISH QoS 0 and QoS 1 round trip", function()
  local payload = '{"msg":"CURRENT-STATE"}'
  local p, rest = mqtt.parse(mqtt.publish("897/SERIAL-REDACTED/status/current", payload, 0))
  h.eq({ p.type, p.topic, p.payload, p.qos, p.packet_id, rest },
    { "publish", "897/SERIAL-REDACTED/status/current", payload, 0, nil, "" }, "QoS 0")
  p = mqtt.parse(mqtt.publish("897/SERIAL-REDACTED/command", payload, 1, 513))
  h.eq({ p.topic, p.payload, p.qos, p.packet_id }, { "897/SERIAL-REDACTED/command", payload, 1, 513 }, "QoS 1")
end)

test("a large fixture payload parsed byte by byte, followed by a second packet", function()
  local file = assert(io.open(h.FIXTURES .. "state_change.json", "rb"))
  -- Over 16 KB once repeated: a three-byte remaining length.
  local payload = file:read("a"):rep(16)
  file:close()
  local pingresp = "\xd0\x00"
  local stream = mqtt.publish("897/SERIAL-REDACTED/status/current", payload, 1, 7) .. pingresp
  local buffer, packets = "", {}
  for i = 1, #stream do
    buffer = buffer .. stream:sub(i, i)
    local p, rest, err = mqtt.parse(buffer)
    h.eq(err, nil, "parse error at byte " .. i)
    if p then
      packets[#packets + 1] = p
      buffer = rest
    else
      h.eq(rest, buffer, "incomplete buffer kept")
    end
  end
  h.eq(#packets, 2, "packet count")
  h.eq({ packets[1].payload == payload, packets[1].packet_id, packets[2].type }, { true, 7, "pingresp" }, "packets")
  h.eq(buffer, "", "nothing left")
end)

test("malformed packets are reported", function()
  local p, rest, err = mqtt.parse("\x90\x01\x00")
  h.eq({ p, rest, err }, { nil, "\x90\x01\x00", "short SUBACK" }, "short SUBACK")
end)

return tests
