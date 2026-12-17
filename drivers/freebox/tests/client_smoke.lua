-- Smoke test of src/client.lua against tests/fake_box.lua, over real TLS, with the runtime's
-- cosock over luasocket and LuaSec. Hub-only cosock channels are stubbed.
-- Usage (from the driver directory): lua5.3 tests/client_smoke.lua <mode> <port> <cert dir>

local libs = assert(os.getenv("ST_LUA_LIBS"), "ST_LUA_LIBS must be set")
package.path = table.concat({ "src/?.lua", "tests/?.lua", libs .. "/?.lua", package.path,
  -- After the system path: the hub libs' socket/init.lua must not shadow luasocket.
  libs .. "/?/init.lua" }, ";")
for _, name in ipairs({ "capability", "environment_update", "device_lifecycle", "driver_lifecycle" }) do
  package.preload["cosock.socket." .. name] = function() return {} end
end
package.preload["cosock.timer"] = function() return {} end

local cosock = require "cosock"
local client = require "client"
local h = require "helpers"

local mode, port, dir = arg[1], math.tointeger(tonumber(arg[2])), arg[3]
assert(mode and port and dir, "usage: client_smoke.lua <mode> <port> <cert dir>")

local CAFILE = dir .. "/root.pem"
local SNI = "sni=mafreebox.freebox.fr host=mafreebox.freebox.fr"

local function box(extra)
  local opts = { host = "127.0.0.1", port = port, cafile = CAFILE, timeout = 1, app_token = "test-app-token" }
  for k, v in pairs(extra or {}) do opts[k] = v end
  return client.box(opts)
end

local function pair(extra)
  -- A clock that moves one second per reading.
  local clock = 0
  local opts = { host = "127.0.0.1", port = port, cafile = CAFILE, timeout = 1, window = 60,
    sleep = function() end,
    now = function()
      clock = clock + 1
      return clock
    end }
  for k, v in pairs(extra or {}) do opts[k] = v end
  return client.pair(opts)
end

