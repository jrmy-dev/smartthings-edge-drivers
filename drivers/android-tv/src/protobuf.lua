-- Just enough protobuf for the Android TV Remote v2 messages: varints and length-delimited fields.
-- Messages are written by hand from field numbers (docs/protocols/android-tv.md); decoding keeps
-- every field as a list, since a field can repeat.

local M = {}

-- Negative numbers are written as their 64-bit two's complement, as protobuf does for int32.
function M.varint(n)
  local out = {}
  repeat
    local byte = n & 0x7f
    n = n >> 7
    out[#out + 1] = string.char(n ~= 0 and byte | 0x80 or byte)
  until n == 0
  return table.concat(out)
end

-- Returns the value and the position after it, or nil when the varint is not complete yet.
function M.read_varint(data, pos)
  local value, shift = 0, 0
  while true do
    local byte = data:byte(pos)
    if not byte then return nil end
    value = value | ((byte & 0x7f) << shift)
    pos = pos + 1
    if byte < 128 then return value, pos end
    shift = shift + 7
    if shift > 63 then error("varint too long") end
  end
end

function M.uint(field, value)
  return M.varint(field << 3) .. M.varint(value)
end

function M.bool(field, value)
  return M.uint(field, value and 1 or 0)
end

function M.bytes(field, value)
  return M.varint((field << 3) | 2) .. M.varint(#value) .. value
end

M.message = M.bytes

-- Decodes one message into { [field] = { value, ... } }: varints as integers, length-delimited
-- fields as strings (decode them again when they are messages).
function M.decode(data)
  local fields, pos = {}, 1
  while pos <= #data do
    local key
    key, pos = M.read_varint(data, pos)
    if not key then error("truncated key") end
    local field, wire = key >> 3, key & 7
    local value
    if wire == 0 then
      value, pos = M.read_varint(data, pos)
      if not value then error("truncated varint") end
    elseif wire == 2 then
      local len
      len, pos = M.read_varint(data, pos)
      if not len or pos + len - 1 > #data then error("truncated field " .. field) end
      value = data:sub(pos, pos + len - 1)
      pos = pos + len
    elseif wire == 5 then
      if pos + 3 > #data then error("truncated fixed32") end
      value = data:sub(pos, pos + 3)
      pos = pos + 4
    elseif wire == 1 then
      if pos + 7 > #data then error("truncated fixed64") end
      value = data:sub(pos, pos + 7)
      pos = pos + 8
    else
      error("unsupported wire type " .. wire)
    end
    local list = fields[field]
    if not list then
      list = {}
      fields[field] = list
    end
    list[#list + 1] = value
  end
  return fields
end

-- The last value of a field, as protobuf does for a non-repeated field.
function M.last(fields, field)
  local list = fields[field]
  return list and list[#list]
end

-- Messages on the wire are prefixed with their length as a varint.
function M.frame(message)
  return M.varint(#message) .. message
end

-- Splits one framed message off the front of a buffer: the message and the rest, or nil when
-- the buffer does not hold a whole message yet.
function M.unframe(buffer)
  local len, pos = M.read_varint(buffer, 1)
  if not len or #buffer < pos + len - 1 then return nil end
  return buffer:sub(pos, pos + len - 1), buffer:sub(pos + len)
end

return M
