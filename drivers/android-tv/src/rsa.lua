-- RSA key and self-signed certificate for the TV's TLS client authentication. The TV pairs with
-- a client certificate and hashes its RSA modulus and exponent into the pairing secret, so the
-- hub's own certificate API, which makes only EC keys, cannot serve. Randomness and SHA-256 come
-- from the caller (the hub's native crypto), so this module stays pure and testable.

local bn = require "bignum"

local M = {}

local E = 65537
local E_BIG = bn.from_int(E)

-- Odd primes below 2^16, to sieve candidates before the costly Miller-Rabin rounds: a bigger
-- sieve leaves about a third fewer candidates than one below 2000. Built at the first key.
local small_primes

local function sieve()
  if small_primes then return small_primes end
  local limit, composite, list = 65536, {}, {}
  for i = 3, limit, 2 do
    if not composite[i] then
      list[#list + 1] = i
      for j = i * i, limit, 2 * i do composite[j] = true end
    end
  end
  small_primes = list
  return list
end

-- x^-1 mod p, for a small prime p.
local function inv_small(x, p)
  local r, b, e = 1, x % p, p - 2
  while e > 0 do
    if e & 1 == 1 then r = r * b % p end
    b = b * b % p
    e = e >> 1
  end
  return r
end

-- Miller-Rabin on an odd candidate with `rounds` random bases.
local function probably_prime(p, rounds, random_bytes)
  local ctx = bn.mont(p)
  local p_minus_1 = bn.sub(p, { 1 })
  local s = 0
  while bn.bit(p_minus_1, s) == 0 do s = s + 1 end
  local d = p_minus_1
  for _ = 1, s do d = bn.divmod_small(d, 2) end
  local one_m = bn.to_mont(ctx, { 1 })
  local minus_one_m = bn.to_mont(ctx, p_minus_1)
  local same = function(a, b)
    for i = 1, ctx.n do
      if a[i] ~= b[i] then return false end
    end
    return true
  end
  local len = (bn.bitlen(p) + 7) // 8
  for _ = 1, rounds do
    local a
    repeat
      a = bn.from_bytes(random_bytes(len - 1))
    until bn.cmp(a, { 2 }) >= 0
    local x = bn.powm_mont(ctx, bn.to_mont(ctx, a), d)
    if not (same(x, one_m) or same(x, minus_one_m)) then
      local witness = true
      for _ = 1, s - 1 do
        x = bn.montmul(ctx, x, x)
        if same(x, minus_one_m) then
          witness = false
          break
        end
        if same(x, one_m) then break end
      end
      if witness then return false end
    end
  end
  return true
end

-- A random prime of exactly `bits` bits (a multiple of 8) with its top two bits set, so that two
-- of them multiply to 2 * bits bits, and with p - 1 prime to E.
local function random_prime(bits, random_bytes, yield)
  while true do
    local bytes = { random_bytes(bits // 8):byte(1, -1) }
    bytes[1] = bytes[1] | 0xc0
    bytes[#bytes] = bytes[#bytes] | 1
    local base = bn.from_bytes(string.char(table.unpack(bytes)))
    local primes = sieve()
    local residues = {}
    for i, sp in ipairs(primes) do
      local _, r = bn.divmod_small(base, sp)
      residues[i] = r
    end
    local _, e_residue = bn.divmod_small(base, E)
    -- Walk base, base + 2, ... keeping the residues current instead of dividing again.
    for delta = 0, 2 * 4096, 2 do
      local candidate = true
      for i, sp in ipairs(primes) do
        if (residues[i] + delta) % sp == 0 then
          candidate = false
          break
        end
      end
      if candidate and (e_residue + delta) % E ~= 1 then
        local p = bn.add(base, bn.from_int(delta))
        if bn.bitlen(p) ~= bits then break end
        if yield then yield() end
        if probably_prime(p, 5, random_bytes) then return p end
      end
    end
  end
end

-- (1 + k * m) / E, with k chosen so that the division is exact: E^-1 mod m, for m prime to E.
local function inverse_of_e(m)
  local _, r = bn.divmod_small(m, E)
  local k = (E - inv_small(r, E)) % E
  local q, rem = bn.divmod_small(bn.mul_small(m, k, 1), E)
  assert(rem == 0, "inverse_of_e: inexact division")
  return q
end

-- A new key: { n, e, d, p, q, dp, dq, qinv } as numbers. `random_bytes(len)` must be
-- cryptographically random; `yield`, when given, runs between prime tests so a long generation
-- does not starve the rest of the driver.
function M.generate(bits, random_bytes, yield)
  local half = bits // 2
  local p, q
  repeat
    p = random_prime(half, random_bytes, yield)
    q = random_prime(half, random_bytes, yield)
  until bn.cmp(p, q) ~= 0
  if bn.cmp(p, q) < 0 then p, q = q, p end
  local p1, q1 = bn.sub(p, { 1 }), bn.sub(q, { 1 })
  local key = {
    n = bn.mul(p, q),
    e = E_BIG,
    d = inverse_of_e(bn.mul(p1, q1)),
    p = p,
    q = q,
    dp = inverse_of_e(p1),
    dq = inverse_of_e(q1),
  }
  local ctx_p = bn.mont(p)
  key.qinv = bn.powm(ctx_p, q, bn.sub(p, { 2 }))
  key.ctx_p, key.ctx_q = ctx_p, bn.mont(q)
  return key
end

-- m^d mod n through the Chinese remainder theorem, checked by raising it back to e.
function M.private_op(key, m)
  local ctx_p = key.ctx_p or bn.mont(key.p)
  local ctx_q = key.ctx_q or bn.mont(key.q)
  local m1 = bn.powm(ctx_p, bn.mod(m, key.p), key.dp)
  local m2 = bn.powm(ctx_q, bn.mod(m, key.q), key.dq)
  local diff
  if bn.cmp(m1, m2) >= 0 then
    diff = bn.sub(m1, m2)
  else
    diff = bn.sub(bn.add(m1, key.p), m2)
  end
  local h = bn.mod(bn.mul(key.qinv, diff), key.p)
  local s = bn.add(m2, bn.mul(h, key.q))
  assert(bn.cmp(bn.powm(bn.mont(key.n), s, key.e), m) == 0, "RSA self-check failed")
  return s
end

-- DER

local function der_len(n)
  if n < 0x80 then return string.char(n) end
  if n < 0x100 then return string.char(0x81, n) end
  return string.char(0x82, n >> 8, n & 0xff)
end

local function tlv(tag, content)
  return string.char(tag) .. der_len(#content) .. content
end

local function seq(...)
  return tlv(0x30, table.concat({ ... }))
end

local function der_int(num)
  local b = bn.to_bytes(num)
  if b == "" or b:byte(1) >= 0x80 then b = "\0" .. b end
  return tlv(0x02, b)
end

local OID_RSA = "\6\9\42\134\72\134\247\13\1\1\1"
local OID_SHA256_RSA = "\6\9\42\134\72\134\247\13\1\1\11"
local OID_CN = "\6\3\85\4\3"
local NULL = "\5\0"
-- DigestInfo prefix of a SHA-256 hash in a PKCS #1 v1.5 signature
local SHA256_PREFIX = "\48\49\48\13\6\9\96\134\72\1\101\3\4\2\1\5\0\4\32"

function M.private_key_der(key)
  return seq(der_int({}), der_int(key.n), der_int(key.e), der_int(key.d), der_int(key.p),
    der_int(key.q), der_int(key.dp), der_int(key.dq), der_int(key.qinv))
end

-- PKCS #1 v1.5 signature of a SHA-256 hash.
function M.sign_sha256(key, hash)
  assert(#hash == 32, "sign_sha256 needs a 32-byte hash")
  local len = (bn.bitlen(key.n) + 7) // 8
  local t = SHA256_PREFIX .. hash
  local em = "\0\1" .. string.rep("\255", len - #t - 3) .. "\0" .. t
  return bn.to_bytes(M.private_op(key, bn.from_bytes(em)), len)
end

local function utc_time(t)
  return tlv(0x17, os.date("!%y%m%d%H%M%SZ", t))
end

-- The last UTCTime, written out: the hub's time_t cannot represent dates past 2038.
local NOT_AFTER = tlv(0x17, "491231235959Z")

-- A self-signed X.509 v3 certificate for the key. `serial` is 16 random bytes, `now` a Unix time.
function M.certificate_der(key, common_name, serial, now, sha256)
  local name = seq(tlv(0x31, seq(OID_CN, tlv(0x0c, common_name))))
  local sig_alg = seq(OID_SHA256_RSA, NULL)
  local spki = seq(seq(OID_RSA, NULL), tlv(0x03, "\0" .. seq(der_int(key.n), der_int(key.e))))
  local tbs = seq(
    tlv(0xa0, der_int({ 2 })),
    der_int(bn.from_bytes(string.char(serial:byte(1) & 0x7f) .. serial:sub(2))),
    sig_alg,
    name,
    -- The TV only checks that the certificate stays the same, so it can outlive the hub.
    seq(utc_time(now - 86400), NOT_AFTER),
    name,
    spki)
  return seq(tbs, sig_alg, tlv(0x03, "\0" .. M.sign_sha256(key, sha256(tbs))))
end

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

function M.pem(label, der)
  local out = {}
  for i = 1, #der, 3 do
    local a, b, c = der:byte(i, i + 2)
    local v = (a << 16) | ((b or 0) << 8) | (c or 0)
    local chunk = {}
    for k = 3, 0, -1 do
      local idx = (v >> (6 * k)) & 63
      chunk[#chunk + 1] = B64:sub(idx + 1, idx + 1)
    end
    if not b then
      chunk[3], chunk[4] = "=", "="
    elseif not c then
      chunk[4] = "="
    end
    out[#out + 1] = table.concat(chunk)
  end
  local body = table.concat(out)
  local lines = { "-----BEGIN " .. label .. "-----" }
  for i = 1, #body, 64 do lines[#lines + 1] = body:sub(i, i + 63) end
  lines[#lines + 1] = "-----END " .. label .. "-----"
  return table.concat(lines, "\n") .. "\n"
end

return M
