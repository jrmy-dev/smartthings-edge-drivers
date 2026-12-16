"""Protocol probe for the Dyson HushJet Purifier Compact (HJ10).

Development tool, not part of the driver: it establishes the facts recorded in
docs/protocols/dyson-hj10.md. Written from the protocol as described by
libdyson-neon (Apache-2.0), homebridge-dyson-pure-cool (MIT) and hass-dyson (MIT); no code is
copied from them.

Subcommands:
  credentials  one-time MyDyson login (email OTP), saves local credentials to out/
  listen       connects to the purifier on the LAN and logs every message raw to out/
  set-speed    like listen, plus one STATE-SET of the fan speed (then restores it)
  anonymize    turns out/ logs into the driver's test fixtures with serial and IP masked

Secrets (account password, local MQTT password) are never printed or written to the logs.
"""

from __future__ import annotations

import argparse
import base64
import getpass
import hashlib
import json
import re
import socket
import ssl
import sys
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

OUT = Path(__file__).resolve().parent / "out"
REPO = Path(__file__).resolve().parents[2]
FIXTURES = REPO / "drivers" / "dyson-local" / "tests" / "fixtures"
CREDENTIALS = OUT / "credentials.json"

API_HOSTS = {"global": "https://appapi.cp.dyson.com", "cn": "https://appapi.cp.dyson.cn"}
USER_AGENT = "android client"
# libdyson-neon: AES-256-CBC, key bytes 0x01..0x20, zero IV.
LOCAL_CREDENTIALS_KEY = bytes(range(1, 33))
LOCAL_CREDENTIALS_IV = bytes(16)

SERIAL_MASK = "SERIAL-REDACTED"
IP_MASK = "192.0.2.10"


def now_iso() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


# ---------------------------------------------------------------------------------------------
# Cloud: one-time credential retrieval


def cmd_credentials(args: argparse.Namespace) -> None:
    import requests

    host = API_HOSTS[args.region]
    session = requests.Session()
    session.headers["User-Agent"] = USER_AGENT

    def call(method: str, path: str, **kwargs: Any) -> requests.Response:
        response = session.request(method, host + path, timeout=30, **kwargs)
        print(f"{method} {path} -> HTTP {response.status_code}")
        return response

    # Two-phase use without a terminal: `--request-only` sends the emailed code and keeps the
    # challenge; a second run with `--otp` finishes the login from it.
    challenge_file = OUT / "challenge.json"
    stored = json.loads(challenge_file.read_text(encoding="utf-8")) if challenge_file.exists() else None
    if args.otp and not (stored and stored["email"] == args.email):
        # Requesting a new code here would make the typed one stale and burn an email.
        sys.exit("No pending code for this email: run with --request-only first.")
    if args.otp and not args.request_only:
        challenge_id = stored["challengeId"]
    else:
        call("GET", "/v1/provisioningservice/application/Android/version").raise_for_status()
        status = call(
            "POST",
            "/v3/userregistration/email/userstatus",
            params={"country": args.country},
            json={"email": args.email},
        )
        status.raise_for_status()
        account_status = status.json().get("accountStatus")
        print(f"accountStatus = {account_status}")
        if account_status != "ACTIVE":
            sys.exit("The account is not ACTIVE; check the email and the country code.")

        auth = call(
            "POST",
            "/v3/userregistration/email/auth",
            params={"country": args.country, "culture": "en-US"},
            json={"email": args.email},
        )
        if auth.status_code == 429:
            sys.exit("Dyson refused: OTP requested too often. Wait a few minutes and retry.")
        auth.raise_for_status()
        challenge_id = auth.json()["challengeId"]
        if args.request_only:
            OUT.mkdir(exist_ok=True)
            challenge_file.write_text(json.dumps({"email": args.email, "challengeId": challenge_id}), encoding="utf-8")
            print("Code sent by email. Rerun with --otp <code> to finish.")
            return

    if args.password_file:
        # utf-8-sig drops the BOM Notepad may add; only the line ending is stripped, since
        # spaces can be part of a password.
        lines = Path(args.password_file).read_text(encoding="utf-8-sig").splitlines()
        password = lines[0].rstrip("\r\n") if lines else ""
        if not password:
            sys.exit(f"{args.password_file} is empty.")
    else:
        password = getpass.getpass("MyDyson account password (not echoed): ")
    otp = args.otp or input("Code received by email: ").strip()
    verify = call(
        "POST",
        "/v3/userregistration/email/verify",
        json={
            "email": args.email,
            "password": password,
            "challengeId": challenge_id,
            "otpCode": otp,
        },
    )
    if verify.status_code == 400:
        sys.exit("Login refused (wrong password or code).")
    verify.raise_for_status()
    challenge_file.unlink(missing_ok=True)
    token_info = verify.json()
    print(f"verify response keys: {sorted(token_info)}")
    session.headers["Authorization"] = f"{token_info['tokenType']} {token_info['token']}"

    manifest = call("GET", "/v2/provisioningservice/manifest")
    manifest.raise_for_status()
    devices = manifest.json()

    OUT.mkdir(exist_ok=True)
    saved = []
    redacted = []
    for device in devices:
        encrypted = device.get("LocalCredentials")
        local_password = decrypt_local_password(encrypted) if encrypted else None
        saved.append(
            {
                "serial": device.get("Serial"),
                "name": device.get("Name"),
                "product_type": device.get("ProductType"),
                "version": device.get("Version"),
                "local_password": local_password,
            }
        )
        redacted.append(redact_manifest_entry(device))
        print(
            f"device: name={device.get('Name')!r} product_type={device.get('ProductType')!r} "
            f"version={device.get('Version')!r} local_credentials={'yes' if local_password else 'NO'}"
        )

    CREDENTIALS.write_text(json.dumps(saved, indent=2), encoding="utf-8")
    (OUT / "manifest.redacted.json").write_text(json.dumps(redacted, indent=2), encoding="utf-8")
    print(f"Saved {len(saved)} device(s) to {CREDENTIALS} (secret, git-ignored).")
    print(f"Saved the manifest without secrets to {OUT / 'manifest.redacted.json'}.")


