# lametric — test checklist

## Automated (development machine)
```sh
ST_LUA_LIBS=<path to lua_libs-api_v21> drivers/lametric/tests/run.sh
```
In Docker (alpine, Lua 5.3, luasocket, LuaSec, openssl), as for the other drivers:
- `tests/test_lametric.lua`: `src/lametric.lua` against the recorded device answer in
  `tests/fixtures/` (an LM 37X8, anonymised): values, the Basic authorization, command and
  notification bodies (sounds, priorities, icons, emoji and bracketed icon ids, cycles, empty and
  long text), poll outcomes,
  changed values.
- `tests/client_smoke.lua`: `src/client.lua` against `tests/fake_clock.lua` over real TLS, with
  expired self-signed certificates made for the run by `tests/make_certs.sh` (no key is
  committed): first contact and pin, commands and refusals, a notification in UTF-8, 401,
  chunked answers and a bad chunk; another clock's key refused before the API key is sent; a
  clock that hangs; a clock that is down.
- `src/init.lua` is only parsed. It needs the hub, see below.

## On a hub and a clock
Keep `smartthings edge:drivers:logcat <driverId> --hub-address <hub IP>` open; every driver line
starts with `lametric:`.

### Setup
- [x] Scan: one "LaMetric Time" device; a second scan before its settings are filled creates
      nothing.
- [x] IP address and API key saved: "pinned the clock's certificate key", the device online with
      the clock's volume, brightness, mode and screensaver.
- [ ] Wrong API key: "the clock refused the API key", the device offline; the right key brings it
      back.

### Reading
- [ ] A volume or brightness change from the LaMetric app shows within 30 s.
- [ ] Clock unplugged: offline after about 90 s; plugged back: online.

### Commands
- [x] Volume slider, volume up and down.
- [x] Brightness level (switches to Manual), Auto and Manual.
- [x] Screensaver on and off.
- [x] Next and previous app.
- [x] A routine notification without sound, then with a sound, then an accented text.
- [x] A notification with an emoji (its animated icon, text without it), then `[a2867] text`.

### Pinning
- [ ] IP set to another HTTPS device on the LAN: "nothing was sent", the device offline;
      Refresh pins that device (then set the IP back and Refresh again).
