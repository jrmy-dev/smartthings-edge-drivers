-- Freebox OS API JSON, both ways, and the rules around it: API discovery, the answer envelope,
-- pairing and session messages, the Internet connection, the Wi-Fi switch, LAN hosts and poll
-- outcomes. Pure, so it is tested without a box (docs/protocols/freebox.md).

local M = {}

M.POLL_S = 30
-- Consecutive failed polls before the device reads offline.
M.OFFLINE_AFTER = 3
-- Pairing: the authorization request is checked every 2 s for up to 3 minutes. The box may give
-- up sooner on its own ("timeout").
M.PAIR_WINDOW_S = 180
M.PAIR_INTERVAL_S = 2
-- How the hub shows up in Freebox OS (Gestion des accès > Applications) and on the box's screen.
M.APP_ID = "smartthings.edge.freebox"
M.APP_NAME = "SmartThings"
M.APP_VERSION = "1.0"
M.DEVICE_NAME = "SmartThings Hub"
-- The name the box's certificate is checked against, whatever address the hub connects to.
M.TLS_NAME = "mafreebox.freebox.fr"
M.DEFAULT_ADDRESS = "mafreebox.freebox.fr"
-- Presence: away once a tracked host has not been seen for this long (minutes).
M.AWAY_DELAY_MIN = 10

-- The right the Wi-Fi switch needs, and its name in Freebox OS.
M.SETTINGS_RIGHT = "settings"
M.SETTINGS_RIGHT_LABEL = "Modification des réglages de la Freebox"

-- `GET /api_version` to the versioned API root, e.g. "/api/v8/".
function M.api_root(info)
  if type(info) ~= "table" then return nil, "no api_version object" end
  local major = type(info.api_version) == "string" and info.api_version:match("^(%d+)")
  if not major then return nil, "unexpected api_version " .. tostring(info.api_version) end
  local base = type(info.api_base_url) == "string" and info.api_base_url or "/api/"
  base = base:gsub("^/*", "/"):gsub("/*$", "/")
  return base .. "v" .. major .. "/"
end

-- The envelope every API answer carries, whatever the HTTP status:
-- `{ "success": true, "result": ... }` or `{ "success": false, "error_code": "...", "msg": "..." }`.
-- Returns true, result or false, error code, message.
function M.envelope(body)
  if type(body) ~= "table" or type(body.success) ~= "boolean" then
    return false, "invalid", "no API envelope"
  end
  if body.success then return true, body.result end
  local code = type(body.error_code) == "string" and body.error_code or "unknown_error"
  local msg = type(body.msg) == "string" and body.msg or ""
  return false, code, msg
end

-- Session errors that a new session fixes.
function M.session_expired(code)
  return code == "auth_required" or code == "invalid_session"
end

-- `GET /login/authorize/{track_id}` status to the pairing outcome: "pending", "granted", or a
-- failure kind ("denied", "timeout", "unknown", "invalid").
function M.pair_status(result)
  local status = type(result) == "table" and result.status
  if status == "pending" or status == "granted" or status == "denied" or status == "timeout"
    or status == "unknown" then
    return status
  end
  return "invalid"
end

M.PAIR_MESSAGES = {
  denied = "the authorization was refused on the Freebox",
  timeout = "the authorization was not accepted on the Freebox in time",
  unknown = "the Freebox no longer knows the authorization request",
  invalid = "unexpected authorization status",
}

-- Whether the session's permissions hold `right`. A right missing from the map is not granted.
function M.has_right(permissions, right)
  return type(permissions) == "table" and permissions[right] == true
end

function M.missing_right_message(right_label)
  return "the Freebox app lacks the \"" .. right_label .. "\" right: grant it in Freebox OS > "
    .. "Paramètres de la Freebox > Gestion des accès > Applications > " .. M.APP_NAME
end

-- `GET /connection/` to { up, state, media, ipv4 }: up only in state "up" ("going_up",
-- "going_down" and "down" are not). nil without a state.
function M.connection(result)
  if type(result) ~= "table" or type(result.state) ~= "string" then return nil end
  return {
    up = result.state == "up",
    state = result.state,
    media = type(result.media) == "string" and result.media or nil,
    ipv4 = type(result.ipv4) == "string" and result.ipv4 ~= "" and result.ipv4 or nil,
  }
end

-- `GET /wifi/config/` (and the answer to its PUT) to the global Wi-Fi switch, or nil.
function M.wifi_enabled(result)
  if type(result) ~= "table" or type(result.enabled) ~= "boolean" then return nil end
  return result.enabled
