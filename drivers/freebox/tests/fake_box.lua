-- A fake Freebox on 127.0.0.1: HTTPS with the certificates of tests/make_certs.sh, answering the
-- Freebox OS API paths the driver uses with the envelopes of tests/fixtures. Blocking LuaSec, run
-- as its own process beside client_smoke.lua. Every request is appended to
-- <dir>/requests-<mode>.log as "METHOD path sni=<name> host=<Host> auth=<session|-> body".
-- Usage: lua5.3 tests/fake_box.lua <mode> <port> <cert dir>

local socket = require "socket"
local ssl = require "ssl"

local mode, port, dir = arg[1], math.tointeger(tonumber(arg[2])), arg[3]
assert(mode and port and dir, "usage: fake_box.lua <mode> <port> <cert dir>")

local APP_TOKEN = "test-app-token"
local CHALLENGE = "test-challenge"
-- HMAC-SHA1(APP_TOKEN, CHALLENGE), from `openssl dgst -sha1 -hmac`.
local PASSWORD = "3c1fa6f904c88716b4b9220f4ce1a97bda7c7584"
local ROOT = "/api/v16/"

local leaf = ({ wrongroot = "foreign-box", wrongname = "other-box" })[mode] or "box"
local params = {
  mode = "server",
  protocol = "any",
  key = dir .. "/" .. leaf .. ".key",
  certificate = dir .. "/" .. leaf .. ".pem",
  options = { "all" },
}

local function fixture(name)
  local file = assert(io.open("tests/fixtures/" .. name, "r"))
  local text = file:read("a")
  file:close()
  return text
end

local log = assert(io.open(dir .. "/requests-" .. mode .. ".log", "w"))
local sessions, tracks, wifi = 0, 0, "true"

local function fail(status, code)
  return status, string.format('{"success":false,"error_code":"%s","msg":"test"}', code)
end

local function ok(result)
  return 200, '{"success":true,"result":' .. result .. '}'
end

local function permissions()
  return mode == "rights" and '{"settings":false}' or '{"settings":true}'
end

local function answer(method, path, session, body)
  if method == "GET" and path == "/api_version" then return 200, fixture("api_version.json") end
  if path:sub(1, #ROOT) ~= ROOT then return 404, "<html>Not found</html>" end
  local api = path:sub(#ROOT + 1)

  if method == "POST" and api == "login/authorize/" then
    return ok('{"app_token":"' .. APP_TOKEN .. '","track_id":7}')
  end
  if method == "GET" and api == "login/authorize/7" then
    tracks = tracks + 1
    local status = "pending"
    if tracks >= 3 then
      status = ({ pair = "granted", pairdenied = "denied", pairexpired = "timeout" })[mode] or "pending"
    end
    return ok('{"status":"' .. status .. '","challenge":"' .. CHALLENGE .. '"}')
  end
  if method == "GET" and api == "login/" then
    return ok('{"logged_in":false,"challenge":"' .. CHALLENGE .. '"}')
  end
  if method == "POST" and api == "login/session/" then
    if mode == "revoked" then return fail(403, "invalid_token") end
    if not body:find('"password":"' .. PASSWORD .. '"', 1, true)
      or not body:find('"app_id":"smartthings.edge.freebox"', 1, true) then
      return fail(403, "invalid_token")
    end
    sessions = sessions + 1
    return ok('{"session_token":"session-' .. sessions .. '","challenge":"' .. CHALLENGE
      .. '","permissions":' .. permissions() .. '}')
  end

  if not session or session ~= "session-" .. sessions then return fail(403, "auth_required") end
  -- "expired": the first session ends after its first call.
  if mode == "expired" and session == "session-1" then
    sessions = sessions + 1
    return fail(403, "invalid_session")
  end
  if mode == "nodev" and api == "connection/" then return fail(400, "nodev") end
  if method == "GET" and api == "connection/" then return 200, fixture("connection-up.json") end
  if api == "wifi/config/" then
    if method == "PUT" then
      if mode == "rights" then return fail(403, "insufficient_rights") end
      wifi = body:match('"enabled":(%a+)') or wifi
    end
    return ok('{"enabled":' .. wifi .. ',"mac_filter_state":"disabled"}')
  end
  if method == "GET" and api == "lan/browser/pub/ether-02:00:00:00:00:01/" then
    return 200, fixture("host-associated.json")
  end
  if method == "GET" and api == "lan/browser/pub/ether-02:00:00:00:00:02/" then
    return 200, fixture("host-away.json")
  end
  if method == "GET" and api:match("^lan/browser/[%w]+/ether%-[%x:]+/$") then return 404, fixture("host-unknown.json") end
  return fail(404, "invalid_request")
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
  local sni_ok, sni = pcall(conn.getsniname, conn)
  log:write(string.format("%s %s sni=%s host=%s auth=%s %s\n", method, path,
    sni_ok and tostring(sni) or "?", tostring(headers.host), headers["x-fbx-app-auth"] or "-", body))
  log:flush()
  if mode == "hang" then
    socket.sleep(3)
    conn:close()
    return
  end
  local status, answer_body = answer(method, path, headers["x-fbx-app-auth"], body)
  conn:send(string.format("HTTP/1.1 %d X\r\nContent-Type: application/json\r\nConnection: close\r\n"
    .. "Content-Length: %d\r\n\r\n%s", status, #answer_body, answer_body))
  conn:close()
end

local server = assert(socket.bind("127.0.0.1", port))
server:settimeout(10)
-- Ends after 10 s without a connection, so a failed client never leaves it running.
while true do
  local raw = server:accept()
  if not raw then break end
  local done, err = pcall(serve, raw)
  if not done then io.stderr:write("fake_box: " .. tostring(err) .. "\n") end
  raw:close()
end
log:close()
