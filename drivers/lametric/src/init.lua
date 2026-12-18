-- lametric: LAN Edge driver for the LaMetric Time, over the clock's local API v2
-- (docs/protocols/lametric.md). No cloud at runtime.

local Driver = require "st.driver"
local capabilities = require "st.capabilities"
local cosock = require "cosock"
local log = require "log"

local client = require "client"
local lametric = require "lametric"

local PROFILE = "lametric"
local DNI_PREFIX = "lametric-"

-- Persisted: the clock's public key, pinned on the first contact (hex).
local PIN = "lametric_pin"
-- Transient.
local VALUES = "lametric_values"
local EMITTED = "lametric_emitted"
local FAILURES = "lametric_failures"
local BUSY = "lametric_busy"
local POLL_TIMER = "lametric_poll_timer"
-- Persisted: set while the clock at the address answers with another key, so Refresh can
-- re-pin even right after a restart.
local MISMATCH = "lametric_mismatch"

local function name_of(device)
  return device.label or device.id
end

local function is_lametric(device)
  return device.device_network_id:sub(1, #DNI_PREFIX) == DNI_PREFIX
end

local function trimmed(value)
  if type(value) ~= "string" then return nil end
  value = value:match("^%s*(.-)%s*$")
  return value ~= "" and value or nil
end

local function host_of(device) return trimmed(device.preferences.ipAddress) end
local function api_key_of(device) return trimmed(device.preferences.apiKey) end

local function warn(device, message)
  log.warn("lametric: " .. name_of(device) .. ": " .. message)
end

local function info(device, message)
  log.info("lametric: " .. name_of(device) .. ": " .. message)
end

local function to_hex(bytes)
  return (bytes:gsub(".", function(c) return string.format("%02x", c:byte()) end))
end

local function from_hex(hex)
  return (hex:gsub("%x%x", function(pair) return string.char(tonumber(pair, 16)) end))
end

local function pin_of(device)
  local stored = device:get_field(PIN)
  return type(stored) == "string" and from_hex(stored) or nil
end

-- One request at a time per clock: a command waits for a poll in flight, up to two timeouts.
local function one_at_a_time(device, fn)
  local waited = 0
  while device:get_field(BUSY) do
    if waited >= 2 * client.TIMEOUT_S then return nil, "busy", "another request is in flight" end
    cosock.socket.sleep(0.1)
    waited = waited + 0.1
  end
  device:set_field(BUSY, true)
  local results = table.pack(pcall(fn))
  device:set_field(BUSY, false)
  if not results[1] then return nil, "error", tostring(results[2]) end
  return table.unpack(results, 2, results.n)
end

local DEVICE_PATH = "/api/v2/device"

-- Sends one request. A request is never sent twice: a command that may have reached the clock
-- is not retried, so a notification never shows twice. Until a clock is pinned only the state is
-- read: commands wait for the first good read.
local function call(device, method, path, body)
  local host, api_key = host_of(device), api_key_of(device)
  if not host or not api_key then return nil, "unset", "IP address or API key not set" end
  if not device:get_field(PIN) and not (method == "GET" and path == DEVICE_PATH) then
    return nil, "unpinned", "the clock has not been read yet"
  end
  local response, kind, detail = one_at_a_time(device, function()
    return client.request({
      host = host, method = method, path = path, body = body, api_key = api_key, pin = pin_of(device),
    })
  end)
  if response and device:get_field(PIN) then device:set_field(MISMATCH, nil, { persist = true }) end
  if kind == "mismatch" then
    device:set_field(MISMATCH, true, { persist = true })
    warn(device, tostring(detail) .. ": nothing was sent. If the clock was replaced, press Refresh to pin the new one")
  end
  return response, kind, detail
end

-- Emission: only what the clock reported, and only what changed unless forced.

local function emit(device, values, force)
  local components = device.profile.components
  for _, item in ipairs(lametric.changes(values, device:get_field(EMITTED), force)) do
    local key, value = item[1], item[2]
    local metadata = item[3] and { state_change = true } or nil
    if key == "volume" then
      device:emit_event(capabilities.audioVolume.volume({ value = value, unit = "%" }, metadata))
    elseif key == "brightness" then
      device:emit_component_event(components.display,
        capabilities.switchLevel.level({ value = value, unit = "%" }, metadata))
    elseif key == "brightness_mode" then
      device:emit_component_event(components.display,
        capabilities.mode.mode({ value = lametric.brightness_mode_label(value) }, metadata))
    elseif key == "screensaver" then
      device:emit_component_event(components.screensaver,
        capabilities.switch.switch(value and "on" or "off", metadata))
    end
  end
  device:set_field(EMITTED, values)
end

local function poll(device, force)
  if not host_of(device) or not api_key_of(device) then return end
  local response, kind, detail = call(device, "GET", DEVICE_PATH)
  local outcome, values
  if response and response.status == 200 then
    values, detail = lametric.values(response.body)
    outcome = values and "ok" or "invalid"
  elseif response and (response.status == 401 or response.status == 403) then
    outcome = "unauthorized"
    warn(device, "the clock refused the API key: check it in the device's settings")
  elseif response then
    outcome, detail = "failed", "HTTP " .. response.status .. ": " .. lametric.message(response.body)
  elseif kind == "mismatch" or kind == "busy" then
    outcome = kind
  else
    outcome, detail = "failed", kind .. ": " .. tostring(detail)
  end
  local failures, action = lametric.after_poll(device:get_field(FAILURES), outcome)
  device:set_field(FAILURES, failures)
  if outcome == "ok" then
    -- Pinned only on a LaMetric's answer, so a mistyped address pins nothing.
    if not device:get_field(PIN) then
      device:set_field(PIN, to_hex(response.key), { persist = true })
      info(device, "pinned the clock's certificate key")
    end
    device:set_field(VALUES, values)
    emit(device, values, force)
  elseif outcome == "failed" or outcome == "invalid" then
    warn(device, "poll failed (" .. failures .. " in a row): " .. tostring(detail))
  end
  if action == "online" then
    device:online()
  elseif action == "offline" then
    device:offline()
  end
end

-- Sends a command built by lametric.lua; `force` is the value it targets, read back right after.
local function command(device, what, force, method, path, body)
  if not method then
    warn(device, what .. ": " .. tostring(path))
    return
  end
  local response, kind, detail = call(device, method, path, body)
  if not response then
    warn(device, what .. " failed: " .. kind .. ": " .. tostring(detail))
  elseif response.status == 401 or response.status == 403 then
    warn(device, what .. ": the clock refused the API key")
    device:offline()
    return
  elseif response.status >= 300 then
    warn(device, what .. " refused: HTTP " .. response.status .. ": " .. lametric.message(response.body))
  end
  -- The state shown always comes back from the clock.
  if force then poll(device, force) end
end

-- Lifecycle.

local function emit_supported(device)
  local components = device.profile.components
  local labels = lametric.BRIGHTNESS_MODE_LABELS
  device:emit_component_event(components.display, capabilities.mode.supportedModes({ value = labels }))
  device:emit_component_event(components.display, capabilities.mode.supportedArguments({ value = labels }))
  device:emit_component_event(components.apps, capabilities.mediaTrackControl.supportedTrackControlCommands({
    value = { "nextTrack", "previousTrack" },
  }))
end

local function start(device)
  device:set_field(FAILURES, 0)
  if not host_of(device) or not api_key_of(device) then
    warn(device, "set the IP address and the API key in the device's settings")
    device:offline()
  else
    poll(device)
  end
end

local function device_init(_driver, device)
  emit_supported(device)
  if not device:get_field(POLL_TIMER) then
    device:set_field(POLL_TIMER, device.thread:call_on_schedule(lametric.POLL_S, function() poll(device) end, "lametric-poll"))
  end
  start(device)
end

local function device_info_changed(_driver, device, _event, args)
  local old = args and args.old_st_store and args.old_st_store.preferences or {}
  if old.ipAddress ~= device.preferences.ipAddress or old.apiKey ~= device.preferences.apiKey then
    -- The pin stays: a request to another clock at the new address is refused until Refresh.
    info(device, "IP address or API key changed")
    start(device)
  end
end

local function device_removed(_driver, device)
  local timer = device:get_field(POLL_TIMER)
  if timer then device.thread:cancel_timer(timer) end
  device:set_field(POLL_TIMER, nil)
end

-- Discovery: a scan creates a clock device unless one is still waiting for its settings, so a
-- second scan after setting up the first adds a second clock. A creation that has not produced
-- a device by then may be attempted again.
local CREATE_RETRY_S = 60
local creating_at

local function discovery(driver, _opts, _should_continue)
  for _, device in ipairs(driver:get_devices()) do
    if is_lametric(device) and not (host_of(device) and api_key_of(device)) then
      log.info("lametric: a LaMetric device is waiting for its settings: no new one")
      return
    end
  end
  if creating_at and os.time() - creating_at < CREATE_RETRY_S then
    log.info("lametric: LaMetric device creation already in progress")
    return
  end
  creating_at = os.time()
  log.info("lametric: creating a LaMetric device")
  driver:try_create_device({
    type = "LAN",
    device_network_id = DNI_PREFIX .. os.time(),
    label = "LaMetric Time",
    profile = PROFILE,
    manufacturer = "LaMetric",
    model = "LaMetric Time",
    vendor_provided_label = "LaMetric Time",
  })
end

-- Capability handlers.

local function notify(_driver, device, cmd)
  local prefs = device.preferences
  command(device, "notification", nil, lametric.notification(cmd.args.notification, {
    icon = prefs.notificationIcon,
    sound = prefs.notificationSound,
    priority = prefs.notificationPriority,
    cycles = prefs.notificationCycles,
  }))
end

local function set_volume(_driver, device, cmd)
  command(device, "volume", "volume", lametric.set_volume(cmd.args.volume, device:get_field(VALUES)))
end

local function volume_up(_driver, device, _cmd)
  command(device, "volume up", "volume", lametric.step_volume(lametric.VOLUME_STEP, device:get_field(VALUES)))
end

local function volume_down(_driver, device, _cmd)
  command(device, "volume down", "volume", lametric.step_volume(-lametric.VOLUME_STEP, device:get_field(VALUES)))
end

local function set_level(_driver, device, cmd)
  command(device, "brightness", "brightness", lametric.set_brightness(cmd.args.level, device:get_field(VALUES)))
end

local function set_mode(_driver, device, cmd)
  command(device, "brightness mode", "brightness_mode", lametric.set_brightness_mode(cmd.args.mode))
end

local function screensaver_on(_driver, device, _cmd)
  command(device, "screensaver on", "screensaver", lametric.set_screensaver(true))
end

local function screensaver_off(_driver, device, _cmd)
  command(device, "screensaver off", "screensaver", lametric.set_screensaver(false))
end

local function next_app(_driver, device, _cmd)
  command(device, "next app", nil, lametric.switch_app("next"))
end

local function previous_app(_driver, device, _cmd)
  command(device, "previous app", nil, lametric.switch_app("prev"))
end

-- Refresh reads the clock again; after a key mismatch it drops the pin first, so the clock now at
-- the address is pinned: the only way to accept another certificate.
local function refresh(_driver, device, _cmd)
  if device:get_field(MISMATCH) then
    info(device, "another certificate answers at this address: pinning it")
    device:set_field(PIN, nil, { persist = true })
    device:set_field(MISMATCH, nil, { persist = true })
    device:set_field(EMITTED, nil)
  end
  device:set_field(FAILURES, 0)
  poll(device)
end

local driver = Driver("lametric", {
  discovery = discovery,
  lifecycle_handlers = {
    init = device_init,
    added = device_init,
    infoChanged = device_info_changed,
    removed = device_removed,
  },
  capability_handlers = {
    [capabilities.notification.ID] = {
      [capabilities.notification.commands.deviceNotification.NAME] = notify,
    },
    [capabilities.audioVolume.ID] = {
      [capabilities.audioVolume.commands.setVolume.NAME] = set_volume,
      [capabilities.audioVolume.commands.volumeUp.NAME] = volume_up,
      [capabilities.audioVolume.commands.volumeDown.NAME] = volume_down,
    },
    [capabilities.switchLevel.ID] = {
      [capabilities.switchLevel.commands.setLevel.NAME] = set_level,
    },
    [capabilities.mode.ID] = {
      [capabilities.mode.commands.setMode.NAME] = set_mode,
    },
    [capabilities.switch.ID] = {
      [capabilities.switch.commands.on.NAME] = screensaver_on,
      [capabilities.switch.commands.off.NAME] = screensaver_off,
    },
    [capabilities.mediaTrackControl.ID] = {
      [capabilities.mediaTrackControl.commands.nextTrack.NAME] = next_app,
      [capabilities.mediaTrackControl.commands.previousTrack.NAME] = previous_app,
    },
    [capabilities.refresh.ID] = {
      [capabilities.refresh.commands.refresh.NAME] = refresh,
    },
  },
})

driver:run()
