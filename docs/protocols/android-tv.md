# Android TV Remote protocol v2

What the `android-tv` driver relies on. Google does not document the protocol; it is the one the
Google TV app and the Android TV Remote Service use. The message layout comes from the
`.proto` files published with [androidtvremote2](https://github.com/tronikos/androidtvremote2)
(Apache-2.0), the library behind Home Assistant's `androidtv_remote` integration. Behaviour was
measured on a Freebox Player Pop (Android TV 12) from a PC and from a SmartThings hub.

## Discovery
mDNS service `_androidtvremote2._tcp`. The instance name is the TV's name (as set in its
settings) and is the driver's identity for the TV; the address is looked up again whenever the
TV stops answering.

## Framing
Every message on both ports is a protobuf message preceded by its length as a varint. Field
numbers below are those of the outer message.

## Pairing (port 6467)
TLS, with a client certificate: the TV accepts any self-signed RSA certificate, and its own is
self-signed too. Messages carry `protocol_version = 2` (field 1) and `status = 200` (field 2).

| Step | Hub sends | TV answers |
|---|---|---|
| 1 | pairing request (10): service name, client name | ack (11) |
| 2 | options (20): hexadecimal encoding, 6 symbols, role input | options |
| 3 | configuration (30), same encoding | ack (31): the TV shows a code |
| 4 | secret (40) | ack (41): paired |

The secret is `SHA-256(client modulus ‖ client exponent ‖ TV modulus ‖ TV exponent ‖ last 4
hex digits of the code as 2 bytes)`, keys as big-endian bytes without leading zeros. Its first
byte must equal the code's first 2 hex digits: a client can reject a mistyped code before
sending. Errors come back as status 400 (error), 401 (bad configuration) or 402 (bad secret).

An RSA key is required: the hash is defined on the RSA modulus and exponent. The SmartThings hub
only generates EC keys, so the driver generates its 2048-bit RSA key in Lua, once per hub (3 to
20 minutes on the hub), seeded from an EC key the hub does generate.

## Remote (port 6466)
TLS with the paired client certificate. The TV opens with:
- configure (1): its features; the client answers with the features both support and its
  device info;
- set active (2): the client answers with its features;
- remote start (40): `started` (field 1) is whether the TV is on. Sent again on each change;
- IME key inject (20): the package of the app on screen (field 1, then 12);
- set volume level (50): max (6), level (7), muted (8). A TV whose volume belongs to another
  device sends a max of 0. **The Freebox Player Pop sends nothing**: its volume is its own and
  is not reported.

Then:
- ping (8) with a value; the client answers (9) with the same value. The TV pings every 5
  seconds, but **only while it receives nothing**: while it receives keys it stops pinging, so
  idle detection must count traffic both ways. After about 16 seconds with no message either
  way, the driver treats the connection as gone;
- key inject (10): key code (field 1) and direction (field 2; 3 is a short press). Key codes are
  Android's `KeyEvent` codes.

## Measured on the Freebox Player Pop
- POWER (26) toggles: it turns the Pop off and on. WAKEUP (224) and SLEEP (223) are ignored.
- A minute or so after being turned off, the Pop leaves the network (`No route to host`). It
  briefly comes back around a minute later, then leaves again. A Wake-on-LAN magic packet sent
  to its MAC brings it back on the network within 5 seconds, **screen still off**: POWER then
  turns it on.
- VOLUME_UP (24), VOLUME_DOWN (25) and MUTE (164) work, and its volume is separate from the
  TV's (the Pop shows its own volume bar).
- Arrows, OK, play and pause work. NEXT (87), PREVIOUS (88) and REWIND (89) are ignored by the
  oqee live TV app.
- After an off from the remote protocol, the session stays open about 16 seconds, then the Pop
  stops answering.
