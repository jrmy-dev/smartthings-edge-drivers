# Freebox: local API (Freebox OS)

What the `freebox` driver relies on. Freebox OS documents its API (the box serves it, and
https://dev.freebox.fr/sdk/os/ has an older copy); Home Assistant's
[freebox integration](https://www.home-assistant.io/integrations/freebox/) and its library
[freebox-api](https://github.com/hacf-fr/freebox-api) use it as well. Targets API v8 and later
(Freebox Pop, Delta, Ultra). *Not yet measured from the driver*: the JSON in
`drivers/freebox/tests/fixtures/` follows the documented shapes, anonymised (MACs
`02:00:00:00:00:0N`, documentation addresses, generic names).

## Transport
- HTTPS on port 443, HTTP/1.1, JSON bodies. The driver polls.
- On the LAN the box answers to `mafreebox.freebox.fr` (the box's DNS resolves it) or its LAN IP
  address, `192.168.1.254` by default.
- The leaf certificate's common name is the box's remote-access domain `<id>.fbxos.fr` (checked
  on an Ultra, 2026-12-17); its subjectAltName has that, `mafreebox.freebox.fr` and
  `mafreebox6.freebox.fr`. It is served with an intermediate that chains to
  one of Free's two roots (`drivers/freebox/src/root_cas.lua`, SHA-256 fingerprints there and in
  `tests/check_roots.sh`). A leaf without key identifiers is expected; OpenSSL accepts it.
- The driver pins those two roots, sends `mafreebox.freebox.fr` as the TLS server name and HTTP
  `Host` whatever the address, and refuses a leaf whose names do not include it, before sending
  anything. An IP address is therefore as safe as the name.
- The driver also pins the leaf's common name at pairing and refuses another box's leaf. The hub
  tested (2026-12-17) reads the common name but not the subjectAltName, so there this pin is the
  check that tells the paired box from another Freebox.

## Answers
`GET /api_version` (no envelope) gives `api_base_url` (`/api/`) and `api_version` (e.g. `"16.1"`):
the root is `/api/v<major>/`. Every other answer carries an envelope, whatever the HTTP status:
`{"success": true, "result": …}` or `{"success": false, "error_code": "…", "msg": "…"}`.

| `error_code` | Meaning | Driver |
|---|---|---|
| `auth_required`, `invalid_session` | the session ended | logs in again, once per call |
| `invalid_token` | the app token was revoked or the box reset | forgets it, offline, asks to pair again |
| `pending_token` | the authorization was never accepted | counted as a failed poll |
| `insufficient_rights` | the app lacks a right | logs which, and where to grant it |
| `nodev` | no such device (e.g. the connection in bridge mode) | logged once |
| `noent` | unknown LAN host | "not seen" |

## Pairing
1. `POST login/authorize/` with `app_id`, `app_name`, `app_version`, `device_name` →
   `{app_token, track_id}`. The request shows on the box's front screen.
2. `GET login/authorize/{track_id}` until `status` leaves `pending`: `granted`, `denied`,
   `timeout` (the box gave up) or `unknown`. The documentation requires this follow-up: a token
   whose authorization was not tracked stays invalid. The box's own timeout is not documented.
3. The person accepts on the box (right arrow on Delta and Pop, "Oui" on the Pop's screen;
   *Ultra not confirmed*). The application then appears in Freebox OS > Paramètres de la Freebox
   > Gestion des accès > Applications, where its rights are set and where it can be revoked.

## Session
`GET login/` → `challenge`; `POST login/session/` with `app_id`, `app_version` and `password` =
lowercase hex HMAC-SHA1 of the challenge keyed with the app token → `session_token` (sent as
`X-Fbx-App-Auth`) and `permissions`, a map of rights (`settings`, `contacts`, `calls`, `explorer`,
`downloader`, `parental`, `pvr`, `home`, `camera`, `player`, `tv`, `vm`, `wdo`, `profile`).
Reading is always allowed; writing settings needs `settings` (« Modification des réglages de la
Freebox »), not granted by default.

## Endpoints used
| Request | Right | Use |
|---|---|---|
| `GET connection/` | none | `state` (`going_up`, `up`, `going_down`, `down`), `media` (`ftth`, `xdsl`, `ethernet`, `backup_4g`), `ipv4`, rates (byte/s), bandwidth (bit/s) |
| `GET wifi/config/` | none | `enabled`: the global Wi-Fi switch |
| `PUT wifi/config/` `{"enabled": bool}` | `settings` | switch every band and SSID on or off; answers the new config |
| `GET lan/browser/{interface}/ether-<mac>/` | none | one LAN host: `active`, `last_time_reachable`, `primary_name`, `access_point` |

The interfaces are `pub` (the main network) and `wifiguest`. One host is read by its id
(`ether-` and the lowercase MAC) rather than the whole list (`lan/browser/pub/`), which Home
Assistant fetches on every poll.

A host counts as seen while it is `active` and has an `access_point`, with
`access_point.wifi_information` when its `connectivity_type` is `wifi`. The box keeps a host
`active` for a few minutes after it leaves the Wi-Fi, but drops its `access_point` at once
(observed on the Ultra, 2026-12-17: a phone that left the Wi-Fi had no `access_point` 18 s later
and stayed `active`, `reachable`, about 4 minutes).

## Not used
- Guest Wi-Fi: no on/off flag. A guest network is a temporary key (`POST wifi/custom_key/`,
  `DELETE wifi/custom_key/{id}`, with a duration and a use count); "on" means at least one key
  exists. Mapping that to a switch would create or delete keys, so the driver leaves it out.
- `GET wifi/state/` (`enabled`, `disabled`, `disabled_planning`): the Wi-Fi planning or standby can
  turn the Wi-Fi off while `wifi/config/` still says `enabled`.
- The event WebSocket (`ws/event`, `lan_host_l3addr_reachable`/`unreachable`): it would give
  arrivals at once, but needs a long-lived connection the driver does not keep.
