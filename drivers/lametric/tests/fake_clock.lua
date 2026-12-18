-- A fake LaMetric Time on 127.0.0.1: HTTPS with the expired self-signed certificates of
-- tests/make_certs.sh, answering the paths the driver uses. Blocking LuaSec, run as its own
-- process beside client_smoke.lua.
-- Every request is appended to <dir>/requests-<mode>.log as "METHOD path auth=<yes|no> body".
-- Usage: lua5.3 tests/fake_clock.lua <mode> <port> <cert dir>

local socket = require "socket"
local ssl = require "ssl"

local mode, port, dir = arg[1], math.tointeger(tonumber(arg[2])), arg[3]
assert(mode and port and dir, "usage: fake_clock.lua <mode> <port> <cert dir>")

-- "dev:test-key"
local AUTH = "Basic ZGV2OnRlc3Qta2V5"
local DEVICE = '{"audio":{"volume":30,"volume_limit":{"max":100,"min":0}},'
  .. '"display":{"brightness":100,"brightness_limit":{"max":100,"min":2},"brightness_mode":"auto",'
  .. '"screensaver":{"enabled":true}},"model":"LM 37X8"}'

local leaf = mode == "mismatch" and "other-clock" or "clock"
local params = {
  mode = "server",
  protocol = "any",
  key = dir .. "/" .. leaf .. ".key",
  certificate = dir .. "/" .. leaf .. ".pem",
  options = { "all" },
}

local log = assert(io.open(dir .. "/requests-" .. mode .. ".log", "w"))

local function reply(conn, status, body, chunked)
  local head = string.format("HTTP/1.1 %d X\r\nContent-Type: application/json\r\nConnection: close\r\n", status)
  if chunked then
    local half = math.floor(#body / 2)
    conn:send(head .. "Transfer-Encoding: chunked\r\n\r\n"
      .. string.format("%x\r\n%s\r\n%x\r\n%s\r\n0\r\n\r\n", half, body:sub(1, half), #body - half, body:sub(half + 1)))
  else
    conn:send(head .. "Content-Length: " .. #body .. "\r\n\r\n" .. body)
  end
end

local function answer(method, path, auth, body)
  if auth ~= AUTH then return 401, '{"errors":[{"message":"Authorization is required"}]}' end
  if method == "GET" and path == "/api/v2/device" then return 200, DEVICE end
  if method == "PUT" and path == "/api/v2/device/audio" then
    if body:find('"volume":999', 1, true) then return 400, '{"errors":[{"message":"Invalid volume"}]}' end
    return 200, '{"success":{"data":{"volume":40}}}'
  end
  if method == "POST" and path == "/api/v2/device/notifications" then return 201, '{"success":{"id":"1"}}' end
  return 404, '{"errors":[{"message":"Not found"}]}'
end

local function serve(raw)
  raw:settimeout(5)
  local conn = assert(ssl.wrap(raw, params))
  if not conn:dohandshake() then
    conn:close()
    return
  end
  local request_line = conn:receive("*l")
  if not request_line then
    conn:close()
    return
  end
  local method, path = request_line:match("^(%u+) (%S+) HTTP/1%.1$")
  local headers = {}
  while true do
    local line = conn:receive("*l")
    if not line or line == "" then break end
    local name, value = line:match("^([^:]+):%s*(.-)%s*$")
    if name then headers[name:lower()] = value end
  end
  local length = tonumber(headers["content-length"] or "0")
  local body = length > 0 and conn:receive(length) or ""
  log:write(string.format("%s %s auth=%s %s\n", method, path, headers.authorization and "yes" or "no", body))
  log:flush()
  if mode == "hang" then
    socket.sleep(3)
    conn:close()
    return
  end
  if mode == "badchunk" then
    conn:send("HTTP/1.1 200 X\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\nxyz\r\n")
  else
    local status, answer_body = answer(method, path, headers.authorization, body)
    reply(conn, status, answer_body, mode == "chunked")
  end
  conn:close()
end

local server = assert(socket.bind("127.0.0.1", port))
server:settimeout(10)
-- Ends after 10 s without a connection, so a failed client never leaves it running.
while true do
  local raw = server:accept()
  if not raw then break end
  local ok, err = pcall(serve, raw)
  if not ok then io.stderr:write("fake_clock: " .. tostring(err) .. "\n") end
  raw:close()
end
log:close()
