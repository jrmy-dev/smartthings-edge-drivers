# govee-lan: test checklist

## Automated (development machine)
```sh
node --test drivers/govee-lan/tools/gen-scenes.test.mjs
node drivers/govee-lan/tools/gen-scenes.mjs --check
ST_LUA_LIBS=<path to lua_libs-api_vXX> drivers/govee-lan/tests/run.sh
```

The Node tests check the scene generator against packets captured from the Govee app driving
the lights. The Lua tests run in Docker (no Lua needed on the host): the pure modules
`src/govee.lua` and `src/scenes.lua`, then `tests/lan_smoke.lua` (the UDP send to a fake light)
and `tests/relay_smoke.lua` (the relay client against a fake relay: answers, error codes, wrong
token, relay down, garbage, hang). `ST_LUA_LIBS` is the directory of the
[SmartThings Lua libs](https://github.com/SmartThingsCommunity/SmartThingsEdgeDrivers/releases)
(`lua_libs-api_vXX`). On Git Bash, `run.sh` sets `MSYS_NO_PATHCONV=1` for the volume paths.

`src/init.lua` only wires the pure functions and is covered by the hub checks below.

## On the hub
Keep `smartthings edge:drivers:logcat <driverId> --hub-address <hub IP>` open throughout. Every
driver log line starts with `govee:`.

### Install and add
- [ ] `edge:drivers:package` succeeds; logcat shows the driver starting.
- [ ] "Scan for nearby devices" creates one "Govee String Lights"; a second scan creates none
      (logcat: "the lights device already exists").
- [ ] Without relay preferences logcat shows "no state relay set, the state shown is the last
      one sent".
- [ ] "Scene" lists the 11 scenes (no " B" scene) and "None".

### Control (IP address set, no relay)
- [ ] Power on and off from the tile: the lights follow, the tile shows the command at once.
- [ ] Level 10, 50, 100: the lights follow.
- [ ] Colour (red, green, blue, a pastel): the lights follow, "Scene" shows "None".
- [ ] Colour temperature 2700, 4000, 6500 K: the lights follow, "Scene" shows "None".
- [ ] Lights off, choose "Classic Christmas": they turn on and show the scene (sent 500 ms after
      the power-on); "Scene" shows "Classic Christmas".
- [ ] After a scene, "None" restores the last colour or temperature set from SmartThings.
- [ ] An invalid "IP address" (e.g. `192.168.1`) logs one warning and sends nothing.

### With a state relay
- [ ] Setting the three relay preferences: within seconds logcat shows "adopted H80C4 at <ip>"
      and the tile shows the real power, level and colour (never the token in the logs).
- [ ] Power the lights on from the Govee app after turning them off from SmartThings: the tile
      follows within 30 s and "Scene" shows "None".
- [ ] Lights unplugged: within about 4 × 30 s the device goes offline (logcat: "no answer from
      the lights, offline"); plugged back: online again by itself. While offline, stopping the
      relay or clearing its address brings the device back online (logcat: "the state relay
      cannot read the lights, back online").
- [ ] Relay stopped, or a wrong token: the lights stay online and controllable, one log line
      says the relay is unreachable, the state stays as last shown. Relay back: the state
      follows again within 30 s.

### Always
- [ ] Hub reboot: the device comes back with its scene and state.
- [ ] Internet cut at the router: control from the SmartThings app on the LAN and a local
      routine (e.g. 23:30 → off) still work.
