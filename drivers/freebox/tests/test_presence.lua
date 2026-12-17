local h = require "helpers"
local presence = require "presence"

local DELAY = 600

-- Replays observations { at, observation } and returns the presence after each.
local function replay(steps, last)
  local seen = {}
  for _, step in ipairs(steps) do
    last = presence.last_seen(last, step[2], step[1])
    seen[#seen + 1] = presence.present(last, step[1], DELAY)
  end
  return seen, last
end

local SEEN = { seen = true }
local GONE = { seen = false }

return {
  { "arrival is immediate", function()
    h.eq(replay({ { 1000, GONE }, { 1030, SEEN } }), { false, true }, "presence")
  end },

  { "a phone off the Wi-Fi for less than the delay stays present", function()
    local steps = { { 1000, SEEN } }
    for t = 1030, 1570, 30 do steps[#steps + 1] = { t, GONE } end
    steps[#steps + 1] = { 1600, SEEN }
    local seen = replay(steps)
    for i, value in ipairs(seen) do h.eq(value, true, "step " .. i) end
  end },

  { "away once the delay has passed", function()
    local seen = replay({ { 1000, SEEN }, { 1599, GONE }, { 1600, GONE } })
    h.eq(seen, { true, true, false }, "presence")
  end },

  { "a failed poll changes nothing", function()
    local seen, last = replay({ { 1000, SEEN }, { 1030, nil } })
    h.eq(seen, { true, true }, "presence")
    h.eq(last, 1000, "last seen kept")
  end },

  { "after a restart, the box's last reachable time counts", function()
    -- Left 5 minutes before the driver started: away 5 minutes later, not at once.
    h.eq(replay({ { 2000, { seen = false, last_reachable = 1700 } }, { 2300, GONE } }),
      { true, false }, "presence")
    -- Left long ago.
    h.eq(replay({ { 2000, { seen = false, last_reachable = 100 } } }), { false }, "away")
  end },

  { "a box clock ahead of the hub's never pushes last seen into the future", function()
    local _, last = replay({ { 1000, { seen = false, last_reachable = 5000 } } })
    h.eq(last, 1000, "clamped to now")
  end },

  { "an older last reachable time never moves last seen back", function()
    local _, last = replay({ { 1000, SEEN }, { 1030, { seen = false, last_reachable = 900 } } })
    h.eq(last, 1000, "kept")
  end },

  { "a host the box never saw is away", function()
    h.eq(replay({ { 1000, GONE } }), { false }, "away")
  end },
}
