-- Android TV Remote v2 messages (docs/protocols/android-tv.md): pairing on port 6467 and the
-- remote session on port 6466. Pure functions: sockets live in client.lua.

local pb = require "protobuf"

local M = {}

M.PAIRING_PORT = 6467
M.REMOTE_PORT = 6466

local PROTOCOL_VERSION = 2
local STATUS_OK = 200
M.STATUS_TEXT = {
  [400] = "error",
  [401] = "bad configuration",
  [402] = "bad secret",
}

local ENCODING_HEXADECIMAL = 3
local CODE_LENGTH = 6
local ROLE_INPUT = 1

-- Pairing ---------------------------------------------------------------------------------

local PAIRING_REQUEST, PAIRING_REQUEST_ACK = 10, 11
local OPTIONS, CONFIGURATION, CONFIGURATION_ACK = 20, 30, 31
local SECRET, SECRET_ACK = 40, 41

local function pairing_message(field, body)
  return pb.frame(pb.uint(1, PROTOCOL_VERSION) .. pb.uint(2, STATUS_OK) .. pb.message(field, body))
end

local function encoding()
  return pb.uint(1, ENCODING_HEXADECIMAL) .. pb.uint(2, CODE_LENGTH)
end

function M.pairing_request(client_name)
  return pairing_message(PAIRING_REQUEST, pb.bytes(1, "atvremote") .. pb.bytes(2, client_name))
end

local function options()
  return pairing_message(OPTIONS, pb.message(1, encoding()) .. pb.uint(3, ROLE_INPUT))
end

local function configuration()
  return pairing_message(CONFIGURATION, pb.message(1, encoding()) .. pb.uint(2, ROLE_INPUT))
end

function M.secret_message(secret)
  return pairing_message(SECRET, pb.bytes(1, secret))
end

-- What a pairing reply asks for next: { send = framed bytes } to answer, { code_shown = true }
-- once the TV shows its code, { paired = true } at the end, or { error = text }.
function M.on_pairing_message(message)
  local ok, fields = pcall(pb.decode, message)
  if not ok then return { error = "bad message: " .. tostring(fields) } end
  local status = pb.last(fields, 2)
  if status ~= STATUS_OK then
    return { error = "TV answered " .. tostring(status) .. " (" .. (M.STATUS_TEXT[status] or "unknown") .. ")" }
  end
  if fields[PAIRING_REQUEST_ACK] then return { send = options() } end
  if fields[OPTIONS] then return { send = configuration() } end
  if fields[CONFIGURATION_ACK] then return { code_shown = true } end
  if fields[SECRET_ACK] then return { paired = true } end
  return { error = "unexpected pairing message" }
end

-- The code the TV shows is 6 hexadecimal characters; the first byte is a checksum of the rest.
function M.normalize_code(code)
  if type(code) ~= "string" then return nil end
  code = code:gsub("%s", ""):upper()
  if not code:match("^%x%x%x%x%x%x$") then return nil end
  return code
end

local function hex_to_bytes(hex)
  return (hex:gsub("%x%x", function(pair) return string.char(tonumber(pair, 16)) end))
end

-- The secret proves both sides saw the same code: sha256 over both RSA public keys and the code's
-- last 4 hex digits; the TV checks it, and its first byte must equal the code's first byte.
-- Keys are { modulus, exponent } as big-endian bytes without leading zeros.
function M.pairing_secret(client_key, server_key, code, sha256)
  code = M.normalize_code(code)
  if not code then return nil, "the code must be 6 characters, 0-9 and A-F" end
  local hash = sha256(client_key.modulus .. client_key.exponent .. server_key.modulus
    .. server_key.exponent .. hex_to_bytes(code:sub(3)))
  if hash:byte(1) ~= tonumber(code:sub(1, 2), 16) then
    return nil, "this code does not match the TV: check it and type it again"
  end
  return hash
end

-- Remote ----------------------------------------------------------------------------------

local CONFIGURE, SET_ACTIVE, REMOTE_ERROR = 1, 2, 3
local PING_REQUEST, PING_RESPONSE = 8, 9
local KEY_INJECT, IME_KEY_INJECT = 10, 20
local REMOTE_START, SET_VOLUME_LEVEL = 40, 50
local APP_LINK_LAUNCH = 90

