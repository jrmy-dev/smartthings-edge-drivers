-- The pure-Lua key and certificate: small keys here, openssl checks a 1024-bit one in run.sh.

local bn = require "bignum"
local rsa = require "rsa"
local x509 = require "x509"
local t = require "helpers"

return {
  { "the certificate carries the key and the common name", function()
    local key = rsa.generate(512, t.random_bytes)
    local der = rsa.certificate_der(key, "SmartThings", t.random_bytes(16), 1700000000, t.sha256)
    local parsed = assert(x509.parse(der))
    t.eq(parsed.modulus, bn.to_bytes(key.n), "modulus")
    t.eq(parsed.exponent, "\x01\x00\x01", "exponent")
    t.eq(parsed.common_name, "SmartThings", "common name")
    t.eq(x509.parse_pem(rsa.pem("CERTIFICATE", der)).modulus, parsed.modulus, "through PEM")
  end },

  { "a signature raised to e gives back the padded hash", function()
    local key = rsa.generate(512, t.random_bytes)
    local hash = t.sha256("message")
    local signature = rsa.sign_sha256(key, hash)
    local m = bn.powm(bn.mont(key.n), bn.from_bytes(signature), key.e)
    t.eq(bn.to_bytes(m):sub(-32), hash, "hash at the end of the padding")
  end },
}
