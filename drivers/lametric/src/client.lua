-- HTTPS to the LaMetric Time. The clock presents a self-signed certificate that no root vouches
-- for, has no address in it and expired in 2025: it cannot be verified. Its public key is pinned
-- instead, the first time the driver reaches the clock, and each request checks it before
-- anything, the API key included, is sent.

local cosock = require "cosock"
local ssl = require "cosock.ssl"
local json = require "st.json"
local lametric = require "lametric"
local x509 = require "x509"

local socket = cosock.socket

local M = {}

M.TIMEOUT_S = 5
local MAX_BODY = 256 * 1024

M.TLS_PARAMS = {
  mode = "client",
  protocol = "any",
  -- Nothing to verify against (see above): the key pin replaces it.
  verify = "none",
  options = { "all", "no_sslv2", "no_sslv3" },
}

-- The public key a pin is made of: modulus and exponent, each length-prefixed so that no other
-- split of the same bytes gives the same pin.
function M.key_of(parsed)
  return string.pack(">s4s4", parsed.modulus, parsed.exponent)
end

local function read_body(conn, headers)
  local length = tonumber(headers["content-length"])
  if length then
    if length > MAX_BODY then return nil, "body too large" end
    if length == 0 then return "" end
    return conn:receive(length)
  end
  if (headers["transfer-encoding"] or ""):lower():find("chunked", 1, true) then
    local parts, total = {}, 0
    while true do
      local line, err = conn:receive("*l")
      if not line then return nil, err end
      local hex = line:match("^%s*(%x+)")
      local size = hex and tonumber(hex, 16)
      if not size then return nil, "bad chunk size" end
      if size == 0 then return table.concat(parts) end
      total = total + size
      if total > MAX_BODY then return nil, "body too large" end
      local chunk, chunk_err = conn:receive(size)
      if not chunk then return nil, chunk_err end
      parts[#parts + 1] = chunk
      conn:receive("*l")
    end
  end
  return conn:receive("*a")
end

local function exchange(conn, opts)
  local body = opts.body and json.encode(opts.body) or nil
  local lines = {
    string.format("%s %s HTTP/1.1", opts.method, opts.path),
    "Host: " .. opts.host .. ":" .. (opts.port or lametric.PORT),
    "Accept: application/json",
    "Authorization: " .. lametric.authorization(opts.api_key),
    "Connection: close",
  }
  if body then
    lines[#lines + 1] = "Content-Type: application/json"
    lines[#lines + 1] = "Content-Length: " .. #body
  elseif opts.method ~= "GET" then
    lines[#lines + 1] = "Content-Length: 0"
  end
  local ok, err = conn:send(table.concat(lines, "\r\n") .. "\r\n\r\n" .. (body or ""))
  if not ok then return nil, "unreachable", "send: " .. tostring(err) end

  local status_line, status_err = conn:receive("*l")
  if not status_line then return nil, "unreachable", "receive: " .. tostring(status_err) end
  local status = tonumber(status_line:match("^HTTP/1%.%d (%d%d%d)"))
  if not status then return nil, "invalid", "not an HTTP answer" end
  local headers = {}
  while true do
    local line, line_err = conn:receive("*l")
    if not line then return nil, "unreachable", "receive: " .. tostring(line_err) end
    if line == "" then break end
    local name, value = line:match("^([^:]+):%s*(.-)%s*$")
    if name then headers[name:lower()] = value end
  end
  local raw, body_err = read_body(conn, headers)
  if not raw then return nil, "unreachable", "body: " .. tostring(body_err) end
  local decoded
  if raw ~= "" then
    local decode_ok, value = pcall(json.decode, raw)
    if decode_ok then decoded = value end
  end
  return { status = status, body = decoded }
end

-- One request; opts: host, method, path, api_key, body (a table, sent as JSON), pin (the key
-- pinned earlier, from key_of; nil on the first contact), timeout, port (tests).
-- Returns { status, body (decoded JSON or nil), key } or nil, kind, detail; kind is one of:
-- - "unreachable": no connection, timeout, or the connection dropped;
-- - "tls": no handshake, or a certificate this driver cannot read;
-- - "mismatch": the clock's key is not the pinned one, nothing was sent;
-- - "invalid": not an HTTP answer.
-- `key` is the clock's key, for the caller to pin on the first contact.
function M.request(opts)
  local timeout = opts.timeout or M.TIMEOUT_S
  local tcp = socket.tcp()
  tcp:settimeout(timeout)
  local ok, err = tcp:connect(opts.host, opts.port or lametric.PORT)
  if not ok then
    tcp:close()
    return nil, "unreachable", "connect: " .. tostring(err)
  end
  local conn, wrap_err = ssl.wrap(tcp, M.TLS_PARAMS)
  if not conn then
    tcp:close()
    return nil, "tls", "wrap: " .. tostring(wrap_err)
  end
  conn:settimeout(timeout)
  local shaken, shake_err = conn:dohandshake()
  if not shaken then
    conn:close()
    local kind = tostring(shake_err):find("timeout", 1, true) and "unreachable" or "tls"
    return nil, kind, "handshake: " .. tostring(shake_err)
  end
  local pem_ok, pem = pcall(function() return conn:getpeercertificate():pem() end)
  local parsed, parse_err
  if pem_ok and pem then parsed, parse_err = x509.parse_pem(pem) end
  if not parsed then
    conn:close()
    return nil, "tls", "cannot read the clock's certificate: " .. tostring(parse_err or pem)
  end
  local key = M.key_of(parsed)
  if opts.pin and key ~= opts.pin then
    conn:close()
    return nil, "mismatch", "the certificate's key is not the one pinned for this clock"
  end
  local ok_exchange, response, kind, detail = pcall(exchange, conn, opts)
  conn:close()
  if not ok_exchange then return nil, "invalid", tostring(response) end
  if response then response.key = key end
  return response, kind, detail
end

return M
