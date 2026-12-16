# Dyson HJ10 local protocol

Measured on 2026-11-03.

## Context
The Dyson HushJet Purifier Compact (HJ10) has no Matter support and no official SmartThings
integration. The `dyson-local` LAN Edge driver (`drivers/dyson-local/`) controls it locally
from the SmartThings hub, with no Dyson cloud at runtime.

Dyson Wi-Fi products expose an MQTT broker on the LAN. Community projects document the protocol
for older models (libdyson-neon, Apache-2.0; homebridge-dyson-pure-cool, MIT, © 2019 Lukas
Rögner; hass-dyson, MIT, © 2025 Christopher Gray); none documents the HJ10's product code or
keys. `tools/dyson-probe` measured one unit on 2026-11-03. No code is reused from those projects.

## Measured on an HJ10 (firmware `0897PF.00.01.004.0007`)
Evidence: `drivers/dyson-local/tests/fixtures/` (serial and device name masked).

| Question | Result |
|---|---|
| Product type, topic root | `ProductType` **`897`**; root `897/<serial>`. Serial format `XXX-XX-XXXXXXXX`. |
| Credentials | Cloud login once (email OTP), `GET /v2/provisioningservice/manifest`, `LocalCredentials` decrypted (AES-256-CBC, key bytes 0x01…0x20, zero IV) → `apPasswordHash`. The manifest also says `ConnectionType: wss` (the cloud link). |
| Transport | **MQTT 3.1.1, plain TCP 1883**. 8883 is closed: no TLS on the LAN. Username = serial, password = `apPasswordHash` as is. |
| Client id | **At most 23 characters** (the MQTT 3.1.1 minimum a broker must accept): a 29-character id got CONNACK "Client identifier not valid" (seen on 2026-12-16). A reconnect that reuses the previous id is reported to be reset, so each connection uses a new one. |
| Subscriptions | **Wildcards are refused** (`#` and `897/<serial>/#` get a failure SUBACK, the session stays up). Exact topics are granted QoS 1: `status/current`, `status/faults`, `status/connection`, `status/software`, `status/summary`. All traffic seen used `status/current` and `status/faults`. |
| Requests (to `897/<serial>/command`) | `REQUEST-CURRENT-STATE` → `CURRENT-STATE`; `REQUEST-PRODUCT-ENVIRONMENT-CURRENT-SENSOR-DATA` → `ENVIRONMENTAL-CURRENT-SENSOR-DATA` (sometimes twice); `REQUEST-CURRENT-FAULTS` → `CURRENT-FAULTS` on `status/faults`. Each `{"msg", "time"}`. |
| State keys (`product-state`) | `fpwr` ON/OFF · `auto` ON/OFF · `fnsp` `AUTO` or `0001`–`0010` · `fnst` FAN/OFF (fan running) · `nmod` ON/OFF (night) · `nmdv` `0000` · `sltm` OFF or minutes (`0015`) · `rhtm` ON · `hflr` `0100` + `hflt` `EHEP` (electrostatic HEPA filter life %) · `cflr` `0100` + `cflt` `CARF` (carbon filter life %). **No oscillation, no `fmod`.** |
| Sensor keys (`data`) | `pm25`, `pm10`, `p25r`, `p10r` (4-digit integers, µg/m³, e.g. `0003`), plus `sltm`. **No VOC, NO₂, formaldehyde, temperature or humidity.** |
| Faults | `CURRENT-FAULTS` with `product-errors`, `product-warnings` (`fltr`), `module-errors`, `module-warnings`, all `OK`. |
| Changes | Every change (device buttons `PUI`, MyDyson app `RAPP`, our commands `LAPP`) is pushed as `STATE-CHANGE` with the **whole** state as `[previous, current]` pairs; empty `STATE-CHANGE` messages also occur. |
| Sensors over time | **Never pushed spontaneously** (15 min observed): sensor data comes only after a request (ours or another client's). |
| Command | `STATE-SET`, `mode-reason: "LAPP"`, `data: {"fnsp": "0003"}` → `STATE-CHANGE` in ~160 ms (`auto` switched to OFF by the device). Restoring `{"fpwr":"ON","auto":"ON","fnsp":"AUTO"}` works. |
| Keepalive | One idle session held 15 min with keepalive 60 s (client PINGREQ), no disconnect. |
| Concurrency | Two local MQTT clients connected together without disconnects; the MyDyson app (through the cloud) works at the same time and its changes and requests reach local clients. |
| Discovery | No mDNS service (`_dyson_mqtt._tcp` or `_mqtt._tcp`) found: manual IP, with a fixed DHCP lease on the router. |

## Hub feasibility
- **TLS**: not needed. A plain TCP client on cosock sockets (`cosock.socket.tcp`, non-blocking
  with `select`) is enough. The `lan` permission covers it.
- **MQTT client**: Edge ships none. We write a minimal MQTT 3.1.1 client in Lua (CONNECT,
  SUBSCRIBE, PUBLISH QoS 0/1 with PUBACK, PINGREQ, DISCONNECT, remaining-length codec), about 250
  lines, instead of vendoring luamqtt (larger, several socket backends, upstream licence not
  verified). Messages are under 2 KB.
- **Persistent connection**: drivers are long-running; one cosock task per device owns its
  socket. Receives use timeouts so a silent socket never blocks other work.
- **Memory**: no per-driver limit is documented in the pages read; the footprint is a few
  tables and one socket per device.
- **Reconnection**: exponential backoff, the device marked offline after a failed connect, the
  full state requested again on every reconnect.
Conclusion: feasible on the Hub v4 without the cloud or any other machine.

## Driver design
`dyson-local` speaks the measured protocol directly:
- Connect to `<ip>:1883`, MQTT 3.1.1, username = serial, password = the local password from the
  device preferences, keepalive 60 s, a fresh client id per connection attempt (hass-dyson
  reports the broker resetting a reconnect that reuses a client id within ~90 s).
- Subscribe to `897/<serial>/status/current` and `…/status/faults` one by one (no wildcard).
- On every connect: request the state, the sensors and the faults. Then request the sensors
  every 60 s and the state every 5 min (a liveness check; changes themselves are pushed).
- Commands are `STATE-SET` with `mode-reason: "LAPP"`; the SmartThings state is only updated
  from the device's `STATE-CHANGE` / `CURRENT-STATE`, never assumed from the command.
- Sensors: `p25r` / `p10r` (falling back to `pm25` / `pm10`); the two pairs were within 1 µg/m³
  in every sample. Which pair Dyson's app shows is not known.
- Not exposed in v1: the sleep timer (`sltm`, no standard capability), faults (logged only).
- The product type is a device preference defaulting to `897`, so another Dyson model can be
  tried without a code change.

## Consequences
- Getting the local password needs the MyDyson account once (email code); nothing else in the
  cloud is used afterwards. If Dyson rotates the local password (e.g. after a Wi-Fi reset), the
  probe must be run again and the preference updated.
- Sensor values depend on our polling; with the MyDyson app open, the app's requests also
  refresh them.
- `tools/dyson-probe` is a development-only Python tool (requests, paho-mqtt, cryptography,
  zeroconf). Its output (`tools/dyson-probe/out/`) holds the local password and is git-ignored.
