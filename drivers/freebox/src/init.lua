-- freebox: LAN Edge driver for the Freebox (Freebox OS API v8 and later: Pop, Delta, Ultra), over
-- the box's local HTTPS API (docs/protocols/freebox.md). No cloud at runtime.
--
-- One Freebox device: the global Wi-Fi switch and the Internet link. One child presence device per
-- tracked phone, listed by MAC address in the Freebox device's settings.

local Driver = require "st.driver"
local capabilities = require "st.capabilities"
local cosock = require "cosock"
local log = require "log"

local client = require "client"
local freebox = require "freebox"
local presence = require "presence"

local PROFILE = "freebox"
local CHILD_PROFILE = "freebox-presence"
local DNI_PREFIX = "freebox-"

-- Persisted: the app token (secret, never logged).
local APP_TOKEN = "freebox_app_token"
-- The paired box's certificate common name, pinned with the token.
local IDENTITY = "freebox_identity"
-- Transient, on the Freebox device.
local BOX = "freebox_box"
local FAILURES = "freebox_failures"
local BUSY = "freebox_busy"
local PAIRING = "freebox_pairing"
local POLL_TIMER = "freebox_poll_timer"
local EMITTED = "freebox_emitted"
local WARNED = "freebox_warned"
-- Children being created: MAC to the time the creation was asked.
local CREATING = "freebox_creating"
-- Transient, on a presence device.
local LAST_SEEN = "freebox_last_seen"
local PRESENT = "freebox_present"

local CREATE_RETRY_S = 60

local function name_of(device)
  return device.label or device.id
end

