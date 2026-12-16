-- govee-lan: LAN Edge driver for the Govee String Lights 2S (H80C4). Commands go straight to
-- the lights over UDP; the hub cannot read their answers, so an optional state relay on the LAN
-- serves the light list and the state (docs/protocols/govee-lan.md). The state logic lives in govee.lua; this file only wires it.

local Driver = require "st.driver"
local capabilities = require "st.capabilities"
local log = require "log"

local govee = require "govee"
local lan = require "lan"
local relay = require "relay"
local scenes = require "scenes"

local PROFILE = "govee-light"
local DNI_PREFIX = "govee-"
-- The lights may drop a scene that arrives while they are still powering on.
local SCENE_AFTER_TURN_ON_S = 0.5

-- Persisted fields.
local GOVEE_ID = "govee_id"
local IP = "ip"
local LAST_SET = "last_set"
local SCENE = "scene"
local OFFLINE = "offline"
-- Runtime fields.
local SET_HS = "set_hs"
local EMITTED = "emitted"
local MISSED = "missed"
local TURNED_ON = "turned_on"
local WAS_ON = "was_on"
local IN_FLIGHT = "in_flight"
local UNSEEN = "unseen"
local POLL_TIMER = "poll_timer"
-- The ipAddress preference already warned about: one warning per value.
local WARNED_IP = "warned_ip"

local PERSIST = { persist = true }
-- The relay preference keys keep the names of the first release, so updates keep their values.
local BRIDGE_PREFS = { "oikiaHost", "oikiaPort", "oikiaToken", "ipAddress" }

-- Whether the relay was unreachable at the last request: its outages are logged once.
local relay_down = false

local function prefix(device)
  return "govee: " .. (device.label or device.id) .. ": "
end

local function configure(device)
  local prefs = device.preferences or {}
  relay.configure({ host = prefs.oikiaHost, port = prefs.oikiaPort, token = prefs.oikiaToken })
end

-- The valid ipAddress preference, or nil: an empty or invalid one must not name the lights.
local function preferred_ip(device)
  return (govee.effective_ip((device.preferences or {}).ipAddress, nil))
end

local function set_scene(device, name)
  device:set_field(SCENE, name, PERSIST)
  local label = govee.scene_label(scenes, name)
  device:emit_component_event(device.profile.components.scene, capabilities.mode.mode({ value = label }))
end

local function is_on(device)
  return device:get_latest_state("main", capabilities.switch.ID, capabilities.switch.switch.NAME) == "on"
end

-- Reachability of the relay: never marks the lights offline, logs once per outage.

local function note_reachability(device, result, reason)
  local down, message = govee.reachability(relay_down, result)
  relay_down = down
  if not message then return end
  if result == "unreachable" then
    log.warn(prefix(device) .. message .. (reason and (": " .. reason) or ""))
  else
    log.info(prefix(device) .. message)
  end
end

-- Offline needs the relay to vouch that the lights are silent: when it cannot (stopped, wrong
-- token, lights not listed), the device goes back online and shows the last state sent.
local function release_offline(device)
  device:set_field(MISSED, nil)
  if device:get_field(OFFLINE) then
    log.info(prefix(device) .. "the state relay cannot read the lights, back online")
    device:set_field(OFFLINE, false, PERSIST)
    device:online()
  end
end

-- `routine`: a scheduled poll, not the one that follows a command (govee.after_status).
local function note_liveness(device, result, routine)
  local missed, online = govee.after_status(device:get_field(MISSED), result, routine, os.time())
  device:set_field(MISSED, missed)
  if online == false and not device:get_field(OFFLINE) then
    log.warn(prefix(device) .. "no answer from the lights, offline")
    device:set_field(OFFLINE, true, PERSIST)
    device:offline()
  elseif online == true and device:get_field(OFFLINE) then
    log.info(prefix(device) .. "the lights answer again")
    device:set_field(OFFLINE, false, PERSIST)
    device:online()
  elseif result ~= "ok" and result ~= "no_answer" then
    release_offline(device)
  end
