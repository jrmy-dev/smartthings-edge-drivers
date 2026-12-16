-- Send-only UDP transport to the Govee lights. The hub cannot bind port 4002, so there
-- is no listener and no scan: commands go to <ip>:4003 from one ephemeral socket, and the light
-- states come from the optional state relay instead.

local cosock = require "cosock"
local json = require "st.json"
local log = require "log"

local govee = require "govee"

local socket = cosock.socket

local M = {}

local sock

-- Only the socket that failed is dropped: a stale failure must not close a newer socket.
local function drop_socket(failed)
  if failed then pcall(function() failed:close() end) end
  if sock == failed then sock = nil end
end

-- The resolver reads "192.168.1" as 192.168.0.1, so the address is checked before it gets there.
local function is_ipv4(ip)
  if type(ip) ~= "string" then return false end
  local a, b, c, d = ip:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
  if not a then return false end
  for _, octet in ipairs({ a, b, c, d }) do
    if #octet > 3 or tonumber(octet) > 255 then return false end
  end
  return true
end

function M.send(ip, message, port)
  if not is_ipv4(ip) then
    log.warn("govee: send failed: invalid address")
    return nil, "invalid address"
  end
  local used
  local ok, sent, err = pcall(function()
    sock = sock or assert(socket.udp())
    used = sock
    return used:sendto(json.encode(message), ip, port or govee.CONTROL_PORT)
  end)
  if ok and sent then return true end
  err = tostring(ok and err or sent):sub(1, 200)
  drop_socket(used)
  log.warn("govee: send failed: " .. err)
  return nil, err
end

function M.send_all(ip, messages, port)
  for _, message in ipairs(messages) do
    local ok, err = M.send(ip, message, port)
    if not ok then return nil, err end
  end
  return true
end

return M
