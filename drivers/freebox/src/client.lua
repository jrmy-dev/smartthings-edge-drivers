-- HTTPS to the Freebox OS API, sessions and pairing.
--
-- TLS: the box's certificate chains to one of Free's two roots, which are pinned: no other root
-- is trusted, and verification is never turned off. LuaSec checks the chain only, not the name,
-- and any Freebox's certificate chains to the same roots, so the name is checked here, before
-- anything is sent: the leaf must name `mafreebox.freebox.fr` (freebox.TLS_NAME) in its
-- subjectAltName. That is the name the box answers to on its LAN; the leaf also names the box's
-- own `<id>.fbxos.fr` remote-access domain, which differs per box and is not used here.
--
-- The address in the preferences only says where to connect: `mafreebox.freebox.fr`, which the
-- box's own DNS resolves on the LAN, or the box's IP address when the hub cannot resolve it.
-- Either way the hub sends `mafreebox.freebox.fr` as the TLS server name (SNI) and as the HTTP
-- Host, and checks the certificate against that name, so an IP address is as safe as the name.
--
-- Each box's leaf also has its own common name, `<id>.fbxos.fr`. It is pinned when the box is
-- paired, and each request checks it before anything, the token included, is sent: some hubs
-- cannot read the subjectAltName, and that check is then what tells this box from another
-- Freebox. A runtime that can read neither checks the chain only (logged once by the driver).

local cosock = require "cosock"
local ssl = require "cosock.ssl"
local json = require "st.json"
local sha1 = require "sha1"
local root_cas = require "root_cas"
local freebox = require "freebox"

local socket = cosock.socket

local M = {}

M.PORT = 443
M.TIMEOUT_S = 10
-- A tracked host, the connection and the Wi-Fi config are a few KB each.
local MAX_BODY = 256 * 1024

-- `cafile` is the roots' PEM contents on the hub (its `ssl` takes contents or a path); the tests
-- pass a path, as stock LuaSec wants.
function M.tls_params(cafile)
  return {
    mode = "client",
    protocol = "any",
    verify = "peer",
    options = { "all", "no_sslv2", "no_sslv3" },
    cafile = cafile or root_cas.PEM,
  }
end

