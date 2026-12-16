-- hue-syncbox: LAN Edge driver for the Philips Hue Play HDMI Sync Box, over the box's local
-- HTTPS API (docs/protocols/hue-syncbox.md). No cloud at runtime.

local Driver = require "st.driver"
local capabilities = require "st.capabilities"
local cosock = require "cosock"
local log = require "log"

local client = require "client"
local syncbox = require "syncbox"

local PROFILE = "hue-syncbox"
local DNI_PREFIX = "hue-syncbox-"

-- Persisted: the bearer token (secret, never logged) and the paired box's uniqueId.
local TOKEN = "syncbox_token"
local UNIQUE_ID = "syncbox_unique_id"
-- Transient.
local VALUES = "syncbox_values"
local EMITTED = "syncbox_emitted"
local FAILURES = "syncbox_failures"
local BUSY = "syncbox_busy"
local PAIRING = "syncbox_pairing"
local POLL_TIMER = "syncbox_poll_timer"
-- Set while the box at the address answers with another box's certificate.
local MISMATCH = "syncbox_mismatch"
local CHAIN_ONLY_LOGGED = "syncbox_chain_only_logged"

local function name_of(device)
  return device.label or device.id
end

local function is_syncbox(device)
  return device.device_network_id:sub(1, #DNI_PREFIX) == DNI_PREFIX
end

local function host_of(device)
  local ip = device.preferences.ipAddress
  if type(ip) ~= "string" then return nil end
  ip = ip:match("^%s*(.-)%s*$")
  return ip ~= "" and ip or nil
end

local function warn(device, message)
  log.warn("syncbox: " .. name_of(device) .. ": " .. message)
end

local function info(device, message)
  log.info("syncbox: " .. name_of(device) .. ": " .. message)
end

-- One request at a time per box: a command waits for a poll in flight, up to two timeouts.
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

local function call(device, method, path, body)
  local host, token, unique_id = host_of(device), device:get_field(TOKEN), device:get_field(UNIQUE_ID)
  if not host or not token or not unique_id then return nil, "unpaired", "not paired" end
  return one_at_a_time(device, function()
    return client.request({
      host = host, method = method, path = path, token = token, body = body, expect_cn = unique_id,
    })
  end)
end

local function note_chain_only(device, response)
  if response and response.cn == nil and not device:get_field(CHAIN_ONLY_LOGGED) then
    device:set_field(CHAIN_ONLY_LOGGED, true)
    warn(device, "this hub cannot read the certificate's name: only its chain to root-hsb is checked")
  end
end

-- Emission: only what the box reported, and only what changed unless forced.

-- `force`: the key a command targeted, emitted even when unchanged; nothing else is forced, so
-- routines on the other attributes do not fire.
local function emit(device, values, force)
  local components = device.profile.components
  for _, item in ipairs(syncbox.changes(values, device:get_field(EMITTED), force)) do
    local key, value = item[1], item[2]
    local metadata = item[3] and { state_change = true } or nil
    if key == "on" then
      device:emit_event(capabilities.switch.switch(value and "on" or "off", metadata))
    elseif key == "mode" then
      device:emit_component_event(components.syncMode,
        capabilities.mode.mode({ value = syncbox.mode_label(value) }, metadata))
    elseif key == "intensity" then
      device:emit_component_event(components.intensity,
        capabilities.mode.mode({ value = syncbox.intensity_label(value) }, metadata))
    elseif key == "input" then
      device:emit_component_event(components.hdmiInput,
        capabilities.mode.mode({ value = syncbox.input_label(value) }, metadata))
    end
  end
  device:set_field(EMITTED, values)
end

local function forget_token(device)
  device:set_field(TOKEN, nil, { persist = true })
  device:offline()
  warn(device, "the box refused the token: press Refresh, then hold the box's button until its LED blinks green")
end

local function note_mismatch(device, kind, detail)
  if kind == "mismatch" then
    device:set_field(MISMATCH, true)
    warn(device, tostring(detail) .. ": if the box was replaced, press Refresh, then hold its button")
  end
end

local function poll(device, force)
  if not host_of(device) or not device:get_field(TOKEN) then return end
  local response, kind, detail = call(device, "GET", "/api/v1")
  note_chain_only(device, response)
  if response then device:set_field(MISMATCH, nil) end
  note_mismatch(device, kind, detail)
  local outcome, values
  if response and response.status == 200 then
    values, detail = syncbox.values(response.body)
    outcome = values and "ok" or "invalid"
  elseif response and response.status == 401 then
    outcome = "unauthorized"
  elseif response then
    outcome, detail = "failed", "HTTP " .. response.status .. ": " .. syncbox.message(response.body)
  else
    outcome = kind == "busy" and "busy" or "failed"
    detail = kind .. ": " .. tostring(detail)
  end
  local failures, action = syncbox.after_poll(device:get_field(FAILURES), outcome)
  device:set_field(FAILURES, failures)
  if outcome == "ok" then
    device:set_field(VALUES, values)
    emit(device, values, force)
  elseif outcome ~= "busy" and outcome ~= "unauthorized" then
    warn(device, "poll failed (" .. failures .. " in a row): " .. detail)
  end
  if action == "online" then
    device:online()
  elseif action == "offline" then
    device:offline()
  elseif action == "unpaired" then
    forget_token(device)
  end
end

-- Pairing runs in its own task: it waits up to a minute for the person to hold the button. A
-- change of address cancels it, and it starts again with the new one.
local function pair(device)
  local host = host_of(device)
  if not host or device:get_field(PAIRING) then return end
  device:set_field(PAIRING, true)
  cosock.spawn(function()
    info(device, "pairing with " .. host .. ": hold the box's button until its LED blinks green (within "
      .. syncbox.PAIR_ATTEMPTS * syncbox.PAIR_INTERVAL_S .. " s)")
    local ok, result, kind, detail = pcall(client.pair, host, {
      cancelled = function() return host_of(device) ~= host end,
    })
    device:set_field(PAIRING, false)
    if host_of(device) ~= host then
      info(device, "the IP address changed during pairing: pairing again")
      pair(device)
      return
    end
    if not ok then
      warn(device, "pairing failed: " .. tostring(result))
      return
    end
    if not result then
      warn(device, "pairing failed: " .. kind .. ": " .. tostring(detail) .. " (press Refresh to try again)")
      return
    end
    device:set_field(UNIQUE_ID, result.unique_id, { persist = true })
    device:set_field(TOKEN, result.token, { persist = true })
    device:set_field(FAILURES, 0)
    device:set_field(MISMATCH, nil)
    if result.chain_only then note_chain_only(device, { cn = nil }) end
    info(device, "paired with Sync Box " .. result.unique_id)
    poll(device)
  end, "syncbox-pair")
end

local function command(device, kind, arg)
  local body, err = syncbox.command(kind, arg, device:get_field(VALUES))
  if not body then
    warn(device, err)
    return
  end
  local response, failure, detail = call(device, "PUT", "/api/v1/execution", body)
  note_chain_only(device, response)
  note_mismatch(device, failure, detail)
  if not response then
    warn(device, "command " .. kind .. " failed: " .. failure .. ": " .. tostring(detail))
  elseif response.status == 401 then
    forget_token(device)
    return
  elseif response.status >= 300 then
    warn(device, "command " .. kind .. " refused: HTTP " .. response.status .. ": " .. syncbox.message(response.body))
  end
  -- The state shown always comes back from the box.
  poll(device, syncbox.COMMAND_KEYS[kind])
end

-- Lifecycle.

local function emit_supported(device)
  local components = device.profile.components
  for component, labels in pairs({
    syncMode = syncbox.MODE_LABELS,
    intensity = syncbox.INTENSITY_LABELS,
    hdmiInput = syncbox.INPUT_LABELS,
  }) do
    device:emit_component_event(components[component], capabilities.mode.supportedModes({ value = labels }))
    device:emit_component_event(components[component], capabilities.mode.supportedArguments({ value = labels }))
  end
end

local function start(device)
  if not host_of(device) then
    warn(device, "IP address not set")
    device:offline()
  elseif device:get_field(TOKEN) then
    poll(device)
  else
    device:offline()
    pair(device)
  end
end

local function device_init(_driver, device)
  if device:get_field(FAILURES) == nil then device:set_field(FAILURES, 0) end
  emit_supported(device)
  if not device:get_field(POLL_TIMER) then
    device:set_field(POLL_TIMER, device.thread:call_on_schedule(syncbox.POLL_S, function() poll(device) end, "syncbox-poll"))
  end
  start(device)
end

local function device_info_changed(_driver, device, _event, args)
  local old = args and args.old_st_store and args.old_st_store.preferences or {}
  if old.ipAddress ~= device.preferences.ipAddress then
    -- The token stays: each request checks that the certificate is still the paired box's.
    info(device, "IP address changed")
    device:set_field(FAILURES, 0)
    start(device)
  end
end

local function device_removed(_driver, device)
  local timer = device:get_field(POLL_TIMER)
  if timer then device.thread:cancel_timer(timer) end
  device:set_field(POLL_TIMER, nil)
end

-- Discovery: one Sync Box per driver (v1). A creation that has not produced a device by then
-- may be attempted again.
local CREATE_RETRY_S = 60
local creating_at

local function discovery(driver, _opts, _should_continue)
  for _, device in ipairs(driver:get_devices()) do
    if is_syncbox(device) then
      log.info("syncbox: the Sync Box device already exists")
      return
    end
  end
  if creating_at and os.time() - creating_at < CREATE_RETRY_S then
    log.info("syncbox: Sync Box device creation already in progress")
    return
  end
  creating_at = os.time()
  log.info("syncbox: creating the Sync Box device")
  driver:try_create_device({
    type = "LAN",
    device_network_id = DNI_PREFIX .. os.time(),
    label = "Sync Box",
    profile = PROFILE,
    manufacturer = "Signify",
    model = "HSB2",
    vendor_provided_label = "Hue Play HDMI Sync Box",
  })
end

-- Capability handlers.

local function switch_on(_driver, device, _command) command(device, "on") end
local function switch_off(_driver, device, _command) command(device, "off") end

local MODE_COMMANDS = { syncMode = "mode", intensity = "intensity", hdmiInput = "input" }

local function set_mode(_driver, device, cmd)
  local kind = MODE_COMMANDS[cmd.component]
  if not kind then
    warn(device, "setMode on unknown component " .. tostring(cmd.component))
    return
  end
  command(device, kind, cmd.args.mode)
end

-- Refresh pairs when there is no token, or when the box at the address is another one (the
-- paired box was replaced): the old token and unique id are then dropped.
local function refresh(_driver, device, _command)
  if host_of(device) and device:get_field(MISMATCH) then
    info(device, "another box answers at this address: pairing with it")
    device:set_field(TOKEN, nil, { persist = true })
    device:set_field(UNIQUE_ID, nil, { persist = true })
    device:set_field(MISMATCH, nil)
    device:set_field(EMITTED, nil)
  end
  if host_of(device) and not device:get_field(TOKEN) then
    pair(device)
  else
    poll(device)
  end
end

local driver = Driver("hue-syncbox", {
  discovery = discovery,
  lifecycle_handlers = {
    init = device_init,
    added = device_init,
    infoChanged = device_info_changed,
    removed = device_removed,
  },
  capability_handlers = {
    [capabilities.switch.ID] = {
      [capabilities.switch.commands.on.NAME] = switch_on,
      [capabilities.switch.commands.off.NAME] = switch_off,
    },
    [capabilities.mode.ID] = {
      [capabilities.mode.commands.setMode.NAME] = set_mode,
    },
    [capabilities.refresh.ID] = {
      [capabilities.refresh.commands.refresh.NAME] = refresh,
    },
  },
})

driver:run()
