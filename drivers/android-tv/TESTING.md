# android-tv — test checklist

## Automated (development machine)
```sh
ST_LUA_LIBS=<path to lua_libs-api_v21> drivers/android-tv/tests/run.sh
```
In Docker (alpine, Lua 5.3, luasocket, LuaSec, openssl), as for the other drivers:
- `tests/test_protocol.lua`: `src/atv.lua` and `src/protobuf.lua` against byte vectors made by
  `tests/gen_vectors.py` with the reference `.proto` files (pairing messages, secret, remote
  messages, keys, state answers).
- `tests/test_rsa.lua` and `tests/rsa_check.lua`: the Lua RSA key and its self-signed
  certificate, checked by `openssl rsa -check` and `openssl verify`.
- `tests/client_smoke.lua`: `src/client.lua` against `tests/fake_tv.lua` over real TLS with
  certificates made for the run by `tests/make_certs.sh` (no key is committed): pairing, a bad
  secret (402), the remote session (configure, set active, a key, ping answers while keys are
  sent), a TV with another key refused before anything is sent, a TV that is down, and the
  Wake-on-LAN packet.
- `src/init.lua` is only parsed. It needs the hub, see below.

## On a hub and a TV
Keep `smartthings edge:drivers:logcat <driverId> --hub-address <hub IP>` open; every driver line
starts with `android-tv:`.

Done on a Freebox Player Pop:
- [x] Discovery: one device named as the TV.
- [x] Key generation on the hub, then the code shown on the TV, typed in the settings: paired.
- [x] Driver reinstall: reconnects without pairing again.
- [x] Arrows and OK; play, pause.
- [x] Volume: the app's + and −, the slider (relative on the Pop), mute.
- [x] Off; on from deep standby with the MAC address set (Wake-on-LAN, then power): the screen
      comes on within about 15 s.
- [x] Channel up, down and a channel number.
- [x] Next, previous, rewind: sent, ignored by oqee live TV (expected, see the README).

Not done yet:
- [ ] A TV that reports its volume (absolute slider).
- [ ] A TV that forgets the pairing: the warning, then Refresh and a new code.
- [ ] Two TVs on the same hub.
- [ ] Hub restart: reconnects without pairing again.
- [ ] A routine turning the TV on and off.