def decrypt_local_password(encrypted: str) -> str:
    from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes

    decryptor = Cipher(algorithms.AES(LOCAL_CREDENTIALS_KEY), modes.CBC(LOCAL_CREDENTIALS_IV)).decryptor()
    plain = decryptor.update(base64.b64decode(encrypted)) + decryptor.finalize()
    plain = plain[: -plain[-1]]
    return json.loads(plain)["apPasswordHash"]


def redact_manifest_entry(device: dict[str, Any]) -> dict[str, Any]:
    serial = device.get("Serial") or ""

    def scrub(value: Any) -> Any:
        if isinstance(value, dict):
            return {k: scrub(v) for k, v in value.items() if k != "LocalCredentials"}
        if isinstance(value, list):
            return [scrub(v) for v in value]
        if isinstance(value, str) and serial and serial in value:
            return value.replace(serial, SERIAL_MASK)
        return value

    return scrub(device)


# ---------------------------------------------------------------------------------------------
# LAN: MQTT probe


def load_device(serial: str | None) -> dict[str, Any]:
    if not CREDENTIALS.exists():
        sys.exit(f"{CREDENTIALS} is missing: run the 'credentials' subcommand first.")
    devices = [d for d in json.loads(CREDENTIALS.read_text(encoding="utf-8")) if d.get("local_password")]
    if serial:
        devices = [d for d in devices if d["serial"] == serial]
    if len(devices) != 1:
        names = [(d["name"], d["product_type"]) for d in devices]
        sys.exit(f"Expected exactly one device, found {names}; pass --serial.")
    return devices[0]


class Log:
    """Raw JSONL log: every received message, every sent message, every connection event."""

    def __init__(self, label: str) -> None:
        OUT.mkdir(exist_ok=True)
        stamp = datetime.now().strftime("%Y%m%d-%H%M%S")
        self.path = OUT / f"{label}-{stamp}.jsonl"
        self.file = self.path.open("a", encoding="utf-8")
        self.started = time.monotonic()

    def write(self, kind: str, **fields: Any) -> None:
        entry = {"t": round(time.monotonic() - self.started, 3), "at": now_iso(), "kind": kind, **fields}
        self.file.write(json.dumps(entry) + "\n")
        self.file.flush()
        summary = fields.get("msg") or fields.get("detail") or ""
        print(f"[{entry['t']:8.1f}s] {kind:10} {fields.get('topic', '')} {summary}")


