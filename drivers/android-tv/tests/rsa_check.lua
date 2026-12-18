-- Makes a key and certificate with the pure-Lua code, writes them out for openssl to check.
-- Usage: lua5.3 tests/rsa_check.lua <bits> <out dir>
package.path = "src/?.lua;" .. package.path
local rsa = require "rsa"

local bits, out = tonumber(arg[1]), arg[2]

-- Test randomness only: /dev/urandom. On the hub the driver seeds from its native crypto.
local urandom = assert(io.open("/dev/urandom", "rb"))
local function random_bytes(n) return urandom:read(n) end

local function sha256(data)
  local path = out .. "/tbs.bin"
  local f = assert(io.open(path, "wb"))
  f:write(data)
  f:close()
  local p = assert(io.popen("openssl dgst -sha256 -binary " .. path, "r"))
  local h = p:read("a")
  p:close()
  return h
end

local t0 = os.clock()
local key = rsa.generate(bits, random_bytes)
local t1 = os.clock()
local cert = rsa.certificate_der(key, "smartthings-test", random_bytes(16), os.time(), sha256)
local t2 = os.clock()
print(string.format("keygen %.2fs, cert %.2fs", t1 - t0, t2 - t1))

local f = assert(io.open(out .. "/key.pem", "w"))
f:write(rsa.pem("RSA PRIVATE KEY", rsa.private_key_der(key)))
f:close()
f = assert(io.open(out .. "/cert.pem", "w"))
f:write(rsa.pem("CERTIFICATE", cert))
f:close()
