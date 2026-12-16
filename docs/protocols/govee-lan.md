# Govee LAN API and the state relay

Measured on a Govee String Lights 2S (SKU H80C4, firmware wifi 1.03.08) on 2026-11-13, with
"LAN Control" turned on in the Govee app.

## Govee LAN API
| Question | Result |
|---|---|
| Discovery | A JSON `scan` sent to multicast `239.255.255.250:4001` is answered on UDP port **4002** of the sender: `{ip, device, sku, bleVersionHard, bleVersionSoft, wifiVersionHard, wifiVersionSoft}`. `device` is a MAC-like id of 8 bytes. |
| Commands | JSON over UDP to port **4003** of the lights, `{"msg": {"cmd": …, "data": …}}`: `turn {value 0\|1}`, `brightness {value 1–100}`, `colorwc {color {r,g,b}, colorTemInKelvin}` (`colorTemInKelvin` 0 means RGB). No answer. |
| State | `devStatus` is answered on port 4002 with `onOff`, `brightness`, `color`, `colorTemInKelvin`. It does not report the scene. |
| Scenes | The undocumented `ptReal` command: `data.command` is an array of base64 BLE packets of 20 bytes (19 payload bytes, zero-padded, then their XOR). Optional `a3 00 01 <lines> 02 <scenceParam…>` / `a3 <n> …` / `a3 ff …` lines carry the scene parameters, then `33 05 04 <code lo> <code hi>` starts it. The encoding follows [wez/govee2mqtt](https://github.com/wez/govee2mqtt) (`src/ble.rs`, MIT). |
| Scene catalogue | Govee's public `GET https://app2.govee.com/appsku/v1/light-effect-libraries?sku=H80C4` lists each scene's `sceneCode` and `scenceParam`. Verified on the lights: "Rainbow" (1 packet), "Classic Christmas" (8 packets, code 34034). |
| Mapped scenes | Scene names ending in " B" are meant for lights "mapped" in the Govee app. Once the lights were mapped, they ignored the catalogue encoding of those scenes, so the driver does not offer them. |
| Timing | A scene sent while the lights power on may be dropped: the driver sends the power-on, waits 500 ms, then the scene. |

## What the hub can do
The SmartThings hub sends UDP datagrams to the lights, but an Edge driver cannot bind UDP port
4002, where the lights answer (checked on a Hub v4, 2026-11-13). So the driver can command the
lights and never read them: without help it shows what it last sent (optimistic state), cannot
tell when the lights are unplugged, and cannot discover them (you give their IP address).

## State relay (optional)
Any machine on the LAN that can bind UDP 4002 can read the lights for the hub. The driver polls
such a relay over HTTP every 30 s and 1 s after each command. Commands never go through the
relay: when it stops, control and local routines keep working.

The reference relay is part of a private home automation server; there is no public one yet. A
relay implements two routes, both `GET`, both authenticated with the header
`X-Oikia-Bridge-Token: <token>` (the name comes from that server and is kept for compatibility).

**`GET /bridge/govee/devices`** → `200` and the lights the relay knows:
```json
[{"device": "AA:BB:CC:DD:EE:FF:00:11", "sku": "H80C4", "ip": "192.168.1.50", "last_seen": "2026-11-13T10:00:00Z"}]
```
`sku`, `ip` and `last_seen` may be missing. With the "IP address" preference set, the driver
adopts the entry with that `ip`; without it, the first entry with a supported SKU, and then
follows its `ip` when the relay reports a new one. `404` means the relay has no Govee route.

**`GET /bridge/govee/devices/<device>/status`** (`<device>` percent-encoded) → `200` and the
last `devStatus` answer:
```json
{"on": true, "brightness": 80, "color": {"r": 255, "g": 0, "b": 0}, "color_temp_k": 0}
```
`brightness` 0–100, `color` 0–255 each, `color_temp_k` 0 for RGB. Other codes: `504` the lights
did not answer (the relay should wait about 2 s; the driver times out after 4 s), `404` unknown
device, anything else the relay is unusable. Three `504` in a row over at least 90 s, on the
routine polls only, mark the device offline. A wrong token or a stopped relay never does: the
driver logs it once and keeps the last state.
