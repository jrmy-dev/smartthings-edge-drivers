local govee = require "govee"
local scenes = require "scenes"
local h = require "helpers"

local tests = {}
local function test(name, fn) tests[#tests + 1] = { name, fn } end

local RED = { r = 255, g = 0, b = 0 }

test("commands_match_the_lan_api", function()
  h.eq(govee.turn(true), { msg = { cmd = "turn", data = { value = 1 } } }, "turn on")
  h.eq(govee.turn(false), { msg = { cmd = "turn", data = { value = 0 } } }, "turn off")
  h.eq(govee.brightness(0).msg.data.value, 1, "brightness floor")
  h.eq(govee.brightness(150).msg.data.value, 100, "brightness ceiling")
  h.eq(govee.colorwc_rgb(RED),
    { msg = { cmd = "colorwc", data = { color = RED, colorTemInKelvin = 0 } } }, "colorwc rgb")
  local warm = govee.colorwc_kelvin(9000).msg.data
  h.eq(warm.colorTemInKelvin, 6500, "kelvin ceiling")
  h.eq(warm.color, { r = 0, g = 0, b = 0 }, "kelvin colour")
  h.eq(govee.colorwc_kelvin(1000).msg.data.colorTemInKelvin, 2700, "kelvin floor")
  h.eq(govee.pt_real({ "a", "b" }), { msg = { cmd = "ptReal", data = { command = { "a", "b" } } } }, "ptReal")
end)

test("restore_defaults_to_warm_white", function()
  h.eq(govee.restore_command(nil), govee.colorwc_kelvin(2700), "no last value")
  h.eq(govee.restore_command({ rgb = { r = 1, g = 2, b = 3 } }), govee.colorwc_rgb({ r = 1, g = 2, b = 3 }), "last rgb")
  h.eq(govee.restore_command({ kelvin = 4000 }), govee.colorwc_kelvin(4000), "last kelvin")
end)

test("scene_commands_turn_on_first", function()
  local packets = scenes.packets["Classic Christmas"]
  h.eq(govee.scene_commands("Classic Christmas", scenes, false),
    { govee.turn(true), govee.pt_real(packets) }, "lights off")
  h.eq(govee.scene_commands("Classic Christmas", scenes, true), { govee.pt_real(packets) }, "lights on")
  h.eq(govee.scene_commands("None", scenes, true), nil, "None")
  h.eq(govee.scene_commands("Nope", scenes, false), nil, "unknown")
  h.eq(govee.scene_commands("Ribbon B", scenes, false), nil, "hidden mapped scene")
end)

test("every_turn_on_sent_sets_turned_on", function()
  h.eq(govee.sends_turn_on({ govee.turn(true), govee.pt_real({ "x" }) }), true, "scene from off")
  h.eq(govee.sends_turn_on({ govee.pt_real({ "x" }) }), false, "scene while on")
  h.eq(govee.sends_turn_on({ govee.turn(false) }), false, "turn off")
  h.eq(govee.sends_turn_on({ govee.turn(true) }), true, "plain on")
  h.eq(govee.sends_turn_on(nil), false, "no commands")
end)

test("modes_end_with_none", function()
  local modes = govee.modes(scenes.labels)
  h.eq(#modes, #scenes.labels + 1, "count")
  h.eq(modes[1], scenes.labels[1], "first")
  h.eq(modes[#modes], "None", "last")
  h.eq(#scenes.labels, 11, "input untouched")
end)

test("labels_map_back_to_keys", function()
  -- Shipped labels are the catalogue names; a build may give scenes other labels.
  local relabeled = { names = { "Candy Cane" }, labels = { "Sucre d'orge" }, packets = { ["Candy Cane"] = { "x" } } }
  h.eq(govee.scene_key(relabeled, "Sucre d'orge"), "Candy Cane", "label")
  h.eq(govee.scene_key(relabeled, "Candy Cane"), "Candy Cane", "key still accepted")
  h.eq(govee.scene_label(relabeled, "Candy Cane"), "Sucre d'orge", "key to label")
  h.eq(govee.scene_key(scenes, "Nope"), nil, "unknown")
  h.eq(govee.scene_key(scenes, "Ribbon B"), nil, "hidden mapped key from an old routine")
  h.eq(govee.scene_label(scenes, "None"), "None", "none")
  for i, key in ipairs(scenes.names) do h.eq(govee.scene_key(scenes, scenes.labels[i]), key, key) end
end)

test("reads_relay_status", function()
  local v = govee.status_values({ on = true, brightness = 50, color = RED, color_temp_k = 0 })
  h.eq(v, { on = true, level = 50, rgb = RED }, "values")
  h.eq(v.kelvin, nil, "no kelvin")
end)

test("status_in_temperature_mode_ignores_color", function()
  local v = govee.status_values({ on = true, brightness = 50, color = { r = 255, g = 180, b = 120 }, color_temp_k = 4000 })
  h.eq(v.kelvin, 4000, "kelvin")
  h.eq(v.rgb, nil, "rgb")
end)

test("odd_status_values_are_not_emitted", function()
  local base = { on = true, brightness = 50, color = RED, color_temp_k = 0 }
  local function with(field, value)
    local copy = {}
    for k, v in pairs(base) do copy[k] = v end
    copy[field] = value
    return govee.status_values(copy)
  end
  h.eq(with("brightness", 0).level, nil, "brightness 0")
  h.eq(with("brightness", 101).level, nil, "brightness 101")
  h.eq(with("brightness", 0).rgb, RED, "rgb kept")
  for _, k in ipairs({ 1000, 9000 }) do
    local v = with("color_temp_k", k)
    h.eq(v.kelvin, nil, "kelvin " .. k)
    h.eq(v.rgb, nil, "rgb with kelvin " .. k)
    h.eq(v.level, 50, "level kept with kelvin " .. k)
  end
  local v = with("on", "yes")
  h.eq(v.on, nil, "on = yes")
  h.eq(v.level, 50, "level kept")
  h.eq(with("color", { r = 300, g = 0, b = 0 }).rgb, nil, "colour out of range")
  h.eq(with("color", { r = 1, g = 2 }).rgb, nil, "colour incomplete")
  h.eq(with("color", { r = 1.5, g = 2, b = 3 }).rgb, nil, "colour not an integer")
end)

test("color_conversion_round_trips", function()
  h.eq(govee.hs_to_rgb(0, 100), RED, "red")
  h.eq(govee.hs_to_rgb(50, 100), { r = 0, g = 255, b = 255 }, "cyan")
  h.eq(govee.hs_to_rgb(0, 0), { r = 255, g = 255, b = 255 }, "white")
  local hue, sat = govee.rgb_to_hs({ r = 0, g = 0, b = 255 })
  h.eq({ hue, sat }, { 67, 100 }, "blue")
  h.eq(govee.rgb_to_hs({ r = 0, g = 0, b = 0 }), nil, "black")
  for set_hue = 0, 100 do
    for set_sat = 0, 100 do
      local back_hue, back_sat = govee.rgb_to_hs(govee.hs_to_rgb(set_hue, set_sat))
      local what = string.format("hue %d sat %d -> %s %s", set_hue, set_sat, tostring(back_hue), tostring(back_sat))
      if set_sat >= 4 then
        h.truthy(govee.is_echo({ hue = back_hue, sat = back_sat }, { hue = set_hue, sat = set_sat }), what)
      else
        h.truthy(math.abs(back_sat - set_sat) <= 1, what)
      end
    end
  end
end)

test("hue_echo_wraps_at_100", function()
  local set = { hue = 0, sat = 100 }
  h.eq(govee.is_echo({ hue = 100, sat = 100 }, set), true, "hue 100")
  h.eq(govee.is_echo({ hue = 99, sat = 100 }, set), true, "hue 99")
  h.eq(govee.is_echo({ hue = 2, sat = 100 }, set), false, "hue 2")
  h.eq(govee.is_echo({ hue = 0, sat = 98 }, set), false, "sat 98")
end)

test("to_emit_sends_changes_only", function()
  local values = { on = true, level = 50, rgb = RED }
  local emitted = {}
  h.eq(govee.to_emit(values, emitted, nil), {
    { "switch", "on" }, { "level", 50 }, { "hue", 0 }, { "saturation", 100 },
  }, "first status")
  h.eq(govee.to_emit(values, emitted, nil), {}, "same status")
  local near_red = { on = true, level = 50, rgb = { r = 255, g = 15, b = 0 } } -- hue 1, sat 100
  local echo_emitted = { switch = "on", level = 50, hue = 0, saturation = 100 }
  h.eq(govee.to_emit(near_red, echo_emitted, { hue = 0, sat = 100 }), {}, "echo of the colour just set")
  h.eq(echo_emitted.hue, 0, "echo keeps the set hue")
  local no_set = { switch = "on", level = 50, hue = 0, saturation = 100 }
  h.eq(govee.to_emit(near_red, no_set, nil), { { "hue", 1 } }, "same reading without a set colour")
  h.eq(govee.to_emit({ on = false, level = 50, rgb = RED }, emitted, nil), { { "switch", "off" } }, "switch only")
  local hue4000, sat4000 = govee.kelvin_to_hs(4000)
  h.eq(govee.to_emit({ on = false, level = 50, kelvin = 4000 }, emitted, nil),
    { { "hue", hue4000 }, { "saturation", sat4000 }, { "kelvin", 4000 } }, "temperature shows its white")
  h.eq(govee.to_emit({ on = false, level = 50, kelvin = 4000 }, emitted, nil), {}, "same temperature")
  h.eq(govee.to_emit({}, {}, nil), {}, "empty status")
end)

test("kelvin_to_hs_gives_the_white", function()
  h.eq({ govee.kelvin_to_hs(2700) }, { 8, 66 }, "2700 K: warm orange")
  local hue, sat = govee.kelvin_to_hs(6500)
  h.truthy(sat <= 10, "6500 K near white, sat " .. sat)
  h.eq(hue, 13, "6500 K hue")
  h.eq({ govee.kelvin_to_hs(4000) }, { 7, 35 }, "4000 K")
end)

test("mode_switch_re_emits_the_same_kelvin", function()
  local emitted = {}
  local hue, sat = govee.kelvin_to_hs(4000)
  local white = { { "hue", hue }, { "saturation", sat }, { "kelvin", 4000 } }
  h.eq(govee.to_emit({ kelvin = 4000 }, emitted, nil), white, "first kelvin")
  govee.to_emit({ rgb = RED }, emitted, nil)
  h.eq(govee.to_emit({ kelvin = 4000 }, emitted, nil), white, "kelvin after a colour")
  h.eq(govee.to_emit({ rgb = RED }, emitted, nil), { { "hue", 0 }, { "saturation", 100 } }, "colour after a temperature")
end)

test("near_white_echo_ignores_the_hue", function()
  h.eq(govee.is_echo({ hue = 50, sat = 2 }, { hue = 0, sat = 3 }), true, "low saturation")
  h.eq(govee.is_echo({ hue = 50, sat = 10 }, { hue = 0, sat = 10 }), false, "saturated")
end)

test("outside_power_on_clears_the_scene", function()
  h.eq(govee.mode_after_status("Candy Cane", false, true, false), "None", "outside power on")
  h.eq(govee.mode_after_status("Candy Cane", false, true, true), "Candy Cane", "driver turned it on")
  h.eq(govee.mode_after_status("Candy Cane", true, false, false), "Candy Cane", "power off")
  h.eq(govee.mode_after_status("Candy Cane", true, true, false), "Candy Cane", "stays on")
  h.eq(govee.mode_after_status("Candy Cane", nil, true, false), "Candy Cane", "first status after a start")
end)

test("outcomes_follow_the_status_code", function()
  h.eq(govee.outcome(200), "ok", "200")
  h.eq(govee.outcome(504), "no_answer", "504")
  h.eq(govee.outcome(404), "unknown_device", "404")
  for _, code in ipairs({ 401, 500, 503 }) do h.eq(govee.outcome(code), "unreachable", tostring(code)) end
  h.eq(govee.outcome(nil), "unreachable", "nil")
end)

test("routine_no_answers_go_offline_after_90_s", function()
  local missed, online = govee.after_status(nil, "no_answer", true, 1000)
  h.eq({ missed, online }, { { count = 1, since = 1000 }, nil }, "first")
  missed, online = govee.after_status(missed, "no_answer", true, 1030)
  missed, online = govee.after_status(missed, "no_answer", true, 1060)
  h.eq({ missed, online }, { { count = 3, since = 1000 }, nil }, "three within 60 s")
  missed, online = govee.after_status(missed, "no_answer", true, 1090)
  h.eq({ missed, online }, { { count = 4, since = 1000 }, false }, "a streak of 90 s")
  missed, online = govee.after_status(missed, "ok", true, 1120)
  h.eq({ missed, online }, { nil, true }, "answer")
  missed = nil
  for _, t in ipairs({ 0, 40, 95 }) do missed, online = govee.after_status(missed, "no_answer", true, t) end
  h.eq(online, false, "three spanning 95 s")
end)

test("after_command_no_answers_do_not_count", function()
  local missed, online
  for t = 0, 200, 1 do missed, online = govee.after_status(missed, "no_answer", false, t) end
  h.eq({ missed, online }, { nil, nil }, "busy lights after commands")
  missed = govee.after_status(nil, "no_answer", true, 0)
  missed, online = govee.after_status(missed, "no_answer", false, 50)
  h.eq({ missed, online }, { { count = 1, since = 0 }, nil }, "kept, not counted")
  missed, online = govee.after_status(missed, "ok", false, 51)
  h.eq({ missed, online }, { nil, true }, "an answer after a command still resets")
end)

test("relay_outage_keeps_the_device_online", function()
  local streak = { count = 2, since = 0 }
  local missed, online = govee.after_status(streak, "unreachable", true, 60)
  h.eq({ missed, online }, { nil, nil }, "unreachable breaks the 504 streak")
  missed, online = govee.after_status(streak, "unknown_device", true, 60)
  h.eq({ missed, online }, { nil, nil }, "unknown device breaks the 504 streak")
  missed = nil
  for i, result in ipairs({ "no_answer", "no_answer", "unreachable", "no_answer", "no_answer", "no_answer" }) do
    missed, online = govee.after_status(missed, result, true, i * 30)
  end
  h.eq({ missed and missed.count, online }, { 3, nil }, "504s around an outage are not consecutive")
  local down, message = govee.reachability(false, "unreachable")
  h.eq({ down, message }, { true, "state relay unreachable" }, "first failure")
  down, message = govee.reachability(true, "unreachable")
  h.eq({ down, message }, { true, nil }, "further failure")
  down, message = govee.reachability(true, "no_answer")
  h.eq({ down, message }, { false, "state relay reachable again" }, "back")
  down, message = govee.reachability(false, "ok")
  h.eq({ down, message }, { false, nil }, "healthy")
end)

test("adopts_the_h80c4_or_the_one_at_ip_address", function()
  local list = {
    { device = "AA", sku = "H6199", ip = "192.168.1.9", last_seen = 1 },
    { device = "BB", sku = "H80C4", ip = "192.168.1.12", last_seen = 1 },
    { device = "CC", sku = "H80C4", ip = "192.168.1.13", last_seen = 1 },
  }
  h.eq(govee.pick_device(list, { "H80C4" }, nil), { device = "BB", sku = "H80C4", ip = "192.168.1.12" }, "by sku")
  h.eq(govee.pick_device(list, { "H80C4" }, "192.168.1.13").device, "CC", "by ip")
  h.eq(govee.pick_device(list, { "H80C4" }, "192.168.1.9").device, "AA", "ip names the lights")
  h.eq(govee.pick_device(list, { "H80C4" }, "192.168.1.99"), nil, "ip not in the list")
  h.eq(govee.pick_device({}, { "H80C4" }, nil), nil, "empty list")
end)

test("effective_ip_prefers_a_valid_preference", function()
  local ip, warning = govee.effective_ip(" 192.168.1.12 ", "192.168.1.9")
  h.eq({ ip, warning }, { "192.168.1.12", nil }, "valid preference")
  for _, bad in ipairs({ "192.168.1", "192.168.1.300" }) do
    ip, warning = govee.effective_ip(bad, "192.168.1.9")
    h.eq(ip, "192.168.1.9", bad)
    h.truthy(warning and warning:find("ipAddress", 1, true), "warning names ipAddress for " .. bad)
  end
  ip, warning = govee.effective_ip("", nil)
  h.eq({ ip, warning }, { nil, nil }, "nothing")
  ip, warning = govee.effective_ip(nil, "192.168.1.9")
  h.eq({ ip, warning }, { "192.168.1.9", nil }, "relay only")
  ip, warning = govee.effective_ip("192.168.1.12", nil)
  h.eq({ ip, warning }, { "192.168.1.12", nil }, "no relay: the preference alone names the lights")
  h.eq(govee.valid_ipv4("10.0.0.1"), true, "valid")
  h.eq(govee.valid_ipv4("10.0.0.1.2"), false, "five parts")
  h.eq(govee.valid_ipv4("a.b.c.d"), false, "letters")
end)

test("level_commands_switch_off_at_zero_and_on_first", function()
  h.eq(govee.level_commands(0, true), { govee.turn(false) }, "level 0")
  h.eq(govee.level_commands(40, true), { govee.brightness(40) }, "on")
  h.eq(govee.level_commands(40, false), { govee.turn(true), govee.brightness(40) }, "off")
  h.eq(govee.sends_turn_on(govee.level_commands(40, false)), true, "turn on is seen")
end)

test("turned_on_lasts_until_a_status_shows_on", function()
  h.eq(govee.turned_on_after_status(true, false), true, "read before the lights react")
  h.eq(govee.turned_on_after_status(true, true), false, "seen on")
  h.eq(govee.turned_on_after_status(nil, false), false, "never set")
end)

test("hue_and_saturation_complete_from_the_value_just_set", function()
  local set = { hue = 33, sat = 80 }
  h.eq({ govee.complete_hs(nil, 50, set, 10, 20) }, { 33, 50 }, "setSaturation after setHue")
  h.eq({ govee.complete_hs(60, nil, set, 10, 20) }, { 60, 80 }, "setHue after setSaturation")
  h.eq({ govee.complete_hs(nil, 50, nil, 10, 20) }, { 10, 50 }, "shown hue")
  h.eq({ govee.complete_hs(nil, nil, nil, nil, nil) }, { 0, 100 }, "defaults")
end)

test("set_hs_is_forgotten_on_another_reading", function()
  local set = { hue = 0, sat = 100 }
  h.eq(govee.set_hs_after_status({ rgb = { r = 255, g = 3, b = 0 } }, set), set, "echo")
  h.eq(govee.set_hs_after_status({ rgb = { r = 0, g = 0, b = 255 } }, set), nil, "other colour")
  h.eq(govee.set_hs_after_status({ kelvin = 4000 }, set), nil, "temperature")
  h.eq(govee.set_hs_after_status({ on = true }, set), set, "no colour reported")
  h.eq(govee.set_hs_after_status({ rgb = RED }, nil), nil, "nothing set")
end)

test("adoption_follows_relay_ip", function()
  local picked = { device = "AA", sku = "H80C4", ip = "192.168.1.12" }
  h.eq({ govee.adoption("AA", "192.168.1.12", picked) }, { "AA", "192.168.1.12", false }, "unchanged")
  h.eq({ govee.adoption("AA", "192.168.1.7", picked) }, { "AA", "192.168.1.12", true }, "new lease")
  h.eq({ govee.adoption(nil, nil, picked) }, { "AA", "192.168.1.12", true }, "first adoption")
  h.eq({ govee.adoption("AA", "192.168.1.7", { device = "AA" }) }, { "AA", "192.168.1.7", false }, "no ip listed")
end)

test("missing_lights_are_logged_once_per_streak", function()
  local unseen, message = govee.visibility(nil, false)
  h.eq({ unseen, message }, { true, "the state relay does not see the lights" }, "first miss")
  unseen, message = govee.visibility(unseen, false)
  h.eq({ unseen, message }, { true, nil }, "still missing")
  unseen, message = govee.visibility(unseen, true)
  h.eq({ unseen, message }, { false, "the state relay sees the lights again" }, "back")
  unseen, message = govee.visibility(unseen, true)
  h.eq({ unseen, message }, { false, nil }, "seen")
end)

test("listed_but_unknown_to_status_logs_once", function()
  h.eq(govee.seen_by_relay(true, "ok"), true, "listed and answered")
  h.eq(govee.seen_by_relay(true, "no_answer"), true, "listed, lights silent")
  h.eq(govee.seen_by_relay(false, nil), false, "not listed")
  local unseen, lines = nil, 0
  for _ = 1, 3 do
    local message
    unseen, message = govee.visibility(unseen, govee.seen_by_relay(true, "unknown_device"))
    if message then lines = lines + 1 end
  end
  h.eq(lines, 1, "three polls listed + 404")
end)

test("commanded_values_show_what_was_sent", function()
  h.eq(govee.commanded_values({ govee.turn(true), govee.brightness(40) }), { on = true, level = 40 }, "on and level")
  h.eq(govee.commanded_values({ govee.turn(false) }), { on = false }, "off")
  h.eq(govee.commanded_values({ govee.colorwc_rgb(RED) }), { rgb = RED }, "colour")
  h.eq(govee.commanded_values({ govee.colorwc_kelvin(3000) }), { kelvin = 3000 }, "temperature")
  h.eq(govee.commanded_values(govee.scene_commands("Candy Cane", scenes, false)), { on = true }, "scene from off")
  h.eq(govee.commanded_values(nil), {}, "nothing")
end)

test("optimistic_colour_does_not_bounce_on_the_echo", function()
  local emitted = { switch = "on", level = 50 }
  local set = { hue = 33, sat = 40 }
  local shown = govee.to_emit(govee.commanded_values({ govee.colorwc_rgb(govee.hs_to_rgb(33, 40)) }), emitted, set)
  h.eq(shown, { { "hue", 33 }, { "saturation", 40 } }, "the hue and saturation set")
  local echo = govee.status_values({ on = true, brightness = 50, color = govee.hs_to_rgb(33, 40), color_temp_k = 0 })
  h.eq(govee.to_emit(echo, emitted, set), {}, "the next status emits nothing")
  local hue, sat = govee.kelvin_to_hs(3000)
  h.eq(govee.to_emit(govee.commanded_values({ govee.colorwc_kelvin(3000) }), emitted, nil),
    { { "hue", hue }, { "saturation", sat }, { "kelvin", 3000 } }, "temperature with its white")
end)

test("adoption_needs_an_id", function()
  h.eq(govee.is_adopted(nil), false, "nil")
  h.eq(govee.is_adopted(""), false, "empty")
  h.eq(govee.is_adopted("3C:E1:00:00:00:00:00:01"), true, "id")
end)

return tests
