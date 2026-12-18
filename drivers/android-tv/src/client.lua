-- TLS sockets to the TV. Both ports authenticate the hub with its client certificate. The TV's
-- certificate is self-signed, so no chain can be checked: its public key is pinned at pairing
-- instead, and every remote connection checks it before sending anything.

local cosock = require "cosock"
local ssl = require "cosock.ssl"
local pb = require "protobuf"
local x509 = require "x509"
local atv = require "atv"

local socket = cosock.socket

local M = {}

M.TIMEOUT_S = 10
-- The TV pings every 5 seconds when it receives nothing; this long without a message either way
-- means the connection is gone.
M.IDLE_S = 16
local MAX_MESSAGE = 64 * 1024

-- `certificate` and `key` are PEM contents on the hub (its `ssl` takes contents or a path); the
-- tests pass paths, as stock LuaSec wants.
function M.tls_params(certificate, key)
  return {
    mode = "client",
    protocol = "any",
    verify = "none",
    options = { "all", "no_sslv2", "no_sslv3" },
    certificates = { { certificate = certificate, key = key } },
  }
end

-- Returns conn and the TV's public key { modulus, exponent, common_name }, or nil, kind, detail
-- with kind "unreachable" (no answer) or "tls" (the TV refused the handshake).
local function connect(opts, port)
  local tcp = socket.tcp()
  tcp:settimeout(opts.timeout or M.TIMEOUT_S)
  local ok, err = tcp:connect(opts.host, port)
  if not ok then
    tcp:close()
    return nil, "unreachable", "connect: " .. tostring(err)
  end
  local conn, wrap_err = ssl.wrap(tcp, M.tls_params(opts.certificate, opts.key))
  if not conn then
    tcp:close()
    return nil, "tls", "wrap: " .. tostring(wrap_err)
  end
  conn:settimeout(opts.timeout or M.TIMEOUT_S)
  local shaken, shake_err = conn:dohandshake()
  if not shaken then
    conn:close()
    local kind = tostring(shake_err):find("timeout", 1, true) and "unreachable" or "tls"
    return nil, kind, "handshake: " .. tostring(shake_err)
  end
  local pem_ok, pem = pcall(function() return conn:getpeercertificate():pem() end)
  local server = pem_ok and x509.parse_pem(pem)
  if not server then
    conn:close()
    return nil, "tls", "cannot read the TV's certificate"
  end
  return conn, server
end

-- One framed message, or nil and the receive error ("timeout", "closed", ...).
function M.read(conn, first)
  local len, shift = 0, 0
  while true do
    local byte, err = first, nil
    first = nil
    if not byte then byte, err = conn:receive(1) end
    if not byte then return nil, err end
    byte = byte:byte()
    len = len | ((byte & 0x7f) << shift)
    if byte < 0x80 then break end
    shift = shift + 7
    if shift > 28 then return nil, "bad length" end
  end
  if len > MAX_MESSAGE then return nil, "message too large" end
  if len == 0 then return "" end
  return conn:receive(len)
end

local function send(conn, bytes)
  local ok, err = conn:send(bytes)
  if not ok then return nil, "send: " .. tostring(err) end
  return true
end

-- Pairing, part one: connects to the pairing port and walks the TV to the point where it shows
-- its code. Returns a session to pass to pair_finish, or nil, kind, detail; kind adds
-- "refused" (the TV answered with an error status) to connect's kinds.
-- opts: host, certificate, key, client_name, timeout, port (tests).
function M.pair_start(opts)
  local conn, server, detail = connect(opts, opts.port or atv.PAIRING_PORT)
  if not conn then return nil, server, detail end
  local function fail(kind, text)
    conn:close()
    return nil, kind, text
  end
  local ok, err = send(conn, atv.pairing_request(opts.client_name))
  if not ok then return fail("unreachable", err) end
  while true do
    local message, read_err = M.read(conn)
    if not message then return fail("unreachable", "receive: " .. tostring(read_err)) end
    local step = atv.on_pairing_message(message)
    if step.error then return fail("refused", step.error) end
    if step.code_shown then return { conn = conn, server = server } end
    if step.send then
      ok, err = send(conn, step.send)
      if not ok then return fail("unreachable", err) end
    end
  end
end

