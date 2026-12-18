-- The LaMetric Time's local API v2, as pure functions: what the driver reads from the clock,
-- and the request bodies it sends. See docs/protocols/lametric.md.

local EMOJI_ICONS = require "icons"

local M = {}

M.PORT = 4343
M.POLL_S = 30
M.OFFLINE_AFTER = 3
-- Longer text is cut: the clock scrolls it, and a routine has no use for more.
M.MAX_TEXT = 500

M.BRIGHTNESS_MODES = { "auto", "manual" }
M.BRIGHTNESS_MODE_LABELS = { "Auto", "Manual" }

M.PRIORITIES = { info = true, warning = true, critical = true }

-- The notification sounds the clock ships with; "alarm1" to "alarm13" are the alarm category.
M.NOTIFICATION_SOUNDS = {
  "bicycle", "car", "cash", "cat", "dog", "dog2", "energy", "knock-knock", "letter_email",
  "lose1", "lose2", "negative1", "negative2", "negative3", "negative4", "negative5",
  "notification", "notification2", "notification3", "notification4", "open_door",
  "positive1", "positive2", "positive3", "positive4", "positive5", "positive6", "statistic",
  "thunder", "water1", "water2", "win", "win2", "wind", "wind_short",
}

-- Preference option keys must match ^\w+$: the one sound with a dash is offered as knock_knock.
local SOUND_ALIASES = { knock_knock = "knock-knock" }

local function index_of(list, value)
  for i, item in ipairs(list) do
    if item == value then return i end
  end
  return nil
end

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

