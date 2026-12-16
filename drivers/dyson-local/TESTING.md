# dyson-local — test checklist

## Automated (development machine)
The pure modules (`src/mqtt.lua`, `src/dyson.lua`) are tested with plain Lua 5.3 against the
recorded fixtures in `tests/fixtures/`. Lua is not needed on the host; the tests run in Docker:

```sh
ST_LUA_LIBS=<path to lua_libs-api_v21> drivers/dyson-local/tests/run.sh
```

`ST_LUA_LIBS` is the SmartThings Lua libs directory (the unit tests use its `dkjson.lua`, the
smoke test its `cosock` and `st/json.lua`): extract the `lua_libs-api_vXX` archive of a
[SmartThingsEdgeDrivers release](https://github.com/SmartThingsCommunity/SmartThingsEdgeDrivers/releases)
(the tests pass with `lua_libs-api_v21`). On Git Bash, `run.sh` sets `MSYS_NO_PATHCONV=1` for
the volume paths.

`tests/connection_smoke.lua` then runs `src/connection.lua` against a fake broker on
127.0.0.1, with the runtime's cosock over luasocket (`lua5.3-socket`) and the hub-only cosock
channels stubbed: handshake order, PUBACK, commands, forced emission, two packets in one read,
wrong password (refused, retried, never logged), state request 5 s after an unanswered
command, reconnect and resync after a drop.

The SmartThings integration test harness is not used: it needs the hub-only
`socket.capability` channels. `src/init.lua` is covered by the hub checks below.

## On the Hub v4
Keep `smartthings edge:drivers:logcat <driverId> --hub-address <hub IP>` open throughout. Every
driver log line starts with `dyson:`.

### Install and add
- [ ] `edge:drivers:package` succeeds; logcat shows the driver starting.
- [ ] "Scan for nearby devices" creates one "Air purifier"; a second scan creates none
      (logcat: "the purifier device already exists"), configured or not.
- [ ] With empty preferences the device is offline and logcat shows "preferences not set:
      ipAddress, serial, localPassword", without any password.
- [ ] Setting the IP, the serial and the local password (from `tools/dyson-probe`): within
      seconds logcat shows "connected to <ip>", the device goes online, and the tile shows the
      power, the fan mode and, within a few seconds, PM2.5, PM10 and the air quality.
- [ ] Both filters appear ("Electrostatic filter", "Carbon filter") with their life in %
      and their status.

### Control
- [ ] Power on and off from the tile: the purifier follows; the tile changes only after the
      purifier confirms ("received STATE-CHANGE" in logcat, at debug level).
- [ ] Fan mode auto, sleep (night mode), low, medium, high: the purifier follows, the tile
      shows the mode the purifier reports.
- [ ] Percent slider: 10 → speed 1, 55 → speed 6, 100 → speed 10; 0 turns it off. In auto the
      percent is not updated (the purifier reports no speed); power off keeps the last speed.
- [ ] Slider to 45 while at 50 %: the slider springs back to 50 % (the purifier kept speed 5).
- [ ] In sleep, moving the slider changes the speed and keeps night mode on.
- [ ] Refresh: logcat shows "sent REQUEST-CURRENT-STATE", "sent
      REQUEST-PRODUCT-ENVIRONMENT-CURRENT-SENSOR-DATA", "sent REQUEST-CURRENT-FAULTS" and the
      matching "received …" lines (debug level).
- [ ] A change made with the purifier's own buttons appears in SmartThings within a second.

### Sensors
- [ ] PM2.5 and PM10 update about every 60 s when they change by 2 µg/m³ or 10 % or more;
      smaller drifts are not emitted.
- [ ] The air quality follows PM2.5 (≤ 9 good, ≤ 35.4 moderate, …) and always matches the
      PM2.5 shown.

### Resilience
- [ ] Purifier Wi-Fi off (or unplugged) for 2 minutes: the device goes offline within about
      50 s (no PINGRESP), logcat shows retries 5, 10, 20 … s; back on: online again, state and
      sensors resynced without any action.
- [ ] Hub reboot: the device comes back online and resynced after the driver starts.
- [ ] MyDyson app open at the same time: both work; a change made in the app appears in
      SmartThings within a second or two.
- [ ] Wrong local password: logcat shows "refused: wrong serial or local password" and the
      retries; the password never appears in logcat. Fixing the preference reconnects at once.
- [ ] Changing the IP preference reconnects to the new address; deleting the device stops
      the connection ("connection stopped").

### Definition of done
- [ ] Internet cut at the router (WAN unplugged): control from the SmartThings app on the LAN
      still works, and a local routine (e.g. PM2.5 > 25 → high) still fires.
