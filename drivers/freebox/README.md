# freebox: SmartThings Edge driver for the Freebox

A LAN Edge driver for the Freebox (Freebox OS API v8 and later: Pop, Delta, Ultra). The
SmartThings hub talks to the box over its local HTTPS API: no cloud, and routines keep working
with the Internet down.

> **Status:** tested on a SmartThings hub with a Freebox Ultra: pairing, the certificate checks,
> the Internet link and phone presence. The Wi-Fi switch is not tested yet. Automated tests run
> against documented answers and a fake box over real TLS (`TESTING.md`).

The device "Freebox" exposes:
- `switch` (component "Wi-Fi"): the box's Wi-Fi, every band and network, on or off. Needs a right
  you grant in Freebox OS, see [Wi-Fi switch](#wi-fi-switch);
- the component "Internet" (`presenceSensor`): present while the box's Internet link is up;
- `refresh`, which reads the box again, or starts pairing when it is not paired.

Each phone you list in its settings gets its own presence device ("Phone 1", or the name the box
gives it), present while the phone is on the box's network (main or guest Wi-Fi, or wired).

The box pushes nothing: the driver reads it every 30 seconds, and right after a command. After
three failed reads in a row the devices are offline.

Not supported: the guest Wi-Fi switch (the API has no on/off for it, see
[the protocol notes](../../docs/protocols/freebox.md#not-used)), the Freebox Player, calls,
downloads, the alarm and the cameras, the public IP address and the bandwidth (SmartThings has no
standard capability for them), and more than one box per hub.

## Security
- Verification is always on. The box's certificate must chain to one of Free's two roots, pinned
  in the driver; no other root is trusted.
- Every Freebox's certificate chains to those roots, so the driver also checks that the
  certificate names `mafreebox.freebox.fr`, the name a Freebox answers to on its own LAN, and
  refuses anything else before sending a request. The hub asks for that name whatever the address
  you give, so the box's IP address is as safe as the name.
- Each box's certificate also carries its own name (`<id>.fbxos.fr`). The driver pins it when you
  pair, and refuses another box's certificate before sending anything, the app token included.
  After Free replaces your box, delete the device and add it again to pair the new one.
  Some hubs cannot read the certificate's alternative names (the hub tested here cannot): this
  check is then what binds the driver to your box. A hub that can read neither checks the chain
  only, and the driver logs it once.
- The app token is kept in the device's driver data and never logged. MAC addresses and the box's
  host names are never logged either.

## Prerequisites
- The hub on the Freebox's network (behind the box, not behind another router).
- The Freebox in router mode (not bridge mode), with Freebox OS API v8 or later.
- Physical access to the box: pairing is accepted on its front screen.
- If the hub's Wi-Fi goes through the Freebox: switching the Wi-Fi off from SmartThings cuts the
  hub off too. Only a wired hub can switch it back on.

## Install
Install **Freebox LAN** from the channel (see the repository README), or package it yourself with
the [SmartThings CLI](https://github.com/SmartThingsCommunity/smartthings-cli), from the
repository root:

```sh
smartthings edge:drivers:package drivers/freebox       # note the driver id
smartthings edge:channels:assign <driverId> --channel <channelId>
smartthings edge:drivers:install <driverId> --hub <hubId> --channel <channelId>
```

## Add the box
1. Be next to the Freebox, then in the SmartThings app: Add device → Scan for nearby devices.
   One "Freebox" appears. The driver handles **one box**: once the device exists, further scans
   create nothing.
2. **Right away, look at the Freebox's front screen**: it asks whether to authorize
   "SmartThings" (on "SmartThings Hub"). Accept it with the right arrow (or by choosing "Oui"),
   within 3 minutes. The SmartThings app does not show that it is waiting: the device just stays
   offline until you accept. Once accepted, it comes online with the box's state.
3. Nothing on the screen? The hub may not reach `mafreebox.freebox.fr`: open the device →
   Settings → "Freebox address" and enter the box's IP address (`192.168.1.254` unless you changed
   the box's network settings). Saving starts pairing again: watch the
   screen.
4. Missed the 3 minutes, or refused by mistake? Open the device, pull down to refresh, and accept
   on the screen.

If the authorization is revoked in Freebox OS or the box is reset, the device goes offline and
the logs say so: press Refresh, then accept on the screen again.

Deleting the device does not remove the authorization from the box: remove "SmartThings" in
Freebox OS > Paramètres de la Freebox > Gestion des accès > Applications.

## Wi-Fi switch
A new application may only read the box. To switch the Wi-Fi from SmartThings, give it the right
in Freebox OS (http://mafreebox.freebox.fr from a computer on the box's network):
**Paramètres de la Freebox > Gestion des accès > Applications > SmartThings**, tick
**« Modification des réglages de la Freebox »**, and save. Without it the switch goes back to the
box's state and the logs say which right is missing.

The switch is the box's global Wi-Fi switch, the one Freebox OS shows. A Wi-Fi planning or
standby set in Freebox OS can still turn the Wi-Fi off on its own.

## Phones (presence)
1. Find each phone's MAC address in Freebox OS > Périphériques réseau (or in the phone's Wi-Fi
   settings).
2. Phones use a private (random) MAC address per network by default. Either turn it off for your
   home network in the phone's Wi-Fi settings, or use the private address the phone shows for
   that network: it stays the same on that network.
3. Open the Freebox device → Settings → "Phones to track", and enter the addresses separated by
   commas, e.g. `aa:bb:cc:dd:ee:01, aa:bb:cc:dd:ee:02`. A presence device appears for each
   within 30 seconds, named after the box's name for the phone when it has one. Rename it as you
   like.
4. To stop tracking a phone, remove its address from the list: its device is deleted. Deleting the
   presence device alone does not stop it: it comes back at the next read.

A phone is present as soon as the box sees it on its network (on the Wi-Fi: associated with it),
and away once the box has not seen it for
"Away after" minutes (10 by default). Phones leave the Wi-Fi while they sleep; a short delay gives
false departures, a long one late ones.

Why a list of addresses rather than a device per host found: the box knows every device that ever
joined the network (TVs, guests' phones, plugs), and creating a device for each would flood the
app. Listing the phones also means the driver reads only those hosts, one request each, instead
of the box's whole host list every 30 seconds.

## Logs
`smartthings edge:drivers:logcat <driverId> --hub-address <hub IP>`. Every line starts with
`freebox:`; the pairing request line starts with `PAIRING:`.

## Protocol
[`docs/protocols/freebox.md`](../../docs/protocols/freebox.md).