local FEATURE_PING, FEATURE_KEY, FEATURE_IME = 1, 2, 4
local FEATURE_POWER, FEATURE_VOLUME, FEATURE_APP_LINK = 32, 64, 512
M.FEATURES = FEATURE_PING | FEATURE_KEY | FEATURE_IME | FEATURE_POWER | FEATURE_VOLUME | FEATURE_APP_LINK

local DIRECTION_SHORT = 3

M.KEYS = {
  HOME = 3, BACK = 4,
  UP = 19, DOWN = 20, LEFT = 21, RIGHT = 22, SELECT = 23,
  VOLUME_UP = 24, VOLUME_DOWN = 25, POWER = 26,
  NUMBER0 = 7, NUMBER1 = 8, NUMBER2 = 9, NUMBER3 = 10, NUMBER4 = 11,
  NUMBER5 = 12, NUMBER6 = 13, NUMBER7 = 14, NUMBER8 = 15, NUMBER9 = 16,
  MENU = 82, PLAY_PAUSE = 85, STOP = 86, NEXT = 87, PREVIOUS = 88,
  REWIND = 89, FAST_FORWARD = 90, MUTE = 164,
  PLAY = 126, PAUSE = 127,
  CHANNEL_UP = 166, CHANNEL_DOWN = 167, SETTINGS = 176,
  SLEEP = 223, WAKEUP = 224,
}

local function remote_message(field, body)
  return pb.frame(pb.message(field, body))
end

function M.key(name)
  local code = M.KEYS[name]
  if not code then return nil, "unknown key " .. tostring(name) end
  return remote_message(KEY_INJECT, pb.uint(1, code) .. pb.uint(2, DIRECTION_SHORT))
end

-- A package name opens through the Play Store's launch link; a URL opens as is.
function M.launch(app)
  if type(app) ~= "string" or app == "" then return nil, "no app to launch" end
  local link = app:find("://", 1, true) and app or ("market://launch?id=" .. app)
  return remote_message(APP_LINK_LAUNCH, pb.bytes(1, link))
end

-- The same answer as androidtvremote2, which TVs are known to accept.
local function device_info()
  return pb.uint(3, 1) .. pb.bytes(4, "1") .. pb.bytes(5, "atvremote") .. pb.bytes(6, "1.0.0")
end

-- Handles one remote message: { send = bytes to answer } and/or state changes
-- { on = bool, app = package, volume = { level, max, muted } }, or { error = text }.
local function on_remote_message(message)
  local fields = pb.decode(message)
  local result = {}

  local configure = pb.last(fields, CONFIGURE)
  if configure then
    local tv = pb.decode(configure)
    local features = (pb.last(tv, 1) or 0) & M.FEATURES
    result.send = remote_message(CONFIGURE, pb.uint(1, features) .. pb.message(2, device_info()))
  end

  if fields[SET_ACTIVE] then
    result.send = remote_message(SET_ACTIVE, pb.uint(1, M.FEATURES))
  end

  local ping = pb.last(fields, PING_REQUEST)
  if ping then
    local value = pb.last(pb.decode(ping), 1) or 0
    result.send = remote_message(PING_RESPONSE, pb.uint(1, value))
  end

  local start = pb.last(fields, REMOTE_START)
  if start then
    result.on = (pb.last(pb.decode(start), 1) or 0) ~= 0
  end

  local ime = pb.last(fields, IME_KEY_INJECT)
  if ime then
    local app_info = pb.last(pb.decode(ime), 1)
    local package = app_info and pb.last(pb.decode(app_info), 12)
    if package and package ~= "" then result.app = package end
  end

  local volume = pb.last(fields, SET_VOLUME_LEVEL)
  if volume then
    local v = pb.decode(volume)
    result.volume = {
      max = pb.last(v, 6) or 0,
      level = pb.last(v, 7) or 0,
      muted = (pb.last(v, 8) or 0) ~= 0,
    }
  end

  if fields[REMOTE_ERROR] then
    result.error = "the TV reported a remote error"
  end
  return result
end

function M.on_remote_message(message)
  local ok, result = pcall(on_remote_message, message)
  if not ok then return { error = "bad message: " .. tostring(result) } end
  return result
end

return M
