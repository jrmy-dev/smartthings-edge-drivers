local h = require "helpers"
local json = require "dkjson"
local syncbox = require "syncbox"

local function fixture(name)
  local file = assert(io.open("tests/fixtures/" .. name, "r"))
  local text = file:read("a")
  file:close()
  return assert(json.decode(text))
end

local function state(execution) return { execution = execution } end

return {
  { "a syncing box", function()
    h.eq(syncbox.values(fixture("state-syncing.json")),
      { on = true, mode = "video", input = 2, intensity = "high" }, "values")
  end },

  { "a box in powersave reads its last mode and that mode's intensity", function()
    h.eq(syncbox.values(fixture("state-powersave.json")),
      { on = false, mode = "music", input = 1, intensity = "subtle" }, "values")
  end },

  { "passthrough reads the last sync mode", function()
    h.eq(syncbox.values(state({ mode = "passthrough", syncActive = false, hdmiSource = "input4",
      lastSyncMode = "game", game = { intensity = "intense" } })),
      { on = false, mode = "game", input = 4, intensity = "intense" }, "values")
  end },

  { "unexpected values are left out", function()
    h.eq(syncbox.values(state({ mode = "ambient", syncActive = "yes", hdmiSource = "input9",
      lastSyncMode = "-- UNKNOWN --" })), {}, "all unknown")
    h.eq(syncbox.values(state({ mode = "video", syncActive = true, hdmiSource = "hdmi1",
      video = { intensity = "maximal" } })), { on = true, mode = "video" }, "bad input and intensity")
    h.eq(syncbox.values(state({ mode = "video", hdmiSource = "input0", video = "high" })),
      { mode = "video" }, "input 0, intensity not an object")
  end },

  { "no execution object is an error", function()
    for _, bad in ipairs({ { device = {} }, { execution = 3 }, "text", nil }) do
      local values, err = syncbox.values(bad)
      h.eq(values, nil, "values of " .. tostring(bad))
      h.eq(err, "no execution object", "error")
    end
  end },

  { "on, off, mode and input bodies", function()
    h.eq(syncbox.command("on"), { syncActive = true }, "on")
    h.eq(syncbox.command("off"), { syncActive = false }, "off")
    h.eq(syncbox.command("mode", "Music"), { mode = "music" }, "label")
    h.eq(syncbox.command("mode", "game"), { mode = "game" }, "API value")
    h.eq(syncbox.command("input", "HDMI 3"), { hdmiSource = "input3" }, "input")
  end },

  { "intensity goes top-level while syncing, under the mode otherwise", function()
    h.eq(syncbox.command("intensity", "High", { on = true, mode = "video" }),
      { intensity = "high" }, "syncing")
    h.eq(syncbox.command("intensity", "subtle", { on = false, mode = "music" }),
      { music = { intensity = "subtle" } }, "not syncing")
    h.eq(syncbox.command("intensity", "Intense", {}), { intensity = "intense" }, "state unknown")
    h.eq(syncbox.command("intensity", "Intense"), { intensity = "intense" }, "no state")
  end },

  { "unknown arguments are refused", function()
    for _, case in ipairs({ { "mode", "ambient" }, { "mode", nil }, { "input", "HDMI 5" },
      { "input", "input1" }, { "intensity", "maximal" }, { "brightness", 3 } }) do
      local body, err = syncbox.command(case[1], case[2], {})
      h.eq(body, nil, case[1] .. " " .. tostring(case[2]))
      h.truthy(err, "error for " .. case[1])
    end
  end },

  { "labels map both ways", function()
    for i, mode in ipairs(syncbox.MODES) do
      h.eq(syncbox.command("mode", syncbox.mode_label(mode)), { mode = mode }, "mode " .. i)
    end
    for i, intensity in ipairs(syncbox.INTENSITIES) do
      h.eq(syncbox.command("intensity", syncbox.intensity_label(intensity), { on = true }),
        { intensity = intensity }, "intensity " .. i)
    end
    for input = 1, 4 do
      h.eq(syncbox.command("input", syncbox.input_label(input)), { hdmiSource = "input" .. input }, "input")
    end
    h.eq(syncbox.mode_label("passthrough"), nil, "no label")
    h.eq(syncbox.input_label(nil), nil, "no input")
  end },

  { "the button is not held yet", function()
    h.eq(syncbox.awaits_button(503, nil), true, "503")
    h.eq(syncbox.awaits_button(400, { code = 16, message = "Invalid state" }), true, "code 16")
    h.eq(syncbox.awaits_button(403, { message = "Press the button first" }), true, "message")
    h.eq(syncbox.awaits_button(400, { code = 2, message = "Invalid JSON" }), false, "other 4xx")
    h.eq(syncbox.awaits_button(500, { code = 16 }), false, "500")
    h.eq(syncbox.awaits_button(401, nil), false, "401 without body")
    h.eq(syncbox.awaits_button(200, nil), false, "200")
  end },

  { "poll outcomes: offline from the third failure, 401 needs pairing", function()
    h.eq({ syncbox.after_poll(2, "ok") }, { 0, "online" }, "ok")
    h.eq({ syncbox.after_poll(nil, "failed") }, { 1 }, "first failure")
    h.eq({ syncbox.after_poll(1, "invalid") }, { 2 }, "second failure")
    h.eq({ syncbox.after_poll(2, "failed") }, { 3, "offline" }, "third failure")
    h.eq({ syncbox.after_poll(5, "failed") }, { 6, "offline" }, "still offline")
    h.eq({ syncbox.after_poll(2, "busy") }, { 2 }, "busy changes nothing")
    h.eq({ syncbox.after_poll(2, "unauthorized") }, { 0, "unpaired" }, "401")
  end },

  { "changes: only what changed, plus the key a command targeted", function()
    local values = { on = true, mode = "video", input = 2, intensity = "high" }
    h.eq(syncbox.changes(values, nil), { { "on", true, false }, { "mode", "video", false },
      { "input", 2, false }, { "intensity", "high", false } }, "first")
    h.eq(syncbox.changes(values, values), {}, "same")
    h.eq(syncbox.changes({ on = false, mode = "video", input = 2, intensity = "high" }, values),
      { { "on", false, false } }, "switch only")
    h.eq(syncbox.changes(values, values, "input"), { { "input", 2, true } }, "ignored command")
    h.eq(syncbox.changes({ on = true, mode = "music", input = 2, intensity = "high" }, values, "mode"),
      { { "mode", "music", true } }, "command applied")
    h.eq(syncbox.changes({ mode = "music" }, values), { { "mode", "music", false } }, "unknowns skipped")
  end },

  { "every command targets a key", function()
    h.eq(syncbox.COMMAND_KEYS, { on = "on", off = "on", mode = "mode", input = "input",
      intensity = "intensity" }, "keys")
  end },
}
