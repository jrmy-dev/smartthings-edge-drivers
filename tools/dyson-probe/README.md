# dyson-probe

Development tool for the Dyson HushJet Purifier Compact (HJ10). It retrieves the purifier's
local MQTT password (the `dyson-local` driver needs it), establishes the protocol facts recorded
in [`docs/protocols/dyson-hj10.md`](../../docs/protocols/dyson-hj10.md), and produces the
anonymised fixtures in `drivers/dyson-local/tests/fixtures/` used by the driver's tests. It is
not part of the driver, and nothing at runtime depends on it or on the Dyson cloud.

The protocol was learned from libdyson-neon (Apache-2.0), homebridge-dyson-pure-cool (MIT) and
hass-dyson (MIT). No code is copied from them.

## What it does

1. `credentials`: logs in to MyDyson once (email + password + code sent by email), lists the
   account's devices, and decrypts each device's **local** MQTT password. Saved to
   `out/credentials.json` (git-ignored, secret). The redacted manifest (no credentials) goes to
   `out/manifest.redacted.json`.
2. `listen`: on the LAN, checks which of TCP 1883/8883 is open (and the TLS certificate if
   8883), optionally browses mDNS, connects over MQTT, subscribes to each `<type>/<serial>/status/…`
   topic one by one (or `#` with `--all-topics`, to learn whether other topics exist and whether
   a wildcard is refused), requests the current state, the sensor data and the faults, then logs every
   message raw for N minutes.
3. `set-speed`: same as `listen`, plus one `STATE-SET` of the fan speed once the current state
   is known, and a restore of the previous power, mode and speed 20 s later (also on Ctrl+C or
   when the run ends first).
4. `anonymize`: copies the logs to `drivers/dyson-local/tests/fixtures/` with the serial, the
   device name and the IP masked, plus one file per message type (`current_state.json`, `state_change.json`, ...).
   It checks every input first and writes nothing if a local password appears anywhere.

Every log line is JSON: `t` (seconds since start), `kind` (`tcp`, `tls`, `mdns`, `connect`,
`subscribe`, `suback`, `tx`, `rx`, `disconnect`, `note`, `end`), and the topic and payload.
Passwords are never logged.

## Run it (Windows, from the repository root)

Python 3.10 or later. The PC must be on the home Wi-Fi/LAN, like the purifier.

```powershell
cd tools\dyson-probe
python -m venv .venv
.venv\Scripts\pip install -r requirements.txt
```

1. Credentials, once (you will type the password and the emailed code):

   ```powershell
   .venv\Scripts\python probe.py credentials --email you@example.com --country FR
   ```

   The serial and the local password the driver needs are then in `out/credentials.json`
   (`serial` and `local_password`).

   If the login fails with HTTP 429 right after the code is sent, see
   [libdyson-neon#41](https://github.com/libdyson-wg/libdyson-neon/pull/41): it reports that
   MyDyson rate-limits the `android client` User-Agent this tool sends (`USER_AGENT` in
   `probe.py`). A login with it still worked here on 2026-11-03.

   Without a terminal (e.g. from an agent), split it: `--request-only` sends the code, then a
   second run with `--otp <code> --password-file out\password.txt` finishes (delete the file
   afterwards).

2. Find the purifier's IP in your router, and give it a fixed DHCP lease while you are there.

3. Listen 5 minutes with the MyDyson app **closed** on every phone:

   ```powershell
   .venv\Scripts\python probe.py listen --ip 192.168.1.X --minutes 5 --mdns
   ```

   Touch the purifier's own buttons once or twice during the run (power, speed) so state changes
   are captured. If the connect line shows a refusal, rerun with `--protocol 3.1`.

   Then once more for one minute with `--all-topics`, to see whether the purifier publishes
   outside its own root or refuses the wildcard:

   ```powershell
   .venv\Scripts\python probe.py listen --ip 192.168.1.X --minutes 1 --all-topics
   ```

4. Speed test (it sets speed 3, then restores the previous speed after 20 s):

   ```powershell
   .venv\Scripts\python probe.py set-speed --ip 192.168.1.X --speed 3 --minutes 2
   ```

5. Two clients: open the MyDyson app on a phone and keep it on the purifier's screen, then:

   ```powershell
   .venv\Scripts\python probe.py listen --ip 192.168.1.X --minutes 5
   ```

   Change the speed from the app during the run. The log shows whether the probe gets
   disconnected (`disconnect` lines) and whether it sees the app's changes.

6. Idle keepalive: a long run with no polling, to see whether the purifier drops idle clients:

   ```powershell
   .venv\Scripts\python probe.py listen --ip 192.168.1.X --minutes 15 --keepalive 60
   ```

7. Fixtures (serial and IP masked):

   ```powershell
   .venv\Scripts\python probe.py anonymize --ip 192.168.1.X
   ```

`out/` stays on your PC: it holds the local password.
