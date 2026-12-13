-- What an install that was cut off leaves behind in Mason, removed by scripts/provision.lua.
--
-- Mason writes mason/staging/<package>.lock (holding its pid) and removes it when the install ends. An
-- nvim that quits while installing leaves it, and every later install of that package returns at once
-- ("Lockfile exists, installation is already running in another process"). The bootstrap's `Lazy!
-- install` / `restore` quit while LazyVim's own installs run: that is how codelldb stayed missing on
-- macOS, retries included. A lock whose process is gone is removed; a running one is kept.
--
-- It can also leave the package's links: the install is not recorded, and every new one stops at
-- '".../mason/bin/codelldb" is already linked'.
local M = {}

---@param dir string Mason's staging directory
---@return string[] removed lock file names
function M.locks(dir)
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

--- The links of a package that is neither installed nor being installed (links and Windows .cmd wrappers
--- only: a real file of that name is somebody's own and is left alone).
---@param pkg table a mason-registry Package
---@param root string Mason's install root
---@return string[] removed paths, relative to root
function M.links(pkg, root)
  local removed = {}
  if pkg:is_installed() or pkg:is_installing() then
    return removed
  end
  local function drop(rel)
    local st = vim.uv.fs_lstat(root .. "/" .. rel)
    if st and (st.type == "link" or rel:match("%.cmd$")) and vim.uv.fs_unlink(root .. "/" .. rel) then
      removed[#removed + 1] = rel
    end
  end
  for name in pairs(pkg.spec.bin or {}) do
    drop("bin/" .. name)
    drop("bin/" .. name .. ".cmd")
  end
  -- a directory entry ("lldb/") is linked file by file: every link below it, then the emptied directories
  local function sweep(rel)
    local st = vim.uv.fs_lstat(root .. "/" .. rel)
    if st and st.type == "directory" then
      for name in vim.fs.dir(root .. "/" .. rel) do
        sweep(rel .. "/" .. name)
      end
      vim.uv.fs_rmdir(root .. "/" .. rel) -- only if nothing of somebody's own is left
    else
      drop(rel)
    end
  end
  for _, kind in ipairs({ "share", "opt" }) do
    for name in pairs(pkg.spec[kind] or {}) do
      sweep(kind .. "/" .. (name:gsub("/$", "")))
    end
  end
  return removed
end

return M
