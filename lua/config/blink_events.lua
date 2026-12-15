-- blink.cmp tells its own changes of the buffer from yours with a flag, "ignore the next CursorMoved". A change
-- of its own that leaves the cursor where it was clears the flag again 10 ms later, and that timer also cleared
-- the flag of the NEXT change: an item chosen within 10 ms of a redraw of the menu had its preview taken for
-- your typing, the menu closed and <CR> was a new line. Here a timer only clears what its own change set.
local M = {}

function M.install()
  local ok, events = pcall(require, "blink.cmp.lib.buffer_events")
  if not ok or events._xyno_timers then
    return
  end
  events._xyno_timers = true
  local suppress = events.suppress_events_for_callback
  events.suppress_events_for_callback = function(self, cb)
    local turn = (self.xyno_turn or 0) + 1
    self.xyno_turn = turn
    local defer = vim.defer_fn
    local function mine(fn, ms)
      return defer(function()
        if self.xyno_turn == turn then
          fn()
        end
      end, ms)
    end
    -- the only timer the method itself sets; the callback keeps the real vim.defer_fn
    local done, err = pcall(suppress, self, function()
      cb()
      vim.defer_fn = mine
    end)
    vim.defer_fn = defer
    if not done then
      error(err, 0)
    end
  end
end

return M