end

-- One relay request at a time per device: returns nil when one is already running.
local function exclusive(device, fn, ...)
  if device:get_field(IN_FLIGHT) then return nil end
  device:set_field(IN_FLIGHT, true)
  local ok, value, result, reason = pcall(fn, ...)
  device:set_field(IN_FLIGHT, false)
  if not ok then return true, nil, "unreachable", tostring(value) end
  return true, value, result, reason
end

local function note_visibility(device, seen)
  local unseen, message = govee.visibility(device:get_field(UNSEEN), seen)
  device:set_field(UNSEEN, unseen)
  if message then
    if unseen then log.warn(prefix(device) .. message) else log.info(prefix(device) .. message) end
  end
end

-- Adoption: the Govee id and IP of the lights, from the relay's list, read before every status
-- so that the stored IP follows the lights' DHCP lease. True when the relay lists the lights, false
-- when it does not, nil when the list could not be read.

local function adopt(device)
  if not relay.configured() then return nil end
  local ran, list, result, reason = exclusive(device, relay.fetch_devices)
  if not ran then return nil end
  note_reachability(device, result, reason)
  if not list then
    release_offline(device)
    return nil
  end
  local picked = govee.pick_device(list, scenes.skus, preferred_ip(device))
  if not picked then return false end
  local govee_id, ip, changed = govee.adoption(device:get_field(GOVEE_ID), device:get_field(IP), picked)
  if changed then
    device:set_field(GOVEE_ID, govee_id, PERSIST)
    device:set_field(IP, ip, PERSIST)
    log.info(prefix(device) .. "adopted " .. tostring(picked.sku) .. " at " .. tostring(ip))
  end
  return true
end

-- State from the relay.

local EVENTS = {
  switch = capabilities.switch.switch,
  level = capabilities.switchLevel.level,
  hue = capabilities.colorControl.hue,
  saturation = capabilities.colorControl.saturation,
  kelvin = function(value) return capabilities.colorTemperature.colorTemperature({ value = value, unit = "K" }) end,
}

local function emit_values(device, values, set_hs)
  for _, item in ipairs(govee.to_emit(values, device:get_field(EMITTED), set_hs)) do
    device:emit_event(EVENTS[item[1]](item[2]))
  end
end

local function apply_status(device, status)
  local values = govee.status_values(status)
  local mode = device:get_field(SCENE) or govee.NONE
  local new_mode = govee.mode_after_status(mode, device:get_field(WAS_ON), values.on, device:get_field(TURNED_ON))
  device:set_field(TURNED_ON, govee.turned_on_after_status(device:get_field(TURNED_ON), values.on))
  if new_mode ~= mode then set_scene(device, new_mode) end
  local set_hs = govee.set_hs_after_status(values, device:get_field(SET_HS))
  device:set_field(SET_HS, set_hs)
  emit_values(device, values, set_hs)
  if values.on ~= nil then device:set_field(WAS_ON, values.on) end
end

-- Visibility is noted once per poll, after both the list and the status.
local function poll(device, routine)
  local listed = adopt(device)
  if listed == nil then return end
  local govee_id = device:get_field(GOVEE_ID)
  if not listed or not govee.is_adopted(govee_id) then
    release_offline(device)
    note_visibility(device, govee.seen_by_relay(false, nil))
    return
  end
  local ran, status, result, reason = exclusive(device, relay.fetch_status, govee_id)
  if not ran then return end
  note_liveness(device, result, routine)
  note_reachability(device, result, reason)
  note_visibility(device, govee.seen_by_relay(true, result))
  -- A 404 needs nothing more: the list is read again before the next status anyway.
  if result == "ok" then apply_status(device, status) end
end

local function poll_soon(device)
  device.thread:call_with_delay(govee.AFTER_COMMAND_S, function() poll(device) end, "govee-after-command")
end

-- Commands: straight to the lights; a status request follows unless more is coming. Returns
-- false when nothing was sent (already logged): the caller then leaves the state as it was.

