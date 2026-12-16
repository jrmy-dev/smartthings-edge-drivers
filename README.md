# SmartThings Edge drivers

Local (LAN) Edge drivers for the SmartThings Hub, for devices that have no local SmartThings
integration. Each driver talks to its device directly on the LAN: no vendor cloud at runtime,
routines can run on the hub, and control keeps working when the Internet is down.

| Driver | Device | Protocol |
|---|---|---|
| [`dyson-local`](drivers/dyson-local) | Dyson HushJet Purifier Compact (HJ10) | Local MQTT ([notes](docs/protocols/dyson-hj10.md)) |
| [`govee-lan`](drivers/govee-lan) | Govee String Lights 2S (H80C4) | Govee LAN API, scenes included ([notes](docs/protocols/govee-lan.md)) |

## Home Assistant
The HJ10 also has a Home Assistant integration built from the same measurements:
[jrmy-dev/ha-dyson-hushjet](https://github.com/jrmy-dev/ha-dyson-hushjet) (HACS, local MQTT, no
cloud). It uses the `dyson-probe` tool of this repository to get the local password.

## Install
Each driver's README gives its prerequisites and the steps to package and install it on your
hub with the [SmartThings CLI](https://github.com/SmartThingsCommunity/smartthings-cli).

## Layout
- `drivers/<name>/`: one Edge driver (`config.yml`, `profiles/`, `src/`, `tests/`), its README
  and its manual test checklist (`TESTING.md`).
- `docs/protocols/`: what was measured on each device's local protocol.
- `tools/`: development tools (credentials retrieval, protocol probes).

## Tests
The pure Lua modules run under plain Lua 5.3 in Docker; see each driver's `TESTING.md`.

## License
[Apache-2.0](LICENSE), except `drivers/govee-lan/tools/catalogue/`, an excerpt of Govee's public
scene catalogue kept to regenerate and test the scene packets: it is Govee's data. Not
affiliated with, endorsed or sponsored by Dyson, Govee or Samsung SmartThings; product names
are trademarks of their owners.
