-- Smoke test of src/client.lua against tests/fake_box.lua, over real TLS, with the runtime's
-- cosock over luasocket and LuaSec. Hub-only cosock channels are stubbed.
-- Usage (from the driver directory): lua5.3 tests/client_smoke.lua <mode> <port> <cert dir>

local libs = assert(os.getenv("ST_LUA_LIBS"), "ST_LUA_LIBS must be set")
package.path = table.concat({ "src/?.lua", "tests/?.lua", libs .. "/?.lua", package.path }, ";")
for _, name in ipairs({ "capability", "environment_update", "device_lifecycle", "driver_lifecycle" }) do
  package.preload["cosock.socket." .. name] = function() return {} end
end
package.preload["cosock.timer"] = function() return {} end

local cosock = require "cosock"
local client = require "client"
local h = require "helpers"

local mode, port, dir = arg[1], math.tointeger(tonumber(arg[2])), arg[3]
assert(mode and port and dir, "usage: client_smoke.lua <mode> <port> <cert dir>")

local BOX = "TESTBOX0001"
local CAFILE = dir .. "/root.pem"

local function request(extra)
  local opts = { host = "127.0.0.1", port = port, cafile = CAFILE, timeout = 1 }
  for k, v in pairs(extra) do opts[k] = v end
  return client.request(opts)
end

local function pair(extra)
  -- A clock that moves one second per reading: the window counts registration attempts.
  local clock = 0
  local opts = { port = port, cafile = CAFILE, timeout = 1, window = 4, sleep = function() end,
    now = function()
      clock = clock + 1
      return clock
    end }
  for k, v in pairs(extra or {}) do opts[k] = v end
  return client.pair("127.0.0.1", opts)
end

local function logged()
  local file = io.open(dir .. "/requests-" .. mode .. ".log", "r")
  if not file then return {} end
  local lines = {}
  for line in file:lines() do lines[#lines + 1] = line end
  file:close()
  return lines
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
  local r, kind, detail = request({ method = "GET", path = "/api/v1", token = "test-token", expect_cn = BOX:lower() })
  h.truthy(r, "state: " .. tostring(kind) .. " " .. tostring(detail))
  h.eq(r.status, 200, "state status")
  h.eq(r.cn, BOX, "certificate name read")
  h.eq(r.body.execution.hdmiSource, "input2", "state body")
  r = request({ method = "PUT", path = "/api/v1/execution", token = "test-token", expect_cn = BOX,
    body = { mode = "music" } })
  h.eq(r.status, 200, "command status")
  h.eq(r.body, nil, "empty answer")
  r = request({ method = "PUT", path = "/api/v1/execution", token = "test-token", expect_cn = BOX,
    body = { hdmiSource = "input9" } })
  h.eq(r.status, 400, "refused command")
  h.eq(r.body.message, "Invalid value", "refusal message")
  local lines = logged()
  h.eq(lines[1], "GET /api/v1 auth=yes ", "state request")
  h.eq(lines[2], 'PUT /api/v1/execution auth=yes {"mode":"music"}', "command request")
end

function cases.unauthorized()
  local r = request({ method = "GET", path = "/api/v1", token = "wrong", expect_cn = BOX })
  h.eq(r.status, 401, "401")
end

function cases.chunked()
  local r = request({ method = "GET", path = "/api/v1", token = "test-token", expect_cn = BOX })
  h.eq(r.status, 200, "status")
  h.eq(r.body.execution.mode, "video", "chunked body")
end

function cases.wrongroot()
  local r, kind = request({ method = "GET", path = "/api/v1", token = "test-token", expect_cn = BOX })
  h.eq(r, nil, "no answer")
  h.eq(kind, "tls", "refused at the handshake")
  h.eq(#logged(), 0, "nothing sent")
  local result, pair_kind = pair()
  h.eq(result, nil, "no pairing")
  h.eq(pair_kind, "tls", "pairing refused at the handshake")
end

function cases.wrongcn()
  local r, kind, detail = request({ method = "GET", path = "/api/v1", token = "test-token", expect_cn = BOX })
  h.eq(r, nil, "no answer")
  h.eq(kind, "mismatch", "another box")
  h.truthy(detail:find("TESTBOX9999", 1, true), "detail names the certificate")
  h.eq(#logged(), 0, "the token was never sent")
  local result, pair_kind = pair()
  h.eq(result, nil, "no pairing")
  h.eq(pair_kind, "mismatch", "the box's uniqueId is not its certificate's")
  h.eq(#logged(), 1, "only GET /api/v1/device was sent")
end

function cases.hang()
  local started = os.time()
  local r, kind = request({ method = "GET", path = "/api/v1", token = "test-token", expect_cn = BOX })
  h.eq(r, nil, "no answer")
  h.eq(kind, "unreachable", "timeout")
  h.truthy(os.time() - started <= 3, "returns within the timeout")
end

function cases.down()
  local r, kind = request({ method = "GET", path = "/api/v1", token = "test-token" })
  h.eq(r, nil, "no answer")
  h.eq(kind, "unreachable", "connection refused")
end

function cases.pair()
  local result, kind, detail = pair()
  h.truthy(result, "paired: " .. tostring(kind) .. " " .. tostring(detail))
  h.eq(result, { token = "test-token", unique_id = BOX, chain_only = false }, "result")
  local lines = logged()
  h.eq(#lines, 4, "device, then three registrations")
  h.eq(lines[1], "GET /api/v1/device auth=no ", "no token to read the device")
  h.eq(lines[2], 'POST /api/v1/registrations auth=no {"appName":"SmartThings","instanceName":"Edge driver"}',
    "registration request")
end

function cases.pairtimeout()
  local result, kind, detail = pair({ window = 3 })
  h.eq(result, nil, "no token")
  h.eq(kind, "timeout", "timeout")
  h.eq(detail, "the button was not held within 3 s", "detail")
  h.eq(#logged(), 4, "device, then three registrations")
end

function cases.badchunk()
  local r, kind = request({ method = "GET", path = "/api/v1", token = "test-token", expect_cn = BOX })
  h.eq(r, nil, "no answer")
  h.eq(kind, "unreachable", "bad chunk size")
end

function cases.pairdrop()
  local result, kind, detail = pair()
  h.truthy(result, "paired after a dropped attempt: " .. tostring(kind) .. " " .. tostring(detail))
  h.eq(result.token, "test-token", "token")
  h.eq(#logged(), 5, "device, then four registrations")
end

function cases.paircancel()
  local calls = 0
  local result, kind = pair({ window = 10, cancelled = function()
    calls = calls + 1
    return calls > 2
  end })
  h.eq(result, nil, "no token")
  h.eq(kind, "cancelled", "cancelled")
  h.eq(#logged(), 3, "device, then two registrations")
end

function cases.refused()
  local result, kind, detail = pair()
  h.eq(result, nil, "no token")
  h.eq(kind, "refused", "refused")
  h.eq(detail, "HTTP 400: Invalid JSON", "detail")
end

cosock.spawn(function()
  local ok, err = pcall(function()
    assert(cases[mode], "unknown mode " .. mode)
    if mode ~= "down" then wait_for_box() end
    -- wait_for_box's probe connections never reach the TLS layer: they are not logged.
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
