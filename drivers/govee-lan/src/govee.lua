-- Pure Govee LAN protocol helpers: no hub modules, so the Lua tests run them on any Lua 5.3.
-- Commands are built here and sent by the driver; state comes from the optional state relay's status JSON.

local govee = {}

govee.NONE = "None"
govee.KELVIN_MIN = 2700
govee.KELVIN_MAX = 6500
govee.DEFAULT_KELVIN = 2700
govee.POLL_S = 30
govee.AFTER_COMMAND_S = 1
govee.MAX_MISSED = 3
govee.OFFLINE_AFTER_S = 90
govee.CONTROL_PORT = 4003

local function clamp(value, low, high)
  return math.max(low, math.min(high, value))
end

local function round(x)
  return math.floor(x + 0.5)
end

local function whole(value, low, high)
  if type(value) ~= "number" or value ~= math.floor(value) or value < low or value > high then return nil end
  return math.tointeger(value)
end

function govee.modes(labels)
  local modes = {}
  for i, label in ipairs(labels) do modes[i] = label end
  modes[#modes + 1] = govee.NONE
  return modes
end

-- SmartThings sends the label; the key (the English catalogue name) is what is stored and what
-- indexes the packets. A key is accepted too, so a routine saved before the labels still works.
function govee.scene_key(scenes, value)
  for i, label in ipairs(scenes.labels) do
    if label == value then return scenes.names[i] end
  end
  if scenes.packets[value] then return value end
  return nil
end

function govee.scene_label(scenes, key)
  for i, name in ipairs(scenes.names) do
    if name == key then return scenes.labels[i] end
  end
  return key
end

local function message(cmd, data)
  return { msg = { cmd = cmd, data = data } }
end

function govee.turn(on)
  return message("turn", { value = on and 1 or 0 })
end

function govee.brightness(level)
  return message("brightness", { value = clamp(round(level), 1, 100) })
end

function govee.colorwc_rgb(rgb)
  return message("colorwc", { color = { r = rgb.r, g = rgb.g, b = rgb.b }, colorTemInKelvin = 0 })
end

function govee.colorwc_kelvin(kelvin)
  return message("colorwc", {
    color = { r = 0, g = 0, b = 0 },
    colorTemInKelvin = clamp(round(kelvin), govee.KELVIN_MIN, govee.KELVIN_MAX),
  })
end

function govee.pt_real(packets)
  return message("ptReal", { command = packets })
end

-- Nil for "None" and unknown names. The lights are turned on first when they are off.
function govee.scene_commands(name, scenes, is_on)
  local packets = name ~= govee.NONE and scenes.packets[name] or nil
  if not packets then return nil end
  local commands = {}
  if not is_on then commands[1] = govee.turn(true) end
  commands[#commands + 1] = govee.pt_real(packets)
  return commands
end

-- `last` is what SmartThings set last: { rgb = ... } or { kelvin = ... }; warm white when never set.
function govee.restore_command(last)
  if last and last.rgb then return govee.colorwc_rgb(last.rgb) end
  if last and last.kelvin then return govee.colorwc_kelvin(last.kelvin) end
  return govee.colorwc_kelvin(govee.DEFAULT_KELVIN)
end

-- Level 0 switches the lights off; a level set while off turns them on first.
function govee.level_commands(level, is_on)
  if level <= 0 then return { govee.turn(false) } end
  local commands = {}
  if not is_on then commands[1] = govee.turn(true) end
  commands[#commands + 1] = govee.brightness(level)
  return commands
end

-- The next status then shows "on" because of us, not because someone else powered the lights.
function govee.sends_turn_on(commands)
  for _, command in ipairs(commands or {}) do
    if command.msg.cmd == "turn" and command.msg.data.value == 1 then return true end
  end
  return false
end

function govee.status_values(status)
  local values = {}
  if type(status) ~= "table" then return values end
  if type(status.on) == "boolean" then values.on = status.on end
  values.level = whole(status.brightness, 1, 100)
  local temperature = whole(status.color_temp_k, 0, math.huge)
  if temperature == 0 then
    local color = status.color
    if type(color) == "table" then
      local r, g, b = whole(color.r, 0, 255), whole(color.g, 0, 255), whole(color.b, 0, 255)
      if r and g and b then values.rgb = { r = r, g = g, b = b } end
    end
  elseif temperature and temperature >= govee.KELVIN_MIN and temperature <= govee.KELVIN_MAX then
    values.kelvin = temperature
  end
  return values
end

-- SmartThings hue and saturation are 0..100; the value is always full (the level is separate).
function govee.hs_to_rgb(hue, sat)
  local h = (hue % 100) * 3.6
  local s = sat / 100
  local function channel(n)
    local k = (n + h / 60) % 6
    return round(255 * (1 - s * math.max(0, math.min(k, 4 - k, 1))))
  end
  return { r = channel(5), g = channel(3), b = channel(1) }
end

function govee.rgb_to_hs(rgb)
  local r, g, b = rgb.r, rgb.g, rgb.b
  local max, min = math.max(r, g, b), math.min(r, g, b)
  if max == 0 then return nil end
  local delta = max - min
  local degrees = 0
  if delta > 0 then
    if max == r then
      degrees = ((g - b) / delta) % 6
    elseif max == g then
      degrees = (b - r) / delta + 2
    else
      degrees = (r - g) / delta + 4
    end
    degrees = degrees * 60
  end
  return round(degrees / 3.6) % 100, round(delta / max * 100)
end

-- The colour of a white at `kelvin` (Tanner Helland's approximation), as SmartThings hue and
-- saturation: in temperature mode the app's colour swatch then shows that white.
function govee.kelvin_to_hs(kelvin)
  local t = kelvin / 100
  local r, g, b
  if t <= 66 then
    r = 255
    g = 99.4708025861 * math.log(t) - 161.1195681661
  else
    r = 329.698727446 * (t - 60) ^ -0.1332047592
    g = 288.1221695283 * (t - 60) ^ -0.0755148492
  end
  if t >= 66 then
    b = 255
  elseif t <= 19 then
    b = 0
  else
    b = 138.5177312231 * math.log(t - 10) - 305.0447927307
  end
  local function channel(v) return round(clamp(v, 0, 255)) end
  return govee.rgb_to_hs({ r = channel(r), g = channel(g), b = channel(b) })
end

-- The lights round the colour we set, so a reading within +-1 is our own value coming back.
function govee.is_echo(reported, set)
  local hue_gap = math.abs(reported.hue - set.hue) % 100
  local hue_close = math.min(hue_gap, 100 - hue_gap) <= 1
  -- Near white the hue is meaningless and rounds arbitrarily.
  if reported.sat <= 3 and set.sat <= 3 then hue_close = true end
  return hue_close and math.abs(reported.sat - set.sat) <= 1
end

-- What the commands just sent will make the lights show, in status_values' shape, so it can be
-- emitted at once through to_emit; a later status still overrides it.
function govee.commanded_values(messages)
  local values = {}
  for _, message in ipairs(messages or {}) do
    local cmd, data = message.msg.cmd, message.msg.data
    if cmd == "turn" then
      values.on = data.value == 1
    elseif cmd == "brightness" then
      values.level = data.value
    elseif cmd == "colorwc" then
      if data.colorTemInKelvin == 0 then
        values.rgb, values.kelvin = data.color, nil
      else
        values.kelvin, values.rgb = data.colorTemInKelvin, nil
      end
    end
  end
  return values
end

-- The hue and saturation SmartThings set are forgotten once the lights report something else.
function govee.set_hs_after_status(values, set_hs)
  if not set_hs or values.kelvin then return nil end
  if values.rgb then
    local hue, sat = govee.rgb_to_hs(values.rgb)
    if hue and not govee.is_echo({ hue = hue, sat = sat }, set_hs) then return nil end
  end
  return set_hs
end

-- setHue and setSaturation carry one half: the other is the one just set, else the one shown.
function govee.complete_hs(hue, sat, set_hs, shown_hue, shown_sat)
  hue = hue or (set_hs and set_hs.hue) or shown_hue or 0
  sat = sat or (set_hs and set_hs.sat) or shown_sat or 100
  return hue, sat
end

-- Changes against what was last emitted, in the order switch, level, hue, saturation, kelvin.
-- Updates `emitted` with what it returns; `set_hs` is the hue and saturation SmartThings just set.
function govee.to_emit(values, emitted, set_hs)
  -- Switching between colour and temperature drops the other mode's remembered values.
  if values.rgb then emitted.kelvin = nil end
  local wanted = {}
  if values.on ~= nil then wanted[#wanted + 1] = { "switch", values.on and "on" or "off" } end
  if values.level then wanted[#wanted + 1] = { "level", values.level } end
  if values.rgb then
    local hue, sat = govee.rgb_to_hs(values.rgb)
    if hue then
      if set_hs and govee.is_echo({ hue = hue, sat = sat }, set_hs) then hue, sat = set_hs.hue, set_hs.sat end
      wanted[#wanted + 1] = { "hue", hue }
      wanted[#wanted + 1] = { "saturation", sat }
    end
  end
  if values.kelvin then
    local hue, sat = govee.kelvin_to_hs(values.kelvin)
    wanted[#wanted + 1] = { "hue", hue }
    wanted[#wanted + 1] = { "saturation", sat }
    wanted[#wanted + 1] = { "kelvin", values.kelvin }
  end
  local changes = {}
  for _, item in ipairs(wanted) do
    if emitted[item[1]] ~= item[2] then
      emitted[item[1]] = item[2]
      changes[#changes + 1] = item
    end
  end
  return changes
end

-- A scene cannot be read back: power on by someone else means the scene is gone. `was_on` is nil
-- for the first status after a driver start, which only sets the baseline.
function govee.mode_after_status(mode, was_on, now_on, turned_on_by_driver)
  if was_on == false and now_on and not turned_on_by_driver then return govee.NONE end
  return mode
end

-- A driver power-on counts until a status shows the lights on: one read before they react keeps it.
function govee.turned_on_after_status(turned_on, now_on)
  if now_on then return false end
  return turned_on == true
end

function govee.outcome(code)
  if code == 200 then return "ok" end
  if code == 504 then return "no_answer" end
  if code == 404 then return "unknown_device" end
  return "unreachable"
end

-- `missed` is nil or { count, since }: the routine polls answered 504 in a row and the time of
-- the first. Offline needs MAX_MISSED of them spanning OFFLINE_AFTER_S; the poll that follows a
-- command neither counts nor breaks the streak (the lights may be busy with a scene), and any
-- other result breaks it. Returns the new `missed` and true (online), false (offline) or nil.
function govee.after_status(missed, result, routine, now)
  if result == "ok" then return nil, true end
  if result ~= "no_answer" then return nil, nil end
  if not routine then return missed, nil end
  local next_missed = { count = (missed and missed.count or 0) + 1, since = missed and missed.since or now }
  if next_missed.count >= govee.MAX_MISSED and now - next_missed.since >= govee.OFFLINE_AFTER_S then
    return next_missed, false
  end
  return next_missed, nil
end

function govee.reachability(down, result)
  if result == "unreachable" then
    if down then return true, nil end
    return true, "state relay unreachable"
  end
  if down then return false, "state relay reachable again" end
  return false, nil
end

-- A preferred IP names the lights; without one the first light of a known SKU is adopted.
function govee.pick_device(list, skus, pref_ip)
  local known = {}
  for _, sku in ipairs(skus) do known[sku] = true end
  for _, entry in ipairs(list) do
    local matches
    if pref_ip then matches = entry.ip == pref_ip else matches = known[entry.sku] end
    if matches then return { device = entry.device, sku = entry.sku, ip = entry.ip } end
  end
  return nil
end

-- The id and IP to store after a pick, and whether they changed (persist and log only then).
-- The relay's table follows the lights' DHCP lease, so a new IP replaces the stored one.
function govee.adoption(stored_id, stored_ip, picked)
  local ip = picked.ip or stored_ip
  return picked.device, ip, picked.device ~= stored_id or ip ~= stored_ip
end

-- One visibility outcome per poll: listed by the relay and its status route knows them.
function govee.seen_by_relay(listed, status_result)
  return listed == true and status_result ~= "unknown_device"
end

-- Whether the relay's list is missing the lights, with a message on each change: once per streak.
function govee.visibility(unseen, seen)
  if seen then
    if unseen then return false, "the state relay sees the lights again" end
    return false, nil
  end
  if unseen then return true, nil end
  return true, "the state relay does not see the lights"
end

function govee.valid_ipv4(s)
  if type(s) ~= "string" then return false end
  local a, b, c, d = s:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
  if not a then return false end
  for _, part in ipairs({ a, b, c, d }) do
    if #part > 3 or tonumber(part) > 255 then return false end
  end
  return true
end

function govee.effective_ip(pref, from_relay)
  local trimmed = type(pref) == "string" and pref:match("^%s*(.-)%s*$") or ""
  if trimmed == "" then return from_relay, nil end
  if govee.valid_ipv4(trimmed) then return trimmed, nil end
  return from_relay, string.format("ignoring the ipAddress preference %q: not an IPv4 address", trimmed)
end

function govee.is_adopted(govee_id)
  return type(govee_id) == "string" and govee_id ~= ""
end

return govee