local function base64(text)
  local out = {}
  for i = 1, #text, 3 do
    local a, b, c = text:byte(i, i + 2)
    local n = (a << 16) | ((b or 0) << 8) | (c or 0)
    local quad = {}
    for j = 1, 4 do
      local index = (n >> (6 * (4 - j))) & 0x3f
      quad[j] = B64:sub(index + 1, index + 1)
    end
    if not b then quad[3] = "=" end
    if not c then quad[4] = "=" end
    out[#out + 1] = table.concat(quad)
  end
  return table.concat(out)
end

-- The Authorization header: the user is always "dev", the password the device's API key.
function M.authorization(api_key)
  return "Basic " .. base64("dev:" .. api_key)
end

function M.brightness_mode_label(mode)
  return M.BRIGHTNESS_MODE_LABELS[index_of(M.BRIGHTNESS_MODES, mode) or 0]
end

local function number_in(value)
  return math.type(value) and math.floor(value) or nil
end

-- The values shown, from GET /api/v2/device; only the fields the clock reports are set.
function M.values(device)
  if type(device) ~= "table" then return nil, "not a JSON object" end
  local values = {}
  local audio, display = device.audio, device.display
  if type(audio) == "table" then values.volume = number_in(audio.volume) end
  if type(display) == "table" then
    values.brightness = number_in(display.brightness)
    if index_of(M.BRIGHTNESS_MODES, display.brightness_mode) then
      values.brightness_mode = display.brightness_mode
    end
    if type(display.screensaver) == "table" and type(display.screensaver.enabled) == "boolean" then
      values.screensaver = display.screensaver.enabled
    end
    if type(display.brightness_limit) == "table" then
      values.brightness_min = number_in(display.brightness_limit.min)
      values.brightness_max = number_in(display.brightness_limit.max)
    end
  end
  if type(audio) == "table" and type(audio.volume_limit) == "table" then
    values.volume_min = number_in(audio.volume_limit.min)
    values.volume_max = number_in(audio.volume_limit.max)
  end
  if next(values) == nil then return nil, "no audio or display in the answer" end
  return values
end

local function clamp(value, low, high)
  value = math.floor(value + 0.5)
  if low and value < low then value = low end
  if high and value > high then value = high end
  return value
end

-- Request bodies; each returns method, path, body, or nil and an error.
function M.set_brightness(level, current)
  if type(level) ~= "number" then return nil, "brightness must be a number" end
  current = current or {}
  -- Setting a level only holds in manual mode: in auto the clock follows its light sensor.
  return "PUT", "/api/v2/device/display", {
    brightness = clamp(level, current.brightness_min or 0, current.brightness_max or 100),
    brightness_mode = "manual",
  }
end

function M.set_brightness_mode(label)
  local index = index_of(M.BRIGHTNESS_MODE_LABELS, label) or index_of(M.BRIGHTNESS_MODES, label)
  if not index then return nil, "unknown brightness mode " .. tostring(label) end
  return "PUT", "/api/v2/device/display", { brightness_mode = M.BRIGHTNESS_MODES[index] }
end

function M.set_screensaver(enabled)
  return "PUT", "/api/v2/device/display", { screensaver = { enabled = enabled == true } }
end

function M.set_volume(level, current)
  if type(level) ~= "number" then return nil, "volume must be a number" end
  current = current or {}
  return "PUT", "/api/v2/device/audio", {
    volume = clamp(level, current.volume_min or 0, current.volume_max or 100),
  }
end

-- One step of the app's volume buttons.
M.VOLUME_STEP = 5

function M.step_volume(delta, current)
  if not current or not current.volume then return nil, "the volume is not known yet" end
  return M.set_volume(current.volume + delta, current)
end

function M.switch_app(direction)
  if direction ~= "next" and direction ~= "prev" then return nil, "unknown direction" end
  return "PUT", "/api/v2/device/apps/" .. direction, nil
end

local function trim(text)
  return (text:gsub("^%s+", ""):gsub("%s+$", ""))
end

-- Cuts at a character boundary: the text is UTF-8.
local function cut(text, max)
  if #text <= max then return text end
  local stop = max
  while stop > 0 and (text:byte(stop + 1) or 0) & 0xc0 == 0x80 do stop = stop - 1 end
  return text:sub(1, stop)
end

-- Selectors and joiners that only shape an emoji, dropped with it.
local EMOJI_PARTS = { [0x200D] = true, [0x20E3] = true, [0xFE0E] = true, [0xFE0F] = true }

-- `text` without the emoji the clock cannot draw, and the icon of the first one in EMOJI_ICONS.
-- Unmapped emoji in the BMP (such as U+2728) stay: they share ranges with symbols the font has.
-- Code points past the BMP are all pictographs here, so they go even when unmapped; text that
-- is not valid UTF-8 is left alone.
local function take_emoji(text)
  local kept, icon, dropped = {}, nil, false
  local ok = pcall(function()
    for _, cp in utf8.codes(text) do
      local mapped = EMOJI_ICONS[cp]
      if mapped then
        icon = icon or mapped
        dropped = true
      elseif cp < 0x10000 and not EMOJI_PARTS[cp] then
        kept[#kept + 1] = utf8.char(cp)
      else
        dropped = true
      end
    end
  end)
  if not ok or not dropped then return text, nil end
  -- The space each side of a dropped emoji would leave a double space.
  return (table.concat(kept):gsub("  +", " ")), icon
end

-- The notification for `text`, with the settings from the device's preferences:
-- icon (an icon id such as "i2867" or "a7956", or empty), sound ("none" or a sound name),
-- priority ("info", "warning" or "critical") and cycles (how many times it scrolls).
-- An icon id in brackets in the text, such as "[a230]", wins over the first emoji's icon,
-- which wins over the preference; either may be the whole text.
function M.notification(text, prefs)
  if type(text) ~= "string" then return nil, "the notification has no text" end
  local icon
  text = text:gsub("%[([ai]%d+)%]", function(id)
    icon = icon or id
    return ""
  end)
  local emoji_icon
  text, emoji_icon = take_emoji(text)
  icon = icon or emoji_icon
  text = cut(trim(text), M.MAX_TEXT)
  if text == "" and not icon then return nil, "the notification text is empty" end
  prefs = prefs or {}
  if not icon and type(prefs.icon) == "string" and trim(prefs.icon) ~= "" then icon = trim(prefs.icon) end
  local frame = { text = text }
  if icon then frame.icon = icon end
  local cycles = math.tointeger(prefs.cycles) or 1
  if cycles < 1 then cycles = 1 end
  local model = { cycles = cycles, frames = { frame } }
  local sound = SOUND_ALIASES[prefs.sound] or prefs.sound
  if type(sound) == "string" and sound ~= "" and sound ~= "none" then
    local category
    if sound:match("^alarm%d+$") then
      category = "alarms"
    elseif index_of(M.NOTIFICATION_SOUNDS, sound) then
      category = "notifications"
    else
      return nil, "unknown sound " .. sound
    end
    model.sound = { category = category, id = sound, ["repeat"] = 1 }
  end
  local priority = M.PRIORITIES[prefs.priority] and prefs.priority or "info"
  return "POST", "/api/v2/device/notifications", { priority = priority, icon_type = "none", model = model }
end

-- After a poll: the new count of consecutive failures and what to do, given the outcome:
-- - "ok": back to 0, online;
-- - "unauthorized" (wrong API key) and "mismatch" (another certificate): offline at once;
-- - "busy": nothing changes;
-- - anything else: one more failure, offline from the OFFLINE_AFTER-th in a row.
function M.after_poll(failures, outcome)
  failures = failures or 0
  if outcome == "ok" then return 0, "online" end
  if outcome == "unauthorized" or outcome == "mismatch" then return failures, "offline" end
  if outcome == "busy" then return failures, nil end
  failures = failures + 1
  if failures >= M.OFFLINE_AFTER then return failures, "offline" end
  return failures, nil
end

local KEYS = { "volume", "brightness", "brightness_mode", "screensaver" }

-- What changed since the last emitted values, as { key, value, forced }: `force` (a key) is
-- listed even when unchanged, so the app sees the answer to a command the clock ignored.
function M.changes(values, emitted, force)
  emitted = emitted or {}
  local changed = {}
  for _, key in ipairs(KEYS) do
    if values[key] ~= nil and (key == force or values[key] ~= emitted[key]) then
      changed[#changed + 1] = { key, values[key], key == force }
    end
  end
  return changed
end

-- The error text of an answer: {"errors":[{"message":"..."}]}.
function M.message(body)
  if type(body) == "table" and type(body.errors) == "table" and type(body.errors[1]) == "table" then
    return tostring(body.errors[1].message)
  end
  return "no message"
end

return M
