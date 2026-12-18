# lametric: SmartThings Edge driver for the LaMetric Time

A LAN Edge driver for the LaMetric Time. The SmartThings hub talks to the clock over its local
API v2: no LaMetric cloud, and routines keep working with the Internet down.

> **Status:** written and tested against a fake clock over real TLS (`TESTING.md`). The API
> was measured, read-only, on an LM 37X8 (firmware 2.3.9); the 2022 LaMetric Time is untested.

The device "LaMetric Time" exposes:
- `notification`: routines can show a text on the clock (routine action "Notification",
  "Send a message" depending on the app). Sound, priority, icon and number of scrolls come from
  the device's settings; there is **no sound by default**;
- `audioVolume`: the volume, 0 to 100 %. The app's buttons move it by 5 from the value the app
  shows, which changes only once the clock has answered: presses in quick succession count as
  one, so wait for the value to move before pressing again;
- the component "Brightness" (`switchLevel` and `mode`): the display brightness, and Auto (the
  light sensor) or Manual. Setting a level switches to Manual, as the LaMetric app does. The
  clock keeps the level within its own limit (2 % at the least on an LM 37X8);
- the component "Screensaver" (`switch`): the screensaver on or off, as set in the LaMetric app
  (when dark, or between two times);
- the component "Apps" (`mediaTrackControl`): next and previous app, as the clock's buttons;
- `refresh`, which reads the clock again.

The clock pushes nothing: the driver reads it every 30 seconds and right after each command, so
a change made from the LaMetric app or the clock's buttons shows within 30 seconds. After three
failed reads in a row the device is offline; a wrong API key puts it offline at once.

Not supported: the radio, alarms, Bluetooth, timers, and pushing data to an app.

## Security
- The clock's certificate is self-signed, names no address and expired in 2025: no root can
  vouch for it. The driver pins its public key instead, on the first answer that is a LaMetric's
  state, and checks it on every request **before sending anything**, the API key included.
  Until then it sends no command.
- A clock that answers with another key (another device took the address, the clock was
  replaced) is refused and the device goes offline; the logs say so. Pressing Refresh then pins
  the key now at that address.
- The first contact trusts whatever answers at the address: set the IP of your clock.
- The API key is kept in the device's settings and never logged.

## Prerequisites
- The clock set up in the LaMetric app, on the same LAN as the hub.
- A **fixed DHCP lease** for the clock on your router: the driver talks to that address.
- The clock's **API key**: sign in at [developer.lametric.com](https://developer.lametric.com)
  with your LaMetric account → **My Devices** → your clock. This is the device's key; no app
  needs to be created.

## Install
Install **LaMetric Time LAN** from the channel (see the repository README), or package it
yourself with the [SmartThings CLI](https://github.com/SmartThingsCommunity/smartthings-cli),
from the repository root:

```sh
smartthings edge:drivers:package drivers/lametric       # note the driver id
smartthings edge:channels:assign <driverId> --channel <channelId>
smartthings edge:drivers:install <driverId> --hub <hubId> --channel <channelId>
```

## Add the clock
1. In the SmartThings app: Add device → Scan for nearby devices. One "LaMetric Time" appears.
2. Open it → Settings and fill in "IP address" and "API key". The device comes online with the
   clock's volume, brightness and screensaver.
3. For another clock, scan again once the first one is set up.

## Notifications from a routine
Add the clock to a routine's actions and pick the notification action, then type the text.
Accented and non-Latin characters are sent as is; the clock shows the ones its font has.

The clock cannot draw emoji. The first emoji of the text that has an icon becomes the
notification's icon, animated where the catalog has one (for example ❤️ 🚪 🔔 💡 🔥 ☀️ 🌧️ ❄️ 🎄
🎂 📦 ⚠️ ✅); [`src/icons.lua`](src/icons.lua) lists the 136 that have one. Those are taken out of
the text, as is every other emoji outside the font's range; the few older symbols without an
icon, such as ✨, are sent as is. For any other icon, put its id in brackets anywhere in the text: `[a2867] Bonne année`.
Ids are on [developer.lametric.com/icons](https://developer.lametric.com/icons): `a` for animated,
`i` for static. An emoji or bracketed id alone, with no text, shows just the icon.

The device's settings choose:
- **Notification sound**: none (default), one of the notification sounds, or `alarm1` to
  `alarm13`;
- **Notification priority**: Info is not shown while the screensaver is on; Warning interrupts
  info notifications; Critical interrupts both and shows even over the screensaver;
- **Notification icon**: an icon id from [developer.lametric.com/icons](https://developer.lametric.com/icons),
  e.g. `i2867`, or empty; used when the text has no emoji or bracketed id;
- **Notification cycles**: how many times the text scrolls, 1 by default: the notification
  scrolls once, then the clock goes back to its app. Raise it for text meant to be read from
  across the room.

A notification is sent once and never retried, so it cannot show twice.

## Logs
`smartthings edge:drivers:logcat <driverId> --hub-address <hub IP>`. Every line starts with
`lametric:`.

## Protocol
[`docs/protocols/lametric.md`](../../docs/protocols/lametric.md).