-- The leaf's subjectAltName DNS names, lower case, or nil when this runtime cannot read them.
local function names_of(cert)
  local ok, names = pcall(function()
    local found = {}
    local extensions = cert:extensions()
    local san = extensions and extensions["2.5.29.17"]
    for _, name in ipairs(san and san.dNSName or {}) do found[#found + 1] = name:lower() end
    return found
  end)
  if ok and type(names) == "table" and #names > 0 then return names end
  return nil
end

-- The leaf's common name, lower case: the box's own `<id>.fbxos.fr`, or nil when this runtime
-- cannot read it.
local function common_name_of(cert)
  local ok, name = pcall(function()
    for _, entry in ipairs(cert:subject()) do
      if entry.name == "commonName" or entry.oid == "2.5.4.3" then return entry.value:lower() end
    end
  end)
  if ok and type(name) == "string" and name ~= "" then return name end
  return nil
end

local function names_include(names, name)
  for _, candidate in ipairs(names) do
    if candidate == name then return true end
  end
  return false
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
  local parts, total = {}, 0
  while true do
    local block, err, partial = conn:receive(8192)
    local data = block or partial
    if data and #data > 0 then
      total = total + #data
      if total > MAX_BODY then return nil, "body too large" end
      parts[#parts + 1] = data
    end
    if not block then
      if err == "closed" then return table.concat(parts) end
      return nil, err
    end
  end
end

local function exchange(conn, opts)
  local body = opts.body and json.encode(opts.body) or nil
  local lines = {
    string.format("%s %s HTTP/1.1", opts.method, opts.path),
    "Host: " .. freebox.TLS_NAME,
    "Accept: application/json",
    "Connection: close",
  }
  if opts.session then lines[#lines + 1] = "X-Fbx-App-Auth: " .. opts.session end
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

-- One request; opts: host, port, method, path, session (the session token), body (a table, sent
-- as JSON), cafile, timeout, identity (the paired box's common name, if known). Returns
-- { status, body (decoded JSON or nil), names_read, identity } or nil, kind, detail; kind is one
-- of:
-- - "unreachable": no connection, timeout, or the connection dropped;
-- - "tls": handshake refused, e.g. a certificate that does not chain to Free's roots;
-- - "mismatch": the certificate does not name mafreebox.freebox.fr, or is another box's than
--   `identity`; nothing was sent;
-- - "invalid": not an HTTP answer.
-- `names_read` is false when the runtime could not read the subjectAltName; `identity` is the
-- certificate's common name, or nil when the runtime could not read it.
function M.request(opts)
  local timeout = opts.timeout or M.TIMEOUT_S
  local tcp = socket.tcp()
  tcp:settimeout(timeout)
  local ok, err = tcp:connect(opts.host, opts.port or M.PORT)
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
  pcall(conn.sni, conn, freebox.TLS_NAME)
  local shaken, shake_err = conn:dohandshake()
  if not shaken then
    conn:close()
    local kind = tostring(shake_err):find("timeout", 1, true) and "unreachable" or "tls"
    return nil, kind, "handshake: " .. tostring(shake_err)
  end
  local cert_ok, cert = pcall(conn.getpeercertificate, conn)
  if not cert_ok then cert = nil end
  local names = cert and names_of(cert)
  if names and not names_include(names, freebox.TLS_NAME) then
    conn:close()
    return nil, "mismatch", "the certificate is for " .. table.concat(names, ", ") .. ", not "
      .. freebox.TLS_NAME
  end
  local identity = cert and common_name_of(cert)
  if opts.identity and identity and identity ~= opts.identity then
    conn:close()
    return nil, "mismatch", "the certificate is another Freebox's than the one paired"
  end
  local ok_exchange, response, kind, detail = pcall(exchange, conn, opts)
  conn:close()
  if not ok_exchange then return nil, "invalid", tostring(response) end
  if response then
    response.names_read = names ~= nil
    response.identity = identity
  end
  return response, kind, detail
end

-- The session password: lowercase hex HMAC-SHA1 of the challenge, keyed with the app token. The
-- hub's Lua libraries ship `sha1` (mpeterv/sha1, MIT), whose `hmac` returns that hex.
function M.password(app_token, challenge)
  return sha1.hmac(app_token, challenge)
end

-- A box: where it is and, once paired, its app token. Calls return true, result or false, code,
-- detail; code is an API error code ("invalid_token", "insufficient_rights", "noent", ...) or
-- one of request's kinds. Fields after a call: permissions (the session's rights), identity (the
-- box's common name, pinned at the first answer when opts gave none), chain_only (true when
-- neither the name nor the identity could be checked).
-- opts: host, port, cafile, timeout, app_token, identity, on_session (called with the
-- permissions of each new session).
local Box = {}
Box.__index = Box

function M.box(opts)
  return setmetatable({ opts = opts }, Box)
end

-- A request to the box, envelope read whatever the HTTP status (errors come as 4xx with one).
function Box:raw(method, path, body, session)
  local o = self.opts
  local response, kind, detail = M.request({
    host = o.host, port = o.port, cafile = o.cafile, timeout = o.timeout,
    method = method, path = path, body = body, session = session,
    identity = self.identity or o.identity,
  })
  if not response then return false, kind, detail end
  self.identity = self.identity or o.identity or response.identity
  -- The identity checks this answer only when its certificate showed one.
  self.chain_only = not response.names_read and not (self.identity and response.identity)
  if path == "/api_version" then
    if response.status ~= 200 or type(response.body) ~= "table" then
      return false, "invalid", "GET /api_version answered HTTP " .. response.status
    end
    return true, response.body
  end
  local ok, result, msg = freebox.envelope(response.body)
  if not ok and result == "invalid" then
    return false, "invalid", "HTTP " .. response.status .. " without an API envelope"
  end
  return ok, result, msg
end

-- The versioned API root, discovered once per box object.
function Box:root()
  if self.api then return true, self.api end
  local ok, info, detail = self:raw("GET", "/api_version")
  if not ok then return false, info, detail end
  local root, err = freebox.api_root(info)
  if not root then return false, "invalid", err end
  self.api = root
  return true, root
end

-- A call without a session (pairing, login).
function Box:call_open(method, path, body)
  local ok, root, detail = self:root()
  if not ok then return false, root, detail end
  return self:raw(method, root .. path, body)
end

function Box:login()
  self.session = nil
  local ok, result, detail = self:call_open("GET", "login/")
  if not ok then return false, result, detail end
  local challenge = type(result) == "table" and result.challenge
  if type(challenge) ~= "string" then return false, "invalid", "no challenge" end
  ok, result, detail = self:call_open("POST", "login/session/", {
    app_id = freebox.APP_ID,
    app_version = freebox.APP_VERSION,
    password = M.password(self.opts.app_token, challenge),
  })
  if not ok then return false, result, detail end
  local token = type(result) == "table" and result.session_token
  if type(token) ~= "string" or token == "" then return false, "invalid", "no session_token" end
  self.session = token
  self.permissions = type(result.permissions) == "table" and result.permissions or {}
  if self.opts.on_session then self.opts.on_session(self.permissions) end
  return true
end

-- A call with the session: opens it first if needed, and once more if it expired.
function Box:call(method, path, body)
  if not self.opts.app_token then return false, "unpaired", "not paired" end
  if not self.session then
    local ok, code, detail = self:login()
    if not ok then return false, code, detail end
  end
  local ok, result, detail = self:call_open_session(method, path, body)
  if not ok and freebox.session_expired(result) then
    local login_ok, code, login_detail = self:login()
    if not login_ok then return false, code, login_detail end
    ok, result, detail = self:call_open_session(method, path, body)
  end
  return ok, result, detail
end

function Box:call_open_session(method, path, body)
  local ok, root, detail = self:root()
  if not ok then return false, root, detail end
  return self:raw(method, root .. path, body, self.session)
end

-- Pairing: asks the box for an app token, then waits for the person to accept it on the box.
-- Returns { app_token, identity, chain_only } or nil, kind, detail; kind adds the pairing outcomes ("denied",
-- "timeout", "unknown", "invalid") and "cancelled" (once opts.cancelled() is true) to the
-- call's codes. The token is only returned once granted: a token never accepted is useless.
-- opts: the box's, plus window, interval, sleep and now (tests), cancelled, on_request (called
-- once the request shows on the box).
function M.pair(opts)
  local box = M.box(opts)
  local ok, result, detail = box:call_open("POST", "login/authorize/", {
    app_id = freebox.APP_ID,
    app_name = freebox.APP_NAME,
    app_version = freebox.APP_VERSION,
    device_name = freebox.DEVICE_NAME,
  })
  if not ok then return nil, result, detail end
  local app_token = type(result) == "table" and result.app_token
  local track_id = type(result) == "table" and type(result.track_id) == "number"
    and math.tointeger(result.track_id)
  if type(app_token) ~= "string" or app_token == "" or not track_id then
    return nil, "invalid", "no app_token or track_id"
  end
  if opts.on_request then opts.on_request() end

  local now = opts.now or socket.gettime
  local sleep = opts.sleep or socket.sleep
  local window = opts.window or freebox.PAIR_WINDOW_S
  local deadline = now() + window
  local cancelled = opts.cancelled or function() return false end
  while true do
    if cancelled() then return nil, "cancelled", "pairing cancelled" end
    local track_ok, track, track_detail = box:call_open("GET", "login/authorize/" .. track_id)
    -- A check that does not get through is tried again until the deadline.
    if track_ok then
      local status = freebox.pair_status(track)
      if status == "granted" then
        return { app_token = app_token, identity = box.identity, chain_only = box.chain_only }
      end
      if status ~= "pending" then return nil, status, freebox.PAIR_MESSAGES[status] end
    elseif track ~= "unreachable" then
      return nil, track, track_detail
    end
    if now() >= deadline then break end
    sleep(opts.interval or freebox.PAIR_INTERVAL_S)
  end
  return nil, "timeout", "the authorization was not accepted on the Freebox within " .. window .. " s"
end

return M
