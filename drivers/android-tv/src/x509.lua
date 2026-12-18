-- Reads what pairing needs from an X.509 certificate: the RSA modulus and exponent, and the
-- subject's common name. Only the DER structure is walked; nothing is verified.

local M = {}

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local B64_VALUE = {}
for i = 1, #B64 do B64_VALUE[B64:byte(i)] = i - 1 end

local function base64_decode(text)
  local out, bits, nbits = {}, 0, 0
  for i = 1, #text do
    local value = B64_VALUE[text:byte(i)]
    if value then
      bits = (bits << 6) | value
      nbits = nbits + 6
      if nbits >= 8 then
        nbits = nbits - 8
        out[#out + 1] = string.char((bits >> nbits) & 0xff)
      end
    end
  end
  return table.concat(out)
end

function M.pem_to_der(pem)
  local body = pem:match("%-%-%-%-%-BEGIN CERTIFICATE%-%-%-%-%-(.-)%-%-%-%-%-END CERTIFICATE%-%-%-%-%-")
  if not body then return nil, "no certificate in PEM" end
  return base64_decode(body)
end

-- One TLV at pos: tag, content start, content end, position after it.
local function tlv(der, pos)
  local tag, first = der:byte(pos), der:byte(pos + 1)
  if not tag or not first then error("truncated DER") end
  local len, start = first, pos + 2
  if first >= 0x80 then
    local count = first - 0x80
    if count < 1 or count > 4 then error("unsupported DER length") end
    len = 0
    for i = 0, count - 1 do
      local byte = der:byte(pos + 2 + i)
      if not byte then error("truncated DER") end
      len = len * 256 + byte
    end
    start = pos + 2 + count
  end
  local stop = start + len - 1
  if stop > #der then error("truncated DER") end
  return tag, start, stop, stop + 1
end

-- The children of a constructed TLV, as { tag, start, stop } entries.
local function children(der, start, stop)
  local list, pos = {}, start
  while pos <= stop do
    local tag, cstart, cstop, after = tlv(der, pos)
    list[#list + 1] = { tag = tag, start = cstart, stop = cstop }
    pos = after
  end
  return list
end

local function expect(node, tag, what)
  if not node or node.tag ~= tag then error("unexpected DER for " .. what) end
  return node
end

-- Big-endian integer bytes without leading zeros: the form the pairing secret hashes.
local function unsigned(der, node)
  local bytes = der:sub(node.start, node.stop)
  return (bytes:gsub("^\0+", ""))
end

local OID_COMMON_NAME = "\x55\x04\x03"
local OID_RSA = "\x2a\x86\x48\x86\xf7\x0d\x01\x01\x01"

local function common_name(der, name)
  for _, set in ipairs(children(der, name.start, name.stop)) do
    for _, pair in ipairs(children(der, set.start, set.stop)) do
      local parts = children(der, pair.start, pair.stop)
      if parts[1] and der:sub(parts[1].start, parts[1].stop) == OID_COMMON_NAME and parts[2] then
        return der:sub(parts[2].start, parts[2].stop)
      end
    end
  end
  return nil
end

-- Returns { modulus, exponent, common_name } or nil and an error.
function M.parse(der)
  local ok, result = pcall(function()
    local _, cstart, cstop = tlv(der, 1)
    local cert = children(der, cstart, cstop)
    local tbs = expect(cert[1], 0x30, "tbsCertificate")
    local fields = children(der, tbs.start, tbs.stop)
    local i = 1
    if fields[1] and fields[1].tag == 0xa0 then i = 2 end
    local subject = expect(fields[i + 4], 0x30, "subject")
    local spki = children(der, expect(fields[i + 5], 0x30, "subjectPublicKeyInfo").start, fields[i + 5].stop)
    local algorithm = children(der, expect(spki[1], 0x30, "algorithm").start, spki[1].stop)
    if der:sub(algorithm[1].start, algorithm[1].stop) ~= OID_RSA then error("not an RSA key") end
    local bits = expect(spki[2], 0x03, "subjectPublicKey")
    if der:byte(bits.start) ~= 0 then error("unexpected unused bits") end
    local _, kstart, kstop = tlv(der, bits.start + 1)
    local key = children(der, kstart, kstop)
    return {
      modulus = unsigned(der, expect(key[1], 0x02, "modulus")),
      exponent = unsigned(der, expect(key[2], 0x02, "exponent")),
      common_name = common_name(der, subject),
    }
  end)
  if not ok then return nil, tostring(result) end
  return result
end

function M.parse_pem(pem)
  local der, err = M.pem_to_der(pem)
  if not der then return nil, err end
  return M.parse(der)
end

return M
