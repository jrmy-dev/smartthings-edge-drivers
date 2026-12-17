-- Presence of a tracked host, debounced: present at once when the box sees it, away only once it
-- has not been seen for the away delay. Phones drop off the Wi-Fi while they sleep, and an
-- immediate "away" would fire departure routines with someone at home. Pure.

local M = {}

-- The last time the host was seen (Unix seconds) after an observation at `now`:
-- - `observation` nil (the box could not be asked): unchanged;
-- - seen: now;
-- - not seen: the later of the previous value and the box's `last_reachable`, never in the
--   future (the hub's and the box's clocks may differ a little). That also gives a host that
--   left shortly before a restart of the driver its remaining delay instead of "away" at once.
function M.last_seen(previous, observation, now)
  if not observation then return previous end
  if observation.seen then return now end
  local reachable = observation.last_reachable
  if reachable and reachable > now then reachable = now end
  if reachable and (not previous or reachable > previous) then return reachable end
  return previous
end

-- Whether the host counts as present at `now`: a host never seen is away.
function M.present(last_seen, now, delay_s)
  return last_seen ~= nil and now - last_seen < delay_s
end

return M