local function send(device, messages, more_coming)
  local pref = (device.preferences or {}).ipAddress
  local ip, warning = govee.effective_ip(pref, device:get_field(IP))
  -- tostring gives an unset preference its own value ("nil"), so it is warned about once too.
  local warned = warning and tostring(pref) or nil
  if warned and warned ~= device:get_field(WARNED_IP) then log.warn(prefix(device) .. warning) end
  device:set_field(WARNED_IP, warned)
  if not ip then
    log.warn(prefix(device) .. "no IP address yet")
    return false
  end
  if not lan.send_all(ip, messages) then return false end
  -- The next status shows "on" because of us, so the scene is kept.
  if govee.sends_turn_on(messages) then device:set_field(TURNED_ON, true) end
  if not more_coming then poll_soon(device) end
  return true
end

local function send_steps(device, commands)
  if #commands > 1 and govee.sends_turn_on({ commands[1] }) then
    if not send(device, { commands[1] }, true) then return false end
    local rest = { table.unpack(commands, 2) }
    device.thread:call_with_delay(SCENE_AFTER_TURN_ON_S, function() send(device, rest) end, "govee-after-turn-on")
    return true
  end
  return send(device, commands)
end

-- Lifecycle.

local function device_init(_driver, device)
  configure(device)
  -- Start online: the polls mark the device offline again if the lights stay silent.
  device:set_field(OFFLINE, false, PERSIST)
  device:set_field(MISSED, nil)
  device:online()
  if device:get_field(EMITTED) == nil then device:set_field(EMITTED, {}) end
  local scene = device.profile.components.scene
  local modes = govee.modes(scenes.labels)
  device:emit_component_event(scene, capabilities.mode.supportedModes({ value = modes }))
  device:emit_component_event(scene, capabilities.mode.supportedArguments({ value = modes }))
  device:emit_component_event(scene, capabilities.mode.mode({ value = govee.scene_label(scenes, device:get_field(SCENE) or govee.NONE) }))
  device:emit_event(capabilities.colorTemperature.colorTemperatureRange({
    value = { minimum = govee.KELVIN_MIN, maximum = govee.KELVIN_MAX }, unit = "K",
  }))
  if not relay.configured() then log.warn(prefix(device) .. "no state relay set, the state shown is the last one sent") end
  -- init and added both arrive for a new device: one poll schedule per device.
  if device:get_field(POLL_TIMER) == nil then
    device:set_field(POLL_TIMER, device.thread:call_on_schedule(govee.POLL_S, function() poll(device, true) end, "govee-poll"))
  end
  poll(device, true)
end

local function device_info_changed(_driver, device, _event, args)
  configure(device)
  local old = (args and args.old_st_store and args.old_st_store.preferences) or {}
  local new = device.preferences or {}
  local changed = false
  for _, name in ipairs(BRIDGE_PREFS) do
    if old[name] ~= new[name] then changed = true end
  end
  if not changed then return end
  log.info(prefix(device) .. "settings changed")
  device:set_field(GOVEE_ID, nil, PERSIST)
  device:set_field(UNSEEN, nil)
  release_offline(device)
  poll(device)
end

-- Discovery: one device per driver; it is adopted once the relay lists the lights. A creation that
-- has not produced a device by then may be attempted again.
local CREATE_RETRY_S = 60
local creating_at

local function discovery(driver, _opts, _should_continue)
  if #driver:get_devices() > 0 then
    log.info("govee: the lights device already exists")
    return
  end
  if creating_at and os.time() - creating_at < CREATE_RETRY_S then
    log.info("govee: lights device creation already in progress")
    return
  end
  creating_at = os.time()
  log.info("govee: creating the lights device")
  driver:try_create_device({
    type = "LAN",
    device_network_id = DNI_PREFIX .. os.time(),
    label = "Govee String Lights",
    profile = PROFILE,
    manufacturer = "Govee",
    model = "H80C4",
    vendor_provided_label = "Govee String Lights",
  })
