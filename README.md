# SmartThings Edge drivers

Local (LAN) Edge drivers for the SmartThings Hub, for devices that have no local SmartThings
integration. Each driver talks to its device directly on the LAN: no vendor cloud at runtime,
routines can run on the hub, and control keeps working when the Internet is down.

| Driver | Device | Protocol |
|---|---|---|
| [`android-tv`](drivers/android-tv) | Android TV and Google TV (tested: Freebox Player Pop) | Android TV Remote v2, as the Google TV app ([notes](docs/protocols/android-tv.md)) |
| [`dyson-local`](drivers/dyson-local) | Dyson HushJet Purifier Compact (HJ10) | Local MQTT ([notes](docs/protocols/dyson-hj10.md)) |
| [`freebox`](drivers/freebox) | Freebox Pop, Delta, Ultra | Freebox OS local HTTPS API: Wi-Fi, Internet link, phone presence ([notes](docs/protocols/freebox.md)) |
| [`govee-lan`](drivers/govee-lan) | Govee String Lights 2S (H80C4) | Govee LAN API, scenes included ([notes](docs/protocols/govee-lan.md)) |
| [`hue-syncbox`](drivers/hue-syncbox) | Philips Hue Play HDMI Sync Box | Local HTTPS API ([notes](docs/protocols/hue-syncbox.md)) |
| [`lametric`](drivers/lametric) | LaMetric Time | Local API v2: notifications, volume, brightness ([notes](docs/protocols/lametric.md)) |

## Home Assistant
The HJ10 also has a Home Assistant integration built from the same measurements:
[jrmy-dev/ha-dyson-hushjet](https://github.com/jrmy-dev/ha-dyson-hushjet) (HACS, local MQTT, no
cloud). It uses the `dyson-probe` tool of this repository to get the local password.

## Install
1. Open the channel invitation, sign in with your Samsung account and enroll your hub:
   **https://bestow-regional.api.smartthings.com/invite/o3jVyZERgmlV**
2. Pick the driver in **Available drivers** and install it on the hub.
3. In the SmartThings app, **Add device → Scan for nearby devices**, then fill in the device's
   settings as its README explains.

Each driver's README also gives the steps to package and install it yourself with the
[SmartThings CLI](https://github.com/SmartThingsCommunity/smartthings-cli).

## Releases
Versions follow [semantic versioning](https://semver.org) and are cut from the
[conventional commits](https://www.conventionalcommits.org) by `scripts/release.sh`, which
writes [CHANGELOG.md](CHANGELOG.md), tags `vX.Y.Z`, creates the GitHub release and publishes the
changed drivers to the channel. One version covers the whole repository.

## Layout
- `drivers/<name>/`: one Edge driver (`config.yml`, `profiles/`, `src/`, `tests/`), its README
  and its manual test checklist (`TESTING.md`).
- `docs/protocols/`: what was measured on each device's local protocol.
- `tools/`: development tools (credentials retrieval, protocol probes).

## Tests
The pure Lua modules run under plain Lua 5.3 in Docker; see each driver's `TESTING.md`.

## License
[Apache-2.0](LICENSE), except `drivers/govee-lan/tools/catalogue/`, an excerpt of Govee's public
scene catalogue kept to regenerate and test the scene packets: it is Govee's data.
`drivers/hue-syncbox/src/root_hsb.lua` holds Signify's public `root-hsb` certificate, as
published in [aiohuesyncbox](https://github.com/mvdwetering/aiohuesyncbox) (Apache-2.0).
`drivers/freebox/src/root_cas.lua` holds Free's two public root certificates, as published in
the [Freebox OS documentation](https://dev.freebox.fr/sdk/os/). Not affiliated with, endorsed or
sponsored by Dyson, Free, Google, Govee, LaMetric, Signify (Philips Hue) or Samsung SmartThings; product names
are trademarks of their owners.
