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

--- `path` as the file system spells it, also when its last parts are not there yet: the nearest
--- directory that exists is resolved (links, the platform's separators), the rest is put behind it.
function M.resolved(path)
  local at, rest = vim.fs.normalize(path), ""
  while true do
    local real = vim.uv.fs_realpath(at)
    if real then
      return vim.fs.normalize(real) .. rest
    end
    local up = vim.fs.dirname(at)
    if up == at then
      return vim.fs.normalize(path)
    end
    at, rest = up, "/" .. vim.fs.basename(at) .. rest
  end
end

--- `path` below the directory `dir`, with "/" between its parts; nil when it is not below it. (One side
--- may spell a path with "\" and the other with "/".)
function M.below(path, dir)
  local p, d = vim.fs.normalize(path), vim.fs.normalize(dir)
  if vim.startswith(p, d .. "/") then
    return p:sub(#d + 2)
  end
end

--- Is `path` inside the worktree of a session?
function M.in_worktree(path)
  return M.below(path, M.resolved(M.worktree_base())) ~= nil
end

return M
