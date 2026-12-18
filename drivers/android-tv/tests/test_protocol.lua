-- The protocol modules against bytes from androidtvremote2 (tests/vectors.lua).

local pb = require "protobuf"
local x509 = require "x509"
local atv = require "atv"
local v = require "vectors"
local t = require "helpers"

local function unframe(framed)
  local message, rest = pb.unframe(framed)
  t.eq(rest, "", "nothing after the message")
  return message
end

return {
  { "varints round-trip, negative ones as 10 bytes", function()
    for _, n in ipairs({ 0, 1, 127, 128, 300, 16383, 16384, 2 ^ 31 // 1, 2 ^ 53 // 1 }) do
      local encoded = pb.varint(n)
      local decoded, pos = pb.read_varint(encoded, 1)
      t.eq(decoded, n, "varint " .. n)
      t.eq(pos, #encoded + 1, "position after " .. n)
    end
    t.eq(#pb.varint(-1), 10, "negative varint length")
    t.eq(pb.read_varint(pb.varint(-1), 1), -1, "negative varint")
  end },

  { "unframe waits for a whole message and keeps what follows", function()
    local two = pb.frame("abc") .. pb.frame("de")
    t.eq(pb.unframe(two:sub(1, 3)), nil, "partial message")
    t.eq(pb.unframe("\x80"), nil, "partial length")
    local first, rest = pb.unframe(two)
    t.eq(first, "abc", "first message")
    t.eq(pb.unframe(rest), "de", "second message")
  end },

  { "decode rejects truncated input", function()
    t.eq(pcall(pb.decode, "\x0a\x05ab"), false, "short length-delimited field")
  end },

  { "certificates give the modulus, exponent and common name the library sees", function()
    local client = x509.parse_pem(v.client_pem)
    t.eq(client.modulus, v.client_modulus, "client modulus")
    t.eq(client.exponent, v.client_exponent, "client exponent")
    t.eq(client.common_name, "client", "client common name")
    local server = x509.parse_pem(v.server_pem)
    t.eq(server.modulus, v.server_modulus, "server modulus")
    t.eq(server.common_name, v.server_common_name, "server common name")
  end },

  { "a broken certificate is an error, not a crash", function()
    local parsed, err = x509.parse("\x30\x82\x01")
    t.eq(parsed, nil, "result")
    t.truthy(err, "error text")
    t.eq(x509.parse_pem("nothing"), nil, "not PEM")
  end },

  { "pairing messages match the library byte for byte", function()
    t.eq(atv.pairing_request("SmartThings"), v.pairing_request, "pairing request")
    t.eq(atv.on_pairing_message(v.pairing_request_ack), { send = v.options }, "options")
    t.eq(atv.on_pairing_message(v.options_ack), { send = v.configuration }, "configuration")
    t.eq(atv.on_pairing_message(v.configuration_ack), { code_shown = true }, "code shown")
    t.eq(atv.on_pairing_message(v.secret_ack), { paired = true }, "paired")
  end },

  { "a status other than 200 stops pairing with its meaning", function()
    local result = atv.on_pairing_message(v.bad_secret)
    t.eq(result.error, "TV answered 402 (bad secret)", "error")
  end },

  { "the secret matches the library and the code's checksum", function()
    local client = x509.parse_pem(v.client_pem)
    local server = x509.parse_pem(v.server_pem)
    local secret = atv.pairing_secret(client, server, v.code, t.sha256)
    t.eq(secret, v.secret, "secret")
    t.eq(atv.secret_message(secret), v.secret_message, "secret message")
    t.eq(atv.pairing_secret(client, server, " " .. v.code:lower() .. " ", t.sha256), v.secret, "code typed in lower case")
    local none, err = atv.pairing_secret(client, server, v.wrong_code, t.sha256)
    t.eq(none, nil, "wrong code")
    t.truthy(err:find("does not match"), "wrong code error")
    t.eq(atv.pairing_secret(client, server, "12345", t.sha256), nil, "short code")
    t.eq(atv.pairing_secret(client, server, "GGGGGG", t.sha256), nil, "not hexadecimal")
  end },

  { "the remote answers configure, set active and ping like the library", function()
    t.eq(atv.on_remote_message(v.tv_configure).send, v.configure_reply, "configure")
    t.eq(atv.on_remote_message(v.tv_set_active).send, v.set_active_reply, "set active")
    t.eq(atv.on_remote_message(v.ping).send, v.ping_reply, "ping")
  end },

  { "the remote reports power, app and volume", function()
    t.eq(atv.on_remote_message(v.start_on), { on = true }, "on")
    t.eq(atv.on_remote_message(v.start_off), { on = false }, "off")
    t.eq(atv.on_remote_message(v.ime), { app = "org.example.launcher" }, "app")
    t.eq(atv.on_remote_message(v.volume), { volume = { level = 25, max = 100, muted = true } }, "volume")
  end },

  { "keys and app links match the library", function()
    t.eq(atv.key("VOLUME_UP"), v.key_volume_up, "volume up")
    t.eq(atv.key("NOPE"), nil, "unknown key")
    t.eq(atv.launch("org.example.app"), v.launch_package, "package")
    t.eq(atv.launch("https://www.youtube.com"), v.launch_url, "URL")
    t.eq(atv.launch(""), nil, "empty")
  end },

  { "framed vectors hold exactly one message", function()
    unframe(v.pairing_request)
    unframe(v.secret_message)
    unframe(v.key_volume_up)
  end },
}
