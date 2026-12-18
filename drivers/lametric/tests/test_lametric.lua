local h = require "helpers"
local json = require "dkjson"
local lametric = require "lametric"

local function fixture(name)
  local file = assert(io.open("tests/fixtures/" .. name, "r"))
  local text = file:read("a")
  file:close()
  return assert(json.decode(text))
end

local CURRENT = { volume = 30, volume_min = 0, volume_max = 100, brightness_min = 2, brightness_max = 100 }

return {
  { "the device answer of an LM 37X8", function()
    h.eq(lametric.values(fixture("device.json")), {
      volume = 30, volume_min = 0, volume_max = 100,
      brightness = 100, brightness_min = 2, brightness_max = 100, brightness_mode = "auto",
      screensaver = true,
    }, "values")
  end },

  { "only what the clock reports is read", function()
    h.eq(lametric.values({ audio = { volume = 12 } }), { volume = 12 }, "audio only")
    h.eq(lametric.values({ display = { brightness_mode = "semi" } }), nil, "unknown mode ignored")
    local values, err = lametric.values({ id = "1" })
    h.eq(values, nil, "nothing")
    h.eq(err, "no audio or display in the answer", "error")
    h.eq(lametric.values("x"), nil, "not an object")
  end },

  { "basic authorization with the dev user", function()
    h.eq(lametric.authorization("key"), "Basic ZGV2OmtleQ==", "two padding")
    h.eq(lametric.authorization("k"), "Basic ZGV2Oms=", "one padding")
    h.eq(lametric.authorization("ke1"), "Basic ZGV2OmtlMQ==", "dev:ke1")
    h.eq(lametric.authorization("ab"), "Basic ZGV2OmFi", "no padding")
  end },

  { "brightness sets manual mode, within the clock's limit", function()
    local method, path, body = lametric.set_brightness(40, CURRENT)
    h.eq({ method, path, body }, { "PUT", "/api/v2/device/display", { brightness = 40, brightness_mode = "manual" } }, "40")
    h.eq(select(3, lametric.set_brightness(0, CURRENT)).brightness, 2, "clamped to the minimum")
    h.eq(select(3, lametric.set_brightness(120, CURRENT)).brightness, 100, "clamped to the maximum")
    h.eq(select(3, lametric.set_brightness(33.6, nil)).brightness, 34, "rounded, default range")
    h.eq(lametric.set_brightness("x"), nil, "not a number")
  end },

  { "brightness mode from the app's labels", function()
    h.eq({ lametric.set_brightness_mode("Auto") }, { "PUT", "/api/v2/device/display", { brightness_mode = "auto" } }, "Auto")
    h.eq(select(3, lametric.set_brightness_mode("manual")).brightness_mode, "manual", "api value")
    h.eq(lametric.set_brightness_mode("Night"), nil, "unknown")
    h.eq(lametric.brightness_mode_label("auto"), "Auto", "label")
  end },

  { "screensaver", function()
    h.eq({ lametric.set_screensaver(false) }, { "PUT", "/api/v2/device/display", { screensaver = { enabled = false } } }, "off")
    h.eq(select(3, lametric.set_screensaver(true)).screensaver.enabled, true, "on")
  end },

  { "volume, set and stepped", function()
    h.eq({ lametric.set_volume(55, CURRENT) }, { "PUT", "/api/v2/device/audio", { volume = 55 } }, "set")
    h.eq(select(3, lametric.set_volume(-3, CURRENT)).volume, 0, "clamped")
    h.eq(select(3, lametric.step_volume(5, CURRENT)).volume, 35, "up")
    h.eq(select(3, lametric.step_volume(-5, { volume = 2 })).volume, 0, "down to 0")
    local method, err = lametric.step_volume(5, {})
    h.eq(method, nil, "unknown volume")
    h.eq(err, "the volume is not known yet", "error")
  end },

  { "apps", function()
    h.eq({ lametric.switch_app("next") }, { "PUT", "/api/v2/device/apps/next" }, "next")
    h.eq(select(2, lametric.switch_app("prev")), "/api/v2/device/apps/prev", "prev")
    h.eq(lametric.switch_app("first"), nil, "unknown")
  end },

  { "a notification with the defaults: no sound", function()
    local method, path, body = lametric.notification("  Porte ouverte  ")
    h.eq({ method, path }, { "POST", "/api/v2/device/notifications" }, "request")
    h.eq(body, { priority = "info", icon_type = "none", model = { cycles = 1, frames = { { text = "Porte ouverte" } } } }, "body")
  end },

  { "a notification with icon, sound, priority and cycles", function()
    local _, _, body = lametric.notification("Lave-linge terminé", {
      icon = " i2867 ", sound = "positive1", priority = "warning", cycles = 2,
    })
    h.eq(body, {
      priority = "warning", icon_type = "none",
      model = { cycles = 2, frames = { { text = "Lave-linge terminé", icon = "i2867" } },
        sound = { category = "notifications", id = "positive1", ["repeat"] = 1 } },
    }, "body")
    h.eq(select(3, lametric.notification("x", { sound = "alarm3" })).model.sound.category, "alarms", "alarm category")
    h.eq(select(3, lametric.notification("x", { sound = "knock_knock" })).model.sound.id, "knock-knock", "preference key")
    h.eq(select(3, lametric.notification("x", { priority = "urgent", cycles = 0 })).priority, "info", "unknown priority")
    h.eq(select(3, lametric.notification("x", { cycles = 0 })).model.cycles, 1, "at least one cycle")
    h.eq(select(3, lametric.notification("x", { sound = "none", icon = "" })).model, { cycles = 1, frames = { { text = "x" } } }, "none")
  end },

  { "an emoji becomes the frame's icon and leaves the text", function()
    local frame = select(3, lametric.notification("Test \u{2764}\u{FE0F}")).model.frames[1]
    h.eq(frame, { text = "Test", icon = "a230" }, "heart with selector")
    frame = select(3, lametric.notification("\u{1F6AA} Porte \u{1F525} ouverte", { icon = "i2867" })).model.frames[1]
    h.eq(frame, { text = "Porte ouverte", icon = "a9766" }, "first emoji wins over the preference")
    frame = select(3, lametric.notification("Salut \u{1F44B}\u{1F3FD} \u{1F984}")).model.frames[1]
    h.eq(frame, { text = "Salut", icon = "i109" }, "skin tone and unmapped emoji dropped")
    frame = select(3, lametric.notification("Caf\u{E9} \u{2192} pr\u{EA}t")).model.frames[1]
    h.eq(frame, { text = "Caf\u{E9} \u{2192} pr\u{EA}t" }, "accents and arrows kept")
    frame = select(3, lametric.notification("\u{2764}\u{FE0F}")).model.frames[1]
    h.eq(frame, { text = "", icon = "a230" }, "emoji only")
    h.eq(select(3, lametric.notification("bad \xff\u{1F525}")).model.frames[1], { text = "bad \xff\u{1F525}" }, "invalid UTF-8 untouched")
    h.eq(select(3, lametric.notification("a  b")).model.frames[1], { text = "a  b" }, "spaces kept without emoji")
    h.eq(select(3, lametric.notification("\u{1F984} \u{1F525}")).model.frames[1], { text = "", icon = "a7756" }, "first emoji with an icon")
  end },

  { "an icon id in brackets wins over emoji and preference", function()
    local frame = select(3, lametric.notification("[a2867] Bonne ann\u{E9}e \u{1F384}", { icon = "i1" })).model.frames[1]
    h.eq(frame, { text = "Bonne ann\u{E9}e", icon = "a2867" }, "bracketed id")
    h.eq(select(3, lametric.notification("[i94]")).model.frames[1], { text = "", icon = "i94" }, "id only")
    h.eq(select(3, lametric.notification("[x12] ok")).model.frames[1], { text = "[x12] ok" }, "not an id")
    h.eq({ lametric.notification("  ", { icon = "i94" }) }, { nil, "the notification text is empty" }, "preference alone is not enough")
  end },

  { "every emoji maps to a catalog id", function()
    for cp, id in pairs(require "icons") do
      h.eq(math.type(cp) == "integer" and type(id) == "string" and id:match("^[ai]%d+$") ~= nil, true, string.format("U+%X", cp))
    end
  end },

  { "a notification refuses no text and unknown sounds", function()
    h.eq({ lametric.notification("   ") }, { nil, "the notification text is empty" }, "empty")
    h.eq({ lametric.notification(nil) }, { nil, "the notification has no text" }, "nil")
    h.eq({ lametric.notification("x", { sound = "boom" }) }, { nil, "unknown sound boom" }, "unknown sound")
  end },

  { "long text is cut at a character boundary", function()
    local text = string.rep("a", lametric.MAX_TEXT - 1) .. "é"
    local body = select(3, lametric.notification(text))
    h.eq(#body.model.frames[1].text, lametric.MAX_TEXT - 1, "the split é is dropped")
    body = select(3, lametric.notification(string.rep("b", lametric.MAX_TEXT + 10)))
    h.eq(#body.model.frames[1].text, lametric.MAX_TEXT, "ASCII cut")
  end },

  { "after a poll", function()
    h.eq({ lametric.after_poll(2, "ok") }, { 0, "online" }, "ok")
    h.eq({ lametric.after_poll(0, "unauthorized") }, { 0, "offline" }, "wrong key: offline at once")
    h.eq({ lametric.after_poll(1, "mismatch") }, { 1, "offline" }, "another clock: offline at once")
    h.eq({ lametric.after_poll(1, "busy") }, { 1, nil }, "busy")
    h.eq({ lametric.after_poll(0, "failed") }, { 1, nil }, "one failure")
    h.eq({ lametric.after_poll(2, "failed") }, { 3, "offline" }, "third failure")
  end },

  { "changes", function()
    local values = { volume = 30, brightness = 100, brightness_mode = "auto", screensaver = true, volume_min = 0 }
    h.eq(#lametric.changes(values, nil), 4, "all at first")
    h.eq(lametric.changes(values, values), {}, "nothing changed")
    h.eq(lametric.changes(values, values, "volume"), { { "volume", 30, true } }, "forced")
    h.eq(lametric.changes({ volume = 31, screensaver = false }, values),
      { { "volume", 31, false }, { "screensaver", false, false } }, "two changed")
  end },

  { "error messages", function()
    h.eq(lametric.message({ errors = { { message = "Bad key" } } }), "Bad key", "errors")
    h.eq(lametric.message(nil), "no message", "none")
  end },
}
