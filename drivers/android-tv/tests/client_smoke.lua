-- Smoke test of src/client.lua against tests/fake_tv.lua, over real TLS with client
-- certificates, with the runtime's cosock over luasocket and LuaSec. Hub-only cosock channels
-- are stubbed.
-- Usage (from the driver directory): lua5.3 tests/client_smoke.lua <mode> <port> <cert dir>

local libs = assert(os.getenv("ST_LUA_LIBS"), "ST_LUA_LIBS must be set")
package.path = table.concat({ "src/?.lua", "tests/?.lua", libs .. "/?.lua", package.path }, ";")
for _, name in ipairs({ "capability", "environment_update", "device_lifecycle", "driver_lifecycle" }) do
  package.preload["cosock.socket." .. name] = function() return {} end
end
package.preload["cosock.timer"] = function() return {} end

local cosock = require "cosock"
local client = require "client"
local atv = require "atv"
local x509 = require "x509"
local h = require "helpers"

local mode, port, dir = arg[1], math.tointeger(tonumber(arg[2])), arg[3]
assert(mode and port and dir, "usage: client_smoke.lua <mode> <port> <cert dir>")

local function read_file(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local data = f:read("a")
  f:close()
  return data
end

local HUB = { certificate = dir .. "/hub.pem", key = dir .. "/hub.key" }
local hub_key = assert(x509.parse_pem(read_file(dir .. "/hub.pem")))
local tv_key = assert(x509.parse_pem(read_file(dir .. "/tv.pem")))

local function opts(extra)
  local o = { host = "127.0.0.1", port = port, timeout = 2, client_name = "SmartThings",
    certificate = HUB.certificate, key = HUB.key }
  for k, v in pairs(extra or {}) do o[k] = v end
  return o
end

local function received()
  local lines = {}
  for line in (read_file(dir .. "/received-" .. mode .. ".log") or ""):gmatch("[^\n]+") do
    lines[#lines + 1] = line
  end
  return lines
end

local function hex(bytes)
  return (bytes:gsub(".", function(c) return string.format("%02x", c:byte()) end))
end

local function wait_for_tv()
  for _ = 1, 50 do
    local probe = cosock.socket.tcp()
    probe:settimeout(0.2)
    local ok = probe:connect("127.0.0.1", port)
    probe:close()
    if ok then return end
    cosock.socket.sleep(0.1)
  end
  error("the fake TV did not start")
end

-- wait_for_tv's probe connection counts as one accepted connection: the fake TV drops it.
local cases = {}

function cases.pair()
  local session, kind, detail = client.pair_start(opts())
  h.truthy(session, "code shown: " .. tostring(kind) .. " " .. tostring(detail))
  local code = assert(read_file(dir .. "/code-pair.txt"), "the TV showed no code")
  local wrong = string.format("%02X", (tonumber(code:sub(1, 2), 16) + 1) % 256) .. code:sub(3)
  local none, bad_kind = client.pair_finish(session, wrong, hub_key, h.sha256)
  h.eq(none, nil, "a wrong code is refused")
  h.eq(bad_kind, "bad_code", "caught before sending")
  local pinned, finish_kind, finish_detail = client.pair_finish(session, code, hub_key, h.sha256)
  h.truthy(pinned, "paired: " .. tostring(finish_kind) .. " " .. tostring(finish_detail))
  h.eq(pinned, { modulus = tv_key.modulus, exponent = tv_key.exponent }, "the TV's key is pinned")
  local lines = received()
  h.eq(#lines, 4, "request, options, configuration, secret")
  h.eq(lines[1], hex(select(1, require("protobuf").unframe(atv.pairing_request("SmartThings")))), "pairing request")
end

function cases.pair402()
  local session = assert(client.pair_start(opts()))
  local code = assert(read_file(dir .. "/code-pair402.txt"))
  local pinned, kind, detail = client.pair_finish(session, code, hub_key, h.sha256)
  h.eq(pinned, nil, "not paired")
  h.eq(kind, "refused", "refused")
  h.eq(detail, "TV answered 402 (bad secret)", "detail")
end

function cases.remote()
  local conn, kind, detail = client.remote_connect(opts({ pinned = tv_key }))
  h.truthy(conn, "connected: " .. tostring(kind) .. " " .. tostring(detail))
  local states = {}
  local outbox, inbox = cosock.channel.new()
  local reason = client.run_remote(conn, inbox, function(state)
    states[#states + 1] = state
    -- From another coroutine, as the capability handlers do while the session waits.
    if state.on then cosock.spawn(function() assert(outbox:send(atv.key("VOLUME_UP"))) end) end
  end)
  conn:close()
  h.truthy(reason:find("closed", 1, true), "ends when the TV closes: " .. reason)
  h.eq(states, { { on = true }, { app = "org.example.launcher" } }, "states")
  local lines = received()
  -- The key goes out as soon as the TV says it is on, before the ping that follows.
  local function ping_reply(value)
    return hex(select(1, require("protobuf").unframe(atv.on_remote_message("\x42\x02\x08" .. string.char(value)).send)))
  end
  h.eq(#lines, 5, "configure, set active, key, ping, later ping")
  h.eq(lines[3], hex(select(1, require("protobuf").unframe(atv.key("VOLUME_UP")))), "key")
  h.eq(lines[4], ping_reply(42), "ping reply")
  h.eq(lines[5], ping_reply(43), "later ping reply")
end

function cases.mismatch()
  local other = assert(x509.parse_pem(read_file(dir .. "/other-tv.pem")))
  local conn, kind = client.remote_connect(opts({ pinned = other }))
  h.eq(conn, nil, "not connected")
  h.eq(kind, "mismatch", "another TV")
  h.eq(#received(), 0, "nothing sent")
end

function cases.down()
  local session, kind = client.pair_start(opts())
  h.eq(session, nil, "no session")
  h.eq(kind, "unreachable", "connection refused")
end

function cases.wake()
  local listener = assert(cosock.socket.udp())
  assert(listener:setsockname("0.0.0.0", 9))
  listener:settimeout(2)
  h.eq(client.wake("nope"), nil, "a bad MAC is refused")
  assert(client.wake("AA:BB:CC:DD:EE:0F"))
  local packet = assert(listener:receive())
  h.eq(packet, string.rep("\xff", 6) .. string.rep("\xaa\xbb\xcc\xdd\xee\x0f", 16), "magic packet")
end

cosock.spawn(function()
  local ok, err = pcall(function()
    assert(cases[mode], "unknown mode " .. mode)
    if mode ~= "down" and mode ~= "wake" then wait_for_tv() end
    cases[mode]()
  end)
  if not ok then
    print("FAIL client_smoke " .. mode .. ": " .. tostring(err))
    os.exit(1)
  end
  print("ok client_smoke " .. mode)
  os.exit(0)
end, "smoke")

cosock.run()
