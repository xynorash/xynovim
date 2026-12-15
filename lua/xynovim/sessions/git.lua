-- The git side of agent sessions (lua/xynovim/sessions): snapshots of a working tree, the reviewed
-- baseline of a session, the changes against it and per-file accept / reject.
--
-- Everything here reads or writes a directory an agent has written to. So: git runs without hooks,
-- fsmonitor and external diff programs, on a private index (the user's index is never touched), no
-- path is followed through a symbolic link (a planted link would otherwise let "accept" copy a file
-- from outside the project into it), and file content is compared and copied byte for byte.
local M = {}

local uv = vim.uv

local IDENTITY = {
  GIT_AUTHOR_NAME = "xynovim",
  GIT_AUTHOR_EMAIL = "xynovim@localhost",
  GIT_COMMITTER_NAME = "xynovim",
  GIT_COMMITTER_EMAIL = "xynovim@localhost",
}

--- Run git in `dir`. Returns stdout, or nil and what git said.
---@param dir string
---@param args string[]
---@param opts? { index?: string, stdin?: string, env?: table<string,string>, ok?: fun(code: integer): boolean }
function M.run(dir, args, opts)
  opts = opts or {}
  local env = vim.fn.environ()
  -- an nvim started from a git hook or alias would point every call at that repository
  env.GIT_DIR, env.GIT_WORK_TREE, env.GIT_INDEX_FILE, env.GIT_OBJECT_DIRECTORY = nil, nil, nil, nil
  env.GIT_OPTIONAL_LOCKS = "0"
  -- what the agent can write in .git (git_write) must not change what the review sees: no replace refs,
  -- no grafts
  env.GIT_NO_REPLACE_OBJECTS, env.GIT_GRAFT_FILE = "1", "/dev/null"
  env.GIT_INDEX_FILE = opts.index
  for k, v in pairs(opts.env or {}) do
    env[k] = v
  end
  local cmd = {
    "git",
    "-C",
    dir,
    "-c",
    "core.hooksPath=/dev/null",
    "-c",
    "core.fsmonitor=false",
    "-c",
    "core.quotePath=false",
    "-c",
    "diff.ignoreSubmodules=all",
    "-c",
    "submodule.recurse=false",
  }
  vim.list_extend(cmd, args)
  local ok, res = pcall(function()
    -- trust: read-only git plumbing with hooks and fsmonitor off; no program of the project runs
    return vim.system(cmd, { env = env, clear_env = true, stdin = opts.stdin }):wait(120000)
  end)
  if not ok then
    return nil, tostring(res)
  end
  if res.code ~= 0 and not (opts.ok and opts.ok(res.code)) then
    return nil, vim.trim(res.stderr or "") ~= "" and vim.trim(res.stderr) or ("git exited with " .. res.code)
  end
  return res.stdout or "", nil, res.code
end

local function line(dir, args, opts)
  local out, err = M.run(dir, args, opts)
  if not out then
    return nil, err
  end
  return (out:gsub("\n+$", ""))
end

--- The top of the work tree holding `path`, resolved, or nil outside a repository.
function M.root(path)
  local top = line(path, { "rev-parse", "--show-toplevel" })
  return top and top ~= "" and (uv.fs_realpath(top) or top) or nil
end

--- Does git ignore `rel`? (A tracked file is never ignored.)
function M.ignored(dir, rel)
  local _, err = M.run(dir, { "check-ignore", "-q", "--", rel })
  return err == nil
end

function M.head(root)
  return line(root, { "rev-parse", "-q", "--verify", "HEAD^{commit}" })
end

local function tmpfile(suffix)
  return vim.fn.tempname() .. (suffix or "")
end

--- A private index for `dir`: a copy of its real one (so only changed files are hashed again).
local function private_index(dir)
  local idx = tmpfile(".index")
  local real = line(dir, { "rev-parse", "--git-path", "index" })
  if real then
    if real:sub(1, 1) ~= "/" and not real:match("^%a:") then
      real = dir .. "/" .. real
    end
    local st = uv.fs_stat(real)
    uv.fs_copyfile(real, idx)
    -- git reads a file again when it is not older than the index, whatever size and time say ("racy"):
    -- the copy keeps the index's time, else a change of the same size in that second would be missed
    if st then
      uv.fs_utime(idx, st.mtime.sec, st.mtime.sec)
    end
  end
  return idx
end

--- Ignore files that ignore themselves (`*` in a new tests/.gitignore): they hide what is next to them from
--- `git add -A`, and so from the review. Only the ignore file is added (it shows with its content);
--- rejecting it brings the rest into view. (Directories git lists as ignored are looked into one level.)
local function self_ignoring(dir)
  local out = M.run(dir, { "ls-files", "-z", "-o", "-i", "--exclude-standard", "--directory" })
  local candidates = {}
  for entry in (out or ""):gmatch("([^%z]+)") do
    local rel = entry:gsub("/+$", "")
    if entry:sub(-1) == "/" then
      rel = rel .. "/.gitignore"
    end
    if vim.fs.basename(rel) == ".gitignore" and (uv.fs_lstat(dir .. "/" .. rel) or {}).type == "file" then
      candidates[#candidates + 1] = rel
    end
  end
  if #candidates == 0 then
    return {}
  end
  -- hidden by its own rule, not by one that was there before it (target/ is ignored by the project)
  local checked = M.run(dir, { "check-ignore", "-v", "-z", "--stdin" }, {
    stdin = table.concat(candidates, "\0") .. "\0",
    ok = function(code)
      return code == 1
    end,
  })
  local fields, self = vim.split(checked or "", "\0", { plain = true }), {}
  for i = 1, #fields - 3, 4 do
    if fields[i + 3] ~= "" and fields[i] == fields[i + 3] then
      self[#self + 1] = fields[i + 3]
    end
  end
  return self
end

--- The tree of everything in the working tree of `dir` as git sees it (tracked and untracked, ignored
--- files left out, but not an ignore file that ignores itself). The user's index is not touched.
function M.snapshot(dir)
  local idx = private_index(dir)
  local _, err = M.run(dir, { "add", "-A", "--", "." }, { index = idx })
  if not err then
    for _, rel in ipairs(self_ignoring(dir)) do
      _, err = M.run(dir, { "add", "-f", "--", rel }, { index = idx })
      if err then
        break
      end
    end
  end
  if err then
    uv.fs_unlink(idx)
    return nil, err
  end
  local tree
  tree, err = line(dir, { "write-tree" }, { index = idx })
  uv.fs_unlink(idx)
  return tree, err
end

--- A commit of `tree` (parent optional).
function M.commit(dir, tree, parent, message)
  local args = { "commit-tree", tree, "-m", message }
  if parent then
    vim.list_extend(args, { "-p", parent })
  end
  return line(dir, args, { env = IDENTITY })
end

function M.set_ref(dir, ref, sha)
  local _, err = M.run(dir, { "update-ref", ref, sha })
  return err == nil, err
end

function M.delete_refs(dir, prefix)
  local out = M.run(dir, { "for-each-ref", "--format=%(refname)", prefix })
  for ref in (out or ""):gmatch("[^\n]+") do
    M.run(dir, { "update-ref", "-d", ref })
  end
end

-- ------------------------------------------------------------------ paths

--- A path of the repository that stays inside `root`: relative, no "..", nothing below .git, and no
--- symbolic link among its parent directories. Returns the absolute path, or nil and why (and true when
--- only a parent is in the way).
function M.safe_path(root, rel)
  if type(rel) ~= "string" or rel == "" or rel:sub(1, 1) == "/" or rel:find("%z") then
    return nil, "not a path of the repository: " .. tostring(rel)
  end
  local parts = vim.split(rel, "/", { plain = true })
  for _, part in ipairs(parts) do
    if part == "" or part == "." or part == ".." or part:lower() == ".git" then
      return nil, "not a path of the repository: " .. rel
    end
  end
  local at = root
  for i, part in ipairs(parts) do
    at = at .. "/" .. part
    if i < #parts then
      local st = uv.fs_lstat(at)
      if st and st.type ~= "directory" then
        return nil, ("%s: %s is not a directory (a %s)"):format(rel, table.concat(parts, "/", 1, i), st.type), true
      end
    end
  end
  return at
end

--- The state of a file of a work tree: { content, mode }, or false when it is not there.
--- A symbolic link is its target (mode 120000), never what it points to.
function M.work_state(root, rel)
  local path, why, blocked = M.safe_path(root, rel)
  if blocked then
    return false -- below what is a file (or a link) now: the file is not there, and nothing is followed
  end
  if not path then
    return nil, why
  end
  local st = uv.fs_lstat(path)
  if not st then
    return false
  end
  if st.type == "link" then
    local target = uv.fs_readlink(path)
    if not target then
      return nil, "cannot read the link " .. rel
    end
    return { content = target, mode = "120000" }
  end
  if st.type == "directory" then
    return false -- a directory where the file was: the file itself is gone
  end
  if st.type ~= "file" then
    return nil, rel .. " is a " .. st.type
  end
  local fd, err = uv.fs_open(path, "r", 438)
  if not fd then
    return nil, err
  end
  local size = uv.fs_fstat(fd).size
  local data = size > 0 and uv.fs_read(fd, size, 0) or ""
  uv.fs_close(fd)
  if not data then
    return nil, "cannot read " .. rel
  end
  return { content = data, mode = bit.band(st.mode, 64) ~= 0 and "100755" or "100644" }
end

--- Make the file of a work tree what `state` says (false: remove it).
function M.write_state(root, rel, state)
  local path, why = M.safe_path(root, rel)
  if not path then
    return false, why
  end
  local st = uv.fs_lstat(path)
  if st and st.type == "directory" then
    if not state then
      return true
    end
    if not uv.fs_rmdir(path) then
      return false, rel .. " is a directory that is not empty"
    end
    st = nil
  end
  if not state then
    if st then
      local ok, err = uv.fs_unlink(path)
      if not ok then
        return false, err
      end
      -- directories that held only this file go with it, as git does
      local dir = vim.fs.dirname(path)
      while dir ~= root and #dir > #root and uv.fs_rmdir(dir) do
        dir = vim.fs.dirname(dir)
      end
    end
    return true
  end
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  if state.mode == "120000" then
    if st then
      uv.fs_unlink(path)
    end
    local ok, err = uv.fs_symlink(state.content, path)
    return ok == true, err
  end
  -- a new file next to it, then renamed over it: never written through a link, never half written
  local tmp = ("%s.xynovim-%d-%d"):format(path, uv.os_getpid(), uv.hrtime())
  local perm = state.mode == "100755" and 493 or 420
  if st and st.type == "file" then
    perm = bit.band(st.mode, 511)
    if state.mode == "100755" then
      perm = bit.bor(perm, 73)
    elseif bit.band(perm, 64) ~= 0 then
      perm = bit.band(perm, bit.bnot(73))
    end
  end
  local fd, err = uv.fs_open(tmp, "wx", perm)
  if not fd then
    return false, err
  end
  uv.fs_fchmod(fd, perm)
  local n = #state.content > 0 and uv.fs_write(fd, state.content, 0) or 0
  uv.fs_close(fd)
  if n ~= #state.content then
    uv.fs_unlink(tmp)
    return false, "could not write " .. rel
  end
  local ok
  ok, err = uv.fs_rename(tmp, path)
  if not ok then
    uv.fs_unlink(tmp)
    return false, err
  end
  return true
end

--- The state of `rel` in the tree of `treeish`, in its working-tree form (filters and line endings
--- applied, as a checkout would write it). false when the tree has no such file.
function M.tree_state(dir, treeish, rel)
  local out, err = M.run(dir, { "ls-tree", "-z", "--full-tree", treeish, "--", ":(literal)" .. rel })
  if not out then
    return nil, err
  end
  local mode, kind, sha = out:match("^(%d+) (%a+) (%x+)\t")
  if not mode or kind ~= "blob" then
    return false
  end
  local content
  if mode == "120000" then
    content, err = M.run(dir, { "cat-file", "blob", sha })
  else
    content, err = M.run(dir, { "cat-file", "--filters", "--path=" .. rel, sha })
  end
  if not content then
    return nil, err
  end
  return { content = content, mode = mode }
end

function M.same(a, b)
  if not a or not b then
    return not a and not b
  end
  return a.content == b.content and a.mode == b.mode
end

function M.binary(state)
  return state and state.mode ~= "120000" and state.content:sub(1, 8000):find("%z") ~= nil or false
end

--- The files that differ between two trees: { path, status = "A"|"M"|"D"|"T", add, del, binary, gitlink }.
function M.changes(dir, from, to)
  local raw, err = M.run(dir, { "diff-tree", "-r", "-z", "--no-renames", "--raw", "--no-ext-diff", from, to })
  if not raw then
    return nil, err
  end
  local files, by_path = {}, {}
  local fields = vim.split(raw, "\0", { plain = true })
  local i = 1
  while i < #fields do
    local om, nm, status = fields[i]:match("^:(%d+) (%d+) %x+ %x+ (%a)")
    if not om then
      break
    end
    local f = { path = fields[i + 1], status = status, add = 0, del = 0, gitlink = om == "160000" or nm == "160000" }
    files[#files + 1] = f
    by_path[f.path] = f
    i = i + 2
  end
  local stat =
    M.run(dir, { "diff-tree", "-r", "-z", "--no-renames", "--numstat", "--no-ext-diff", "--no-textconv", from, to })
  for entry in (stat or ""):gmatch("([^%z]+)") do
    local add, del, path = entry:match("^([%d%-]+)\t([%d%-]+)\t(.*)$")
    local f = path and by_path[path]
    if f then
      f.binary = add == "-"
      f.add, f.del = tonumber(add) or 0, tonumber(del) or 0
    end
  end
  return files
end

--- The commit `base` with `rel` set to `state`: the new reviewed baseline.
function M.with_file(dir, base, parent, rel, state)
  local idx = tmpfile(".index")
  local function fail(err)
    uv.fs_unlink(idx)
    return nil, err
  end
  local _, err = M.run(dir, { "read-tree", base }, { index = idx })
  if err then
    return fail(err)
  end
  if not state then
    _, err = M.run(dir, { "update-index", "--force-remove", "--", rel }, { index = idx })
  else
    local args = { "hash-object", "-w", "--stdin" }
    if state.mode == "120000" then
      args[#args + 1] = "--no-filters"
    else
      args[#args + 1] = "--path=" .. rel
    end
    local sha
    sha, err = line(dir, args, { stdin = state.content })
    if not sha then
      return fail(err)
    end
    _, err = M.run(dir, { "update-index", "--add", "--replace", "--cacheinfo", state.mode, sha, rel }, { index = idx })
  end
  if err then
    return fail(err)
  end
  local tree
  tree, err = line(dir, { "write-tree" }, { index = idx })
  if not tree then
    return fail(err)
  end
  uv.fs_unlink(idx)
  return M.commit(dir, tree, parent, "xynovim: reviewed " .. rel)
end

--- Three-way merge of texts: `current` plus what changed from `base` to `other`.
--- Returns the text and the number of conflicts (0: clean).
function M.merge(current, base, other)
  local paths = {}
  for i, text in ipairs({ current, base, other }) do
    paths[i] = tmpfile(".merge")
    local f = assert(io.open(paths[i], "wb"))
    f:write(text)
    f:close()
  end
  local out, err, code = M.run(vim.fs.dirname(paths[1]), {
    "merge-file",
    "-p",
    "--diff-algorithm=histogram",
    "-L",
    "your file",
    "-L",
    "before the agent",
    "-L",
    "agent",
    paths[1],
    paths[2],
    paths[3],
  }, {
    ok = function(c)
      return c > 0 and c < 128
    end,
  })
  for _, p in ipairs(paths) do
    uv.fs_unlink(p)
  end
  if not out then
    return nil, err
  end
  return out, code or 0
end

return M
