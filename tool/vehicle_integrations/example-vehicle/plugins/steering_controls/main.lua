-- Example hardware map: comfort 0x520 contains a button bitmask followed by
-- an unsigned, wrapping encoder position. Replace these for the actual vehicle.
local veloce = require("veloce")
local actions = {
  "select", "back", "voice", "playPause", "next", "previous", "up", "down",
}
local buttons = {}
local previous_position
local action_topic = "controls.action.v1"

local function observe_button(action, down)
  local button = buttons[action]
  if button == nil then
    -- A control already held at connection or reload is not a new press.
    buttons[action] = { observed = down, stable = down, revision = 0 }
    return
  end
  if button.observed == down then return end
  button.observed = down
  button.revision = button.revision + 1
  local revision = button.revision
  if button.timer then
    veloce.timer.clear(button.timer)
    button.timer = nil
  end
  if down == button.stable then return end
  button.timer = veloce.timer.set_timeout(25, function()
    if button.revision ~= revision then return end
    button.stable = down
    button.timer = nil
    if down then
      veloce.events.publish(action_topic, {action = action})
    end
  end)
end

function on_load()
  veloce.can.subscribe({bus = "comfort", ids = {0x520}, mask = 0x7ff, extended = false}, function(frame)
    local data = frame.data
    if frame.type ~= "data" or (#data ~= 2 and #data ~= 3) then return end
    for index, action in ipairs(actions) do
      observe_button(action, (data[1] & (1 << (index - 1))) ~= 0)
    end
    if data[3] then observe_button("cycleSession", (data[3] & 1) ~= 0) end
    local position = data[2]
    if previous_position ~= nil then
      local detents = (position - previous_position + 128) % 256 - 128
      -- Ignore discontinuities after reconnection; the next frame resynchronizes.
      if detents ~= 0 and math.abs(detents) <= 16 then
        veloce.events.publish(action_topic, {action = "rotary", detents = detents})
      end
    end
    previous_position = position
  end)
end