-- A presence device carries its MAC as child key. The hub may set `parent_device_id` on the
-- Freebox device itself (to the hub's id), so that field does not tell them apart.
local function is_child(device)
  return device.parent_assigned_child_key ~= nil
end

local function warn(device, message)
  log.warn("freebox: " .. name_of(device) .. ": " .. message)
end

local function info(device, message)
  log.info("freebox: " .. name_of(device) .. ": " .. message)
end

-- A warning logged once until `clear_warning`: polls repeat every 30 s.
local function warn_once(device, key, message)
  local warned = device:get_field(WARNED) or {}
  if warned[key] then return end
  warned[key] = true
  device:set_field(WARNED, warned)
  warn(device, message)
end

local function clear_warning(device, key)
  local warned = device:get_field(WARNED)
  if warned then warned[key] = nil end
end

local function address_of(device)
  return freebox.address(device.preferences.address)
end

local function tracked_macs(device)
  return (freebox.parse_macs(device.preferences.trackedMacs))
end

-- The box client, kept between polls so the session is reused; rebuilt when the address or the
-- app token changes.
local function box_of(device)
  local token = device:get_field(APP_TOKEN)
  if not token then return nil end
  local address = address_of(device)
  local box = device:get_field(BOX)
  if box and box.opts.host == address and box.opts.app_token == token then return box end
  box = client.box({
    host = address,
    app_token = token,
    identity = device:get_field(IDENTITY),
    on_session = function(permissions)
      if freebox.has_right(permissions, freebox.SETTINGS_RIGHT) then
        clear_warning(device, "right")
      else
        warn_once(device, "right", "the Wi-Fi switch will not work: "
          .. freebox.missing_right_message(freebox.SETTINGS_RIGHT_LABEL))
      end
    end,
  })
  device:set_field(BOX, box)
  return box
end

-- One exchange with the box at a time: a command waits for a poll in flight, up to two timeouts.
local function one_at_a_time(device, fn)
  local waited = 0
  while device:get_field(BUSY) do
    if waited >= 2 * client.TIMEOUT_S then return false, "busy", "another request is in flight" end
    cosock.socket.sleep(0.1)
    waited = waited + 0.1
  end
  device:set_field(BUSY, true)
  local results = table.pack(pcall(fn))
  device:set_field(BUSY, false)
  if not results[1] then return false, "error", tostring(results[2]) end
  return table.unpack(results, 2, results.n)
end

-- Failures that are not an API answer: the box could not be asked at all.
local TRANSPORT = { unreachable = true, tls = true, mismatch = true, invalid = true, busy = true, error = true,
  unpaired = true }

local function note_transport(device, box, code, detail)
  if box and box.chain_only then
    warn_once(device, "chain_only", "this hub cannot read the certificate's names: only its chain to "
      .. "Free's roots is checked")
  end
  -- A box paired before identities were pinned gets its own at its next answer.
  if box and box.identity and not device:get_field(IDENTITY) and device:get_field(APP_TOKEN) then
    device:set_field(IDENTITY, box.identity, { persist = true })
  end
  if code == "mismatch" then
    warn_once(device, "mismatch", tostring(detail) .. ": the address does not lead to a Freebox")
  elseif code == "ok" then
    clear_warning(device, "mismatch")
  end
end

-- Whether a failed call ends the poll, and as what: the box could not be asked, or no session
-- could be opened (the app token was refused: "revoked").
local function poll_stop(box, ok, code)
  if ok then return nil end
  if TRANSPORT[code] then return code end
  if not box.session then return code == "invalid_token" and "revoked" or code end
  return nil
end

-- Emission: only what changed, unless forced.

local function emit_switch(device, enabled, force)
  local emitted = device:get_field(EMITTED) or {}
  if emitted.wifi == enabled and not force then return end
  emitted.wifi = enabled
  device:set_field(EMITTED, emitted)
  device:emit_event(capabilities.switch.switch(enabled and "on" or "off", force and { state_change = true } or nil))
end

local function emit_internet(device, up)
  local emitted = device:get_field(EMITTED) or {}
  if emitted.internet == up then return end
  emitted.internet = up
  device:set_field(EMITTED, emitted)
  local event = up and capabilities.presenceSensor.presence.present()
    or capabilities.presenceSensor.presence.not_present()
  device:emit_component_event(device.profile.components.internet, event)
end

local function emit_presence(child, present)
  if child:get_field(PRESENT) == present then return end
  child:set_field(PRESENT, present)
  child:emit_event(present and capabilities.presenceSensor.presence.present()
    or capabilities.presenceSensor.presence.not_present())
end

local function set_children_online(device, online)
  for _, child in ipairs(device:get_child_list()) do
    if online then child:online() else child:offline() end
  end
end

-- Presence devices.

local function create_child(driver, device, mac, index, name)
  local creating = device:get_field(CREATING) or {}
  if creating[mac] and os.time() - creating[mac] < CREATE_RETRY_S then return end
  creating[mac] = os.time()
  device:set_field(CREATING, creating)
  info(device, "creating presence device " .. index)
  driver:try_create_device({
    type = "EDGE_CHILD",
    label = name or ("Phone " .. index),
    profile = CHILD_PROFILE,
    parent_device_id = device.id,
    parent_assigned_child_key = mac,
    manufacturer = "Free",
    model = "Freebox presence",
    vendor_provided_label = "Freebox presence",
  })
end

-- Deletes the presence devices of MACs no longer tracked. The others are created by the polls,
-- which know the box's name for each host.
local function prune_children(driver, device)
  local tracked = {}
  for _, mac in ipairs(tracked_macs(device)) do tracked[mac] = true end
  for _, child in ipairs(device:get_child_list()) do
    if not tracked[child.parent_assigned_child_key] then
      info(device, "deleting presence device " .. name_of(child) .. ": no longer tracked")
      driver:try_delete_device(child.id)
    end
  end
end

-- What the box knows of a host, on the main network, else on the guest Wi-Fi. Returns the host
-- (freebox.host) or nil, code, detail when the box could not answer.
local function lookup_host(box, mac)
  local id = freebox.host_id(mac)
  local ok, result, detail = box:call("GET", "lan/browser/pub/" .. id .. "/")
  local host
  if ok then
    host = freebox.host(result)
  elseif freebox.host_unknown(result) then
    host = { seen = false }
  else
    return nil, result, detail
  end
  if host.seen then return host end
  -- The guest network may not exist: any refusal there only means "not seen there".
  local guest_ok, guest = box:call("GET", "lan/browser/wifiguest/" .. id .. "/")
  if guest_ok then return freebox.merge_hosts(host, freebox.host(guest)) end
  if TRANSPORT[guest] or not box.session then return nil, guest end
  return host
end

-- Polling.

local function forget_token(device)
  device:set_field(APP_TOKEN, nil, { persist = true })
  device:set_field(IDENTITY, nil, { persist = true })
  device:set_field(BOX, nil)
  device:offline()
  set_children_online(device, false)
  warn(device, "the Freebox no longer accepts this hub's authorization (it was revoked in Freebox OS, or "
    .. "the box was reset): press Refresh, then accept the new request on the Freebox's screen")
end

-- One round of requests; returns the outcome for freebox.after_poll and a detail.
local function poll_once(driver, device, box)
  local ok, result, detail = box:call("GET", "connection/")
  local stop = poll_stop(box, ok, result)
  if stop then return stop, detail end
  if ok then
    clear_warning(device, "connection")
    local connection = freebox.connection(result)
    if connection then emit_internet(device, connection.up) end
  elseif result == "nodev" then
    warn_once(device, "connection", "the Freebox is in bridge mode: it does not report the Internet link")
  else
    warn_once(device, "connection", "connection status refused: " .. tostring(result) .. " " .. tostring(detail))
  end

  ok, result, detail = box:call("GET", "wifi/config/")
  stop = poll_stop(box, ok, result)
  if stop then return stop, detail end
  if ok then
    local enabled = freebox.wifi_enabled(result)
    if enabled ~= nil then emit_switch(device, enabled) end
  end

  local delay = freebox.away_delay_s(device.preferences.awayDelay)
  local now = os.time()
  for index, mac in ipairs(tracked_macs(device)) do
    local host, code, host_detail = lookup_host(box, mac)
    stop = poll_stop(box, host ~= nil, code)
    if stop then return stop, host_detail end
    local child = device:get_child_by_parent_assigned_key(mac)
    if not child then
      create_child(driver, device, mac, index, host and host.name)
    elseif host then
      local last_seen = presence.last_seen(child:get_field(LAST_SEEN), host, now)
      child:set_field(LAST_SEEN, last_seen)
      emit_presence(child, presence.present(last_seen, now, delay))
    else
      warn_once(device, "host", "a tracked host could not be read: " .. tostring(code) .. " " .. tostring(host_detail))
    end
  end
  return "ok"
end

local function poll(driver, device)
  local box = box_of(device)
  if not box then return end
  local ok, outcome, detail = one_at_a_time(device, function() return true, poll_once(driver, device, box) end)
  note_transport(device, box, outcome, detail)
  local failures, action = freebox.after_poll(device:get_field(FAILURES), outcome)
  device:set_field(FAILURES, failures)
  if outcome ~= "ok" and outcome ~= "busy" and outcome ~= "revoked" then
    warn(device, "poll failed (" .. failures .. " in a row): " .. tostring(outcome) .. ": " .. tostring(detail))
  end
  if action == "online" then
    device:online()
    set_children_online(device, true)
  elseif action == "offline" then
    device:offline()
    set_children_online(device, false)
  elseif action == "unpaired" then
    forget_token(device)
  end
end

-- Pairing runs in its own task: the person has PAIR_WINDOW_S to accept the request on the box.
-- A change of address cancels it, and it starts again at the new one.
local function pair(driver, device)
  if device:get_field(PAIRING) or device:get_field(APP_TOKEN) then return end
  local address = address_of(device)
  device:set_field(PAIRING, true)
  cosock.spawn(function()
    info(device, "asking " .. address .. " for an authorization")
    local ok, result, kind, detail = pcall(client.pair, {
      host = address,
      cancelled = function() return address_of(device) ~= address end,
      on_request = function()
        info(device, "PAIRING: on the Freebox's front screen, accept the \"" .. freebox.APP_NAME
          .. "\" request with the right arrow, within " .. freebox.PAIR_WINDOW_S // 60 .. " minutes")
      end,
    })
    device:set_field(PAIRING, false)
    if not ok then
      warn(device, "pairing failed: " .. tostring(result))
      return
    end
    if not result then
      if kind == "cancelled" then
        info(device, "the address changed during pairing: pairing at the new one")
        pair(driver, device)
      elseif kind == "mismatch" then
        warn(device, "pairing failed: " .. tostring(detail) .. ": the address does not lead to a Freebox")
      else
        warn(device, "pairing failed: " .. tostring(kind) .. ": " .. tostring(detail)
          .. " (press Refresh to try again)")
      end
      return
    end
    device:set_field(APP_TOKEN, result.app_token, { persist = true })
    device:set_field(IDENTITY, result.identity, { persist = true })
    device:set_field(FAILURES, 0)
    device:set_field(WARNED, nil)
    info(device, "paired with the Freebox")
    poll(driver, device)
  end, "freebox-pair")
end

local function set_wifi(driver, device, enabled)
  local box = box_of(device)
  if not box then
    warn(device, "not paired: press Refresh, then accept the request on the Freebox's screen")
    local wifi = (device:get_field(EMITTED) or {}).wifi
    if wifi ~= nil then emit_switch(device, wifi, true) end
    return
  end
  local ok, result, detail = one_at_a_time(device, function()
    return box:call("PUT", "wifi/config/", { enabled = enabled })
  end)
  note_transport(device, box, ok and "ok" or result, detail)
  if ok then
    local now_enabled = freebox.wifi_enabled(result)
    if now_enabled ~= nil then emit_switch(device, now_enabled, true) end
    return
  end
  if result == "insufficient_rights" then
    warn(device, "Wi-Fi not switched: " .. freebox.missing_right_message(freebox.SETTINGS_RIGHT_LABEL))
  elseif result == "invalid_token" and not box.session then
    forget_token(device)
    return
  else
    warn(device, "Wi-Fi not switched: " .. tostring(result) .. ": " .. tostring(detail))
  end
  -- The app shows the switch as asked: put it back to what the box reports.
  local emitted = device:get_field(EMITTED) or {}
  if emitted.wifi ~= nil then emit_switch(device, emitted.wifi, true) end
  poll(driver, device)
end

-- Lifecycle.

local function parent_init(driver, device, pairing)
  if device:get_field(FAILURES) == nil then device:set_field(FAILURES, 0) end
  if not device:get_field(POLL_TIMER) then
    device:set_field(POLL_TIMER, device.thread:call_on_schedule(freebox.POLL_S,
      function() poll(driver, device) end, "freebox-poll"))
  end
  prune_children(driver, device)
  if device:get_field(APP_TOKEN) then
    poll(driver, device)
  else
    device:offline()
    if not pairing then
      warn(device, "not paired: press Refresh, then accept the request on the Freebox's screen")
    end
  end
end

local function device_init(driver, device)
  if is_child(device) then return end
  parent_init(driver, device)
end

-- A new presence device shows its state at the next poll: the parent device is not looked up
-- here, where the platform warns it may deadlock.
local function device_added(driver, device)
  if is_child(device) then return end
  parent_init(driver, device, true)
  -- A new Freebox device pairs at once: the person just added it and is near the box.
  pair(driver, device)
end

local function device_info_changed(driver, device, _event, args)
  if is_child(device) then return end
  local old = args and args.old_st_store and args.old_st_store.preferences or {}
  local prefs = device.preferences
  if freebox.address(old.address) ~= address_of(device) then
    -- The app token is the box's, not the address's: it stays, and the certificate is checked at
    -- the new address as at the old one.
    info(device, "address changed")
    device:set_field(FAILURES, 0)
    device:set_field(BOX, nil)
    device:set_field(WARNED, nil)
    if device:get_field(APP_TOKEN) then poll(driver, device) else pair(driver, device) end
  end
  if old.trackedMacs ~= prefs.trackedMacs then
    local macs, invalid = freebox.parse_macs(prefs.trackedMacs)
    info(device, "tracking " .. #macs .. " host(s)")
    if invalid > 0 then
      warn(device, invalid .. " entry(ies) of the tracked hosts are not MAC addresses (aa:bb:cc:dd:ee:ff), ignored")
    end
    prune_children(driver, device)
    poll(driver, device)
  end
end

local function device_removed(_driver, device)
  if is_child(device) then return end
  local timer = device:get_field(POLL_TIMER)
  if timer then device.thread:cancel_timer(timer) end
  device:set_field(POLL_TIMER, nil)
end

-- Discovery: one Freebox per driver. A creation that has not produced a device by then may be
-- attempted again.
local creating_at

local function discovery(driver, _opts, _should_continue)
  for _, device in ipairs(driver:get_devices()) do
    if not is_child(device) and device.device_network_id:sub(1, #DNI_PREFIX) == DNI_PREFIX then
      log.info("freebox: the Freebox device already exists")
      return
    end
  end
  if creating_at and os.time() - creating_at < CREATE_RETRY_S then
    log.info("freebox: Freebox device creation already in progress")
    return
  end
  creating_at = os.time()
  log.info("freebox: creating the Freebox device")
  driver:try_create_device({
    type = "LAN",
    device_network_id = DNI_PREFIX .. os.time(),
    label = "Freebox",
    profile = PROFILE,
    manufacturer = "Free",
    model = "Freebox",
    vendor_provided_label = "Freebox",
  })
end

-- Capability handlers.

local function switch_on(driver, device, _command) set_wifi(driver, device, true) end
local function switch_off(driver, device, _command) set_wifi(driver, device, false) end

-- Refresh on the Freebox device pairs when it is not paired; on a presence device, it polls.
local function refresh(driver, device, _command)
  if is_child(device) then
    local parent = device:get_parent_device()
    if parent then poll(driver, parent) end
    return
  end
  if device:get_field(APP_TOKEN) then
    poll(driver, device)
  else
    pair(driver, device)
  end
end

local driver = Driver("freebox", {
  discovery = discovery,
  lifecycle_handlers = {
    init = device_init,
    added = device_added,
    infoChanged = device_info_changed,
    removed = device_removed,
  },
  capability_handlers = {
    [capabilities.switch.ID] = {
      [capabilities.switch.commands.on.NAME] = switch_on,
      [capabilities.switch.commands.off.NAME] = switch_off,
    },
    [capabilities.refresh.ID] = {
      [capabilities.refresh.commands.refresh.NAME] = refresh,
    },
  },
})

driver:run()
