-- android-tv: LAN Edge driver for Android TV and Google TV devices, over the Android TV Remote
-- protocol v2 (docs/protocols/android-tv.md), the one the Google TV app uses. No cloud.

local Driver = require "st.driver"
local capabilities = require "st.capabilities"
local cosock = require "cosock"
local log = require "log"
local mdns = require "st.mdns"
local security = require "st.security"

local client = require "client"
local atv = require "atv"
local rsa = require "rsa"
local x509 = require "x509"

local PROFILE = "android-tv"
local DNI_PREFIX = "android-tv:"
local SERVICE = "_androidtvremote2._tcp"
local CLIENT_NAME = "SmartThings"
local KEY_BITS = 2048
local MAX_DELAY_S = 30

-- Persisted device fields: the TV's address and its public key pinned at pairing (hex).
local HOST = "atv_host"
local PINNED = "atv_pinned"
-- Transient.
local CONN = "atv_conn"
local RUNNING = "atv_running"
local PAIRING = "atv_pairing"
local PAIR_SESSION = "atv_pair_session"
local ON = "atv_on"
local VOLUME = "atv_volume"
local WAKING = "atv_waking"
-- Until the TV reports its new state: POWER toggles, so a second one would undo the first.
local POWER_SENT = "atv_power_sent"
local POWER_WAIT_S = 20
-- A session shorter than this does not reset the reconnection back-off.
local SHORT_SESSION_S = 5
-- How long a TV woken by Wake-on-LAN may take to come back on the network.
local WAKE_S = 60
local TLS_WARNED = "atv_tls_warned"

local socket = cosock.socket

-- The hub's client certificate, shared by every TV: { certificate, key (PEM), public }.
local identity
local generating = false
-- Devices added while the key was being made: they pair as soon as it is ready.
local waiting_to_pair = {}

local function name_of(device)
  return device.label or device.id
end

local function warn(device, message)
  log.warn("android-tv: " .. name_of(device) .. ": " .. message)
end

local function info(device, message)
  log.info("android-tv: " .. name_of(device) .. ": " .. message)
end

local function sha256(data)
  return assert(security.digest("sha256", data))
end

local function to_hex(bytes)
  return (bytes:gsub(".", function(c) return string.format("%02x", c:byte()) end))
end

local function from_hex(hex)
  return (hex:gsub("%x%x", function(pair) return string.char(tonumber(pair, 16)) end))
end

local function pinned_key(device)
  local stored = device:get_field(PINNED)
  if type(stored) ~= "table" or not stored.modulus then return nil end
  return { modulus = from_hex(stored.modulus), exponent = from_hex(stored.exponent) }
end

-- Identity: one RSA key per hub, made on the hub, because the TV's pairing hash needs an RSA key
-- and the hub only generates EC keys. The EC key the hub does generate seeds a SHA-256 counter.

