-- Unsigned big integers, enough to make and use an RSA key on the hub, which offers no bignum or
-- RSA API. Numbers are little-endian arrays of 30-bit limbs with no leading zero limb (zero is {}):
-- a limb product plus two limbs of carry stays below 2^62, inside Lua 5.3's 64-bit integers.

local M = {}

local BITS = 30
local BASE = 1 << BITS
local MASK = BASE - 1
M.LIMB_BITS = BITS

local function trim(a)
  local n = #a
  while n > 0 and a[n] == 0 do
    a[n] = nil
    n = n - 1
  end
  return a
end

function M.from_int(x)
  local a = {}
  while x > 0 do
    a[#a + 1] = x & MASK
    x = x >> BITS
  end
  return a
end

-- Big-endian bytes to a number.
function M.from_bytes(s)
  local a, acc, nbits = {}, 0, 0
  for k = #s, 1, -1 do
    acc = acc | (s:byte(k) << nbits)
    nbits = nbits + 8
    if nbits >= BITS then
      a[#a + 1] = acc & MASK
      acc = acc >> BITS
      nbits = nbits - BITS
    end
  end
  if nbits > 0 then a[#a + 1] = acc end
  return trim(a)
end

-- A number to big-endian bytes: the shortest form, or left-padded to `len` bytes.
function M.to_bytes(a, len)
  local out, acc, nbits = {}, 0, 0
  for i = 1, #a do
    acc = acc | (a[i] << nbits)
    nbits = nbits + BITS
    while nbits >= 8 do
      out[#out + 1] = acc & 0xff
      acc = acc >> 8
      nbits = nbits - 8
    end
  end
  if nbits > 0 then out[#out + 1] = acc end
  while #out > 0 and out[#out] == 0 do out[#out] = nil end
  local s = string.reverse(string.char(table.unpack(out)))
  if len then
    assert(#s <= len, "number too long")
    s = string.rep("\0", len - #s) .. s
  end
  return s
end

function M.bitlen(a)
  local n = #a
  if n == 0 then return 0 end
  local top, bits = a[n], 0
  while top > 0 do
    top = top >> 1
    bits = bits + 1
  end
  return (n - 1) * BITS + bits
end

-- Bit `i` of `a`, counted from 0 at the least significant end.
function M.bit(a, i)
  return ((a[i // BITS + 1] or 0) >> (i % BITS)) & 1
end

function M.cmp(a, b)
  if #a ~= #b then return #a < #b and -1 or 1 end
  for i = #a, 1, -1 do
    if a[i] ~= b[i] then return a[i] < b[i] and -1 or 1 end
  end
  return 0
end

function M.add(a, b)
  local r, carry = {}, 0
  for i = 1, math.max(#a, #b) do
    local s = (a[i] or 0) + (b[i] or 0) + carry
    r[i] = s & MASK
    carry = s >> BITS
  end
  if carry > 0 then r[#r + 1] = carry end
  return r
end

-- a - b, for a >= b.
function M.sub(a, b)
  local r, borrow = {}, 0
  for i = 1, #a do
    local s = a[i] - (b[i] or 0) - borrow
    if s < 0 then
      r[i] = s + BASE
      borrow = 1
    else
      r[i] = s
      borrow = 0
    end
  end
  assert(borrow == 0, "negative difference")
  return trim(r)
end

-- a * k + c, for small integers 0 <= k, c < 2^24.
function M.mul_small(a, k, c)
  local r, carry = {}, c or 0
  for i = 1, #a do
    local s = a[i] * k + carry
    r[i] = s & MASK
    carry = s >> BITS
  end
  if carry > 0 then r[#r + 1] = carry end
  return trim(r)
end

-- a // k and a % k, for a small integer 0 < k < 2^24.
function M.divmod_small(a, k)
  local q, r = {}, 0
  for i = #a, 1, -1 do
    local cur = (r << BITS) | a[i]
    q[i] = cur // k
    r = cur % k
  end
  return trim(q), r
end

function M.mul(a, b)
  local r, na, nb = {}, #a, #b
  if na == 0 or nb == 0 then return r end
  for i = 1, na + nb do r[i] = 0 end
  for i = 1, na do
    local ai, carry = a[i], 0
    for j = 1, nb do
      local s = r[i + j - 1] + ai * b[j] + carry
      r[i + j - 1] = s & MASK
      carry = s >> BITS
    end
    r[i + nb] = carry
  end
  return trim(r)
end

-- a mod m, by shifting a in bit by bit: slow but only used a few times per key.
function M.mod(a, m)
  local r = {}
  for i = M.bitlen(a) - 1, 0, -1 do
    r = M.mul_small(r, 2, M.bit(a, i))
    if M.cmp(r, m) >= 0 then r = M.sub(r, m) end
  end
  return r
end

-- Montgomery arithmetic modulo an odd m: the modular exponentiations behind prime tests and
-- signatures. Values inside are padded to exactly n limbs.

local function pad(a, n)
  local r = {}
  for i = 1, n do r[i] = a[i] or 0 end
  return r
end

function M.mont(m)
  assert(#m > 0 and m[1] & 1 == 1, "modulus must be odd")
  local n = #m
  -- -m^-1 mod 2^30, by Newton's iteration on the low limb: each step doubles the correct bits
  local x = 1
  for _ = 1, 5 do
    x = (x * ((2 - ((m[1] * x) & MASK)) & MASK)) & MASK
  end
  local r2 = { 1 }
  for _ = 1, 2 * n * BITS do
    r2 = M.mul_small(r2, 2)
    if M.cmp(r2, m) >= 0 then r2 = M.sub(r2, m) end
  end
  return { m = pad(m, n), n = n, ninv = (BASE - x) & MASK, r2 = pad(r2, n), modulus = m }
end

-- a * b / R mod m, with R = 2^(30 n).
local function montmul(ctx, a, b)
  local m, n, ninv = ctx.m, ctx.n, ctx.ninv
  local t = {}
  for i = 1, n + 2 do t[i] = 0 end
  for i = 1, n do
    local ai, carry = a[i], 0
    for j = 1, n do
      local s = t[j] + ai * b[j] + carry
      t[j] = s & MASK
      carry = s >> BITS
    end
    local s = t[n + 1] + carry
    t[n + 1] = s & MASK
    t[n + 2] = s >> BITS
    local u = (t[1] * ninv) & MASK
    carry = (t[1] + u * m[1]) >> BITS
    for j = 2, n do
      s = t[j] + u * m[j] + carry
      t[j - 1] = s & MASK
      carry = s >> BITS
    end
    s = t[n + 1] + carry
    t[n] = s & MASK
    t[n + 1] = t[n + 2] + (s >> BITS)
    t[n + 2] = 0
  end
  local ge = t[n + 1] > 0
  if not ge then
    ge = true
    for i = n, 1, -1 do
      if t[i] ~= m[i] then
        ge = t[i] > m[i]
        break
      end
    end
  end
  if ge then
    local borrow = 0
    for i = 1, n do
      local s = t[i] - m[i] - borrow
      if s < 0 then
        t[i] = s + BASE
        borrow = 1
      else
        t[i] = s
        borrow = 0
      end
    end
  end
  t[n + 1], t[n + 2] = nil, nil
  return t
end

function M.to_mont(ctx, a)
  return montmul(ctx, pad(a, ctx.n), ctx.r2)
end

function M.from_mont(ctx, a)
  return trim(montmul(ctx, a, pad({ 1 }, ctx.n)))
end

M.montmul = montmul

-- base^e mod m, with base and result in Montgomery form, by 4-bit fixed windows.
function M.powm_mont(ctx, base_m, e)
  local table_m = { [0] = M.to_mont(ctx, { 1 }), base_m }
  for i = 2, 15 do table_m[i] = montmul(ctx, table_m[i - 1], base_m) end
  local bits = M.bitlen(e)
  local x = table_m[0]
  for top = ((bits + 3) // 4) * 4 - 1, 3, -4 do
    for _ = 1, 4 do x = montmul(ctx, x, x) end
    local w = (M.bit(e, top) << 3) | (M.bit(e, top - 1) << 2) | (M.bit(e, top - 2) << 1) | M.bit(e, top - 3)
    if w > 0 then x = montmul(ctx, x, table_m[w]) end
  end
  return x
end

-- base^e mod m, for base < m.
function M.powm(ctx, base, e)
  return M.from_mont(ctx, M.powm_mont(ctx, M.to_mont(ctx, base), e))
end

return M
