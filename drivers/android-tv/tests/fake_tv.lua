-- A fake Android TV on 127.0.0.1: TLS with the certificates of tests/make_certs.sh, speaking the
-- pairing or the remote protocol depending on the mode. Blocking LuaSec, run as its own process
-- beside client_smoke.lua. It writes the code it "shows" to <dir>/code-<mode>.txt and what it
-- receives to <dir>/received-<mode>.log, one hex-encoded message per line.
-- Usage: lua5.3 tests/fake_tv.lua <mode> <port> <cert dir>

package.path = table.concat({ "src/?.lua", "tests/?.lua", package.path }, ";")
local socket = require "socket"
local ssl = require "ssl"
local pb = require "protobuf"
local x509 = require "x509"
local h = require "helpers"

local mode, port, dir = arg[1], math.tointeger(tonumber(arg[2])), arg[3]
assert(mode and port and dir, "usage: fake_tv.lua <mode> <port> <cert dir>")

local params = {
  mode = "server",
  protocol = "any",
  key = dir .. "/tv.key",
  certificate = dir .. "/tv.pem",
  -- Ask for the client certificate but accept a self-signed one, as the TV does.
  verify = { "peer", "fail_if_no_peer_cert" },
  verifyext = { "lsec_continue" },
  options = { "all" },
}

local log = assert(io.open(dir .. "/received-" .. mode .. ".log", "w"))

local function read(conn)
  local len, shift = 0, 0
  while true do
    local byte = conn:receive(1)
    if not byte then return nil end
    byte = byte:byte()
    len = len | ((byte & 0x7f) << shift)
    if byte < 0x80 then break end
    shift = shift + 7
  end
  local message = conn:receive(len)
  if message then
    log:write((message:gsub(".", function(c) return string.format("%02x", c:byte()) end)), "\n")
    log:flush()
  end
  return message
end

local function outer(field, body, status)
  return pb.frame(pb.uint(1, 2) .. pb.uint(2, status or 200) .. pb.message(field, body))
end

local function read_file(path)
  local f = assert(io.open(path, "rb"))
  local data = f:read("a")
  f:close()
  return data
end

local function pairing(conn)
  local client = assert(x509.parse_pem(conn:getpeercertificate():pem()))
  local server = assert(x509.parse_pem(read_file(dir .. "/tv.pem")))
  assert(read(conn), "pairing request")
  conn:send(outer(11, ""))
  assert(read(conn), "options")
  conn:send(outer(20, pb.message(1, pb.uint(1, 3) .. pb.uint(2, 6)) .. pb.uint(3, 1)))
  assert(read(conn), "configuration")
  -- The code: the hash of both keys and the last two bytes gives the first byte. Written before
  -- the acknowledgement, so the client finds it as soon as it is told the code is shown.
  local tail = "\x4b\x2f"
  local hash = h.sha256(client.modulus .. client.exponent .. server.modulus .. server.exponent .. tail)
  local f = assert(io.open(dir .. "/code-" .. mode .. ".txt", "w"))
  f:write(string.format("%02X4B2F", hash:byte(1)))
  f:close()
  conn:send(outer(31, ""))
  local secret = read(conn)
  if not secret then return end
  local got = pb.last(pb.decode(pb.last(pb.decode(secret), 40)), 1)
  if mode == "pair402" or got ~= hash then
    conn:send(outer(41, pb.bytes(1, ""), 402))
  else
    conn:send(outer(41, pb.bytes(1, hash)))
  end
end

local function remote(conn)
  local function send(field, body) conn:send(pb.frame(pb.message(field, body))) end
  send(1, pb.uint(1, 622) .. pb.message(2, pb.bytes(1, "Fake TV") .. pb.bytes(2, "Test")))
  assert(read(conn), "configure reply")
  send(2, "")
  assert(read(conn), "set active reply")
  send(40, pb.bool(1, true))
  send(20, pb.message(1, pb.bytes(12, "org.example.launcher")))
  send(8, pb.uint(1, 42))
  -- The client presses a key once it knows the TV is on, then answers the ping.
  assert(read(conn), "key")
  assert(read(conn), "ping reply")
  -- As the TV does every 5 seconds, a ping while the client waits.
  socket.sleep(0.5)
  send(8, pb.uint(1, 43))
  assert(read(conn), "later ping reply")
end

local server = assert(socket.bind("127.0.0.1", port))
server:settimeout(10)
-- Ends after 10 s without a connection, so a failed client never leaves it running.
while true do
  local raw = server:accept()
  if not raw then break end
  raw:settimeout(5)
  local ok, err = pcall(function()
    local conn = assert(ssl.wrap(raw, params))
    if not conn:dohandshake() then return end
    if mode:find("^pair") then
      pairing(conn)
    elseif mode ~= "mismatch" then
      remote(conn)
    end
    conn:close()
  end)
  if not ok then io.stderr:write("fake_tv: " .. tostring(err) .. "\n") end
  raw:close()
end
log:close()