end

-- Lowercase, colon-separated MAC from "AA:BB:..", "aa-bb-..", "aabb.." or "aabb.ccdd.eeff";
-- nil when it is not 12 hex digits with only those separators.
function M.normalize_mac(text)
  if type(text) ~= "string" then return nil end
  text = text:match("^%s*(.-)%s*$")
  if text:find("[^%x:%-%.]") then return nil end
  local hex = text:gsub("[:%-%.]", ""):lower()
  if #hex ~= 12 then return nil end
  return (hex:gsub("(%x%x)", "%1:"):sub(1, 17))
end

-- The tracked hosts preference ("aa:bb:.., 11-22-..") to unique normalized MACs, in order, and
-- the count of entries that are not MACs.
function M.parse_macs(text)
  local macs, seen, invalid = {}, {}, 0
  if type(text) ~= "string" then return macs, invalid end
  for entry in text:gmatch("[^,;%s]+") do
    local mac = M.normalize_mac(entry)
    if not mac then
      invalid = invalid + 1
    elseif not seen[mac] then
      seen[mac] = true
      macs[#macs + 1] = mac
    end
  end
  return macs, invalid
end

-- The LAN browser's id of the host with that MAC.
function M.host_id(mac) return "ether-" .. mac end

-- Error codes of `GET /lan/browser/{interface}/{id}/` for a host the box does not know.
function M.host_unknown(code)
  return code == "noent" or code == "not_found" or code == "invalid_id"
end

-- Whether an active host is still connected. The box keeps a host `active` for a few minutes
-- after it leaves, but drops its `access_point` as soon as it leaves the Wi-Fi: a host counts
-- only while it has one, and on the Wi-Fi only with its `wifi_information`.
local function connected(result)
  local access_point = result.access_point
  if type(access_point) ~= "table" then return false end
  if access_point.connectivity_type ~= "wifi" then return true end
  return type(access_point.wifi_information) == "table"
end

-- A LAN host to what presence needs: { seen, last_reachable, name }.
-- - seen: the box counts it active and, on the Wi-Fi, associated. A phone associated with the
--   Wi-Fi stays so while it sleeps; an inactive host may keep stale Wi-Fi details, which do not
--   make it seen;
-- - last_reachable: `last_time_reachable` (Unix seconds), or nil;
-- - name: the box's name for it, used once to label a new presence device.
function M.host(result)
  if type(result) ~= "table" then return { seen = false } end
  local last = tonumber(result.last_time_reachable)
  local name = result.primary_name
  if type(name) ~= "string" or name == "" then name = nil end
  return {
    seen = result.active == true and connected(result),
    last_reachable = last and last > 0 and last or nil,
    name = name,
  }
end

-- A host seen on several interfaces (main and guest Wi-Fi): seen on any, reachable at the latest.
function M.merge_hosts(a, b)
  if not a then return b end
  if not b then return a end
  local last = a.last_reachable
  if b.last_reachable and (not last or b.last_reachable > last) then last = b.last_reachable end
  return { seen = a.seen or b.seen, last_reachable = last, name = a.name or b.name }
end

-- After a poll: the new count of consecutive failures and what to do, given the outcome:
-- - "ok": online;
-- - "revoked": the box refused the app token, so it needs pairing again;
-- - "busy": another request was in flight; nothing changes;
-- - anything else: one more failure, offline from the OFFLINE_AFTER-th in a row.
function M.after_poll(failures, outcome)
  failures = failures or 0
  if outcome == "ok" then return 0, "online" end
  if outcome == "revoked" then return 0, "unpaired" end
  if outcome == "busy" then return failures, nil end
  failures = failures + 1
  if failures >= M.OFFLINE_AFTER then return failures, "offline" end
  return failures, nil
end

-- The away delay preference, in seconds: whole minutes from 1 to 60, else the default.
function M.away_delay_s(minutes)
  minutes = math.tointeger(tonumber(minutes or "") or 0)
  if not minutes or minutes < 1 or minutes > 60 then minutes = M.AWAY_DELAY_MIN end
  return minutes * 60
end

-- The address preference, trimmed, or the default when empty.
function M.address(text)
  if type(text) == "string" then text = text:match("^%s*(.-)%s*$") end
  if type(text) ~= "string" or text == "" then return M.DEFAULT_ADDRESS end
  return text
end

return M
