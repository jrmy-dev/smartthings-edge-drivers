local govee = require "govee"
local scenes = require "scenes"
local h = require "helpers"

local tests = {}
local function test(name, fn) tests[#tests + 1] = { name, fn } end

-- Mapped (" B") scenes are not offered: mapped lights ignore their catalogue encoding.
local CHRISTMAS_ORDER = {
  "Classic Christmas", "Christmas", "Christmas Tree", "Christmas Eve", "Christmas Bell",
  "Candy Cane", "Delivering Gifts", "Let It Snow", "Winter Twilight", "Winter", "New Years",
}

test("scenes_lua_is_well_formed", function()
  h.eq(#scenes.names, #CHRISTMAS_ORDER, "name count")
  h.eq(#scenes.labels, #CHRISTMAS_ORDER, "label count")
  for i, name in ipairs(CHRISTMAS_ORDER) do h.eq(scenes.names[i], name, "christmas set position " .. i) end
  for _, name in ipairs(scenes.names) do
    h.truthy(name:sub(-2) ~= " B", name .. " is not a mapped scene")
    local packets = scenes.packets[name]
    h.truthy(type(packets) == "table" and #packets > 0, name .. " has packets")
    for _, packet in ipairs(packets) do
      h.eq(#packet, 28, name .. " packet length")
      h.truthy(packet:match("^[A-Za-z0-9+/]+=?$"), name .. " is base64")
    end
  end
end)

test("lua_sends_the_generated_list_unchanged", function()
  local sent = govee.pt_real(scenes.packets["Classic Christmas"]).msg.data.command
  h.eq(sent, {
    "owABBwIDKQAC/xkAAf9yAf4UFBo=",
    "owEBABQG/38A/9aS////SYoA/0k=",
    "owJPANEfAAAAgAAAgAMgAAL/Gec=",
    "owMAAf9lA/4UFAMAFAP/fwD/1ns=",
    "owSS/08AAACAAgD5AhoAAAABAOc=",
    "owUBPj4AABQUAwAUAf9/AAAAgLE=",
    "o/8CAPkBAAAAAAAAAAAAAAAAAKY=",
    "MwUE8oQAAAAAAAAAAAAAAAAAAEQ=",
  }, "Classic Christmas packets")
end)

return tests