-- Pairing, part two: sends the secret for the code the person typed. Returns the TV's public key
-- to pin, or nil, kind, detail; kind "bad_code" keeps the session open for another try, any
-- other kind closes it. `client` is the hub's own public key from x509.
function M.pair_finish(session, code, client, sha256)
  local secret, code_err = atv.pairing_secret(client, session.server, code, sha256)
  if not secret then return nil, "bad_code", code_err end
  local conn = session.conn
  local ok, err = send(conn, atv.secret_message(secret))
  if not ok then
    conn:close()
    return nil, "unreachable", err
  end
  local message, read_err = M.read(conn)
  conn:close()
  if not message then return nil, "unreachable", "receive: " .. tostring(read_err) end
  local step = atv.on_pairing_message(message)
  if step.error then return nil, "refused", step.error end
  if not step.paired then return nil, "refused", "the TV did not confirm the pairing" end
  return { modulus = session.server.modulus, exponent = session.server.exponent }
end

function M.pair_cancel(session)
  if session and session.conn then session.conn:close() end
end

-- The remote session: connects to the remote port and checks the TV's key against the paired
-- one. Returns conn, or nil, kind, detail; kind "tls" usually means the TV forgot the pairing,
-- "mismatch" that another device answers at this address.
-- opts: host, certificate, key, pinned { modulus, exponent }, timeout, port (tests).
function M.remote_connect(opts)
  local conn, server, detail = connect(opts, opts.port or atv.REMOTE_PORT)
  if not conn then return nil, server, detail end
  local pinned = opts.pinned
  if not pinned or server.modulus ~= pinned.modulus or server.exponent ~= pinned.exponent then
    conn:close()
    return nil, "mismatch", "the TV's key is not the one paired with"
  end
  conn:settimeout(M.IDLE_S)
  return conn
end

-- Wake-on-LAN: a TV in deep standby leaves the network, and only this magic packet, broadcast
-- on the LAN, wakes its network card. Returns true, or nil and why (a MAC that does not parse).
function M.wake(mac)
  local hex = type(mac) == "string" and mac:gsub("[%s:%-]", ""):lower() or ""
  if not hex:match("^%x+$") or #hex ~= 12 then return nil, "not a MAC address" end
  local bytes = hex:gsub("%x%x", function(pair) return string.char(tonumber(pair, 16)) end)
  local udp, err = socket.udp()
  if not udp then return nil, err end
  -- An unbound UDP socket has no descriptor yet, so the broadcast option would fail.
  local bound, bind_err = udp:setsockname("0.0.0.0", 0)
  local allowed, option_err = bound and udp:setoption("broadcast", true)
  if not allowed then
    udp:close()
    return nil, "socket: " .. tostring(bind_err or option_err)
  end
  local ok, send_err = udp:sendto(string.rep("\xff", 6) .. string.rep(bytes, 16), "255.255.255.255", 9)
  udp:close()
  if not ok then return nil, "send: " .. tostring(send_err) end
  return true
end

-- The first byte of a message TLS already decrypted, or nil: select only sees the socket, so
-- messages that arrived together would otherwise wait for the next one. The hub's ssl has no
-- dirty(), hence a read that does not wait.
local function buffered(conn)
  conn:settimeout(0)
  local byte, err = conn:receive(1)
  conn:settimeout(M.IDLE_S)
  if byte then return byte end
  if err == "closed" then return nil, err end
end

-- Runs the remote session until it ends: answers the TV, passes every state change
-- { on, app, volume } to on_state, and sends the framed messages that arrive on outbox (a cosock
-- channel receiver; closing its sender ends the session). Returns why it ended.
-- Sending from this coroutine also restarts the idle wait: the TV skips its pings while it
-- receives messages, so a session busy sending keys hears nothing for longer than IDLE_S.
function M.run_remote(conn, outbox, on_state)
  while true do
    local first, closed = buffered(conn)
    if closed then return "receive: closed" end
    local readable = first ~= nil
    if not readable then
      local ready, _, err = socket.select({ conn, outbox }, {}, M.IDLE_S)
      if not ready then return "no message from the TV: " .. tostring(err) end
      for _, ready_one in ipairs(ready) do
        if ready_one == conn then readable = true end
      end
      if not readable then
        local bytes = outbox:receive()
        if not bytes then return "stopped" end
        local ok, send_err = send(conn, bytes)
        if not ok then return send_err end
      end
    end
    if readable then
      local message, err = M.read(conn, first)
      if not message then return "receive: " .. tostring(err) end
      local result = atv.on_remote_message(message)
      if result.send then
        local ok, send_err = send(conn, result.send)
        if not ok then return send_err end
      end
      if result.error then return result.error end
      if result.on ~= nil or result.app or result.volume then on_state(result) end
    end
  end
end

return M
