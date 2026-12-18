-- Smoke test of src/client.lua against tests/fake_clock.lua, over real TLS, with the runtime's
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
local x509 = require "x509"
local h = require "helpers"

local mode, port, dir = arg[1], math.tointeger(tonumber(arg[2])), arg[3]
assert(mode and port and dir, "usage: client_smoke.lua <mode> <port> <cert dir>")

local function key_of_file(name)
  local file = assert(io.open(dir .. "/" .. name .. ".pem", "r"))
  local pem = file:read("a")
  file:close()
  return client.key_of(assert(x509.parse_pem(pem)))
end

local PIN = key_of_file("clock")

local function request(extra)
  local opts = { host = "127.0.0.1", port = port, api_key = "test-key", timeout = 1 }
  for k, v in pairs(extra) do opts[k] = v end
  return client.request(opts)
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
local function wait_for_clock()
  for _ = 1, 50 do
    local tcp = cosock.socket.tcp()
    tcp:settimeout(0.2)
    local ok = tcp:connect("127.0.0.1", port)
    tcp:close()
    if ok then return end
    cosock.socket.sleep(0.1)
  end
  error("the fake clock did not start")
end

local cases = {}

function cases.ok()
  -- First contact: no pin yet, the expired certificate is accepted and its key returned.
  local r, kind, detail = request({ method = "GET", path = "/api/v2/device" })
  h.truthy(r, "device: " .. tostring(kind) .. " " .. tostring(detail))
  h.eq(r.status, 200, "device status")
  h.eq(r.key, PIN, "the clock's key, to pin")
  h.eq(r.body.audio.volume, 30, "device body")
  r = request({ method = "PUT", path = "/api/v2/device/audio", pin = PIN, body = { volume = 40 } })
  h.eq(r.status, 200, "command status")
  r = request({ method = "PUT", path = "/api/v2/device/audio", pin = PIN, body = { volume = 999 } })
  h.eq(r.status, 400, "refused command")
  h.eq(r.body.errors[1].message, "Invalid volume", "refusal message")
  r = request({ method = "POST", path = "/api/v2/device/notifications", pin = PIN,
    body = { model = { frames = { { text = "Lave-linge terminé" } } } } })
  h.eq(r.status, 201, "notification")
  local lines = logged()
  h.eq(lines[1], "GET /api/v2/device auth=yes ", "device request")
  h.eq(lines[2], 'PUT /api/v2/device/audio auth=yes {"volume":40}', "command request")
  h.eq(lines[4], 'POST /api/v2/device/notifications auth=yes {"model":{"frames":[{"text":"Lave-linge terminé"}]}}',
    "UTF-8 text sent as is")
end

function cases.unauthorized()
  local r = request({ method = "GET", path = "/api/v2/device", pin = PIN, api_key = "wrong" })
  h.eq(r.status, 401, "401")
  h.eq(r.body.errors[1].message, "Authorization is required", "message")
end

function cases.chunked()
  local r = request({ method = "GET", path = "/api/v2/device", pin = PIN })
  h.eq(r.status, 200, "status")
  h.eq(r.body.display.brightness_mode, "auto", "chunked body")
end

function cases.mismatch()
  local r, kind, detail = request({ method = "GET", path = "/api/v2/device", pin = PIN })
  h.eq(r, nil, "no answer")
  h.eq(kind, "mismatch", "another clock")
  h.truthy(detail:find("pinned", 1, true), "detail")
  h.eq(#logged(), 0, "the API key was never sent")
end

function cases.hang()
  local started = os.time()
  local r, kind = request({ method = "GET", path = "/api/v2/device", pin = PIN })
  h.eq(r, nil, "no answer")
  h.eq(kind, "unreachable", "timeout")
  h.truthy(os.time() - started <= 3, "returns within the timeout")
end

function cases.badchunk()
  local r, kind = request({ method = "GET", path = "/api/v2/device", pin = PIN })
  h.eq(r, nil, "no answer")
  h.eq(kind, "unreachable", "bad chunk size")
end

function cases.down()
  local r, kind = request({ method = "GET", path = "/api/v2/device" })
  h.eq(r, nil, "no answer")
  h.eq(kind, "unreachable", "connection refused")
end

cosock.spawn(function()
  local ok, err = pcall(function()
    assert(cases[mode], "unknown mode " .. mode)
    if mode ~= "down" then wait_for_clock() end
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
