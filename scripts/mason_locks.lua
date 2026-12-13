-- Mason's install locks left behind, for scripts/provision.lua.
--
-- Mason writes mason/staging/<package>.lock (holding its pid) and removes it when the install ends. An
-- nvim that quits while installing leaves it, and every later install of that package returns at once
-- ("Lockfile exists, installation is already running in another process"). The bootstrap's `Lazy!
-- install` / `restore` quit while LazyVim's own installs run: that is how codelldb stayed missing on
-- macOS, retries included. A lock whose process is gone is removed; a running one is kept.
local M = {}

---@param dir string Mason's staging directory
---@return string[] removed lock file names
function M.clear(dir)
  local removed = {}
  if vim.uv.fs_stat(dir) == nil then
    return removed
  end
  for name, kind in vim.fs.dir(dir) do
    if kind == "file" and name:match("%.lock$") then
      local path = dir .. "/" .. name
      local f = io.open(path)
      local pid = f and tonumber((f:read("*a") or ""):match("%d+"))
      if f then
        f:close()
      end
      if not (pid and vim.uv.kill(pid, 0) == 0) and vim.uv.fs_unlink(path) then
        removed[#removed + 1] = name
      end
    end
  end
  return removed
end

return M
