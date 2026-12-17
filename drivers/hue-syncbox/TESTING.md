# hue-syncbox — test checklist

## Automated (development machine)
```sh
ST_LUA_LIBS=<path to lua_libs-api_v21> drivers/hue-syncbox/tests/run.sh
```
In Docker (alpine, Lua 5.3, luasocket, LuaSec, openssl), as for the other drivers:
- `tests/test_syncbox.lua`: `src/syncbox.lua` against the recorded states in
  `tests/fixtures/` (a box syncing, a box in powersave): values, command bodies, pairing
  answers, poll outcomes, changed values.
- `tests/client_smoke.lua`: `src/client.lua` against `tests/fake_box.lua` over real TLS, with a
  test root and leaves made for the run by `tests/make_certs.sh` (no key is committed): state,
  commands and refusals, 401, chunked answers and a bad chunk; a leaf under another root
  refused at the handshake; a leaf of another box refused before the token is sent; a box that
  hangs; a box that is down; pairing (button not held twice, then a token), a dropped attempt
  during pairing, pairing timeout, cancellation and refusal.
- `src/init.lua` is only parsed. It needs the hub, see below.

## On a hub and a box (not done yet)
Keep `smartthings edge:drivers:logcat <driverId> --hub-address <hub IP>` open; every driver line
starts with `syncbox:`.

### TLS on the hub, first
- [ ] Handshake and `GET /api/v1/device` from the hub: setting the IP starts pairing, and logcat
      shows "pairing with <ip>" and no TLS error. This checks that the hub's `ssl` takes the root
      as PEM contents in `cafile` (stock LuaSec wants a path).
- [ ] Logcat does **not** show "this hub cannot read the certificate's name". If it does, the
      hub's LuaSec cannot read the leaf: only the chain is checked, which must be documented.

### Pairing
- [ ] Before the button: no error, attempts continue. Note the box's exact answer
      (503, or a 4xx and its code) in `docs/protocols/hue-syncbox.md`.
- [ ] Holding the button: "paired with Sync Box <id>", the device online with its state.
- [ ] Not holding it for 3 minutes: "pairing failed: timeout" about 3 minutes after "pairing
      with", Refresh starts it again.
- [ ] Changing the IP during pairing: "the IP address changed during pairing", pairing goes on
      with the new address.
- [ ] The hub appears as "SmartThings" in the Hue Sync app's registrations.

### Reading
- [ ] The tile matches the box: sync on/off, mode, intensity, input.
- [ ] A change from the Hue Sync app shows within 10 s.
- [ ] Box unplugged: offline after about 30 s; plugged back: online with its state.

### Commands
- [ ] On, off, each mode, each input, each intensity while syncing.
- [ ] Intensity while the sync is off: the box keeps it for that mode (`{"<mode>": {"intensity"}}`),
      and starting the sync uses it.
- [ ] A routine turning the sync on.
- [ ] A routine on "sync is on" does not fire again when only the intensity or input changes.

### Errors
- [ ] Registration removed in the Hue Sync app: the device offline, logcat asks to press Refresh
      and hold the button; re-pairing works.
- [ ] Wrong IP (another HTTPS device on the LAN): refused at the handshake or as another box,
      nothing sent.
