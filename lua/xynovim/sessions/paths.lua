-- Where the worktrees of agent sessions live (a module of its own: config/workspace_trust.lua asks too).
local M = {}

--- Outside every project, so cargo and rust-analyzer of the project never see them
--- (vim.g.xynovim_session_worktrees overrides).
function M.worktree_base()
  local base = vim.g.xynovim_session_worktrees
  if type(base) ~= "string" or base == "" then
    base = (vim.env.XDG_DATA_HOME or (vim.uv.os_homedir() .. "/.local/share")) .. "/xynovim-agent-worktrees"
  end
  return base
end

--- Is `path` inside the worktree of a session?
function M.in_worktree(path)
  local base = M.worktree_base()
  base = vim.uv.fs_realpath(base) or base
  return vim.startswith(path, base .. "/")
end

return M
