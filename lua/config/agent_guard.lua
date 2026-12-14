-- What every agent start goes through, whatever starts it (99 in plugins/ninety-nine.lua, the claude
-- terminal in config/claude_sandbox.lua): auto-save is paused while any agent runs, and the worktree
-- is checkpointed before the agent starts.
local M = {}

local running, we_disabled_autosave = 0, false

--- Keep auto-save off for one agent run: it would write the user's stale buffers over the agent's
--- edits. Returns the release function; calling it again does nothing. One counter for every kind of
--- agent, so the end of one run does not switch auto-save back on under another.
function M.hold()
  if running == 0 then
    local ok, as = pcall(require, "auto-save")
    we_disabled_autosave = ok and as.enabled() == true
    if we_disabled_autosave then
      as.off()
    end
  end
  running = running + 1
  local done = false
  return function()
    if done then
      return
    end
    done = true
    running = math.max(0, running - 1)
    if running == 0 and we_disabled_autosave then
      we_disabled_autosave = false
      -- Only undo our own change: if the user switched auto-save back on
      -- meanwhile, there is nothing to restore.
      local ok, as = pcall(require, "auto-save")
      if ok and as.enabled() ~= true then
        as.on()
      end
    end
  end
end

--- Run `start()` once the checkpoint of the worktree holding `path` is taken (at once outside a git
--- repository). The agent must not start before the checkpoint holds the state from before it (a fast
--- agent rewrote files while the snapshot was still reading them): it starts from the snapshot's
--- `done`, however long that takes (over 15 s on a loaded Windows or macOS machine). The history ends
--- every snapshot itself (a hung git is killed after 30 s); should one never end, `timed_out()` runs
--- after `timeout_ms` and nothing starts.
function M.checkpoint(path, label, timeout_ms, start, timed_out)
  if path == "" or not vim.fs.root(path, ".git") then
    return start()
  end
  local over = false
  vim.defer_fn(function()
    if not over then
      over = true -- a checkpoint that ends now starts nothing
      timed_out()
    end
  end, timeout_ms or 120000)
  require("xyno_history").snapshot({
    path = path,
    force = true,
    label = label,
    done = function()
      if not over then
        over = true
        start()
      end
    end,
  })
end

return M
