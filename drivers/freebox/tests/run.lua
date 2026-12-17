-- Plain Lua 5.3 test runner for the pure modules. Run from the driver directory: see tests/run.sh.

-- ST_LUA_LIBS gives the hub's `sha1` (the session password) and `dkjson` (fixtures).
local libs = assert(os.getenv("ST_LUA_LIBS"), "ST_LUA_LIBS must be set")
package.path = table.concat({ "src/?.lua", "tests/?.lua", libs .. "/?.lua", package.path,
  -- After the system path: the hub libs' socket/init.lua must not shadow luasocket.
  libs .. "/?/init.lua" }, ";")

local suites = { "test_freebox", "test_presence", "test_hmac" }
local passed, failed = 0, 0

for _, suite_name in ipairs(suites) do
  local suite = require(suite_name)
  for _, case in ipairs(suite) do
    local ok, err = pcall(case[2])
    if ok then
      passed = passed + 1
    else
      failed = failed + 1
      print(string.format("FAIL %s: %s\n  %s", suite_name, case[1], tostring(err)))
    end
  end
end

print(string.format("%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
