-- neotest keeps the positions of a project in one tree; `lib.positions.merge(orig, new)` puts `new` into it,
-- walking up from `orig` until it contains `new`. The parent of a drive's root is the root itself, so for a
-- path it can never contain the walk does not end: Neovim spins at 100 % and takes no key again. On Windows
-- one directory has several spellings (`C:\lib\std` from a buffer name, `C:/lib/std` from cargo, the drive
-- letter in either case) and `contains` compares strings: a panic stop of a debugged test opens the
-- standard library's source and froze the editor (windows-latest, about every other run).
local M = {}

M.win = vim.fn.has("win32") == 1

--- `path` written the way `base` is, as far as Windows takes them for the same names: backslashes, and the
--- leading components both have (compared without case) in `base`'s case. Elsewhere `path` is returned: case
--- and backslashes are part of a name there.
---@param base string
---@param path string
---@param win? boolean
function M.respell(base, path, win)
  if win == nil then
    win = M.win
  end
  if not win then
    return path
  end
  local b = vim.split((base:gsub("/", "\\")), "\\", { plain = true })
  local p = vim.split((path:gsub("/", "\\")), "\\", { plain = true })
  for i = 1, math.min(#b, #p) do
    if b[i]:lower() ~= p[i]:lower() then
      break
    end
    p[i] = b[i]
  end
  return table.concat(p, "\\")
end

--- What no walk up from another path reaches: the drive or share, "/" for a rooted path, "" for a relative one.
local function volume(path)
  if M.win then
    return (path:match("^%a:") or path:match("^\\\\[^\\]+\\[^\\]+") or ""):lower()
  end
  return path:sub(1, 1) == "/" and "/" or ""
end

--- The tree with its paths (and the ids, which begin with them) in `base`'s spelling; the tree itself when
--- there is nothing to change.
local function respelled(tree, base)
  local changed = false
  for _, node in tree:iter_nodes() do
    local data = node:data()
    local path = M.respell(base, data.path)
    if path ~= data.path then
      changed = true
      break
    end
  end
  if not changed then
    return tree
  end
  local list = vim.deepcopy(tree:to_list())
  local function walk(item)
    if vim.islist(item) then
      for _, child in ipairs(item) do
        walk(child)
      end
      return
    end
    local path = M.respell(base, item.path)
    if vim.startswith(item.id, item.path) then
      item.id = path .. item.id:sub(#item.path + 1)
    end
    item.path = path
  end
  walk(list)
  return require("neotest.types").Tree.from_list(list, function(pos)
    return pos.id
  end)
end

--- Put the above in front of neotest's merge (once).
function M.install()
  local positions = require("neotest.lib").positions
  if positions._xyno_merge then
    return
  end
  positions._xyno_merge = true
  local merge = positions.merge
  positions.merge = function(orig, new)
    local base = M.respell(orig:data().path, orig:data().path)
    orig, new = respelled(orig, base), respelled(new, base)
    if volume(orig:data().path) ~= volume(new:data().path) then
      return orig -- another drive: not part of this project's tree
    end
    return merge(orig, new)
  end
end

return M
