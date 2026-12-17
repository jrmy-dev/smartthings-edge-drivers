-- The Sync Box's JSON, both ways, and the rules around it: `GET /api/v1` to values, commands to
-- the body of `PUT /api/v1/execution`, pairing answers and poll outcomes. Pure, so it is tested
-- without a box (docs/protocols/hue-syncbox.md).

local M = {}

M.POLL_S = 10
-- Consecutive failed polls before the device reads offline.
M.OFFLINE_AFTER = 3
-- Pairing: one registration attempt per second for a minute, while the button is held.
-- Long enough to read the instructions and walk to the box.
M.PAIR_WINDOW_S = 180
M.PAIR_INTERVAL_S = 1
-- What the box lists the hub as in the Hue Sync app.
M.APP_NAME = "SmartThings"
M.INSTANCE_NAME = "Edge driver"
-- The API's "invalid state" error code: during pairing, the button is not held yet.
M.INVALID_STATE = 16

M.MODES = { "video", "music", "game" }
M.MODE_LABELS = { "Video", "Music", "Game" }
M.INTENSITIES = { "subtle", "moderate", "high", "intense" }
M.INTENSITY_LABELS = { "Subtle", "Moderate", "High", "Intense" }
M.INPUT_LABELS = { "HDMI 1", "HDMI 2", "HDMI 3", "HDMI 4" }

local function index_of(list, value)
  for i, item in ipairs(list) do
    if item == value then return i end
  end
  return nil
end

-- The API value for an app label or an API value, case ignored; nil when it is neither.
local function api_value(values, labels, given)
  if type(given) ~= "string" then return nil end
  local lower = given:lower()
  for i, value in ipairs(values) do
    if lower == value or lower == labels[i]:lower() then return value end
  end
  return nil
end

function M.mode_label(mode) return M.MODE_LABELS[index_of(M.MODES, mode) or 0] end
function M.intensity_label(intensity) return M.INTENSITY_LABELS[index_of(M.INTENSITIES, intensity) or 0] end
function M.input_label(input) return M.INPUT_LABELS[input or 0] end

-- `GET /api/v1` to { on, mode, input, intensity }:
-- - on is `execution.syncActive`;
-- - mode is `execution.mode` while it is a sync mode, else `execution.lastSyncMode`: the mode
--   the box syncs in when started (passthrough and powersave are not sync modes);
-- - input is the number of `execution.hdmiSource` ("input2" -> 2);
-- - intensity is that mode's own (`execution.video.intensity`, ...).
-- A value of an unexpected shape is left out (nil). Fails only without an `execution` object.
function M.values(state)
  local execution = type(state) == "table" and state.execution
  if type(execution) ~= "table" then return nil, "no execution object" end
  local function sync_mode(value)
    return index_of(M.MODES, value) and value or nil
  end
  local values = {}
  if type(execution.syncActive) == "boolean" then values.on = execution.syncActive end
  values.mode = sync_mode(execution.mode) or sync_mode(execution.lastSyncMode)
  local source = type(execution.hdmiSource) == "string" and execution.hdmiSource:match("^input(%d)$")
  local input = source and tonumber(source)
  if input and input >= 1 and input <= 4 then values.input = input end
  local settings = values.mode and execution[values.mode]
  if type(settings) == "table" and index_of(M.INTENSITIES, settings.intensity) then
    values.intensity = settings.intensity
  end
  return values
end

-- The `PUT /api/v1/execution` body for a command, given the current values, or nil and why.
-- - on / off: `syncActive`; on also wakes the box from powersave;
-- - mode: `mode`, which also starts the sync in it;
-- - input: `hdmiSource`;
-- - intensity: top-level `intensity` applies to the current mode while syncing only; otherwise
--   it goes under the mode the box would sync in, without starting the sync.
function M.command(kind, arg, current)
  current = current or {}
  if kind == "on" then return { syncActive = true } end
  if kind == "off" then return { syncActive = false } end
  if kind == "mode" then
    local mode = api_value(M.MODES, M.MODE_LABELS, arg)
    if not mode then return nil, "unknown sync mode " .. tostring(arg) end
    return { mode = mode }
  end
  if kind == "input" then
    local input = index_of(M.INPUT_LABELS, arg)
    if not input then return nil, "unknown HDMI input " .. tostring(arg) end
    return { hdmiSource = "input" .. input }
  end
  if kind == "intensity" then
    local intensity = api_value(M.INTENSITIES, M.INTENSITY_LABELS, arg)
    if not intensity then return nil, "unknown intensity " .. tostring(arg) end
    if current.on or not current.mode then return { intensity = intensity } end
    return { [current.mode] = { intensity = intensity } }
  end
  return nil, "unknown command " .. tostring(kind)
end

-- The box's error message, for logs.
function M.message(body)
  if type(body) == "table" and type(body.message) == "string" then return body.message end
  return "no message"
end

-- During pairing, the box's answer until its button is held: "invalid state", code 16, which
-- some firmwares send as 503 and others as a 4xx.
function M.awaits_button(status, body)
  if status == 503 then return true end
  if type(status) ~= "number" or status < 400 or status >= 500 then return false end
  if type(body) == "table" and body.code == M.INVALID_STATE then return true end
  local message = M.message(body):lower()
  return message:find("invalid state", 1, true) ~= nil or message:find("button", 1, true) ~= nil
end

-- After a poll: the new count of consecutive failures and what to do, given the outcome:
-- - "ok": online;
-- - "unauthorized": the box answers but refuses the token, so it needs pairing again;
-- - "busy": another request was in flight; nothing changes;
-- - anything else: one more failure, offline from the OFFLINE_AFTER-th in a row.
function M.after_poll(failures, outcome)
  failures = failures or 0
  if outcome == "ok" then return 0, "online" end
  if outcome == "unauthorized" then return 0, "unpaired" end
  if outcome == "busy" then return failures, nil end
  failures = failures + 1
  if failures >= M.OFFLINE_AFTER then return failures, "offline" end
  return failures, nil
end

-- The value a command targets, which the app waits to see again even when it did not change.
M.COMMAND_KEYS = { on = "on", off = "on", mode = "mode", input = "input", intensity = "intensity" }

-- What changed since the last emitted values, as { key, value, forced }: `force` (a key) is
-- listed even when unchanged, so the app sees the answer to a command the box ignored.
function M.changes(values, emitted, force)
  emitted = emitted or {}
  local changed = {}
  for _, key in ipairs({ "on", "mode", "input", "intensity" }) do
    if values[key] ~= nil and (key == force or values[key] ~= emitted[key]) then
      changed[#changed + 1] = { key, values[key], key == force }
    end
  end
  return changed
end

return M
