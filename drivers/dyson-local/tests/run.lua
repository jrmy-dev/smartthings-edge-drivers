-- Plain Lua 5.3 test runner for the pure modules. Run from the driver directory with ST_LUA_LIBS
-- set to the SmartThings Lua libs directory (for dkjson): see tests/run.sh.

local libs = os.getenv("ST_LUA_LIBS")
if not libs or libs == "" then
  io.stderr:write("ST_LUA_LIBS must point to the SmartThings Lua libs directory\n")
  os.exit(2)
end
package.path = table.concat({ "src/?.lua", "tests/?.lua", libs .. "/?.lua", package.path }, ";")

local suites = { "test_mqtt", "test_dyson" }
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
