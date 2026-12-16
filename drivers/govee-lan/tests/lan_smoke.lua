-- Smoke test of src/lan.lua against a fake light (UDP receiver) on 127.0.0.1, with the runtime's
-- cosock over luasocket (lua5.3-socket). Hub-only cosock channels are stubbed.
-- Usage (from the driver directory): lua5.3 tests/lan_smoke.lua send <port>

local libs = assert(os.getenv("ST_LUA_LIBS"), "ST_LUA_LIBS must be set")
package.path = table.concat({ "src/?.lua", "tests/?.lua", libs .. "/?.lua", package.path }, ";")
for _, name in ipairs({ "capability", "environment_update", "device_lifecycle", "driver_lifecycle" }) do
  package.preload["cosock.socket." .. name] = function() return {} end
end
package.preload["cosock.timer"] = function() return {} end

local cosock = require "cosock"
local json = require "st.json"
local govee = require "govee"
local scenes = require "scenes"
local lan = require "lan"
local h = require "helpers"
local socket = cosock.socket

local mode, port = arg[1], math.tointeger(tonumber(arg[2]))
assert(mode == "send" and port, "usage: lan_smoke.lua send <port>")

local received = {}
local function fake_light(bind_port, sink)
  local light = assert(socket.udp())
  assert(light:setsockname("127.0.0.1", bind_port))
  cosock.spawn(function()
    while true do
      local data = light:receivefrom()
      if not data then break end
      sink[#sink + 1] = data
    end
  end, "light")
end
local on_default_port = {}
fake_light(port, received)
fake_light(govee.CONTROL_PORT, on_default_port)

local function fail(what, err)
  print("FAIL lan_smoke " .. mode .. ": " .. what .. (err and (": " .. tostring(err)) or ""))
  os.exit(1)
end

local function wait_for(count)
  for _ = 1, 20 do
    if #received >= count then return end
    socket.sleep(0.05)
  end
  fail("expected " .. count .. " datagrams, got " .. #received)
end

cosock.spawn(function()
  local ok, err = pcall(function()
    -- Exact wire form of one command.
    assert(lan.send("127.0.0.1", govee.turn(true), port))
    wait_for(1)
    h.eq(json.decode(received[1]), { msg = { cmd = "turn", data = { value = 1 } } }, "turn datagram")

    -- A scene is a turn then one ptReal carrying every packet, in that order.
    local commands = govee.scene_commands("Classic Christmas", scenes, false)
    assert(lan.send_all("127.0.0.1", commands, port))
    wait_for(3)
    h.eq(json.decode(received[2]), { msg = { cmd = "turn", data = { value = 1 } } }, "scene turn")
    local pt = json.decode(received[3])
    h.eq(pt.msg.cmd, "ptReal", "scene ptReal")
    h.eq(#pt.msg.data.command, 8, "eight packets")
    h.eq(pt.msg.data.command, scenes.packets["Classic Christmas"], "golden packets")
    h.eq(#received, 3, "no extra datagrams")

    -- Without a port the command goes to the Govee control port.
    assert(lan.send("127.0.0.1", govee.turn(false)))
    for _ = 1, 20 do
      if #on_default_port >= 1 then break end
      socket.sleep(0.05)
    end
    h.eq(#on_default_port, 1, "default port datagram")
    h.eq(json.decode(on_default_port[1]), { msg = { cmd = "turn", data = { value = 0 } } }, "default port turn")

    -- A bad address is an error value, never a raised error, and sends nothing.
    local sent, send_err = lan.send("192.168.1", govee.turn(false), port)
    h.eq(sent, nil, "bad address result")
    h.truthy(send_err, "bad address error")

    -- send_all stops at the first error and the socket recovers afterwards.
    local all, all_err = lan.send_all("192.168.1", { govee.turn(true), govee.turn(false) }, port)
    h.eq(all, nil, "send_all bad address result")
    h.truthy(all_err, "send_all error")
    assert(lan.send("127.0.0.1", govee.turn(false), port))
    wait_for(4)
    h.eq(json.decode(received[4]), { msg = { cmd = "turn", data = { value = 0 } } }, "after error")
    socket.sleep(0.3)
    h.eq(#received, 4, "nothing sent to the bad address")
  end)
  if not ok then fail("assertion", err) end
  print("send ok")
  os.exit(0)
end, "driver")

cosock.run()
