local dyson = require "dyson"
local h = require "helpers"

local tests = {}
local function test(name, fn) tests[#tests + 1] = { name, fn } end

local function model_from(payloads)
  local model = dyson.new_model()
  for _, payload in ipairs(payloads) do dyson.apply(model, payload) end
  return model
end

local function find(payloads, predicate)
  for _, payload in ipairs(payloads) do
    if predicate(payload) then return payload end
  end
  error("no matching fixture message")
end

local function changes(payload, key, from, to)
  local pair = payload.msg == "STATE-CHANGE" and (payload["product-state"] or {})[key]
  return type(pair) == "table" and pair[1] == from and pair[2] == to
end

test("topics, requests and STATE-SET match the recorded shapes", function()
  h.eq(dyson.topics("897", "SERIAL-REDACTED"), {
    current = "897/SERIAL-REDACTED/status/current",
    faults = "897/SERIAL-REDACTED/status/faults",
    command = "897/SERIAL-REDACTED/command",
  }, "topics")
  local log = "log-set-speed-20261103-122421.jsonl"
  local json = require "dkjson"
  local file = assert(io.open(h.FIXTURES .. log, "rb"))
  local sent = {}
  for line in file:read("a"):gmatch("[^\n]+") do
    local entry = json.decode(line)
    if entry.kind == "tx" then sent[#sent + 1] = entry.payload end
  end
  file:close()
  h.eq(dyson.request(dyson.REQUEST_STATE, "2026-11-03T11:24:24Z"), sent[1], "state request")
  h.eq(dyson.request(dyson.REQUEST_SENSORS, "2026-11-03T11:24:24Z"), sent[2], "sensor request")
  h.eq(dyson.request(dyson.REQUEST_FAULTS, "2026-11-03T11:24:24Z"), sent[3], "fault request")
  h.eq(dyson.state_set({ fnsp = "0003" }, "2026-11-03T11:24:25Z"), sent[4], "STATE-SET")
end)

test("every fixture message goes through apply and values", function()
  local kinds = {}
  for _, name in ipairs(h.log_names()) do
    local model = dyson.new_model()
    for _, payload in ipairs(h.log_payloads(name)) do
      local kind = dyson.apply(model, payload)
      kinds[tostring(kind)] = (kinds[tostring(kind)] or 0) + 1
      dyson.values(model)
    end
  end
  h.truthy(kinds.state and kinds.env and kinds.faults and kinds["nil"], "all kinds seen")
end)

test("CURRENT-STATE: on, auto, no percent, filters full", function()
  local model = model_from({ h.fixture_payload("current_state.json") })
  h.eq(dyson.values(model), {
    switch = "on", fan_mode = "auto", air_quality = "unknown",
    hepa_life = 100, carbon_life = 100, hepa_status = "normal", carbon_status = "normal",
  }, "values")
end)

test("a STATE-CHANGE whose pairs are all equal changes nothing", function()
  local model = model_from({ h.fixture_payload("current_state.json") })
  local empty = find(h.log_payloads("log-listen-20261103-121749.jsonl"), function(p)
    if p.msg ~= "STATE-CHANGE" then return false end
    for _, pair in pairs(p["product-state"]) do
      if pair[1] ~= pair[2] then return false end
    end
    return true
  end)
  h.eq(dyson.apply(model, empty), nil, "kind")
  h.eq(dyson.values(model).fan_mode, "auto", "fan mode kept")
end)

test("power off from the device buttons: off, percent kept", function()
  local model = model_from({ h.fixture_payload("current_state.json"), h.fixture_payload("state_change.json") })
  local v = dyson.values(model)
  h.eq({ v.switch, v.fan_mode, v.percent }, { "off", "off", nil }, "values")
end)

test("the button session log replayed in order ends in the state it shows", function()
  local payloads = h.log_payloads("log-listen-20261103-121749.jsonl")
  local model, seen = dyson.new_model(), {}
  for _, payload in ipairs(payloads) do
    dyson.apply(model, payload)
    local v = dyson.values(model)
    seen[#seen + 1] = string.format("%s/%s/%s", v.switch, v.fan_mode, tostring(v.percent))
  end
  -- Night mode was switched on with the buttons and never off again.
  h.eq({ model.product.fpwr, model.product.auto, model.product.fnsp, model.product.nmod },
    { "ON", "ON", "AUTO", "ON" }, "final product state")
  h.eq(seen[#seen], "on/sleep/nil", "final values")
  local joined = table.concat(seen, " ")
  for _, expected in ipairs({ "off/off/nil", "on/low/10", "on/medium/50", "on/high/100", "on/sleep/40" }) do
    h.truthy(joined:find(expected, 1, true), "passes through " .. expected)
  end
end)

test("night mode shows sleep whatever the speed", function()
  local model = model_from(h.log_payloads("log-listen-20261103-122537.jsonl"))
  h.eq(dyson.values(model).fan_mode, "sleep", "night mode with auto")
end)

test("manual speed 0004 without night mode: medium and 40 %", function()
  local payloads = h.log_payloads("log-listen-20261103-123132.jsonl")
  local model = model_from({ h.fixture_payload("current_state.json") })
  -- The recorded change ran with night mode on; turn it off to isolate the speed mapping.
  local change = find(payloads, function(p) return changes(p, "fnsp", "0003", "0004") end)
  change["product-state"].nmod = { "ON", "OFF" }
  h.eq(dyson.apply(model, change), "state", "kind")
  local v = dyson.values(model)
  h.eq({ v.switch, v.fan_mode, v.percent }, { "on", "medium", 40 }, "values")
end)

test("the app session log ends back in auto", function()
  local model = model_from(h.log_payloads("log-listen-20261103-123132.jsonl"))
  local v = dyson.values(model)
  h.eq({ v.switch, v.fan_mode, v.percent }, { "on", "auto", nil }, "values")
end)

test("sensors from the fixture: PM2.5 3, PM10 3, good", function()
  local model = model_from({ h.fixture_payload("environmental_current_sensor_data.json") })
  local v = dyson.values(model)
  h.eq({ v.fine_dust, v.dust, v.air_quality }, { 3, 3, "good" }, "values")
end)

test("sensors fall back to pm25 and pm10", function()
  local model = dyson.new_model()
  h.eq(dyson.apply(model, { msg = "ENVIRONMENTAL-CURRENT-SENSOR-DATA", data = { pm25 = "0012", pm10 = "0020" } }),
    "env", "kind")
  local v = dyson.values(model)
  h.eq({ v.fine_dust, v.dust, v.air_quality }, { 12, 20, "moderate" }, "values")
end)

test("air quality follows the PM2.5 breakpoints", function()
  local cases = {
    { 0, "good" }, { 9, "good" }, { 10, "moderate" }, { 35, "moderate" }, { 36, "slightlyUnhealthy" },
    { 55, "slightlyUnhealthy" }, { 56, "unhealthy" }, { 125, "unhealthy" }, { 126, "veryUnhealthy" },
    { 225, "veryUnhealthy" }, { 226, "hazardous" },
  }
  for _, case in ipairs(cases) do
    local model = dyson.new_model()
    model.env.p25r = string.format("%04d", case[1])
    h.eq(dyson.values(model).air_quality, case[2], "PM2.5 " .. case[1])
  end
  h.eq(dyson.values(dyson.new_model()).air_quality, "unknown", "no reading")
end)

test("filter life and status", function()
  local model = dyson.new_model()
  model.product.hflr, model.product.cflr = "0010", "INV"
  local v = dyson.values(model)
  h.eq({ v.hepa_life, v.hepa_status, v.carbon_life, v.carbon_status }, { 10, "replace", nil, nil }, "low and invalid")
  model.product.hflr = "0011"
  h.eq(dyson.values(model).hepa_status, "normal", "above the threshold")
end)

test("faults are collected", function()
  local model = dyson.new_model()
  h.eq(dyson.apply(model, h.fixture_payload("current_faults.json")), "faults", "kind")
  h.eq(model.faults.fltr, "OK", "filter warning")
end)

test("switch and fan mode commands", function()
  h.eq(dyson.command("on"), { fpwr = "ON" }, "on")
  h.eq(dyson.command("off"), { fpwr = "OFF" }, "off")
  local cases = {
    off = { fpwr = "OFF" },
    auto = { fpwr = "ON", auto = "ON", nmod = "OFF" },
    sleep = { fpwr = "ON", nmod = "ON" },
    low = { fpwr = "ON", auto = "OFF", nmod = "OFF", fnsp = "0003" },
    medium = { fpwr = "ON", auto = "OFF", nmod = "OFF", fnsp = "0006" },
    high = { fpwr = "ON", auto = "OFF", nmod = "OFF", fnsp = "0009" },
  }
  for mode, data in pairs(cases) do
    h.eq(dyson.command("setAirPurifierFanMode", mode), data, mode)
  end
  for _, mode in ipairs({ "quiet", "windFree", "bogus" }) do
    local data, err = dyson.command("setAirPurifierFanMode", mode)
    h.eq(data, nil, mode)
    h.truthy(err, mode .. " error")
  end
end)

test("percent commands", function()
  h.eq(dyson.command("setPercent", 0), { fpwr = "OFF" }, "0")
  h.eq(dyson.command("setPercent", 1), { fpwr = "ON", auto = "OFF", fnsp = "0001" }, "1")
  h.eq(dyson.command("setPercent", 10), { fpwr = "ON", auto = "OFF", fnsp = "0001" }, "10")
  h.eq(dyson.command("setPercent", 41), { fpwr = "ON", auto = "OFF", fnsp = "0005" }, "41")
  h.eq(dyson.command("setPercent", 100), { fpwr = "ON", auto = "OFF", fnsp = "0010" }, "100")
  for _, bad in ipairs({ -1, 101, "50" }) do
    local data, err = dyson.command("setPercent", bad)
    h.eq(data, nil, tostring(bad))
    h.truthy(err, tostring(bad) .. " error")
  end
  h.eq(dyson.command("resetFilter"), nil, "unknown command")
end)

test("significant changes", function()
  h.truthy(dyson.significant("dust", nil, 3), "first dust reading")
  h.eq(dyson.significant("dust", 3, 4), false, "1 unit")
  h.truthy(dyson.significant("dust", 3, 5), "2 units")
  h.eq(dyson.significant("dust", 100, 109), false, "under 10 %")
  h.truthy(dyson.significant("dust", 100, 90), "10 % down")
  h.eq(dyson.significant("dust", 3, nil), false, "no reading")
  h.eq(dyson.significant("value", "auto", "auto"), false, "same mode")
  h.truthy(dyson.significant("value", "auto", "high"), "new mode")
  h.truthy(dyson.significant("value", 100, 99), "filter life")
end)

local function keys(list)
  local out = {}
  for _, item in ipairs(list) do out[#out + 1] = item[1] .. "=" .. tostring(item[2]) end
  table.sort(out)
  return table.concat(out, " ")
end

test("to_emit: state values on change, all of them when forced", function()
  local model = model_from({ h.fixture_payload("current_state.json") })
  local emitted = {}
  h.eq(keys(dyson.to_emit("state", dyson.values(model), emitted, false)),
    "carbon_life=100 carbon_status=normal fan_mode=auto hepa_life=100 hepa_status=normal switch=on",
    "first state")
  h.eq(keys(dyson.to_emit("state", dyson.values(model), emitted, false)), "", "unchanged")
  h.eq(#dyson.to_emit("state", dyson.values(model), emitted, true), 6, "forced re-emits")
end)

test("to_emit: a command the purifier did not take re-emits the real percent", function()
  local model = dyson.new_model()
  model.product = { fpwr = "ON", auto = "OFF", nmod = "OFF", fnsp = "0005" }
  local emitted = {}
  dyson.to_emit("state", dyson.values(model), emitted, false)
  -- setPercent 45 maps to speed 5 again: the purifier answers with an unchanged state.
  local out = dyson.to_emit("state", dyson.values(model), emitted, true)
  h.truthy(keys(out):find("percent=50", 1, true), "percent re-emitted")
end)

test("to_emit: PM2.5 and air quality stay consistent", function()
  local model, emitted = dyson.new_model(), {}
  model.env = { p25r = "0008", p10r = "0008" }
  h.eq(keys(dyson.to_emit("env", dyson.values(model), emitted, false)),
    "air_quality=good dust=8 fine_dust=8", "first reading")
  model.env.p25r = "0009"
  h.eq(keys(dyson.to_emit("env", dyson.values(model), emitted, false)), "", "small drift, same category")
  model.env.p25r = "0010"
  -- 8 -> 10 is a 2-unit drift anyway; 9 -> 10 alone must still be emitted with the category.
  emitted.fine_dust = 9
  h.eq(keys(dyson.to_emit("env", dyson.values(model), emitted, false)),
    "air_quality=moderate fine_dust=10", "category change emits PM2.5 too")
end)

test("to_emit: power off then auto never leaves 0 % on screen", function()
  local model = model_from({ h.fixture_payload("current_state.json") })
  local emitted = { percent = 50 }
  model.product.fpwr = "OFF"
  local off = keys(dyson.to_emit("state", dyson.values(model), emitted, false))
  h.eq(off:find("percent", 1, true), nil, "no percent at power off")
  model.product.fpwr = "ON"
  local on = keys(dyson.to_emit("state", dyson.values(model), emitted, false))
  h.eq({ on:find("percent", 1, true), emitted.percent }, { nil, 50 }, "last speed kept in auto")
end)

return tests