local function random_source()
  local seed, err = security.generate_self_signed_cert({
    return_formats = { pem = true, der = true },
    key_algorithm = { type = "ec", curve = "prime256v1" },
    signature_algorithm = "sha256",
    subject = { common_name = "seed" },
    validity_days = 1,
  })
  assert(seed and seed.key_der, "cannot get randomness from the hub: " .. tostring(err))
  local state = sha256(seed.key_der .. tostring(socket.gettime()) .. tostring({}))
  local counter = 0
  return function(n)
    local out, len = {}, 0
    while len < n do
      counter = counter + 1
      local block = sha256(state .. string.pack(">I8", counter))
      out[#out + 1] = block
      len = len + #block
    end
    return table.concat(out):sub(1, n)
  end
end

local function load_identity(stored)
  if type(stored) ~= "table" or not stored.certificate or not stored.key then return nil end
  local public = x509.parse_pem(stored.certificate)
  if not public then return nil end
  return { certificate = stored.certificate, key = stored.key, public = public }
end

local start_remote, pair, press
local the_driver

local function make_identity(driver)
  the_driver = driver
  if identity or generating then return end
  identity = load_identity(driver.datastore.identity)
  if identity then return end
  generating = true
  cosock.spawn(function()
    log.info("android-tv: making this hub's key for pairing TVs: 3 to 20 minutes, once per hub")
    local started = os.time()
    local ok, err = pcall(function()
      local random_bytes = random_source()
      local key = rsa.generate(KEY_BITS, random_bytes, function() socket.sleep(0.001) end)
      local certificate = rsa.pem("CERTIFICATE",
        rsa.certificate_der(key, CLIENT_NAME, random_bytes(16), os.time(), sha256))
      local stored = { certificate = certificate, key = rsa.pem("RSA PRIVATE KEY", rsa.private_key_der(key)) }
      identity = assert(load_identity(stored), "the new certificate does not parse")
      driver.datastore.identity = stored
      local committed, commit_err = driver.datastore:commit()
      if not committed then log.info("android-tv: key saved on the next datastore write: " .. tostring(commit_err)) end
    end)
    generating = false
    if not ok then
      log.error("android-tv: making the hub's key failed: " .. tostring(err))
      return
    end
    log.info(string.format("android-tv: the hub's key is ready (%d s)", os.time() - started))
    for _, device in ipairs(driver:get_devices()) do
      if waiting_to_pair[device.id] then
        waiting_to_pair[device.id] = nil
        pair(device)
      end
      start_remote(device)
    end
  end, "android-tv-keygen")
end

-- Addresses: the TV's mDNS instance name is its identity on the LAN; its IPv4 address is looked
-- up again whenever it stops answering.

local function discover()
  local response, err = mdns.discover(SERVICE, "local")
  if not response then
    log.warn("android-tv: mDNS discovery failed: " .. tostring(err))
    return {}
  end
  local tvs, order = {}, {}
  for _, found in ipairs(response.found or {}) do
    local name = found.service_info and found.service_info.name
    local address = found.host_info and found.host_info.address
    -- IPv6 records come too; the IPv4 one is enough on a home LAN.
    if name and address and not address:find(":", 1, true) then
      if not tvs[name] then
        tvs[name] = {}
        order[#order + 1] = name
      end
      table.insert(tvs[name], address)
    end
  end
  local list = {}
  for _, name in ipairs(order) do list[#list + 1] = { name = name, addresses = tvs[name] } end
  return list
end

local function answers(address, port)
  local tcp = socket.tcp()
  tcp:settimeout(3)
  local ok = tcp:connect(address, port)
  tcp:close()
  return ok ~= nil
end

local function instance_of(device)
  return device.device_network_id:sub(#DNI_PREFIX + 1)
end

-- Looks the TV up again; returns its address, or the last known one.
local function resolve(device, port)
  for _, tv in ipairs(discover()) do
    if tv.name == instance_of(device) then
      for _, address in ipairs(tv.addresses) do
        if answers(address, port) then
          if address ~= device:get_field(HOST) then
            device:set_field(HOST, address, { persist = true })
            info(device, "found at a new address")
          end
          return address
        end
      end
    end
  end
  return device:get_field(HOST)
end

-- State.

local function emit_volume(device, volume)
  device:set_field(VOLUME, volume)
  if volume.max > 0 then
    device:emit_event(capabilities.audioVolume.volume(math.floor(volume.level * 100 / volume.max + 0.5)))
  end
  device:emit_event(capabilities.audioMute.mute(volume.muted and "muted" or "unmuted"))
end

local function on_state(device, state)
  if state.on ~= nil then device:set_field(POWER_SENT, nil) end
  -- A TV woken from deep standby comes back on the network still off: the POWER that turns it on
  -- waits for the session to know that.
  if state.on ~= nil and device:get_field(WAKING) then
    local waking = device:get_field(WAKING)
    device:set_field(WAKING, nil)
    if not state.on and os.time() <= waking and press(device, "POWER") then
      device:set_field(POWER_SENT, os.time() + POWER_WAIT_S)
    end
  end
  if state.on ~= nil and state.on ~= device:get_field(ON) then
    device:set_field(ON, state.on)
    device:emit_event(capabilities.switch.switch(state.on and "on" or "off"))
  end
  if state.app then log.debug("android-tv: " .. name_of(device) .. ": app " .. state.app) end
  -- A TV whose volume belongs to another device (HDMI-CEC, its own player's) reports a max of 0.
  if state.volume then
    if state.volume.max > 0 then emit_volume(device, state.volume) else device:set_field(VOLUME, nil) end
  end
end

-- The remote session: one connection per TV, read by its own coroutine, which answers the TV's
-- pings; commands write on it from the capability handlers.

-- Each session owns a token: a session that was replaced (Refresh, new pairing) ends on its own
-- and never clears its successor's connection.
start_remote = function(device)
  if device:get_field(RUNNING) or not identity or not pinned_key(device) then return end
  local token = {}
  device:set_field(RUNNING, token)
  local function current() return device:get_field(RUNNING) == token end
  cosock.spawn(function()
    local delay = 1
    while current() and pinned_key(device) do
      local host = device:get_field(HOST) or resolve(device, atv.REMOTE_PORT)
      local conn, kind, detail
      if host then
        conn, kind, detail = client.remote_connect({
          host = host, certificate = identity.certificate, key = identity.key, pinned = pinned_key(device),
        })
      else
        kind, detail = "unreachable", "no address"
      end
      if conn and not current() then
        conn:close()
      elseif conn then
        local started = os.time()
        device:set_field(TLS_WARNED, nil)
        device:online()
        info(device, "connected")
        local outbox, inbox = cosock.channel.new()
        device:set_field(CONN, outbox)
        local why = client.run_remote(conn, inbox, function(state)
          local ok, err = pcall(on_state, device, state)
          if not ok then warn(device, "state not applied: " .. tostring(err)) end
        end)
        if device:get_field(CONN) == outbox then device:set_field(CONN, nil) end
        outbox:close()
        conn:close()
        info(device, "disconnected: " .. why)
        -- A TV that drops every session at once must not be reconnected to in a tight loop.
        if os.time() - started < SHORT_SESSION_S and current() then
          socket.sleep(delay)
          delay = math.min(delay * 2, MAX_DELAY_S)
        else
          delay = 1
        end
      else
        -- A TV in deep standby leaves the network: with a MAC to wake it, it is off, not offline,
        -- so the app still offers to turn it on.
        local mac = device.preferences.macAddress
        if kind ~= "tls" and kind ~= "mismatch" and mac and mac ~= "" then
          -- Not on_state: the POWER a wake-up waits for must wait for the session.
          device:online()
          if device:get_field(ON) ~= false then
            device:set_field(ON, false)
            device:emit_event(capabilities.switch.switch("off"))
          end
        else
          device:offline()
        end
        if kind == "tls" and not device:get_field(TLS_WARNED) then
          device:set_field(TLS_WARNED, true)
          warn(device, "the TV refused the hub's key, it may have forgotten the pairing: "
            .. "with the TV on, press Refresh, then type the code it shows in the device's settings")
        elseif kind == "mismatch" and not device:get_field(TLS_WARNED) then
          -- A reset TV makes a new key; another device may also have taken its address.
          device:set_field(TLS_WARNED, true)
          warn(device, "the TV's key is not the one paired with: if the TV was reset, press "
            .. "Refresh with the TV on, then type the code it shows in the device's settings")
        end
        if kind ~= "tls" then
          info(device, "unreachable (" .. tostring(kind) .. ": " .. tostring(detail) .. "), looking it up again")
          resolve(device, atv.REMOTE_PORT)
        end
        socket.sleep(delay)
        delay = math.min(delay * 2, MAX_DELAY_S)
      end
    end
    if current() then device:set_field(RUNNING, nil) end
  end, "android-tv-remote")
end

local function stop_remote(device)
  device:set_field(RUNNING, nil)
  local outbox = device:get_field(CONN)
  device:set_field(CONN, nil)
  -- The session's coroutine closes the connection: only it uses the socket.
  if outbox then outbox:close() end
end

-- Pairing: Refresh asks the TV for a code, which it shows until the code is typed in the
-- device's settings (the pairingCode preference) or the TV gives up.

pair = function(device)
  if not identity then
    -- Also retries a key generation that failed.
    make_identity(the_driver)
    waiting_to_pair[device.id] = true
    info(device, "the hub's key is still being made: the TV shows its code once it is ready")
    return
  end
  if device:get_field(PAIRING) then return end
  device:set_field(PAIRING, true)
  client.pair_cancel(device:get_field(PAIR_SESSION))
  device:set_field(PAIR_SESSION, nil)
  cosock.spawn(function()
    local host = resolve(device, atv.PAIRING_PORT)
    local session, kind, detail
    if host then
      session, kind, detail = client.pair_start({
        host = host, certificate = identity.certificate, key = identity.key, client_name = CLIENT_NAME,
      })
    else
      kind, detail = "unreachable", "not found on the network"
    end
    device:set_field(PAIRING, nil)
    if not session then
      warn(device, "cannot ask the TV for a code (" .. tostring(kind) .. ": " .. tostring(detail)
        .. "): turn the TV on, then press Refresh")
      return
    end
    device:set_field(PAIR_SESSION, session)
    info(device, "the TV shows a code: type it in the device's settings, under Pairing code")
  end, "android-tv-pair")
end

local function finish_pairing(device, code)
  local session = device:get_field(PAIR_SESSION)
  if not session then
    warn(device, "the TV is not showing a code: with the TV on, press Refresh, then type the new code")
    return
  end
  cosock.spawn(function()
    local pinned, kind, detail = client.pair_finish(session, code, identity.public, sha256)
    if pinned then
      device:set_field(PAIR_SESSION, nil)
      stop_remote(device)
      device:set_field(PINNED, { modulus = to_hex(pinned.modulus), exponent = to_hex(pinned.exponent) },
        { persist = true })
      info(device, "paired")
      start_remote(device)
    elseif kind == "bad_code" then
      warn(device, detail)
    else
      device:set_field(PAIR_SESSION, nil)
      warn(device, "pairing failed (" .. tostring(detail) .. "): press Refresh for a new code")
    end
  end, "android-tv-pair-finish")
end

-- Commands.

press = function(device, key)
  local outbox = device:get_field(CONN)
  if not outbox then
    warn(device, "not connected to the TV: " .. key .. " not sent")
    return false
  end
  local ok, err = outbox:send(assert(atv.key(key)))
  if not ok then warn(device, key .. " not sent: " .. tostring(err)) end
  return ok
end

local function handler(key)
  return function(_driver, device, _command) press(device, key) end
end

-- The TV does not report playback: the status shown is the last command that went through, so
-- the app offers the opposite button.
local function playback(key, status)
  return function(_driver, device, _command)
    if press(device, key) then device:emit_event(capabilities.mediaPlayback.playbackStatus(status)) end
  end
end

-- The Freebox Player Pop ignores WAKEUP and SLEEP, so POWER does both. It toggles, so it is only
-- sent when the TV is known to be in the other state. A TV in deep standby is off the network:
-- turning it on wakes it with Wake-on-LAN, then presses POWER once the session is back.
local function set_power(device, on)
  local current = device:get_field(ON)
  if not on then device:set_field(WAKING, nil) end
  local waiting = math.max(device:get_field(POWER_SENT) or 0, on and device:get_field(WAKING) or 0)
  if os.time() <= waiting then
    info(device, "power already on its way: not sent again")
    return
  end
  if on and not device:get_field(CONN) then
    local mac = device.preferences.macAddress
    if not mac or mac == "" then
      warn(device, "the TV is not reachable: set its MAC address in the device's settings to turn it on from standby")
      return
    end
    local ok, err = client.wake(mac)
    if not ok then
      warn(device, "Wake-on-LAN not sent: " .. tostring(err))
      return
    end
    device:set_field(WAKING, os.time() + WAKE_S)
    -- Reconnects now rather than after the session's back-off.
    stop_remote(device)
    start_remote(device)
    return
  end
  if current == on then return end
  if current == nil then
    warn(device, "the TV has not reported whether it is on yet: power not sent")
    return
  end
  if press(device, "POWER") then device:set_field(POWER_SENT, os.time() + POWER_WAIT_S) end
end

local KEYPAD = {
  UP = "UP", DOWN = "DOWN", LEFT = "LEFT", RIGHT = "RIGHT", SELECT = "SELECT",
  BACK = "BACK", EXIT = "BACK", MENU = "MENU", SETTINGS = "SETTINGS", HOME = "HOME",
}
for digit = 0, 9 do KEYPAD["NUMBER" .. digit] = "NUMBER" .. digit end

local function send_key(_driver, device, command)
  local key = KEYPAD[command.args.keyCode]
  if not key then
    warn(device, "unsupported key " .. tostring(command.args.keyCode))
    return
  end
  press(device, key)
end

local function set_channel(_driver, device, command)
  local channel = tostring(command.args.tvChannel or "")
  if not channel:match("^%d+$") then
    warn(device, "a channel is a number, got " .. channel)
    return
  end
  for digit in channel:gmatch("%d") do
    if not press(device, "NUMBER" .. digit) then return end
  end
end

local MAX_STEPS = 20

local function set_volume(_driver, device, command)
  local volume = device:get_field(VOLUME)
  if not volume then
    -- A TV that does not report its level gets a relative slider: one press per point it moved
    -- (the app's +/- buttons move it by one, several quick taps by several), up to 20. The
    -- slider stays where it was put, so the app's next +/- counts from there, and goes back to
    -- the middle near either end so it can still move both ways.
    local shown = device:get_latest_state("main", capabilities.audioVolume.ID,
      capabilities.audioVolume.volume.NAME) or 50
    local wanted = command.args.volume
    local steps = math.max(-MAX_STEPS, math.min(MAX_STEPS, wanted - shown))
    device:emit_event(capabilities.audioVolume.volume((wanted <= 10 or wanted >= 90) and 50 or wanted))
    for _ = 1, math.abs(steps) do
      if not press(device, steps > 0 and "VOLUME_UP" or "VOLUME_DOWN") then return end
    end
    return
  end
  local target = math.floor(command.args.volume * volume.max / 100 + 0.5)
  local key = target > volume.level and "VOLUME_UP" or "VOLUME_DOWN"
  for _ = 1, math.abs(target - volume.level) do
    if not press(device, key) then return end
  end
end

-- MUTE toggles: when the TV does not report the mute state, mute and unmute both toggle it.
local function set_mute(device, muted)
  local volume = device:get_field(VOLUME)
  if volume and volume.muted == muted then return end
  -- Without a reported state, the last toggle that went through is shown.
  if press(device, "MUTE") and not volume then
    device:emit_event(capabilities.audioMute.mute(muted and "muted" or "unmuted"))
  end
end

-- Lifecycle.

local function emit_supported(device)
  local keys = {}
  for code in pairs(KEYPAD) do keys[#keys + 1] = code end
  table.sort(keys)
  device:emit_event(capabilities.keypadInput.supportedKeyCodes(keys, { visibility = { displayed = false } }))
  device:emit_event(capabilities.mediaPlayback.supportedPlaybackCommands(
    { "play", "pause", "stop", "rewind", "fastForward" }, { visibility = { displayed = false } }))
  device:emit_event(capabilities.mediaTrackControl.supportedTrackControlCommands(
    { "nextTrack", "previousTrack" }, { visibility = { displayed = false } }))
  -- The app greys out a capability that has no state and sends none of its commands. A TV that
  -- reports neither its volume nor its playback (the Freebox Player Pop) would leave volume +/-
  -- and play/pause unusable, so they start from a neutral state the TV replaces if it reports one.
  local function default(capability, attribute, event)
    if device:get_latest_state("main", capability.ID, attribute.NAME) == nil then
      device:emit_event(event)
    end
  end
  default(capabilities.audioVolume, capabilities.audioVolume.volume, capabilities.audioVolume.volume(50))
  default(capabilities.audioMute, capabilities.audioMute.mute, capabilities.audioMute.mute("unmuted"))
  default(capabilities.mediaPlayback, capabilities.mediaPlayback.playbackStatus,
    capabilities.mediaPlayback.playbackStatus("stopped"))
end

local function device_init(driver, device)
  make_identity(driver)
  emit_supported(device)
  if pinned_key(device) then
    start_remote(device)
  else
    device:offline()
  end
end

local function device_added(driver, device)
  device_init(driver, device)
  if not pinned_key(device) then pair(device) end
end

local function device_info_changed(_driver, device, _event, args)
  local old = args and args.old_st_store and args.old_st_store.preferences or {}
  local code = device.preferences.pairingCode
  if type(code) == "string" and code ~= "" and code ~= old.pairingCode then
    finish_pairing(device, code)
  end
end

local function device_removed(_driver, device)
  stop_remote(device)
  client.pair_cancel(device:get_field(PAIR_SESSION))
  device:set_field(PAIR_SESSION, nil)
  waiting_to_pair[device.id] = nil
end

-- Refresh pairs a TV that is not paired, or that refused the hub's key; otherwise it reconnects.
local function refresh(_driver, device, _command)
  if not pinned_key(device) or (device:get_field(TLS_WARNED) and not device:get_field(CONN)) then
    pair(device)
  else
    stop_remote(device)
    start_remote(device)
  end
end

local function discovery(driver, _opts, should_continue)
  make_identity(driver)
  local known = {}
  for _, device in ipairs(driver:get_devices()) do known[device.device_network_id] = true end
  -- mDNS answers can be missed: ask again while the app is still searching.
  while should_continue() do
    for _, tv in ipairs(discover()) do
      local dni = DNI_PREFIX .. tv.name
      if not known[dni] then
        known[dni] = true
        log.info("android-tv: found " .. tv.name)
        driver:try_create_device({
          type = "LAN",
          device_network_id = dni,
          label = tv.name,
          profile = PROFILE,
          manufacturer = "Android TV",
          model = "Android TV Remote v2",
          vendor_provided_label = tv.name,
        })
      end
    end
    socket.sleep(5)
  end
end

local driver = Driver("android-tv", {
  discovery = discovery,
  lifecycle_handlers = {
    init = device_init,
    added = device_added,
    infoChanged = device_info_changed,
    removed = device_removed,
  },
  capability_handlers = {
    [capabilities.switch.ID] = {
      [capabilities.switch.commands.on.NAME] = function(_, device) set_power(device, true) end,
      [capabilities.switch.commands.off.NAME] = function(_, device) set_power(device, false) end,
    },
    [capabilities.keypadInput.ID] = {
      [capabilities.keypadInput.commands.sendKey.NAME] = send_key,
    },
    [capabilities.mediaPlayback.ID] = {
      [capabilities.mediaPlayback.commands.play.NAME] = playback("PLAY", "playing"),
      [capabilities.mediaPlayback.commands.pause.NAME] = playback("PAUSE", "paused"),
      [capabilities.mediaPlayback.commands.stop.NAME] = playback("STOP", "stopped"),
      [capabilities.mediaPlayback.commands.rewind.NAME] = handler("REWIND"),
      [capabilities.mediaPlayback.commands.fastForward.NAME] = handler("FAST_FORWARD"),
    },
    [capabilities.mediaTrackControl.ID] = {
      [capabilities.mediaTrackControl.commands.nextTrack.NAME] = handler("NEXT"),
      [capabilities.mediaTrackControl.commands.previousTrack.NAME] = handler("PREVIOUS"),
    },
    [capabilities.tvChannel.ID] = {
      [capabilities.tvChannel.commands.channelUp.NAME] = handler("CHANNEL_UP"),
      [capabilities.tvChannel.commands.channelDown.NAME] = handler("CHANNEL_DOWN"),
      [capabilities.tvChannel.commands.setTvChannel.NAME] = set_channel,
    },
    [capabilities.audioVolume.ID] = {
      [capabilities.audioVolume.commands.volumeUp.NAME] = handler("VOLUME_UP"),
      [capabilities.audioVolume.commands.volumeDown.NAME] = handler("VOLUME_DOWN"),
      [capabilities.audioVolume.commands.setVolume.NAME] = set_volume,
    },
    [capabilities.audioMute.ID] = {
      [capabilities.audioMute.commands.mute.NAME] = function(_, device) set_mute(device, true) end,
      [capabilities.audioMute.commands.unmute.NAME] = function(_, device) set_mute(device, false) end,
      [capabilities.audioMute.commands.setMute.NAME] = function(_, device, command)
        set_mute(device, command.args.state == "muted")
      end,
    },
    [capabilities.refresh.ID] = {
      [capabilities.refresh.commands.refresh.NAME] = refresh,
    },
  },
})

driver:run()
