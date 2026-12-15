-- Which spelling of a path is which file (the trust gate's rules). A copy of xyno-rust.nvim's
-- lua/xyno_rust/pathid.lua, for the vendored trust fallback and config/workspace_trust.lua;
-- tests/trust-fallback_spec.lua keeps the two alike.
--
-- Windows writes one file many ways: `\` or `/`, `C:` or `c:`, the verbatim `\\?\` and `\\?\UNC\` forms,
-- 8.3 short names, any case in a case-insensitive directory. cargo prints `c:\ws\Cargo.toml` where the
-- plugin walks `c:/ws/Cargo.toml`. Two steps, never more:
--   * `spell` is purely lexical and only unifies what Windows itself defines as the same name: separators,
--     the case of the drive letter and of a UNC server and share, the verbatim prefixes, `.` and `..`.
--     It never folds the case of a file or directory name: a directory can be case-sensitive there.
--   * `real` asks the file system (realpath: the case on disk, long names, links and junctions resolved),
--     so whether two names are one file is its decision, not a string comparison of ours.
-- Elsewhere `spell` returns its argument: a backslash, a colon or a `$` is an ordinary character of a name.
local M = {}

M.win = vim.fn.has("win32") == 1
M.realpath = function(p)
  return vim.uv.fs_realpath(p)
end

--- "c:", "//server/share" or "" (of a path that `spell` returned)
local function volume(s)
  return s:match("^%a:") or s:match("^//[^/]+/[^/]+") or ""
end

function M.spell(p)
  if not p or p == "" or not M.win then
    return p
  end
  local s = p:gsub("\\", "/")
  if s:find("^//[%?%.]/[Uu][Nn][Cc]/") then
    s = "//" .. s:sub(9) -- \\?\UNC\server\share
  elseif s:find("^//[%?%.]/%a:") then
    s = s:sub(5) -- \\?\C:\dir
  end
  local prefix, rest = "", s
  local host, share, tail = s:match("^//+([^/]+)/+([^/]+)(.*)$")
  if host then
    prefix, rest = "//" .. host:lower() .. "/" .. share:lower(), tail
  elseif s:find("^%a:") then
    prefix, rest = s:sub(1, 1):lower() .. ":", s:sub(3)
  end
  local unc = prefix:sub(1, 2) == "//"
  local rooted = rest:sub(1, 1) == "/"
  local parts = {}
  for seg in rest:gmatch("[^/]+") do
    if seg == ".." and #parts > 0 and parts[#parts] ~= ".." then
      parts[#parts] = nil
    elseif seg ~= "." and not (seg == ".." and (rooted or unc)) then -- above the root stays the root
      parts[#parts + 1] = seg
    end
  end
  local body = table.concat(parts, "/")
  if unc then
    return body == "" and prefix or (prefix .. "/" .. body)
  end
  local out = prefix .. (rooted and "/" or "") .. body
  return out == "" and "." or out
end

function M.is_abs(p)
  if M.win then
    return p:find("^[/\\]") ~= nil or p:find("^%a:[/\\]") ~= nil
  end
  return p:sub(1, 1) == "/"
end

--- The file a manifest or build script in `dir` means by `rel`. No `$NAME` or `~` expansion: cargo does none.
function M.join(dir, rel)
  if not M.win then
    return vim.fs.normalize(M.is_abs(rel) and rel or (dir .. "/" .. rel), { expand_env = false })
  end
  rel = rel:gsub("\\", "/")
  if rel:find("^//") or rel:find("^%a:/") then
    return M.spell(rel)
  end
  local drive, tail = rel:match("^(%a):(.*)$")
  if drive then -- "C:x": relative to that drive's current directory
    local here = dir:sub(1, 2):lower() == drive:lower() .. ":"
    return M.spell((here and (dir .. "/") or (drive .. ":/")) .. tail)
  end
  if rel:sub(1, 1) == "/" then -- rooted: on the volume of `dir`
    return M.spell(volume(M.spell(dir)) .. rel)
  end
  return M.spell(dir .. "/" .. rel)
end

--- The directory above, nil at a root (a drive or a share: there is nothing above to look in).
function M.parent(dir)
  if not M.win then
    local up = vim.fs.dirname(dir)
    return up ~= dir and up or nil
  end
  local s = M.spell(dir)
  local vol = volume(s)
  if s == vol or s == vol .. "/" then
    return nil
  end
  local up = s:match("^(.*)/[^/]*$")
  if up and up:find("^%a:$") then
    up = up .. "/"
  end
  return up
end

--- The absolute path a fingerprint name of the workspace `root` stands for.
function M.full(root, name)
  return M.is_abs(name) and name or (root .. "/" .. name)
end

--- The fingerprint name of the file `full`: relative below `root`, else its full spelling.
function M.name(root, full)
  local s = M.spell(full)
  local prefix = root:sub(-1) == "/" and root or (root .. "/")
  if #s > #prefix and s:sub(1, #prefix) == prefix then
    return s:sub(#prefix + 1)
  end
  return s
end

--- One spelling of an existing file, as the file system has it.
function M.real(p)
  local r = M.realpath(p)
  if r then
    return M.spell(r)
  end
  return M.win and M.spell(p) or vim.fs.normalize(p, { expand_env = false })
end

--- Stored fingerprint names in today's spelling (older versions also stored `c:\ws\Cargo.toml` beside
--- `Cargo.toml`). Returns the table and whether a name changed. Two spellings with different contents
--- never merge into either of them.
function M.canon_files(root, files)
  if not M.win then
    return files, false
  end
  local out, changed = {}, false
  for name, h in pairs(files) do
    local new = M.name(root, M.full(root, name))
    changed = changed or new ~= name
    if out[new] == nil then
      out[new] = h
    elseif out[new] ~= h then
      out[new] = "conflicting spellings"
    end
  end
  return out, changed
end

--- Suffix of the fingerprint entry that records where a watched symlink points (nothing can be a file
--- below another file, so no real name ends like this).
M.LINK = "/@symlink"

--- Are all the changed `names` of `root` among the `saved` files (a path or a list)? A link that points
--- somewhere else is a change no save explains.
function M.only_saved(root, names, saved)
  local mine = {}
  for _, one in ipairs(type(saved) == "table" and saved or { saved }) do
    mine[M.real(one)] = true
  end
  for _, name in ipairs(names) do
    if name:sub(-#M.LINK) == M.LINK or not mine[M.real(M.full(root, name))] then
      return false
    end
  end
  return true
end

return M