end

-- Capability handlers: what was sent is shown at once (optimistic), then the status from the relay
-- confirms or overrides it; the scene cannot be read back.

-- Called after the handler's own bookkeeping, so that a colour shows the hue and saturation set.
local function show(device, messages)
  emit_values(device, govee.commanded_values(messages), device:get_field(SET_HS))
end

local function send_and_show(device, messages)
  if send(device, messages) then show(device, messages) end
end

local function switch_on(_driver, device, _command)
  send_and_show(device, { govee.turn(true) })
end

local function switch_off(_driver, device, _command)
  send_and_show(device, { govee.turn(false) })
end

local function set_level(_driver, device, command)
  send_and_show(device, govee.level_commands(command.args.level, is_on(device)))
end

local function current(device, attribute)
  return device:get_latest_state("main", capabilities.colorControl.ID, attribute.NAME)
end

local function send_hs(device, hue, sat)
  hue, sat = govee.complete_hs(hue, sat, device:get_field(SET_HS),
    current(device, capabilities.colorControl.hue), current(device, capabilities.colorControl.saturation))
  local rgb = govee.hs_to_rgb(hue, sat)
  local messages = { govee.colorwc_rgb(rgb) }
  if not send(device, messages) then return end
  device:set_field(SET_HS, { hue = hue, sat = sat })
  device:set_field(LAST_SET, { rgb = rgb }, PERSIST)
  set_scene(device, govee.NONE)
  show(device, messages)
end

local function set_color(_driver, device, command)
  local color = command.args.color or {}
  send_hs(device, color.hue, color.saturation)
end

local function set_hue(_driver, device, command)
  send_hs(device, command.args.hue, nil)
end

local function set_saturation(_driver, device, command)
  send_hs(device, nil, command.args.saturation)
end

local function set_color_temperature(_driver, device, command)
  local message = govee.colorwc_kelvin(command.args.temperature)
  if not send(device, { message }) then return end
  device:set_field(SET_HS, nil)
  device:set_field(LAST_SET, { kelvin = message.msg.data.colorTemInKelvin }, PERSIST)
  set_scene(device, govee.NONE)
  show(device, { message })
end

local function set_mode(_driver, device, command)
  local value = command.args.mode
  local name = value == govee.NONE and govee.NONE or govee.scene_key(scenes, value)
  if name == govee.NONE then
    local messages = { govee.restore_command(device:get_field(LAST_SET)) }
    if not send(device, messages) then return end
    local last = device:get_field(LAST_SET)
    if not (last and last.rgb) then device:set_field(SET_HS, nil) end
    set_scene(device, govee.NONE)
    show(device, messages)
    return
  end
  local commands = name and govee.scene_commands(name, scenes, is_on(device))
  if not commands then
    log.warn(prefix(device) .. "unknown scene " .. tostring(value))
    return
  end
  if send_steps(device, commands) then
    set_scene(device, name)
    show(device, commands)
  end
end

local function refresh(_driver, device, _command)
  poll(device)
end

local driver = Driver("govee-lan", {
  discovery = discovery,
  lifecycle_handlers = {
    init = device_init,
    added = device_init,
    infoChanged = device_info_changed,
  },
  capability_handlers = {
    [capabilities.switch.ID] = {
      [capabilities.switch.commands.on.NAME] = switch_on,
      [capabilities.switch.commands.off.NAME] = switch_off,
    },
    [capabilities.switchLevel.ID] = {
      [capabilities.switchLevel.commands.setLevel.NAME] = set_level,
    },
    [capabilities.colorControl.ID] = {
      [capabilities.colorControl.commands.setColor.NAME] = set_color,
      [capabilities.colorControl.commands.setHue.NAME] = set_hue,
      [capabilities.colorControl.commands.setSaturation.NAME] = set_saturation,
    },
    [capabilities.colorTemperature.ID] = {
      [capabilities.colorTemperature.commands.setColorTemperature.NAME] = set_color_temperature,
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
