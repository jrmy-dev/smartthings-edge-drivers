# Philips Hue Play HDMI Sync Box: local API

What the `hue-syncbox` driver relies on. The API is not officially documented; it is the one the
Hue Sync app uses, also used by Home Assistant's
[aiohuesyncbox](https://github.com/mvdwetering/aiohuesyncbox) and openHAB. Measured on a Sync
Box 8K (`deviceType` HSB2, firmware 2.5.4, `apiLevel` 10) with read-only requests; the JSON in
`drivers/hue-syncbox/tests/fixtures/` is that box's, anonymised (unique id, addresses, names).

## Transport
- HTTPS on port 443, HTTP/1.1, JSON bodies. Nothing is pushed: clients poll.
- The certificate is sent alone: a leaf `CN=<uniqueId>, OU=HSB2, O=Philips Hue` with **no
  subjectAltName**, issued by `CN=root-hsb, O=Philips Hue`. Hostname checks therefore fail
  whatever the address; a client pins `root-hsb` and compares the leaf's common name with the
  box's `uniqueId` (upper case hex, compare ignoring case).
- `root-hsb` (in `drivers/hue-syncbox/src/root_hsb.lua`, from aiohuesyncbox's `hsb_cacert.py`,
  Apache-2.0), SHA-256 fingerprint
  `A8:4F:E4:D6:E4:B7:24:4D:45:D0:A0:03:4F:7E:E1:49:85:2C:EC:B5:2E:BA:7F:C1:2A:3A:CA:76:6E:E6:8C:74`.
  The measured leaf verified against it with `openssl verify`.

## Endpoints
| Request | Auth | Use |
|---|---|---|
| `GET /api/v1/device` | none | `uniqueId`, `name`, `deviceType`, `firmwareVersion` |
| `POST /api/v1/registrations` | none | pairing, see below |
| `GET /api/v1` | bearer | whole state: `device`, `hue`, `execution`, `hdmi`, `behavior`, `ir`, `registrations`, `presets` |
| `PUT /api/v1/execution` | bearer | commands |

`GET /api/v1` without a token answers 401 (measured). A revoked token answers 401 too.

## Pairing
`POST /api/v1/registrations` with `{"appName": "...", "instanceName": "..."}`, repeated while
the person holds the box's button until its LED blinks green. Success is 200 with
`{"registrationId": "...", "accessToken": "..."}`. Until the button is held the box answers
"invalid state": aiohuesyncbox reports it as code 16; clients accept a 503, or a 4xx whose `code`
is 16 or whose message names the state or the button. *Not yet measured on this box.* The
registration then appears in the Hue Sync app's settings, where it can be removed.

## State (`execution`)
| Field | Values |
|---|---|
| `syncActive` | `true` while the lights sync |
| `mode` | `video`, `music`, `game` (syncing), `passthrough`, `powersave` |
| `lastSyncMode` | the sync mode the box starts in |
| `hdmiSource` | `input1` … `input4` |
| `video`, `music`, `game` | per mode: `intensity` (`subtle`, `moderate`, `high`, `intense`) and other settings |

## Commands (`PUT /api/v1/execution`)
Any subset of the fields, answered with an empty 200 or an error `{"code", "message"}`.
- `{"syncActive": true|false}`; `true` also wakes the box from powersave.
- `{"mode": "music"}` switches mode and starts the sync in it.
- `{"hdmiSource": "input3"}`.
- `{"intensity": "high"}` applies to the current mode, while syncing only.
- `{"music": {"intensity": "high"}}` sets a mode's own intensity (aiohuesyncbox's
  `ExecutionUpdate`); the driver sends it while the sync is off. *Not yet measured.*
