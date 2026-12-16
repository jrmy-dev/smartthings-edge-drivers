# dyson-local — SmartThings Edge driver for the Dyson HJ10

A LAN Edge driver for the Dyson HushJet Purifier Compact (HJ10). The SmartThings Hub v4 talks
to the purifier directly over its local MQTT broker (plain TCP 1883), so control, routines and
sensors work without the Dyson cloud. The protocol and the design are in
[`docs/protocols/dyson-hj10.md`](../../docs/protocols/dyson-hj10.md).

The device shows up as an air purifier:
- power (`switch`), fan mode (`airPurifierFanMode`: off, auto, sleep, low, medium, high) and
  fan speed (`fanSpeedPercent`, in steps of 10 %). The switch is the power truth: power off
  keeps the last speed shown (never 0 %), and in auto the purifier reports no speed, so the
  percent keeps the last manual value. Setting 0 % turns the purifier off. The slider does not
  leave night mode: in sleep, a new speed applies with night mode still on (choose another fan
  mode to leave it);
- PM2.5 and PM10 (`dustSensor`, µg/m³) and the air quality (`airQualityHealthConcern`, from
  PM2.5 with the US EPA 2024 breakpoints);
- the two filters as components `hepaFilter` ("Electrostatic filter") and
  `activatedCarbonFilter` ("Carbon filter"), each with its remaining life and a
  `replace` status at 10 % or less.

Not exposed: the sleep timer and the fault codes (faults are logged only).

## Prerequisites
- The purifier's **local password** and serial, from
  [`tools/dyson-probe`](../../tools/dyson-probe) (`credentials` command; needs the MyDyson
  account once). Run it again if the purifier's Wi-Fi is reset.
- A **fixed DHCP lease** for the purifier in your router: the driver connects to a fixed IPv4
  address (the purifier advertises no mDNS service).
- The [SmartThings CLI](https://github.com/SmartThingsCommunity/smartthings-cli), logged in to
  the account that owns the hub.

## Deploy
From the repository root:

```sh
smartthings edge:channels:create                           # once; note the channel id
smartthings edge:drivers:package drivers/dyson-local      # note the driver id
smartthings edge:channels:assign <driverId> --channel <channelId>
smartthings edge:channels:enroll <hubId> --channel <channelId>   # once per hub
smartthings edge:drivers:install <driverId> --hub <hubId> --channel <channelId>
```

To update, package again and assign the new version; the hub picks it up within minutes.

## Add the purifier
1. In the SmartThings app: Add device → Scan for nearby devices. One "Air purifier"
   appears (offline until configured).
2. Open it → Settings and fill in "IP address", "Serial number" and "Local password"
   (leave "Product type" at 897). The device goes online within seconds.

The driver handles **one purifier** in v1: once the device exists, further scans create
nothing (delete the device to start over). A second purifier is not supported yet; it would
need one device per purifier and a way to tell them apart at discovery.

## Routine examples (SmartThings app → Routines)
1. **Polluted air**: If "Air purifier" fine dust (PM2.5) is above 25 µg/m³ → Then set
   the fan mode to High.
2. **Away**: If the location mode changes to Away → Then set "Air purifier" fan mode to
   Auto.
3. **Filter**: If "Electrostatic filter" (or "Carbon filter") filter life is below 10 % →
   Then send a notification to members ("Replace the purifier filter").

Routines 1 and 2 can run locally on the hub (the routine details show "Local" when they
qualify), so they keep working with the Internet down. Routine 3 sends a push notification,
which goes through the SmartThings cloud: it needs the Internet.

## Tests
`TESTING.md`: the automated tests (Docker) and the manual checklist on the hub.
