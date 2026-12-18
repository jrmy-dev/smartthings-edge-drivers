# LaMetric Time: local API v2

What the `lametric` driver relies on. LaMetric documents the API at
[lametric-documentation.readthedocs.io](https://lametric-documentation.readthedocs.io/en/latest/reference-docs/device-api.html);
Home Assistant's `lametric` integration uses it through
[demetriek](https://github.com/frenck/python-demetriek). Measured on a LaMetric Time LM 37X8
(firmware 2.3.9, API 2.3.0) with read-only requests; `drivers/lametric/tests/fixtures/device.json`
is that clock's answer, cut down and anonymised (serial, id, name, network).

## Transport
- HTTPS on port 4343, HTTP/1.1, JSON bodies. Nothing is pushed: clients poll.
- The certificate is self-signed: `CN=SmartAtoms, O=Smart Atoms Inc.`, RSA 2048, no
  subjectAltName, valid from 2015-05-12 to **2025-05-09** (expired). No chain, name or date check
  can pass; demetriek turns verification off. The driver pins the key instead (see the README).
- Port 8080, the documented plain HTTP API, is open too; the driver does not use it, as the API
  key would travel in clear.
- Basic authentication, user `dev`, password the device's API key (developer.lametric.com → My
  Devices). Without it: 401, `{"errors":[{"message":"Authorization is required"}]}` (measured).

## Endpoints used
| Request | Use |
|---|---|
| `GET /api/v2/device` | whole state: `audio`, `display`, `bluetooth`, `wifi`, `model`, `os_version` |
| `PUT /api/v2/device/audio` | `{"volume": n}` |
| `PUT /api/v2/device/display` | `{"brightness": n, "brightness_mode": "auto"\|"manual", "screensaver": {"enabled": b}}`, each optional |
| `PUT /api/v2/device/apps/next`, `/prev` | switch app |
| `POST /api/v2/device/notifications` | notification, see below |

Errors answer `{"errors": [{"message": "..."}]}`.

## State read
On the LM 37X8: `audio.volume` 0–100 with `volume_limit` 0–100; `display.brightness` with
`brightness_limit` 2–100 (the clock clamps to it), `brightness_mode` `auto` or `manual`,
`display.screensaver.enabled` plus the modes `when_dark` and `time_based`. There is no display
on/off field on this model.

## Notifications
```json
{"priority": "info", "icon_type": "none",
 "model": {"cycles": 1, "frames": [{"icon": "i2867", "text": "..."}],
           "sound": {"category": "notifications", "id": "positive1", "repeat": 1}}}
```
- `priority`: `info` (not shown over the screensaver), `warning` (interrupts info), `critical`
  (interrupts both, shown over the screensaver).
- `sound`: optional. Category `notifications` with `bicycle`, `car`, `cash`, `cat`, `dog`,
  `dog2`, `energy`, `knock-knock`, `letter_email`, `lose1`, `lose2`, `negative1`–`negative5`,
  `notification`, `notification2`–`notification4`, `open_door`, `positive1`–`positive6`,
  `statistic`, `thunder`, `water1`, `water2`, `win`, `win2`, `wind`, `wind_short`; category
  `alarms` with `alarm1`–`alarm13`.
- `icon`: an icon id from developer.lametric.com/icons, or omitted. A frame with an icon and an
  empty `text`, or no `text`, is accepted (201) and shows the icon alone.
- The font has no emoji: they are not drawn. The public catalog is listed by
  `GET https://developer.lametric.com/api/v2/icons?page=<n>&page_size=<n>&fields=id,title,code,type`
  (`type` `movie` for animated, code `a<id>`, else `i<id>`; its `search` parameter is ignored),
  with a preview at `https://developer.lametric.com/content/apps/icon_thumbs/<id>.gif`.
- `cycles`: how many times the frames scroll; 0 keeps the notification until dismissed, which the
  driver never sends.
