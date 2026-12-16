-- dyson-local: LAN Edge driver for the Dyson HushJet Purifier Compact (HJ10), speaking the
-- purifier's local MQTT protocol directly (docs/protocols/dyson-hj10.md). No cloud at runtime.

local Driver = require "st.driver"
local capabilities = require "st.capabilities"
local log = require "log"

local connection = require "connection"
local dyson = require "dyson"

local PROFILE = "dyson-purifier"
local DNI_PREFIX = "dyson-local-"
local UG_M3 = "μg/m^3"

local CONNECTION = "dyson_connection"
local CONFIG = "dyson_config"
local EMITTED = "dyson_emitted"

local function name_of(device)
  return device.label or device.id
end

local function is_purifier(device)
  return device.device_network_id:sub(1, #DNI_PREFIX) == DNI_PREFIX
end

-- Emission: only what the device reported, gated by dyson.to_emit.

local function dust_event(attribute)
  return function(value, metadata) return attribute({ value = value, unit = UG_M3 }, metadata) end
end

-- key -> component and attribute event constructor.
local EVENTS = {
  switch = { "main", capabilities.switch.switch },
  fan_mode = { "main", capabilities.airPurifierFanMode.airPurifierFanMode },
  percent = { "main", capabilities.fanSpeedPercent.percent },
  hepa_life = { "hepaFilter", capabilities.filterState.filterLifeRemaining },
  hepa_status = { "hepaFilter", capabilities.filterStatus.filterStatus },
  carbon_life = { "activatedCarbonFilter", capabilities.filterState.filterLifeRemaining },
  carbon_status = { "activatedCarbonFilter", capabilities.filterStatus.filterStatus },
  fine_dust = { "main", dust_event(capabilities.dustSensor.fineDustLevel) },
  dust = { "main", dust_event(capabilities.dustSensor.dustLevel) },
  air_quality = { "main", capabilities.airQualityHealthConcern.airQualityHealthConcern },
}

local function emit(device, kind, model, force)
  -- A forced value may equal the stored one: state_change makes the app redraw it anyway.
  local metadata = force and { state_change = true } or nil
  for _, item in ipairs(dyson.to_emit(kind, dyson.values(model), device:get_field(EMITTED), force)) do
    local target = EVENTS[item[1]]
    device:emit_component_event(device.profile.components[target[1]], target[2](item[2], metadata))
  end
end

local function log_faults(device, model)
  local bad = {}
  for code, value in pairs(model.faults) do
    if value ~= "OK" then bad[#bad + 1] = code .. "=" .. tostring(value) end
  end
  if #bad > 0 then
    table.sort(bad)
    log.warn("dyson: " .. name_of(device) .. ": faults reported: " .. table.concat(bad, ", "))
  end
end

local function on_update(device, kind, model, force)
  if kind == "faults" then
    log_faults(device, model)
  else
    emit(device, kind, model, force)
  end
end

-- Connection management.

local function stop_connection(device)
  local conn = device:get_field(CONNECTION)
  if conn then
    connection.stop(conn)
    device:set_field(CONNECTION, nil)
  end
end

local function start_connection(device)
  local config, missing = connection.config_of(device)
  -- init and added both arrive for a new device: one session per device and configuration.
  if config and device:get_field(CONNECTION)
      and connection.same_config(device:get_field(CONFIG), config) then
    return
  end
  stop_connection(device)
  device:set_field(CONFIG, config)
  if not config then
    log.warn("dyson: " .. name_of(device) .. ": preferences not set: " .. table.concat(missing, ", "))
    device:offline()
    return
  end
  device:set_field(CONNECTION, connection.start(name_of(device), config, {
    on_status = function(online)
      if online then device:online() else device:offline() end
    end,
    on_update = function(kind, model, force) on_update(device, kind, model, force) end,
  }))
end

local function send(device, data, err)
  if not data then
    log.warn("dyson: " .. name_of(device) .. ": " .. tostring(err))
    return
  end
  local conn = device:get_field(CONNECTION)
  if not conn then
    log.warn("dyson: " .. name_of(device) .. ": not configured, command dropped")
    return
  end
  connection.send_command(conn, data)
end

-- Lifecycle.

local function device_init(_driver, device)
  if device:get_field(EMITTED) == nil then device:set_field(EMITTED, {}) end
  device:emit_event(capabilities.airPurifierFanMode.supportedAirPurifierFanModes({ value = dyson.FAN_MODES }))
  device:emit_event(capabilities.airQualityHealthConcern.supportedAirQualityValues({ value = dyson.AIR_QUALITY_VALUES }))
  for _, component in ipairs({ "hepaFilter", "activatedCarbonFilter" }) do
    device:emit_component_event(device.profile.components[component],
      capabilities.filterState.supportedFilterCommands({ value = {} }))
  end
  start_connection(device)
end

local function device_info_changed(_driver, device, _event, _args)
  local new_config = connection.config_of(device)
  if not connection.same_config(device:get_field(CONFIG), new_config) or device:get_field(CONNECTION) == nil then
    log.info("dyson: " .. name_of(device) .. ": preferences changed, reconnecting")
    start_connection(device)
  end
end

local function device_removed(_driver, device)
  stop_connection(device)
end

-- Discovery: one purifier per driver (v1). A creation that has not produced a device by then
-- may be attempted again.
local CREATE_RETRY_S = 60
local creating_at

local function discovery(driver, _opts, _should_continue)
  for _, device in ipairs(driver:get_devices()) do
    if is_purifier(device) then
      log.info("dyson: the purifier device already exists")
      return
    end
  end
  if creating_at and os.time() - creating_at < CREATE_RETRY_S then
    log.info("dyson: purifier device creation already in progress")
    return
  end
  creating_at = os.time()
  log.info("dyson: creating the purifier device")
  driver:try_create_device({
    type = "LAN",
    device_network_id = DNI_PREFIX .. os.time(),
    label = "Air purifier",
    profile = PROFILE,
    manufacturer = "Dyson",
    model = "HJ10",
    vendor_provided_label = "Air purifier",
  })
end

-- Capability handlers: the state shown always comes back from the purifier.

local function switch_on(_driver, device, _command)
  send(device, dyson.command("on"))
end

local function switch_off(_driver, device, _command)
  send(device, dyson.command("off"))
end

local function set_fan_mode(_driver, device, command)
  send(device, dyson.command("setAirPurifierFanMode", command.args.airPurifierFanMode))
end

local function set_percent(_driver, device, command)
  send(device, dyson.command("setPercent", command.args.percent))
end

local function refresh(_driver, device, _command)
  local conn = device:get_field(CONNECTION)
  if conn then connection.refresh(conn) end
end

local driver = Driver("dyson-local", {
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
    [capabilities.airPurifierFanMode.ID] = {
      [capabilities.airPurifierFanMode.commands.setAirPurifierFanMode.NAME] = set_fan_mode,
    },
    [capabilities.fanSpeedPercent.ID] = {
      [capabilities.fanSpeedPercent.commands.setPercent.NAME] = set_percent,
    },
    [capabilities.refresh.ID] = {
      [capabilities.refresh.commands.refresh.NAME] = refresh,
    },
  },
})

driver:run()
