-- TEMPORARY CI diagnostics for the theme-island hang (removed before merge).
-- Loaded with --cmd before the config; writes to stderr.
local uv = vim.uv
local t0 = uv.hrtime()

local function secs()
  return (uv.hrtime() - t0) / 1e9
end

local function note(s)
  io.stderr:write(("[diag %6.2f] %s\n"):format(secs(), s))
  io.stderr:flush()
end
_G.__diag = note

local dumps = 0
local timer = assert(uv.new_timer())
timer:start(
  1000,
  1000,
  -- runs on the main lua_State: the traceback shows whatever is blocked below the event loop
  function()
    if secs() < 20 or dumps >= 3 then
      return
    end
    dumps = dumps + 1
    note("watchdog: mode=" .. vim.inspect(vim.api.nvim_get_mode()))
    note(debug.traceback("watchdog stack"))
    vim.schedule(function()
      note("scheduled callback runs: mode=" .. vim.api.nvim_get_mode().mode)
      local ok, m = pcall(vim.api.nvim_exec2, "messages", { output = true })
      note("messages:\n" .. (ok and m.output or tostring(m)))
      for _, w in ipairs(vim.api.nvim_list_wins()) do
        local b = vim.api.nvim_win_get_buf(w)
        note(("win %d ft=%s %s"):format(w, vim.bo[b].filetype, table.concat(vim.api.nvim_buf_get_lines(b, 0, 8, false), " / ")))
      end
    end)
  end
)
timer:unref()
