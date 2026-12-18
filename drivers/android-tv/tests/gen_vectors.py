"""Writes tests/vectors.lua: expected bytes from androidtvremote2, the library Home Assistant uses.

Run it again only to refresh the vectors, from this folder, in a venv that has the library:
    python -m pip install androidtvremote2==<version>
    python gen_vectors.py

Both certificates come from throwaway keys made here and dropped at once: the vectors hold only
public data.
"""

import hashlib
import importlib.metadata
import pathlib

from androidtvremote2.certificate_generator import generate_selfsigned_cert
from androidtvremote2.pairing import _create_message, _get_modulus_and_exponent, _int_to_bytes
from androidtvremote2.polo_pb2 import Options
from androidtvremote2.remotemessage_pb2 import RemoteDirection, RemoteMessage
from cryptography import x509


def frame(msg) -> bytes:
    data = msg.SerializeToString()
    size = len(data)
    prefix = b""
    while True:
        byte = size & 0x7F
        size >>= 7
        prefix += bytes([byte | 0x80 if size else byte])
        if not size:
            return prefix + data


def lua_string(data: bytes) -> str:
    return '"' + "".join(f"\\x{b:02x}" for b in data) + '"'


client_pem, _ = generate_selfsigned_cert("client")
server_pem, _ = generate_selfsigned_cert("atvremote/test/test/Test TV/00:00:00:00:00:00")
client_cert = x509.load_pem_x509_certificate(client_pem)
server_cert = x509.load_pem_x509_certificate(server_pem)

suffix = "1A2B"
digest = hashlib.sha256()
for value in (*_get_modulus_and_exponent(client_cert), *_get_modulus_and_exponent(server_cert)):
    digest.update(_int_to_bytes(value))
digest.update(bytes.fromhex(suffix))
secret = digest.digest()
code = f"{secret[0]:02X}{suffix}"
wrong_code = f"{(secret[0] + 1) % 256:02X}{suffix}"

pairing_request = _create_message()
pairing_request.pairing_request.client_name = "SmartThings"
pairing_request.pairing_request.service_name = "atvremote"

options = _create_message()
options.options.preferred_role = Options.RoleType.ROLE_TYPE_INPUT
encoding = options.options.input_encodings.add()
encoding.type = Options.Encoding.ENCODING_TYPE_HEXADECIMAL
encoding.symbol_length = 6

configuration = _create_message()
configuration.configuration.client_role = Options.RoleType.ROLE_TYPE_INPUT
configuration.configuration.encoding.type = Options.Encoding.ENCODING_TYPE_HEXADECIMAL
configuration.configuration.encoding.symbol_length = 6

secret_message = _create_message()
secret_message.secret.secret = secret

ack = {}
for name in ("pairing_request_ack", "options", "configuration_ack", "secret_ack"):
    msg = _create_message()
    getattr(msg, name).SetInParent()
    if name == "secret_ack":
        msg.secret_ack.secret = secret
    if name == "options":
        msg.options.CopyFrom(options.options)
        msg.options.preferred_role = Options.RoleType.ROLE_TYPE_OUTPUT
    ack[name] = msg.SerializePartialToString()
bad_secret = _create_message()
bad_secret.status = 402

features = 1 | 2 | 4 | 32 | 64 | 512
tv_configure = RemoteMessage()
tv_configure.remote_configure.code1 = 622
tv_configure.remote_configure.device_info.model = "Test TV"
tv_configure.remote_configure.device_info.vendor = "Test"
configure_reply = RemoteMessage()
configure_reply.remote_configure.code1 = 622 & features
configure_reply.remote_configure.device_info.unknown1 = 1
configure_reply.remote_configure.device_info.unknown2 = "1"
configure_reply.remote_configure.device_info.package_name = "atvremote"
configure_reply.remote_configure.device_info.app_version = "1.0.0"

tv_set_active = RemoteMessage()
tv_set_active.remote_set_active.SetInParent()
set_active_reply = RemoteMessage()
set_active_reply.remote_set_active.active = features

ping = RemoteMessage()
ping.remote_ping_request.val1 = 300
ping.remote_ping_request.val2 = 7
ping_reply = RemoteMessage()
ping_reply.remote_ping_response.val1 = 300

start_on = RemoteMessage()
start_on.remote_start.started = True
start_off = RemoteMessage()
start_off.remote_start.started = False

ime = RemoteMessage()
ime.remote_ime_key_inject.app_info.app_package = "org.example.launcher"
ime.remote_ime_key_inject.app_info.counter = 3

volume = RemoteMessage()
volume.remote_set_volume_level.volume_max = 100
volume.remote_set_volume_level.volume_level = 25
volume.remote_set_volume_level.volume_muted = True

key = RemoteMessage()
key.remote_key_inject.key_code = 24
key.remote_key_inject.direction = RemoteDirection.SHORT

launch = RemoteMessage()
launch.remote_app_link_launch_request.app_link = "market://launch?id=org.example.app"
launch_url = RemoteMessage()
launch_url.remote_app_link_launch_request.app_link = "https://www.youtube.com"

entries = {
    "library_version": importlib.metadata.version("androidtvremote2"),
    "client_pem": client_pem.decode(),
    "server_pem": server_pem.decode(),
    "server_common_name": "atvremote/test/test/Test TV/00:00:00:00:00:00",
    "client_modulus": _int_to_bytes(_get_modulus_and_exponent(client_cert)[0]),
    "client_exponent": _int_to_bytes(_get_modulus_and_exponent(client_cert)[1]),
    "server_modulus": _int_to_bytes(_get_modulus_and_exponent(server_cert)[0]),
    "server_exponent": _int_to_bytes(_get_modulus_and_exponent(server_cert)[1]),
    "code": code,
    "wrong_code": wrong_code,
    "secret": secret,
    "pairing_request": frame(pairing_request),
    "options": frame(options),
    "configuration": frame(configuration),
    "secret_message": frame(secret_message),
    "pairing_request_ack": ack["pairing_request_ack"],
    "options_ack": ack["options"],
    "configuration_ack": ack["configuration_ack"],
    "secret_ack": ack["secret_ack"],
    "bad_secret": bad_secret.SerializePartialToString(),
    "tv_configure": tv_configure.SerializeToString(),
    "configure_reply": frame(configure_reply),
    "tv_set_active": tv_set_active.SerializeToString(),
    "set_active_reply": frame(set_active_reply),
    "ping": ping.SerializeToString(),
    "ping_reply": frame(ping_reply),
    "start_on": start_on.SerializeToString(),
    "start_off": start_off.SerializeToString(),
    "ime": ime.SerializeToString(),
    "volume": volume.SerializeToString(),
    "key_volume_up": frame(key),
    "launch_package": frame(launch),
    "launch_url": frame(launch_url),
}

lines = ["-- Generated by tests/gen_vectors.py from androidtvremote2; do not edit.", "return {"]
for name, value in entries.items():
    if isinstance(value, bytes):
        lines.append(f"  {name} = {lua_string(value)},")
    elif "\n" in value:
        lines.append(f"  {name} = [[\n{value}]],")
    else:
        lines.append(f'  {name} = "{value}",')
lines.append("}")
pathlib.Path(__file__).with_name("vectors.lua").write_text("\n".join(lines) + "\n", encoding="utf-8", newline="\n")
print("wrote vectors.lua with", len(entries), "entries")
