-- Reviewing what a session changed: the files that differ from the reviewed baseline, and accept /
-- reject per file or per hunk, with undo.
--
-- A session has a baseline commit (refs/xynovim/sessions/<id>/base): everything you have reviewed.
-- What is pending is the difference between it and the session's work tree.
--   accept: the change enters the baseline; for a worktree session it is also applied to your own tree
--           (merged three ways when you changed the file yourself meanwhile).
--   reject: the session's work tree goes back to the baseline.
-- The "last turn" view compares with the state at the start of the agent's last turn instead (the ref
-- .../turn); accept and reject mean the same there.
local git = require("xynovim.sessions.git")
local store = require("xynovim.sessions.store")

local M = {}

local undo = {} -- session id -> stack of { rel, before, after }, or a list of those done as one
local group -- the list the current operations go into
local queued = {} -- work to do before the baselines are read next (your own writes)

function M.ref(rec, name)
  return ("refs/xynovim/sessions/%s/%s"):format(rec.id, name)
end

--- The commit the view compares with.
function M.left(rec, mode)
  return mode == "turn" and rec.turn or rec.base
end

--- Do `fn` soon, at the latest before a baseline is read again: a write of yours must not wait for git.
function M.later(fn)
  queued[#queued + 1] = fn
  vim.schedule(M.settle)
end

--- Run what is queued, and bring `rec` (when given) up to the stored baselines.
function M.settle(rec)
  while queued[1] do
    local ok, err = pcall(table.remove(queued, 1))
    if not ok then
      vim.notify("Agent: your edit was not taken into the baseline: " .. tostring(err), vim.log.levels.WARN)
    end
  end
  -- a copy of the record from before one of your writes was taken in (rev counts those)
  local stored = rec and store.load(rec.id)
  if stored and (stored.rev or 0) > (rec.rev or 0) then
    rec.base, rec.turn, rec.last_idle, rec.rev = stored.base, stored.turn, stored.last_idle, stored.rev
  end
end

--- The files changed since `left` in the session's work tree (`tree`: a snapshot of it just taken).
function M.pending(rec, mode, tree)
  M.settle(rec)
  if not rec.base then
    return nil, "not a git repository: there is nothing to compare with"
  end
  if not vim.uv.fs_stat(rec.dir) then
    return nil, "the session's directory is gone: " .. rec.dir
  end
  local err
  if not tree then
    tree, err = git.snapshot(rec.dir)
  end
  if not tree then
    return nil, err
  end
  return git.changes(rec.dir, M.left(rec, mode), tree)
end

-- ------------------------------------------------------------------ hunks

local function lines(text)
  local out = {}
  local from = 1
  while from <= #text do
    local nl = text:find("\n", from, true)
    if not nl then
      out[#out + 1] = text:sub(from)
      break
    end
    out[#out + 1] = text:sub(from, nl)
    from = nl + 1
  end
  return out
end

local function diff_opts()
  local o = { result_type = "indices", algorithm = "histogram", indent_heuristic = true }
  local lm = vim.o.diffopt:match("linematch:(%d+)")
  if lm then
    o.linematch = tonumber(lm) -- split hunks the way the diff windows show them
  end
  return o
end

--- `a` with the given hunks (of M.hunks(a, b)) taken from `b`.
function M.apply(a, b, hunks)
  local al, bl = lines(a), lines(b)
  local out, at = {}, 1
  for _, h in ipairs(hunks) do
    local sa, ca, sb, cb = h[1], h[2], h[3], h[4]
    local upto = ca == 0 and sa or sa - 1
    for i = at, upto do
      out[#out + 1] = al[i]
    end
    for i = sb, sb + cb - 1 do
      out[#out + 1] = bl[i]
    end
    at = ca == 0 and sa + 1 or sa + ca
  end
  for i = at, #al do
    out[#out + 1] = al[i]
  end
  return table.concat(out)
end

--- The hunks from `a` to `b`: { a_start, a_count, b_start, b_count } (vim.diff's indices).
function M.hunks(a, b)
  local opts = diff_opts()
  -- linematch pairs "y" with "y\n": at a missing final newline it would split off the newline, and
  -- rejecting the line added after it would leave that behind
  local function open_end(text)
    return text ~= "" and text:sub(-1) ~= "\n"
  end
  if open_end(a) or open_end(b) then
    opts.linematch = nil
  end
  return (vim.text.diff or vim.diff)(a, b, opts)
end

--- The hunks of `hunks` that touch lines first..last of side "a" or "b".
function M.pick(hunks, side, first, last)
  local out = {}
  for _, h in ipairs(hunks) do
    local start, count = h[side == "a" and 1 or 3], h[side == "a" and 2 or 4]
    local lo, hi = start, start + count - 1
    if count == 0 then
      lo, hi = start, start + 1 -- lines only on the other side: the cursor is next to the filler
    end
    if lo <= last and hi >= first then
      out[#out + 1] = h
    end
  end
  return out
end

-- ------------------------------------------------------------------ operations

local function swap(h)
  return { h[3], h[4], h[1], h[2] }
end

local function text_state(state)
  return state and state.content or ""
end

local function whole_only(rel, ...)
  for i = 1, select("#", ...) do
    local s = select(i, ...)
    if s and (s.mode == "120000" or git.binary(s)) then
      return ("%s is %s: accept or reject the whole file"):format(
        rel,
        s.mode == "120000" and "a symbolic link" or "binary"
      )
    end
  end
end

--- `target` plus the change from `from` to `to`. Returns the state, or nil, why, the merged text
--- with conflict markers (when a text merge was possible).
local function carry(target, from, to)
  if git.same(target, from) then
    return to
  end
  if git.same(target, to) then
    return target
  end
  if not target or not from or not to or target.mode == "120000" or from.mode == "120000" or to.mode == "120000" then
    return nil, "conflict"
  end
  if git.binary(target) or git.binary(from) or git.binary(to) then
    return nil, "conflict"
  end
  local merged, conflicts = git.merge(target.content, from.content, to.content)
  if not merged then
    return nil, conflicts
  end
  local mode = to.mode ~= from.mode and to.mode or target.mode
  if conflicts > 0 then
    return nil, "conflict", { content = merged, mode = mode }
  end
  return { content = merged, mode = mode }
end

--- An unsaved buffer of the file would be out of step with what is written: refuse then.
local function unsaved(root, rel)
  local path = root .. "/" .. rel
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(b) and vim.bo[b].modified and vim.bo[b].buftype == "" then
      local name = vim.api.nvim_buf_get_name(b)
      if name == path or (name ~= "" and vim.uv.fs_realpath(name) == path) then
        return ("%s has unsaved changes in a buffer: save or discard them first"):format(path)
      end
    end
  end
end

local function read_states(rec, rel)
  M.settle(rec)
  local s = {}
  local err
  s.base, err = git.tree_state(rec.dir, rec.base, rel)
  if s.base == nil then
    return nil, err
  end
  s.turn, err = git.tree_state(rec.dir, rec.turn, rel)
  if s.turn == nil then
    return nil, err
  end
  s.work, err = git.work_state(rec.dir, rel)
  if s.work == nil then
    return nil, err
  end
  if rec.worktree then
    s.main, err = git.work_state(rec.root, rel)
    if s.main == nil then
      return nil, err
    end
  end
  return s
end

local function set_tree(rec, field, ref_name, rel, state)
  local commit, err = git.with_file(rec.dir, rec[field], rec.initial, rel, state)
  if not commit then
    return false, err
  end
  local ok
  ok, err = git.set_ref(rec.dir, M.ref(rec, ref_name), commit)
  if not ok then
    return false, err
  end
  rec[field] = commit
  return true
end

--- Bring the files and the two trees from `before` to `after` (only what differs).
local function commit_states(rec, rel, before, after)
  local ok, err
  if rec.worktree and not git.same(before.main, after.main) then
    ok, err = git.write_state(rec.root, rel, after.main)
    if not ok then
      return false, err
    end
  end
  if not git.same(before.work, after.work) then
    ok, err = git.write_state(rec.dir, rel, after.work)
    if not ok then
      return false, err
    end
  end
  if not git.same(before.base, after.base) then
    ok, err = set_tree(rec, "base", "base", rel, after.base)
    if not ok then
      return false, err
    end
  end
  if not git.same(before.turn, after.turn) then
    ok, err = set_tree(rec, "turn", "turn", rel, after.turn)
    if not ok then
      return false, err
    end
  end
  store.save(rec)
  return true
end

--- The change of `rel` from `before` to `after` (states of the work tree) is yours, not the agent's: it
--- goes into the baselines, merged where the agent changed the file too. Where it overlaps a change of
--- the agent the baseline stays: the file is listed with both.
function M.yours(rec, rel, before, after)
  if git.same(before, after) then
    return true
  end
  local base = git.tree_state(rec.dir, rec.base, rel)
  if base == nil then
    return false
  end
  -- what git ignores is in no snapshot: in a baseline it would be listed as deleted
  if base == false and git.ignored(rec.dir, rel) then
    return true
  end
  -- the three are mostly one commit: each is read and written once (git runs on every save)
  local made = {} -- commit -> the one with your change
  local read = rec.base
  for _, field in ipairs({ "base", "turn", "last_idle" }) do
    local old = rec[field]
    if old and not made[old] then
      made[old] = old
      local state
      if old == read then
        state = base
      else
        state = git.tree_state(rec.dir, old, rel)
      end
      local new
      if state ~= nil then
        new = carry(state, before, after)
      end
      if new ~= nil and not git.same(new, state) then
        local commit, err = git.with_file(rec.dir, old, rec.initial, rel, new)
        if not commit then
          return false, err
        end
        made[old] = commit
      end
    end
    if old and made[old] ~= old then
      if field ~= "last_idle" then
        local ok, err = git.set_ref(rec.dir, M.ref(rec, field), made[old])
        if not ok then
          return false, err
        end
      end
      rec[field] = made[old]
    end
  end
  rec.rev = (rec.rev or 0) + 1
  store.save(rec)
  return true
end

local function push(rec, rel, before, after)
  undo[rec.id] = undo[rec.id] or {}
  table.insert(group or undo[rec.id], { rel = rel, before = before, after = after })
end

--- Run `fn`: the accepts and rejects it does are undone together.
function M.together(rec, fn)
  local outer = group
  group = outer or {}
  local ok, err = pcall(fn)
  local done = group
  group = outer
  if not outer and #done > 0 then
    undo[rec.id] = undo[rec.id] or {}
    table.insert(undo[rec.id], done)
  end
  assert(ok, err)
end

--- The state the hunks of `range` turn `from` into, taken from `to`. `range` = { side, first, last }
--- names lines of the view: side "a" the left (compared) file, "b" the session's file.
local function partial(rel, from, to, range, reverse)
  local why = whole_only(rel, from, to)
  if why then
    return nil, why
  end
  local a, b = text_state(from), text_state(to)
  local picked = M.pick(M.hunks(a, b), range.side, range.first, range.last)
  if #picked == 0 then
    return nil, "no change under the cursor"
  end
  local content
  if reverse then
    content = M.apply(b, a, vim.tbl_map(swap, picked))
  else
    content = M.apply(a, b, picked)
  end
  local keep = reverse and to or from -- whose mode stays
  local other = reverse and from or to
  if content == "" and not other then
    return false -- a file that did not exist, with nothing left of it
  end
  return { content = content, mode = (keep or other).mode }
end

--- Accept the change of `rel` (all of it, or the hunks of `range`) as the view `mode` shows it.
--- Returns true; or false, why; or false, "conflict", the file with conflict markers.
---@param opts? { mode?: string, range?: table, markers?: boolean }
function M.accept(rec, rel, opts)
  opts = opts or {}
  local s, err = read_states(rec, rel)
  if not s then
    return false, err
  end
  local left = opts.mode == "turn" and s.turn or s.base
  local desired = s.work
  if opts.range then
    desired, err = partial(rel, left, s.work, opts.range)
    if desired == nil then
      return false, err
    end
  end
  if git.same(left, desired) then
    return false, "nothing to accept in " .. rel
  end
  local why = rec.worktree and unsaved(rec.root, rel)
  if why then
    return false, why
  end
  local base, reason = carry(s.base, left, desired)
  if base == nil then
    return false, reason == "conflict" and (rel .. ": the change overlaps one you have not accepted yet") or reason
  end
  local after = vim.tbl_extend("force", s, { base = base })
  if rec.worktree then
    local main, mreason, marked = carry(s.main, s.base, base)
    if main == nil then
      if mreason ~= "conflict" then
        return false, mreason
      end
      if not (opts.markers and marked) then
        return false, "conflict", marked
      end
      main = marked
    end
    after.main = main
  end
  -- the turn view must no longer show what was accepted
  local turn = carry(s.turn, left, desired)
  if turn ~= nil then
    after.turn = turn
  end
  local ok
  ok, err = commit_states(rec, rel, s, after)
  if not ok then
    return false, err
  end
  push(rec, rel, s, after)
  return true
end

--- Reject the change of `rel` (all of it, or the hunks of `range`): the session's file goes back.
---@param opts? { mode?: string, range?: table }
function M.reject(rec, rel, opts)
  opts = opts or {}
  local s, err = read_states(rec, rel)
  if not s then
    return false, err
  end
  local left = opts.mode == "turn" and s.turn or s.base
  local work = left
  if opts.range then
    work, err = partial(rel, left, s.work, opts.range, true)
    if work == nil then
      return false, err
    end
  end
  if git.same(work, s.work) then
    return false, "nothing to reject in " .. rel
  end
  local why = unsaved(rec.dir, rel)
  if why then
    return false, why
  end
  local after = vim.tbl_extend("force", s, { work = work })
  local ok
  ok, err = commit_states(rec, rel, s, after)
  if not ok then
    return false, err
  end
  push(rec, rel, s, after)
  return true
end

local function revert(rec, entry)
  local s, err = read_states(rec, entry.rel)
  if not s then
    return false, err
  end
  if not git.same(s.work, entry.after.work) or (rec.worktree and not git.same(s.main, entry.after.main)) then
    return false, entry.rel .. " changed since: not undone"
  end
  local why = unsaved(rec.dir, entry.rel) or (rec.worktree and unsaved(rec.root, entry.rel))
  if why then
    return false, why, true
  end
  local before = vim.tbl_extend("force", s, {
    base = entry.before.base,
    turn = entry.before.turn,
    work = entry.before.work,
    main = entry.before.main,
  })
  local ok
  ok, err = commit_states(rec, entry.rel, s, before)
  return ok, err, not ok
end

--- Undo the last accept or reject (or all of them, when they were done as one). Returns the path (or how
--- many files), what was not undone, and a file to show; or nil and why.
function M.undo(rec)
  local stack = undo[rec.id] or {}
  local entry = stack[#stack]
  if not entry then
    return nil, "nothing to undo"
  end
  local list = entry.rel and { entry } or entry
  local done, why = 0, nil
  local left = {}
  for i = #list, 1, -1 do
    local ok, err, again = revert(rec, list[i])
    if ok then
      done = done + 1
    else
      why = err
      if again then
        table.insert(left, 1, list[i]) -- it can be tried again
      end
    end
  end
  if #left > 0 then
    stack[#stack] = entry.rel and left[1] or left
  else
    table.remove(stack)
  end
  if done == 0 then
    return nil, why
  end
  if entry.rel then
    return entry.rel, nil, entry.rel
  end
  return done == 1 and "1 file" or (done .. " files"), why, list[1].rel
end

return M
