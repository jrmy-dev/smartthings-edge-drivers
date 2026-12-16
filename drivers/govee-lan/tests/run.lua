-- Plain Lua 5.3 test runner for the pure modules. Run from the driver directory: see tests/run.sh.

-- The suites are pure; ST_LUA_LIBS is only added to the path when set, for any suite that needs a hub lib.
local paths = { "src/?.lua", "tests/?.lua" }
local libs = os.getenv("ST_LUA_LIBS")
if libs and libs ~= "" then paths[#paths + 1] = libs .. "/?.lua" end
package.path = table.concat(paths, ";") .. ";" .. package.path

local suites = { "test_govee", "test_scenes" }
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
