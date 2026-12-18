# android-tv: SmartThings Edge driver for Android TV and Google TV

A LAN Edge driver for Android TV and Google TV devices. The SmartThings hub talks to the TV over
the Android TV Remote protocol v2, the one the Google TV app uses: no Google or vendor cloud,
nothing to install on the TV, and routines keep working with the Internet down.

> **Status:** tested on a SmartThings hub with a Freebox Player Pop (Android TV 12): pairing,
> power off and on (Wake-on-LAN from deep standby), navigation keys, channels, volume, mute,
> play and pause. Not tested on other TVs yet. Automated tests run the protocol, the RSA key and the
> client against a fake TV over real TLS (`TESTING.md`).

The device exposes:
- `switch`: the TV on or off. See [Power](#power);
- `keypadInput`: arrows, OK, Back, Home, Menu, Settings and digits;
- `mediaPlayback`: play, pause, stop, rewind, fast forward;
- `mediaTrackControl`: next and previous;
- `tvChannel`: channel up, channel down, and a channel number typed as digits;
- `audioVolume` and `audioMute`. See [Volume](#volume);
- `refresh`, which reconnects, or starts pairing when the TV is not paired.

The keys are sent as remote presses: what they do is up to the app on screen. Live TV apps often
ignore next, previous and rewind (oqee, on the Freebox, does).

## Security
- The hub makes its own 2048-bit RSA key and certificate once, on the hub, and keeps them in the
  driver's data. They never leave the hub.
- Pairing pins the TV's public key: the driver refuses, before sending anything, a TV whose
  certificate carries another key.
- The pairing code proves the hub and the TV see the same two keys; it is only used once.

## Prerequisites
- The TV on the same LAN as the hub, and **on** during pairing.
- A fixed DHCP lease is not needed: the driver finds the TV by its mDNS name
  (`_androidtvremote2._tcp`) and looks it up again when its address changes.

## Install
Install **Android TV LAN** from the channel (see the repository README), or package it yourself
with the [SmartThings CLI](https://github.com/SmartThingsCommunity/smartthings-cli), from the
repository root:

```sh
smartthings edge:drivers:package drivers/android-tv       # note the driver id
smartthings edge:channels:assign <driverId> --channel <channelId>
smartthings edge:drivers:install <driverId> --hub <hubId> --channel <channelId>
```

## Add the TV
1. Turn the TV on. In the SmartThings app: Add device → Scan for nearby devices. One device per
   TV appears, named as the TV announces itself.
2. **The first time only**, the hub makes its RSA key: this takes **3 to 20 minutes**, and the
   app shows nothing meanwhile. Keep the TV on.
3. The TV then shows a 6-character code. Open the device → Settings, type it in "Pairing code"
   and save. The device comes online with the TV's state.
4. The code expired, or the TV was off? Open the device, pull down to refresh: the TV shows a
   new code.

If the TV forgets the hub (pairing removed) or is reset, the logs say the TV refused the hub's
key or that its key changed: with the TV on, press Refresh and type the new code.

## Power
The driver sends the remote's power key, as the TV's own remote does. It toggles, so it is only
sent when the TV has said whether it is on.

Many TVs leave the network in deep standby, a minute or so after being turned off: the device
can then not reach them. To turn such a TV on, fill in **"MAC address (to turn on)"** in the
device's settings (the TV's network settings or your router show it). Turning on then:
1. sends a Wake-on-LAN packet, which brings the TV back on the network, screen still off;
2. reconnects, and presses power once the TV says it is off.

The screen comes on 10 to 20 seconds after the command. The app may show a network error
meanwhile: it does not wait that long. With a MAC address set, a TV in deep standby shows as
off rather than offline.

## Volume
TVs that report their volume get an absolute slider. Some report nothing, the Freebox Player Pop
for one: the slider is then relative. Each point it moves sends one volume up or down press, up
to 20 per move, and it goes back to the middle near either end. The app's + and − buttons move
it by one point, so each tap is one press. Mute and unmute show the last press sent.

## Delays
The hub sends a command to the TV within milliseconds. The delay you see between tapping in the
app and the TV reacting is the app and the SmartThings cloud reaching the hub, often 1 to 3
seconds. Routines that run on the hub do not go through the cloud.

## Logs
`smartthings edge:drivers:logcat <driverId> --hub-address <hub IP>`. Every line starts with
`android-tv:`.

## Protocol
[`docs/protocols/android-tv.md`](../../docs/protocols/android-tv.md).
