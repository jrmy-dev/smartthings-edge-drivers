local h = require "helpers"
local json = require "dkjson"
local freebox = require "freebox"

local function fixture(name)
  local file = assert(io.open("tests/fixtures/" .. name, "r"))
  local text = file:read("a")
  file:close()
  return assert(json.decode(text))
end

local function result(name)
  local ok, value = freebox.envelope(fixture(name))
  assert(ok, name .. " is not a successful envelope")
  return value
end

return {
  { "API root from /api_version", function()
    h.eq(freebox.api_root(fixture("api_version.json")), "/api/v16/", "recorded box")
    h.eq(freebox.api_root({ api_version = "8.0", api_base_url = "/api/" }), "/api/v8/", "v8")
    h.eq(freebox.api_root({ api_version = "10.2", api_base_url = "api" }), "/api/v10/", "slashes added")
    h.eq(freebox.api_root({ api_version = "9.0" }), "/api/v9/", "default base")
  end },

  { "API root refuses an unexpected version", function()
    h.eq(freebox.api_root({ api_version = "x" }), nil, "not a number")
    h.eq(freebox.api_root(nil), nil, "no object")
  end },

  { "envelope: success, error and garbage", function()
    local ok, value = freebox.envelope({ success = true, result = { a = 1 } })
    h.eq({ ok, value }, { true, { a = 1 } }, "success")
    local ok2, code, msg = freebox.envelope(fixture("host-unknown.json"))
    h.eq({ ok2, code, msg }, { false, "noent", "unknown host" }, "error")
    local ok3, code3 = freebox.envelope({ success = false })
    h.eq({ ok3, code3 }, { false, "unknown_error" }, "error without a code")
    local ok4, code4 = freebox.envelope("<html>")
    h.eq({ ok4, code4 }, { false, "invalid" }, "not an envelope")
  end },

  { "session errors that a new session fixes", function()
    h.eq(freebox.session_expired("auth_required"), true, "auth_required")
    h.eq(freebox.session_expired("invalid_session"), true, "invalid_session")
    h.eq(freebox.session_expired("invalid_token"), false, "invalid_token needs pairing")
    h.eq(freebox.session_expired("insufficient_rights"), false, "a right is missing")
  end },

  { "pairing statuses", function()
    for _, status in ipairs({ "pending", "granted", "denied", "timeout", "unknown" }) do
      h.eq(freebox.pair_status({ status = status }), status, status)
    end
    h.eq(freebox.pair_status({ status = "maybe" }), "invalid", "unexpected")
    h.eq(freebox.pair_status(nil), "invalid", "nothing")
  end },

  { "rights from the session's permissions", function()
    local permissions = result("login-session.json").permissions
    h.eq(freebox.has_right(permissions, "settings"), false, "recorded session lacks settings")
    h.eq(freebox.has_right({ settings = true }, "settings"), true, "granted")
    h.eq(freebox.has_right({}, "settings"), false, "missing from the map")
    h.eq(freebox.has_right(nil, "settings"), false, "no map")
    h.truthy(freebox.missing_right_message(freebox.SETTINGS_RIGHT_LABEL)
      :find("Gestion des accès > Applications > SmartThings", 1, true), "says where to grant it")
  end },

  { "Internet connection", function()
    h.eq(freebox.connection(result("connection-up.json")),
      { up = true, state = "up", media = "ftth", ipv4 = "203.0.113.10" }, "up")
    h.eq(freebox.connection(result("connection-down.json")),
      { up = false, state = "going_up", media = "ftth" }, "coming up is not up")
    h.eq(freebox.connection({ state = "down" }).up, false, "down")
    h.eq(freebox.connection({}), nil, "no state")
  end },

  { "Wi-Fi switch", function()
    h.eq(freebox.wifi_enabled(result("wifi-config.json")), true, "on")
    h.eq(freebox.wifi_enabled({ enabled = false }), false, "off")
    h.eq(freebox.wifi_enabled({ enabled = "yes" }), nil, "unexpected")
  end },

  { "MAC addresses", function()
    h.eq(freebox.normalize_mac("02:00:00:00:00:0A"), "02:00:00:00:00:0a", "colons")
    h.eq(freebox.normalize_mac(" 02-00-00-00-00-0B "), "02:00:00:00:00:0b", "dashes, spaces")
    h.eq(freebox.normalize_mac("02000000000c"), "02:00:00:00:00:0c", "bare")
    h.eq(freebox.normalize_mac("0200.0000.000d"), "02:00:00:00:00:0d", "dotted")
    h.eq(freebox.normalize_mac("02:00:00:00:00"), nil, "too short")
    h.eq(freebox.normalize_mac("02:00:00:00:00:0g"), nil, "not hex")
    h.eq(freebox.normalize_mac("phone"), nil, "a name")
  end },

  { "tracked hosts preference", function()
    local macs, invalid = freebox.parse_macs("02:00:00:00:00:01, 02-00-00-00-00-02;02:00:00:00:00:01 nope")
    h.eq(macs, { "02:00:00:00:00:01", "02:00:00:00:00:02" }, "unique, in order")
    h.eq(invalid, 1, "one entry is not a MAC")
    h.eq({ freebox.parse_macs("") }, { {}, 0 }, "empty")
    h.eq({ freebox.parse_macs(nil) }, { {}, 0 }, "unset")
    h.eq(freebox.host_id("02:00:00:00:00:01"), "ether-02:00:00:00:00:01", "host id")
  end },

  { "a host associated with the Wi-Fi", function()
    h.eq(freebox.host(result("host-associated.json")),
      { seen = true, last_reachable = 1793376000, name = "Phone 1" }, "host")
  end },

  { "an inactive host with stale Wi-Fi details is not seen", function()
    h.eq(freebox.host(result("host-away.json")),
      { seen = false, last_reachable = 1793370000, name = "Phone 2" }, "host")
  end },

  { "an active host that left the Wi-Fi is not seen", function()
    local host = result("host-associated.json")
    host.access_point = nil
    h.eq(freebox.host(host).seen, false, "still active, no access point")
    host.access_point = { connectivity_type = "wifi" }
    h.eq(freebox.host(host).seen, false, "still active, no Wi-Fi details")
  end },

  { "a wired host goes by active", function()
    local host = result("host-associated.json")
    host.access_point = { connectivity_type = "ethernet" }
    h.eq(freebox.host(host).seen, true, "wired")
    host.active = false
    h.eq(freebox.host(host).seen, false, "inactive")
  end },

  { "a host of unexpected shape", function()
    h.eq(freebox.host(nil), { seen = false }, "nothing")
    h.eq(freebox.host({ active = "yes", last_time_reachable = 0, primary_name = "" }), { seen = false }, "odd values")
    h.eq(freebox.host_unknown("noent"), true, "unknown host")
    h.eq(freebox.host_unknown("auth_required"), false, "not about the host")
  end },

  { "a host on two interfaces", function()
    local main = { seen = false, last_reachable = 100, name = "Phone" }
    local guest = { seen = true, last_reachable = 200 }
    h.eq(freebox.merge_hosts(main, guest), { seen = true, last_reachable = 200, name = "Phone" }, "merged")
    h.eq(freebox.merge_hosts(nil, guest), guest, "only one")
  end },

  { "poll outcomes", function()
    h.eq({ freebox.after_poll(2, "ok") }, { 0, "online" }, "ok")
    h.eq({ freebox.after_poll(1, "revoked") }, { 0, "unpaired" }, "revoked")
    h.eq({ freebox.after_poll(1, "busy") }, { 1 }, "busy")
    h.eq({ freebox.after_poll(nil, "failed") }, { 1 }, "first failure")
    h.eq({ freebox.after_poll(2, "failed") }, { 3, "offline" }, "third failure")
  end },

  { "preferences", function()
    h.eq(freebox.away_delay_s(5), 300, "minutes")
    h.eq(freebox.away_delay_s(nil), 600, "unset")
    h.eq(freebox.away_delay_s(0), 600, "out of range")
    h.eq(freebox.away_delay_s(2.5), 600, "not whole")
    h.eq(freebox.address("  192.0.2.1 "), "192.0.2.1", "trimmed")
    h.eq(freebox.address(""), "mafreebox.freebox.fr", "default")
    h.eq(freebox.address(nil), "mafreebox.freebox.fr", "unset")
  end },
}
