# freebox — test checklist

## Automated (development machine)
```sh
ST_LUA_LIBS=<path to lua_libs-api_v21> drivers/freebox/tests/run.sh
```
In Docker (alpine, Lua 5.3, luasocket, LuaSec, openssl), as for the other drivers:
- `tests/test_freebox.lua`: `src/freebox.lua` against the answers in `tests/fixtures/` (shaped
  after the API documentation, anonymised): API root, envelopes and error codes, pairing
  statuses, rights, the connection, the Wi-Fi switch, MAC parsing, hosts, poll outcomes,
  preferences.
- `tests/test_presence.lua`: `src/presence.lua`, the away delay: immediate arrival, a phone
  asleep for less than the delay, departure, failed polls, the box's last reachable time after a
  restart, clock skew.
- `tests/test_hmac.lua`: the hub's `sha1` library against RFC 2202's HMAC-SHA1 vectors, and the
  session password against `openssl dgst -sha1 -hmac`.
- `tests/check_roots.sh`: `src/root_cas.lua` holds Free's two roots, by SHA-256 fingerprint.
- `tests/client_smoke.lua`: `src/client.lua` against `tests/fake_box.lua` over real TLS, with a
  root, an intermediate and leaves made for the run by `tests/make_certs.sh` (no key is
  committed; the box's leaf has no key identifiers and is served with the intermediate, as a
  real box's):
  - the server name and `Host` are `mafreebox.freebox.fr` though the hub connects to 127.0.0.1;
  - API discovery, login with the HMAC password, one session for all calls, an error envelope in
    a 404;
  - a session that expires (one new login), a missing right, a revoked app token, bridge mode;
  - pairing granted, denied, given up by the box, window run out, cancelled;
  - a leaf for another name refused before anything is sent, a leaf under another root refused
    at the handshake, a box that hangs, a box that is down.
- `src/init.lua` is only parsed. It needs the hub, see below.

## On a hub and a box
Done 2026-12-17 on a Freebox Ultra, the hub on Wi-Fi; unticked items are not tested yet.
Keep `smartthings edge:drivers:logcat <driverId> --hub-address <hub IP>` open; every driver line
starts with `freebox:`. Note what you measure in `docs/protocols/freebox.md`.

### TLS and the address on the hub, first
- [ ] Add the device with the default address (not tried: tested with the box's IP). Logcat shows "asking mafreebox.freebox.fr for an
      authorization" then the `PAIRING:` line, and no TLS error. This checks that the hub's `ssl`
      takes both roots as PEM contents in `cafile` (stock LuaSec wants a path) and that the hub
      resolves `mafreebox.freebox.fr`.
- [x] The box's IP address: pairing works, no TLS error. The hub takes both roots as PEM contents.
- [x] This hub cannot read the subjectAltName but reads the common name: the box's identity is
      pinned and logcat does not show "this hub cannot read the certificate's names".

### Pairing
- [x] The request appears on the box's screen as "SmartThings" / "SmartThings Hub"; note how to
      accept it on this model (arrow, "Oui").
- [x] Accepting (right arrow): "paired with the Freebox", the device online, Wi-Fi and Internet
      shown.
- [ ] Refusing: "pairing failed: denied", Refresh starts it again.
- [ ] Not answering: note when the box gives up ("pairing failed: timeout"): before or after the
      driver's 3 minutes.
- [ ] Changing the address during pairing: "pairing at the new one", a new request on the screen.
- [ ] "SmartThings" listed in Freebox OS > Paramètres de la Freebox > Gestion des accès >
      Applications. Note the rights it gets by default.

### Reading
- [ ] Internet present; unplug the fibre (or the DSL line): not present within 30 s, then present
      again.
- [ ] Wi-Fi switched in Freebox OS: the switch follows within 30 s.
- [ ] Box unplugged: offline after about 90 s, presence devices too; plugged back: online.

### Wi-Fi switch (from a wired hub, or with a way to switch the Wi-Fi back on)
- [ ] Without the right: switching logs « Modification des réglages de la Freebox » and the
      switch goes back. A warning at login says the switch will not work.
- [ ] With the right (ticked in Freebox OS): off and on work, the box answers the new state.

### Presence
- [x] A phone's MAC in "Phones to track": its device appears within 30 s, named after the box's
      name for it. (A typo in a MAC: not tried.)
- [ ] The phone asleep at home for an hour: stays present (note any false departure).
- [x] Leaving the Wi-Fi: away about "Away after" minutes later (1 minute set: away in under a
      minute and a half). Coming back: present within 30 s of joining the Wi-Fi.
- [ ] A phone on the guest Wi-Fi counts as present.
- [ ] Removing the MAC: its device is deleted.
- [x] Logcat never shows a MAC, a host name or a token.

### Errors
- [ ] Authorization revoked in Freebox OS: the device offline, logcat asks to press Refresh and
      accept on the screen; pairing again works.
- [ ] Address of another HTTPS device on the LAN: refused at the handshake or as "not a Freebox",
      nothing sent.
