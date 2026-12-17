-- The session password relies on the hub's `sha1` library: checked against RFC 2202's
-- HMAC-SHA1 test vectors, and the password's shape.
local h = require "helpers"
local sha1 = require "sha1"

local function rep(byte, n) return string.rep(string.char(byte), n) end

return {
  { "RFC 2202 HMAC-SHA1 test vectors", function()
    local cases = {
      { rep(0x0b, 20), "Hi There", "b617318655057264e28bc0b6fb378c8ef146be00" },
      { "Jefe", "what do ya want for nothing?", "effcdf6ae5eb2fa2d27416d5f184df9c259a7c79" },
      { rep(0xaa, 20), rep(0xdd, 50), "125d7342b9ac11cd91a39af48aa17b4f63f175d3" },
      { "\1\2\3\4\5\6\7\8\9\10\11\12\13\14\15\16\17\18\19\20\21\22\23\24\25", rep(0xcd, 50),
        "4c9007f4026250c6bc8414f9bf50c86c2d7235da" },
      { rep(0x0c, 20), "Test With Truncation", "4c1a03424b55e07fe7f27be1d58bb9324a9a5a04" },
      { rep(0xaa, 80), "Test Using Larger Than Block-Size Key - Hash Key First",
        "aa4ae5e15272d00e95705637ce8a3b55ed402112" },
      { rep(0xaa, 80), "Test Using Larger Than Block-Size Key and Larger Than One Block-Size Data",
        "e8e99d0f45237d786d6bbaa7965c7808bbff1a91" },
    }
    for i, case in ipairs(cases) do
      h.eq(sha1.hmac(case[1], case[2]), case[3], "test case " .. i)
    end
  end },

  { "the session password is the lowercase hex HMAC of the challenge", function()
    -- What the client sends: HMAC-SHA1 keyed with the app token, over the challenge.
    -- Expected value from `printf %s test-challenge | openssl dgst -sha1 -hmac test-app-token`.
    h.eq(sha1.hmac("test-app-token", "test-challenge"), "3c1fa6f904c88716b4b9220f4ce1a97bda7c7584",
      "password")
  end },
}