def tcp_scan(ip: str, log: Log) -> dict[int, bool]:
    result = {}
    for port in (1883, 8883):
        try:
            with socket.create_connection((ip, port), timeout=3):
                result[port] = True
        except OSError as error:
            result[port] = False
            log.write("tcp", port=port, open=False, detail=str(error))
            continue
        log.write("tcp", port=port, open=True)
    if result.get(8883):
        context = ssl.create_default_context()
        context.check_hostname = False
        context.verify_mode = ssl.CERT_NONE  # probe only: we record the certificate, we trust nothing
        try:
            with socket.create_connection((ip, 8883), timeout=5) as raw:
                with context.wrap_socket(raw) as tls:
                    cert = tls.getpeercert(binary_form=True) or b""
                    log.write(
                        "tls",
                        port=8883,
                        version=tls.version(),
                        cipher=tls.cipher()[0],
                        cert_sha256=hashlib.sha256(cert).hexdigest(),
                    )
        except OSError as error:
            log.write("tls", port=8883, detail=f"handshake failed: {error}")
    return result


def browse_mdns(log: Log, seconds: float) -> None:
    try:
        from zeroconf import ServiceBrowser, Zeroconf
    except ImportError:
        log.write("mdns", detail="zeroconf not installed, skipped")
        return

    class Listener:
        def add_service(self, zc: Any, service_type: str, name: str) -> None:
            info = zc.get_service_info(service_type, name)
            addresses = info.parsed_addresses() if info else []
            log.write("mdns", service_type=service_type, name=name, addresses=addresses, port=info.port if info else None)

        def update_service(self, *args: Any) -> None:
            pass

        def remove_service(self, *args: Any) -> None:
            pass

    zc = Zeroconf()
    try:
        for service in ("_dyson_mqtt._tcp.local.", "_mqtt._tcp.local."):
            ServiceBrowser(zc, service, Listener())
        time.sleep(seconds)
    finally:
        zc.close()
    log.write("mdns", detail=f"browse finished after {seconds:.0f}s")


