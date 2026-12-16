# govee-lan: SmartThings Edge driver for the Govee String Lights 2S (H80C4)

A LAN Edge driver for the Govee String Lights 2S (SKU H80C4). The SmartThings hub sends every
command straight to the lights over the Govee LAN API (UDP port 4003), so control, scenes and
routines work without the Govee cloud and with the Internet down.

**Limitation:** the hub cannot read the lights' answers (they come back on UDP port 4002, which
an Edge driver may not bind). Without a state relay the device shows what SmartThings last sent:
changes made from the Govee app or the lights' own switch are not seen, and the device is never
marked offline. An optional state relay on the LAN can read the lights for the hub; its HTTP API
is in [`docs/protocols/govee-lan.md`](../../docs/protocols/govee-lan.md). No public relay exists
yet.

The device "Govee String Lights" exposes:
- power (`switch`), brightness (`switchLevel`, 1-100), colour (`colorControl`) and colour
  temperature (`colorTemperature`, 2700-6500 K);
- the component "Scene" (`mode`): 11 Christmas scenes of the Govee catalogue (Classic
  Christmas, Christmas, Christmas Tree, ...) plus "None". Choosing a scene turns the lights on
  first. Choosing a colour or a colour temperature sets the scene to "None". Choosing "None"
  re-sends the last colour or temperature set from SmartThings (warm white 2700 K if none was
  ever set);
- `refresh`, which asks the state relay again (nothing without one).

The scene cannot be read back from the lights: "Scene" keeps the last scene set from
SmartThings. With a relay, a power-on from outside (the Govee app, the lights' switch) shows
"None".

Not supported: DIY scenes, music mode, segment colours, scenes whose name ends in " B" (meant
for lights mapped in the Govee app, which then ignore their catalogue encoding). Other Govee
LAN lights may accept the power, brightness and colour commands, but only the H80C4 was tested
and the scene list is the H80C4's.

Known limitations, found in review and not yet seen on the lights:
- Only a scene chosen while the lights are off waits 500 ms after the power-on. A command sent
  right after a separate power-on (a routine "switch on" then a scene, level or colour) or a
  level set while they are off goes out at once and may be dropped while they start.
- A command sent within 500 ms of a scene chosen while the lights were off can overtake it.
- The state is shown as soon as a command leaves; a send that fails during the 500 ms wait is
  logged but not undone.

## Prerequisites
- **LAN Control** turned on for the lights in the Govee app.
- A **fixed DHCP lease** for the lights on your router: the driver sends to that address.
- The [SmartThings CLI](https://github.com/SmartThingsCommunity/smartthings-cli), logged in to
  the account that owns the hub.

## Install
From the repository root:

```sh
smartthings edge:channels:create                           # once; note the channel id
smartthings edge:drivers:package drivers/govee-lan         # note the driver id
smartthings edge:channels:assign <driverId> --channel <channelId>
smartthings edge:channels:enroll <hubId> --channel <channelId>   # once per hub
smartthings edge:drivers:install <driverId> --hub <hubId> --channel <channelId>
```

To update, package again and assign the new version; the hub picks it up within minutes.

## Add the lights
1. In the SmartThings app: Add device → Scan for nearby devices. One "Govee String Lights"
   appears. The driver handles **one set of lights**: once the device exists, further scans
   create nothing (delete the device to start over).
2. Open it → Settings and fill in "IP address". Commands go to the lights at once.
3. With a state relay, also fill in "State relay address", "State relay port" and "State relay
   token". The driver then adopts the lights from the relay's list and shows their real state
   within seconds. If the relay is stopped or the token is wrong, commands keep working and the
   driver logs it once.

## Scenes
`src/scenes.lua` is generated from `tools/catalogue/h80c4.json` and committed. Packets are built
from each scene's catalogue parameters, as the Govee app sends them.

```sh
node drivers/govee-lan/tools/gen-scenes.mjs          # regenerate src/scenes.lua
node drivers/govee-lan/tools/gen-scenes.mjs --check  # exit 1 if out of date
```

To offer another scene, add its name to `SCENE_NAMES` in `tools/gen-scenes.mjs` and its entry,
copied from the catalogue URL in `docs/protocols/govee-lan.md`, to `tools/catalogue/h80c4.json`.

`tools/catalogue/h80c4.json` is an excerpt of Govee's public scene catalogue for the H80C4
(fetched on 2026-11-13), kept so the packets can be regenerated and tested. It is Govee's data,
not covered by this repository's licence.

## Routine examples (SmartThings app → Routines)
1. **Evening**: If the sun sets → Then "Govee String Lights" switch on and "Scene" Classic
   Christmas.
2. **Night**: If the time is 23:30 → Then "Govee String Lights" switch off.

Both can run locally on the hub (the routine details show "Local" when they qualify).

## Tests
`TESTING.md`: the automated tests and the manual checklist on the hub.
