# hue-syncbox: SmartThings Edge driver for the Philips Hue Play HDMI Sync Box

A LAN Edge driver for the Philips Hue Play HDMI Sync Box. The SmartThings hub talks to the box
over its local HTTPS API: no Hue cloud, and routines keep working with the Internet down.

> **Status:** tested on a SmartThings hub with a real Sync Box: pairing, the certificate
> name check, reading, and every command but the HDMI input. Automated tests run against
> recorded state and a fake box over real TLS (`TESTING.md`).

The device "Sync Box" exposes:
- `switch`: the light sync on or off. On also wakes the box from standby;
- the component "Sync mode" (`mode`): Video, Music or Game. Choosing a mode starts the sync in
  it, as the Hue Sync app does. While the sync is off it shows the mode the box will start in;
- the component "Intensity" (`mode`): Subtle, Moderate, High or Intense, the current mode's;
- the component "HDMI input" (`mode`): HDMI 1 to HDMI 4;
- `refresh`, which reads the box again, or starts pairing when it is not paired.

The box pushes nothing: the driver reads it every 10 seconds and right after each command, so a
change made from the Hue Sync app or the remote shows within 10 seconds. After three failed
reads in a row the device is offline.

Not supported: brightness, presets, the Hue entertainment area, input names, and more than one
box per hub.

## Security
- Verification is always on. The box's certificate must chain to Signify's `root-hsb` root,
  pinned in the driver; no other root is trusted.
- The certificate names no address, only the box's unique id: the driver records that id when it
  pairs and refuses, before sending anything, a box whose certificate carries another one. If
  the hub cannot read the certificate's name, the driver logs it once and then checks the chain
  only: any Sync Box would be accepted at that address.
- The token is kept in the device's driver data and never logged.

## Prerequisites
- The box set up in the Hue Sync app, on the same LAN as the hub.
- A **fixed DHCP lease** for the box on your router: the driver talks to that address.

## Install
Install **Hue Sync Box LAN** from the channel (see the repository README), or package it
yourself with the [SmartThings CLI](https://github.com/SmartThingsCommunity/smartthings-cli),
from the repository root:

```sh
smartthings edge:drivers:package drivers/hue-syncbox       # note the driver id
smartthings edge:channels:assign <driverId> --channel <channelId>
smartthings edge:drivers:install <driverId> --hub <hubId> --channel <channelId>
```

## Add the box
1. In the SmartThings app: Add device → Scan for nearby devices. One "Sync Box" appears. The
   driver handles **one box**: once the device exists, further scans create nothing.
2. Open it → Settings and fill in "IP address".
3. **Right after saving, go to the box and hold its button** until its LED blinks green. The
   driver waits 3 minutes for it, but the SmartThings app does not show that it is waiting:
   the device just stays offline until the box answers. Once paired, it comes online with the
   box's state.
4. Missed the 3 minutes? Open the device, pull down to refresh, and hold the button again.

If the box forgets the hub (registration removed in the Hue Sync app, box reset), the device
goes offline and the logs say so: press Refresh, then hold the button.

If the box is replaced, the new one answers with another unique id and the device goes
offline: press Refresh, then hold the new box's button.

Deleting the device does not remove the hub from the box: remove the "SmartThings" registration
in the Hue Sync app's settings.

## Logs
`smartthings edge:drivers:logcat <driverId> --hub-address <hub IP>`. Every line starts with
`syncbox:`.

## Protocol
[`docs/protocols/hue-syncbox.md`](../../docs/protocols/hue-syncbox.md).