def run_mqtt(args: argparse.Namespace, label: str, speed: int | None) -> None:
    import paho.mqtt.client as mqtt

    device = load_device(args.serial)
    serial, product_type = device["serial"], args.product_type or device["product_type"]
    root = f"{product_type}/{serial}"
    log = Log(label)
    print(f"Logging to {log.path}")
    log.write("device", product_type=product_type, name=device["name"], version=device["version"])

    ports = tcp_scan(args.ip, log)
    if args.mdns:
        browse_mdns(log, 5)
    port = args.port or (1883 if ports.get(1883) else 8883 if ports.get(8883) else None)
    if port is None:
        sys.exit("Neither 1883 nor 8883 is open on that IP; check the address and the Wi-Fi.")

    state: dict[str, Any] = {"connected": False, "current": None}
    # The HJ10 broker refuses wildcard filters (SUBACK failure on "<root>/#"), so each known
    # status topic is subscribed on its own and its SUBACK logged; "#" stays opt-in. Never
    # overlapping filters: they deliver each message twice.
    if args.topic:
        topics = [topic.replace("{root}", root) for topic in args.topic]
    elif args.all_topics:
        topics = ["#"]
    else:
        topics = [f"{root}/status/{name}" for name in ("current", "faults", "connection", "software", "summary")]
    pending: dict[int, str] = {}

    def on_connect(client: Any, userdata: Any, flags: Any, reason_code: Any, properties: Any) -> None:
        log.write("connect", detail=str(reason_code), port=port, protocol=args.protocol)
        if reason_code.is_failure:
            return
        state["connected"] = True
        pending.clear()  # SUBACKs of a previous session will never come
        for topic in topics:
            result, mid = client.subscribe(topic, qos=1)
            if result == mqtt.MQTT_ERR_SUCCESS:
                pending[mid] = topic
            log.write("subscribe", topic=topic, mid=mid, result=result)

    def on_subscribe(client: Any, userdata: Any, mid: int, reason_codes: Any, properties: Any) -> None:
        log.write("suback", topic=pending.pop(mid, None), mid=mid, granted=[str(code) for code in reason_codes])
        if pending:
            return
        for msg in ("REQUEST-CURRENT-STATE", "REQUEST-PRODUCT-ENVIRONMENT-CURRENT-SENSOR-DATA", "REQUEST-CURRENT-FAULTS"):
            send(client, {"msg": msg, "time": now_iso()})

    def on_disconnect(client: Any, userdata: Any, flags: Any, reason_code: Any, properties: Any) -> None:
        state["connected"] = False
        log.write("disconnect", detail=str(reason_code))

    def on_message(client: Any, userdata: Any, message: Any) -> None:
        raw = message.payload.decode("utf-8", errors="replace")
        try:
            payload: Any = json.loads(raw)
        except ValueError:
            payload = raw
        msg = payload.get("msg") if isinstance(payload, dict) else None
        log.write("rx", topic=message.topic, qos=message.qos, retain=message.retain, msg=msg, payload=payload)
        if msg == "CURRENT-STATE":
            state["current"] = dict(payload.get("product-state") or {})
        elif msg == "STATE-CHANGE" and state["current"] is not None:
            for key, change in (payload.get("product-state") or {}).items():
                if isinstance(change, list) and len(change) == 2:
                    state["current"][key] = change[1]

    def send(client: Any, payload: dict[str, Any]) -> None:
        topic = f"{root}/command"
        client.publish(topic, json.dumps(payload), qos=1)
        log.write("tx", topic=topic, msg=payload["msg"], payload=payload)

    protocol = mqtt.MQTTv311 if args.protocol == "3.1.1" else mqtt.MQTTv31
    client = mqtt.Client(
        callback_api_version=mqtt.CallbackAPIVersion.VERSION2,
        client_id=f"dyson-probe-{int(time.time())}",
        protocol=protocol,
    )
    client.username_pw_set(serial, device["local_password"])
    if port == 8883:
        client.tls_set(cert_reqs=ssl.CERT_NONE)  # probe only: what the device presents is logged
        client.tls_insecure_set(True)
    client.on_connect, client.on_subscribe = on_connect, on_subscribe
    client.on_disconnect, client.on_message = on_disconnect, on_message
    client.connect_async(args.ip, port, keepalive=args.keepalive)
    client.loop_start()

    deadline = time.monotonic() + args.minutes * 60
    # Power and mode keys first so the device is in the right mode before its speed is set.
    restore_keys = ("fpwr", "fmod", "auto", "fnsp")
    previous: dict[str, str] = {}
    speed_sent_at: float | None = None
    restored = False
    last_poll = time.monotonic()

    def restore() -> None:
        nonlocal restored
        if previous and state["connected"]:
            send(client, {"msg": "STATE-SET", "time": now_iso(), "mode-reason": "LAPP", "data": previous})
            time.sleep(2)  # leave time for the publish and the STATE-CHANGE to be logged
        else:
            log.write("note", detail=f"could not restore {previous}: not connected")
        restored = True

    try:
        while time.monotonic() < deadline:
            time.sleep(1)
            if speed is not None and speed_sent_at is None and state["connected"] and state["current"]:
                previous = {k: v for k in restore_keys if isinstance(v := state["current"].get(k), str)}
                log.write("note", detail=f"speed test: previous values {previous}")
                send(client, {"msg": "STATE-SET", "time": now_iso(), "mode-reason": "LAPP", "data": {"fnsp": f"{speed:04d}"}})
                speed_sent_at = time.monotonic()
            if speed_sent_at is not None and not restored and time.monotonic() - speed_sent_at > 20:
                restore()
            if args.poll and state["connected"] and time.monotonic() - last_poll >= args.poll:
                last_poll = time.monotonic()
                send(client, {"msg": "REQUEST-PRODUCT-ENVIRONMENT-CURRENT-SENSOR-DATA", "time": now_iso()})
    except KeyboardInterrupt:
        log.write("note", detail="stopped by user")
    finally:
        if speed_sent_at is not None and not restored:
            restore()
        client.loop_stop()
        client.disconnect()
        log.write("end", detail="probe finished")
    print(f"Done. Raw log: {log.path}")


# ---------------------------------------------------------------------------------------------
# Fixtures