local function logged()
  local file = io.open(dir .. "/requests-" .. mode .. ".log", "r")
  if not file then return {} end
  local lines = {}
  for line in file:lines() do lines[#lines + 1] = line end
  file:close()
  return lines
end

local function count(prefix)
  local n = 0
  for _, line in ipairs(logged()) do
    if line:sub(1, #prefix) == prefix then n = n + 1 end
  end
  return n
end

-- The fake starts beside this script: wait until it accepts connections.
local function wait_for_box()
  for _ = 1, 50 do
    local tcp = cosock.socket.tcp()
    tcp:settimeout(0.2)
    local ok = tcp:connect("127.0.0.1", port)
    tcp:close()
    if ok then return end
    cosock.socket.sleep(0.1)
  end
  error("the fake box did not start")
end

local cases = {}

function cases.ok()
  local seen_permissions
  local b = box({ on_session = function(p) seen_permissions = p end })
  local ok, result, detail = b:call("GET", "connection/")
  h.truthy(ok, "connection: " .. tostring(result) .. " " .. tostring(detail))
  h.eq(result.state, "up", "connection state")
  h.eq(b.chain_only, false, "the certificate's names were read")
  h.eq(b.identity, "example.fbxos.fr", "the box's identity pinned")
  h.eq(seen_permissions, { settings = true }, "session permissions")
  local lines = logged()
  h.eq(lines[1], "GET /api_version " .. SNI .. " auth=- ", "API discovery, with the box's name whatever the address")
  h.eq(lines[2], "GET /api/v16/login/ " .. SNI .. " auth=- ", "challenge")
  h.truthy(lines[3]:find('"password":"3c1fa6f904c88716b4b9220f4ce1a97bda7c7584"', 1, true), "HMAC password")
  h.eq(lines[4], "GET /api/v16/connection/ " .. SNI .. " auth=session-1 ", "session header")

  ok, result = b:call("PUT", "wifi/config/", { enabled = false })
  h.eq({ ok, result.enabled }, { true, false }, "Wi-Fi off")
  ok, result = b:call("GET", "lan/browser/pub/ether-02:00:00:00:00:01/")
  h.eq({ ok, result.active }, { true, true }, "tracked host")
  local found, code = b:call("GET", "lan/browser/pub/ether-02:00:00:00:00:09/")
  h.eq({ found, code }, { false, "noent" }, "unknown host, from a 404 with an envelope")
  h.eq(count("POST /api/v16/login/session/"), 1, "one session for all calls")
  h.eq(count("GET /api_version"), 1, "API discovered once")

  local sent = #logged()
  local other = box({ identity = "another.fbxos.fr" })
  local other_ok, kind = other:call("GET", "connection/")
  h.eq({ other_ok, kind }, { false, "mismatch" }, "another box than the one paired")
  h.eq(#logged(), sent, "nothing sent to it")
end

function cases.expired()
  local sessions = 0
  local b = box({ on_session = function() sessions = sessions + 1 end })
  local ok, result = b:call("GET", "connection/")
  h.eq({ ok, result.state }, { true, "up" }, "answered after a new session")
  h.eq(sessions, 2, "logged in again once")
  h.eq(count("GET /api/v16/connection/"), 2, "the call was tried again")
end

function cases.rights()
  local b = box()
  local ok, code = b:call("PUT", "wifi/config/", { enabled = false })
  h.eq({ ok, code }, { false, "insufficient_rights" }, "Wi-Fi switch refused")
  h.eq(b.permissions, { settings = false }, "the session said so")
  h.eq(count("POST /api/v16/login/session/"), 1, "no new session for a missing right")
end

function cases.revoked()
  local ok, code = box():call("GET", "connection/")
  h.eq({ ok, code }, { false, "invalid_token" }, "app token refused")
  h.eq(count("GET /api/v16/connection/"), 0, "nothing asked without a session")
end

function cases.nodev()
  local ok, code = box():call("GET", "connection/")
  h.eq({ ok, code }, { false, "nodev" }, "bridge mode")
end

function cases.pair()
  local result, kind, detail = pair()
  h.truthy(result, "paired: " .. tostring(kind) .. " " .. tostring(detail))
  h.eq(result, { app_token = "test-app-token", identity = "example.fbxos.fr", chain_only = false }, "result")
  local lines = logged()
  h.eq(#lines, 5, "discovery, request, then three checks")
  h.truthy(lines[2]:find("POST /api/v16/login/authorize/ " .. SNI .. " auth=- ", 1, true), "request")
  for _, field in ipairs({ '"app_id":"smartthings.edge.freebox"', '"app_name":"SmartThings"',
    '"app_version":"1.0"', '"device_name":"SmartThings Hub"' }) do
    h.truthy(lines[2]:find(field, 1, true), field)
  end
  h.eq(count("GET /api/v16/login/authorize/7"), 3, "checked until granted")
end

function cases.pairdenied()
  local result, kind = pair()
  h.eq({ result, kind }, { nil, "denied" }, "refused on the box")
end

function cases.pairexpired()
  local result, kind = pair()
  h.eq({ result, kind }, { nil, "timeout" }, "the box gave up")
end

function cases.pairtimeout()
  local result, kind, detail = pair({ window = 4 })
  h.eq({ result, kind }, { nil, "timeout" }, "the window ran out")
  h.truthy(detail:find("within 4 s", 1, true), "detail")
  h.truthy(count("GET /api/v16/login/authorize/7") >= 2, "checked while waiting")
end

function cases.paircancel()
  local calls = 0
  local result, kind = pair({ cancelled = function()
    calls = calls + 1
    return calls > 2
  end })
  h.eq({ result, kind }, { nil, "cancelled" }, "cancelled")
  h.eq(count("GET /api/v16/login/authorize/7"), 2, "checks stop")
end

function cases.wrongname()
  local ok, kind, detail = box():call("GET", "connection/")
  h.eq({ ok, kind }, { false, "mismatch" }, "not a box's certificate name")
  h.truthy(detail:find("other.example", 1, true), "detail names the certificate")
  local result, pair_kind = pair()
  h.eq({ result, pair_kind }, { nil, "mismatch" }, "no pairing")
  h.eq(#logged(), 0, "nothing sent")
end

function cases.wrongroot()
  local ok, kind = box():call("GET", "connection/")
  h.eq({ ok, kind }, { false, "tls" }, "refused at the handshake")
  h.eq(#logged(), 0, "nothing sent")
end

function cases.hang()
  local started = os.time()
  local ok, kind = box():call("GET", "connection/")
  h.eq({ ok, kind }, { false, "unreachable" }, "timeout")
  h.truthy(os.time() - started <= 3, "returns within the timeout")
end

function cases.down()
  local ok, kind = box():call("GET", "connection/")
  h.eq({ ok, kind }, { false, "unreachable" }, "connection refused")
  local result, pair_kind = pair()
  h.eq({ result, pair_kind }, { nil, "unreachable" }, "no pairing")
end

cosock.spawn(function()
  local ok, err = pcall(function()
    assert(cases[mode], "unknown mode " .. mode)
    if mode ~= "down" then wait_for_box() end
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
