-- HTTPS to the Sync Box. Its certificate chains to Signify's `root-hsb` root, which is pinned:
-- no other root is trusted, and verification is never turned off. The leaf has no subject
-- alternative name; its common name is the box's uniqueId, so each request checks it against
-- the paired box before anything, the token included, is sent.

local cosock = require "cosock"
local ssl = require "cosock.ssl"
local json = require "st.json"
local root_hsb = require "root_hsb"
local syncbox = require "syncbox"

local socket = cosock.socket

local M = {}

M.PORT = 443
M.TIMEOUT_S = 5
local MAX_BODY = 256 * 1024

-- `cafile` is the root's PEM contents on the hub (its `ssl` takes contents or a path); the
-- tests pass a path, as stock LuaSec wants.
function M.tls_params(cafile)
  return {
    mode = "client",
    protocol = "any",
    verify = "peer",
    options = { "all", "no_sslv2", "no_sslv3" },
    cafile = cafile or root_hsb.PEM,
  }
end

-- The leaf's common name, or nil when this runtime cannot read the certificate.
local function common_name(conn)
  local ok, cn = pcall(function()
    local cert = conn:getpeercertificate()
    for _, entry in ipairs(cert:subject()) do
      if entry.name == "commonName" or entry.oid == "2.5.4.3" then return entry.value end
    end
  end)
  return ok and cn or nil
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

local function exchange(conn, opts, host)
  local body = opts.body and json.encode(opts.body) or nil
  local lines = {
    string.format("%s %s HTTP/1.1", opts.method, opts.path),
    "Host: " .. host,
    "Accept: application/json",
    "Connection: close",
  }
  if opts.token then lines[#lines + 1] = "Authorization: Bearer " .. opts.token end
  if body then
    lines[#lines + 1] = "Content-Type: application/json"
    lines[#lines + 1] = "Content-Length: " .. #body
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

-- One request; opts: host, method, path, token, body (a table, sent as JSON), expect_cn (the
-- paired box's uniqueId), cafile, timeout. Returns { status, body (decoded JSON or nil), cn }
-- or nil, kind, detail; kind is one of:
-- - "unreachable": no connection, timeout, or the connection dropped;
-- - "tls": handshake refused, e.g. a certificate that does not chain to the pinned root;
-- - "mismatch": the certificate is not the paired box's, nothing was sent;
-- - "invalid": not an HTTP answer.
-- `cn` is nil when the runtime cannot read the certificate: the chain alone is checked then.
function M.request(opts)
  local host = opts.host
  local timeout = opts.timeout or M.TIMEOUT_S
  local tcp = socket.tcp()
  tcp:settimeout(timeout)
  local ok, err = tcp:connect(host, opts.port or M.PORT)
  if not ok then
    tcp:close()
    return nil, "unreachable", "connect: " .. tostring(err)
  end
  local conn, wrap_err = ssl.wrap(tcp, M.tls_params(opts.cafile))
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
  local cn = common_name(conn)
  if opts.expect_cn and cn and cn:upper() ~= opts.expect_cn:upper() then
    conn:close()
    return nil, "mismatch", "the certificate is " .. cn .. ", not the paired box " .. opts.expect_cn
  end
  local ok_exchange, response, kind, detail = pcall(exchange, conn, opts, host)
  conn:close()
  if not ok_exchange then return nil, "invalid", tostring(response) end
  if response then response.cn = cn end
  return response, kind, detail
end

-- Pairs with the box at host: reads its uniqueId (no token needed), then asks for a
-- registration once per interval while the person holds the box's button. Returns
-- { token, unique_id, chain_only } or nil, kind, detail; kind adds "refused" and "timeout" to
-- request's kinds, and "cancelled" once opts.cancelled() is true. A registration attempt that
-- does not get through is tried again, as the box may drop a connection while its LED starts.
-- The window is measured in time: each attempt also spends a TLS handshake.
-- opts: window, interval, cafile, timeout, port, sleep and now (tests), cancelled.
function M.pair(host, opts)
  opts = opts or {}
  local base = { host = host, cafile = opts.cafile, timeout = opts.timeout, port = opts.port }
  local function request(method, path, extra)
    local r = { method = method, path = path }
    for k, v in pairs(base) do r[k] = v end
    for k, v in pairs(extra or {}) do r[k] = v end
    return M.request(r)
  end

  local device, kind, detail = request("GET", "/api/v1/device")
  if not device then return nil, kind, detail end
  if device.status ~= 200 or type(device.body) ~= "table" then
    return nil, "invalid", "GET /api/v1/device answered HTTP " .. device.status
  end
  local unique_id = device.body.uniqueId
  if type(unique_id) ~= "string" or unique_id == "" then
    return nil, "invalid", "GET /api/v1/device has no uniqueId"
  end
  unique_id = unique_id:upper()
  if device.cn and device.cn:upper() ~= unique_id then
    return nil, "mismatch", "the certificate is " .. device.cn .. ", the box says " .. unique_id
  end

  local window = opts.window or syncbox.PAIR_WINDOW_S
  local now = opts.now or socket.gettime
  local deadline = now() + window
  local interval = opts.interval or syncbox.PAIR_INTERVAL_S
  local sleep = opts.sleep or socket.sleep
  local registration = { appName = syncbox.APP_NAME, instanceName = syncbox.INSTANCE_NAME }
  local cancelled = opts.cancelled or function() return false end
  local attempt = 0
  while true do
    attempt = attempt + 1
    if attempt > 1 then sleep(interval) end
    if cancelled() then return nil, "cancelled", "pairing cancelled" end
    local r, r_kind, r_detail = request("POST", "/api/v1/registrations",
      { body = registration, expect_cn = unique_id })
    if not r then
      if r_kind ~= "unreachable" then return nil, r_kind, r_detail end
    elseif r.status >= 200 and r.status < 300 then
      local token = type(r.body) == "table" and r.body.accessToken
      if type(token) ~= "string" or token == "" then
        return nil, "invalid", "the registration has no accessToken"
      end
      return { token = token, unique_id = unique_id, chain_only = device.cn == nil }
    elseif not syncbox.awaits_button(r.status, r.body) then
      return nil, "refused", "HTTP " .. r.status .. ": " .. syncbox.message(r.body)
    end
    if now() >= deadline then break end
  end
  return nil, "timeout", "the button was not held within " .. window .. " s"
end

return M