def cmd_anonymize(args: argparse.Namespace) -> None:
    if not CREDENTIALS.exists():
        sys.exit(f"{CREDENTIALS} is missing: run the 'credentials' subcommand first.")
    devices = json.loads(CREDENTIALS.read_text(encoding="utf-8"))

    def spellings(value: str) -> set[str]:
        # The logs are JSON with ASCII escapes: a name containing U+00E9 is written with the
        # six characters "é", so the escaped form must be masked too.
        return {value, json.dumps(value)[1:-1]}

    passwords = [s for d in devices if d.get("local_password") for s in spellings(d["local_password"])]
    # Longest first, whole tokens only: a short value must not eat part of a longer one
    # (192.168.1.1 inside 192.168.1.10).
    masks = sorted(
        [(s, SERIAL_MASK) for d in devices if d.get("serial") for s in spellings(d["serial"])]
        + [(s, "Purifier") for d in devices if d.get("name") for s in spellings(d["name"])]
        + [(args.ip, IP_MASK)],
        key=lambda pair: len(pair[0]),
        reverse=True,
    )
    patterns = [(re.compile(rf"(?<![\w.]){re.escape(value)}(?![\w.])"), mask) for value, mask in masks]

    def scrub(text: str) -> str:
        for pattern, mask in patterns:
            text = pattern.sub(mask, text)
        return text

    sources = sorted(OUT.glob("*.jsonl"))
    manifest = OUT / "manifest.redacted.json"
    if manifest.exists():
        sources.append(manifest)
    contents = {path: path.read_text(encoding="utf-8") for path in sources}
    # Check everything before writing anything, so a refusal never leaves partial fixtures.
    for path, text in contents.items():
        if any(secret in text for secret in passwords):
            sys.exit(f"A local password appears in {path.name}; refusing to write fixtures.")

    outputs: dict[Path, str] = {}
    first_by_msg: dict[str, Any] = {}
    for path, text in contents.items():
        scrubbed = scrub(text)
        if path == manifest:
            outputs[FIXTURES / "manifest.json"] = scrubbed
            continue
        outputs[FIXTURES / f"log-{path.stem}.jsonl"] = scrubbed
        for line in scrubbed.splitlines():
            entry = json.loads(line)
            # Our own commands echoed back on the command topic are not device messages.
            if entry["kind"] == "rx" and entry.get("msg") and not entry["topic"].endswith("/command"):
                first_by_msg.setdefault(entry["msg"], entry)
    for msg, entry in first_by_msg.items():
        outputs[FIXTURES / f"{msg.lower().replace('-', '_')}.json"] = json.dumps(entry, indent=2) + "\n"

    FIXTURES.mkdir(parents=True, exist_ok=True)
    for path, text in outputs.items():
        path.write_text(text, encoding="utf-8")
    print(f"Wrote {len(first_by_msg)} message fixture(s) and the logs to {FIXTURES}.")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)

    creds = sub.add_parser("credentials", help="one-time MyDyson login, saves local credentials")
    creds.add_argument("--email", required=True)
    creds.add_argument("--country", default="FR", help="account country code (default FR)")
    creds.add_argument("--region", choices=sorted(API_HOSTS), default="global")
    creds.add_argument("--request-only", action="store_true", help="only send the emailed code")
    creds.add_argument("--otp", help="the emailed code (finishes a --request-only run)")
    creds.add_argument("--password-file", help="file whose first line is the account password")

    for name, help_text in (("listen", "log every message"), ("set-speed", "log, then test one speed command")):
        p = sub.add_parser(name, help=help_text)
        p.add_argument("--ip", required=True, help="purifier LAN address")
        p.add_argument("--serial", help="needed only if the account has several devices")
        p.add_argument("--product-type", help="override the manifest's ProductType for the topic root")
        p.add_argument("--port", type=int, help="force 1883 or 8883 (default: whichever is open)")
        p.add_argument("--protocol", choices=("3.1.1", "3.1"), default="3.1.1")
        p.add_argument("--keepalive", type=int, default=60)
        p.add_argument("--minutes", type=float, default=3.0)
        p.add_argument("--poll", type=int, default=0, help="request sensor data every N seconds (0 = once)")
        p.add_argument("--mdns", action="store_true", help="also browse mDNS for 5 s (needs zeroconf)")
        p.add_argument("--all-topics", action="store_true", help="subscribe to '#' instead of the device root")
        p.add_argument("--topic", action="append", help="subscribe to this filter instead ('{root}' expands); repeatable")
        if name == "set-speed":
            p.add_argument("--speed", type=int, required=True, choices=range(1, 11))

    anon = sub.add_parser("anonymize", help="write the test fixtures with serial and IP masked")
    anon.add_argument("--ip", required=True, help="the purifier IP used during the probes")

    args = parser.parse_args()
    if args.command == "credentials":
        cmd_credentials(args)
    elif args.command == "listen":
        run_mqtt(args, "listen", None)
    elif args.command == "set-speed":
        run_mqtt(args, "set-speed", args.speed)
    else:
        cmd_anonymize(args)


if __name__ == "__main__":
    main()
