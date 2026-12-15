-- Agent sessions, the git side (lua/xynovim/sessions): what a session changed, accept / reject per file and
-- per hunk with undo, worktree sessions and their apply into your own tree, and that nothing an agent put into
-- its directory (links, odd paths) makes these write or read outside of it. No agent runs here: the specs
-- write what an agent would; tests/agent-sessions-run_spec.lua runs one in the sandbox.
local H = require("xynotest.helpers")
local uv = vim.uv

local sessions = require("xynovim.sessions")
local changes = require("xynovim.sessions.changes")
local store = require("xynovim.sessions.store")
local git = require("xynovim.sessions.git")

vim.g.xynovim_session_worktrees = H.tmpdir() .. "/worktrees"

local function write(path, text)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local f = assert(io.open(path, "wb"))
  f:write(text)
  f:close()
end
local function read(path)
  local f = io.open(path, "rb")
  local t = f and f:read("*a")
  if f then
    f:close()
  end
  return t
end

local function numbered(n, changed)
  local out = {}
  for i = 1, n do
    out[i] = (changed and changed[i]) or ("line %d"):format(i)
  end
  return table.concat(out, "\n") .. "\n"
end

local function sh(dir, ...)
  local r = vim.system({ "git", "-C", dir, ... }, { text = true }):wait(30000)
  assert(r.code == 0, "git " .. table.concat({ ... }, " ") .. ": " .. (r.stderr or ""))
  return r.stdout
end

local project
local function new_project(files)
  project = uv.fs_realpath(H.tmpdir())
  sh(project, "init", "-q")
  sh(project, "config", "user.email", "t@example.com")
  sh(project, "config", "user.name", "t")
  sh(project, "config", "core.autocrlf", "false")
  for name, text in pairs(files) do
    write(project .. "/" .. name, text)
  end
  sh(project, "add", "-A")
  sh(project, "commit", "-qm", "init")
end

local function session(opts)
  local rec, err = sessions.create(vim.tbl_extend("force", { root = project }, opts or {}))
  H.ok(rec, tostring(err))
  return rec
end

local function paths(rec, mode)
  local out = {}
  for _, f in ipairs(assert(sessions.pending(rec, mode))) do
    out[#out + 1] = f.status .. " " .. f.path
  end
  table.sort(out)
  return out
end

local function index_of(dir)
  return sh(dir, "ls-files", "--stage")
end

describe("an in-place session", function()
  it("compares with the tree as it was at the start, uncommitted and untracked work included", function()
    new_project({ ["a.txt"] = numbered(12), ["gone.txt"] = "bye\n", [".gitignore"] = "ignored.txt\n" })
    write(project .. "/a.txt", numbered(12, { [1] = "mine, not committed" }))
    write(project .. "/untracked.txt", "mine\n")
    local index = index_of(project)
    local rec = session()
    H.eq(project, rec.dir)
    H.eq({}, paths(rec), "nothing is pending before the agent did anything")
    H.eq(index, index_of(project), "your index is not touched")
    H.eq(rec.base, vim.trim(sh(project, "rev-parse", changes.ref(rec, "base"))))

    write(project .. "/a.txt", numbered(12, { [1] = "mine, not committed", [6] = "agent six" }))
    write(project .. "/new/deep.txt", "agent\n")
    write(project .. "/ignored.txt", "not reviewed\n")
    uv.fs_unlink(project .. "/gone.txt")
    H.eq({ "A new/deep.txt", "D gone.txt", "M a.txt" }, paths(rec))
    H.eq(index, index_of(project))
  end)

  it("accepts and rejects single changes, and undoes them", function()
    new_project({ ["a.txt"] = numbered(20) })
    local rec = session()
    local edited = numbered(20, { [2] = "agent two", [15] = "agent fifteen" })
    write(project .. "/a.txt", edited)

    -- the cursor is on line 15 of the session's side: only that change is accepted
    H.ok(changes.accept(rec, "a.txt", { range = { side = "b", first = 15, last = 15 } }))
    H.eq(edited, read(project .. "/a.txt"), "accept writes nothing in your own tree: it is there already")
    H.eq(numbered(20, { [15] = "agent fifteen" }), git.tree_state(project, rec.base, "a.txt").content)

    -- the other one is rejected: the file goes back there, the accepted change stays
    H.ok(changes.reject(rec, "a.txt", { range = { side = "a", first = 2, last = 2 } }))
    H.eq(numbered(20, { [15] = "agent fifteen" }), read(project .. "/a.txt"))
    H.eq({}, paths(rec))

    H.eq("a.txt", changes.undo(rec))
    H.eq(edited, read(project .. "/a.txt"), "the reject is undone")
    H.eq({ "M a.txt" }, paths(rec))
    H.eq("a.txt", changes.undo(rec))
    H.eq(numbered(20), git.tree_state(project, rec.base, "a.txt").content, "the accept is undone")
    H.eq({ nil, "nothing to undo" }, { changes.undo(rec) })
  end)

  it("rejecting a new file removes it, a deleted one brings it back, accepting a deletion keeps it gone", function()
    new_project({ ["keep.txt"] = "k\n", ["dead.txt"] = "d\n" })
    local rec = session()
    write(project .. "/sub/dir/new.txt", "n\n")
    uv.fs_unlink(project .. "/dead.txt")
    H.ok(changes.reject(rec, "sub/dir/new.txt"))
    H.eq(nil, uv.fs_stat(project .. "/sub"), "the directories made for it go too")
    H.ok(changes.accept(rec, "dead.txt"))
    H.eq(nil, uv.fs_stat(project .. "/dead.txt"))
    H.eq({}, paths(rec))
    H.eq("dead.txt", changes.undo(rec))
    H.ok(changes.reject(rec, "dead.txt"))
    H.eq("d\n", read(project .. "/dead.txt"))
    H.eq({}, paths(rec))
  end)

  it("rejects or accepts everything at once, and one undo brings all of it back", function()
    new_project({ ["a.txt"] = "a\n", ["b.txt"] = "b\n" })
    local rec = session()
    write(project .. "/a.txt", "agent a\n")
    write(project .. "/b.txt", "agent b\n")
    write(project .. "/new.txt", "agent\n")
    local review = require("xynovim.sessions.review")
    H.eq({ 3, {} }, { review.apply_all(rec, nil, "reject") })
    H.eq({ "a\n", "b\n" }, { read(project .. "/a.txt"), read(project .. "/b.txt") })
    H.eq(nil, uv.fs_stat(project .. "/new.txt"))
    H.eq({}, paths(rec))
    H.eq("3 files", changes.undo(rec))
    H.eq({ "agent a\n", "agent b\n", "agent\n" }, {
      read(project .. "/a.txt"),
      read(project .. "/b.txt"),
      read(project .. "/new.txt"),
    })
    H.eq({ 3, {} }, { review.apply_all(rec) })
    H.eq({}, paths(rec))
    H.eq("3 files", changes.undo(rec))
    H.eq({ "A new.txt", "M a.txt", "M b.txt" }, paths(rec))
  end)

  it("handles a file that became a directory, and the other way round, in one go", function()
    new_project({ ["x"] = "file\n", ["d/inner.txt"] = "inner\n" })
    local rec = session()
    uv.fs_unlink(project .. "/x")
    write(project .. "/x/y.txt", "below\n")
    vim.fn.delete(project .. "/d", "rf")
    write(project .. "/d", "now a file\n")
    local review = require("xynovim.sessions.review")
    H.eq({ 4, {} }, { review.apply_all(rec, nil, "reject") })
    H.eq({ "file\n", "inner\n" }, { read(project .. "/x"), read(project .. "/d/inner.txt") })
    H.eq({}, paths(rec))
    H.eq("4 files", (changes.undo(rec)))
    H.eq({ "below\n", "now a file\n" }, { read(project .. "/x/y.txt"), read(project .. "/d") })

    -- and accepting them into your tree, from a worktree
    new_project({ ["x"] = "file\n", ["d/inner.txt"] = "inner\n" })
    rec = session({ worktree = true })
    uv.fs_unlink(rec.dir .. "/x")
    write(rec.dir .. "/x/y.txt", "below\n")
    vim.fn.delete(rec.dir .. "/d", "rf")
    write(rec.dir .. "/d", "now a file\n")
    H.eq({ 4, {} }, { review.apply_all(rec) })
    H.eq({ "below\n", "now a file\n" }, { read(project .. "/x/y.txt"), read(project .. "/d") })
    sessions.delete(rec)
  end)

  it("keeps CRLF endings, a missing final newline and the executable bit", function()
    new_project({ ["crlf.txt"] = "a\r\nb\r\nc\r\n", ["end.txt"] = "x\ny", ["run.sh"] = "#!/bin/sh\necho 1\n" })
    local mode = H.is_win and 420 or 493
    uv.fs_chmod(project .. "/run.sh", mode)
    local rec = session()
    write(project .. "/crlf.txt", "a\r\nB\r\nc\r\n")
    write(project .. "/end.txt", "x\ny\nz")
    write(project .. "/run.sh", "#!/bin/sh\necho 2\n")
    H.ok(changes.reject(rec, "crlf.txt", { range = { side = "b", first = 2, last = 2 } }))
    H.eq("a\r\nb\r\nc\r\n", read(project .. "/crlf.txt"))
    H.ok(changes.reject(rec, "end.txt", { range = { side = "b", first = 3, last = 3 } }))
    H.eq("x\ny", read(project .. "/end.txt"))
    H.ok(changes.reject(rec, "run.sh"))
    if not H.is_win then
      H.eq(493, bit.band(uv.fs_stat(project .. "/run.sh").mode, 511))
    end
    H.eq({}, paths(rec))
  end)

  it("takes a binary file whole only", function()
    new_project({ ["blob.bin"] = "\0\1\2\n" })
    local rec = session()
    write(project .. "/blob.bin", "\0\1\3\n")
    local ok, why = changes.accept(rec, "blob.bin", { range = { side = "b", first = 1, last = 1 } })
    H.not_ok(ok)
    H.match(why, "binary", true)
    H.ok(changes.accept(rec, "blob.bin"))
    H.eq({}, paths(rec))
  end)

  -- git trusts size and time of an entry unless the index is no newer than the file ("racy"). The
  -- private index is a copy: with the time of the copy it would lose that doubt and miss the change
  it("sees a change of the same size made in the same second as the index was written", function()
    new_project({ ["a.txt"] = "one\n" })
    sh(project, "config", "core.trustctime", "false")
    local past = os.time() - 100
    assert(uv.fs_utime(project .. "/a.txt", past, past))
    sh(project, "update-index", "--really-refresh")
    assert(uv.fs_utime(project .. "/.git/index", past, past))
    local rec = session()
    write(project .. "/a.txt", "two\n")
    assert(uv.fs_utime(project .. "/a.txt", past, past))
    assert(uv.fs_utime(project .. "/.git/index", past, past))
    H.eq({ "M a.txt" }, paths(rec))
  end)

  it("refuses while a buffer of the file has unsaved changes", function()
    new_project({ ["a.txt"] = "1\n" })
    local rec = session()
    write(project .. "/a.txt", "2\n")
    vim.cmd.edit(vim.fn.fnameescape(project .. "/a.txt"))
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "typed, not saved" })
    local ok, why = changes.reject(rec, "a.txt")
    H.not_ok(ok)
    H.match(why, "unsaved changes", true)
    H.eq("2\n", read(project .. "/a.txt"))
    vim.cmd("bwipeout!")
    H.ok(changes.reject(rec, "a.txt"))
    H.eq("1\n", read(project .. "/a.txt"))
  end)

  it("compares the last turn with the state at its start", function()
    new_project({ ["a.txt"] = numbered(9) })
    local rec = session()
    write(project .. "/a.txt", numbered(9, { [2] = "turn one" }))
    -- what the status hooks do when the next turn starts (tested with a real agent in the run spec)
    local tree = git.snapshot(project)
    rec.turn = git.commit(project, tree, rec.initial, "end of turn one")
    write(project .. "/a.txt", numbered(9, { [2] = "turn one", [8] = "turn two" }))
    local turn = assert(sessions.pending(rec, "turn"))
    H.eq({ "a.txt", 1, 1 }, { turn[1].path, turn[1].add, turn[1].del }, "only turn two")
    H.ok(changes.reject(rec, "a.txt", { mode = "turn" }))
    H.eq(numbered(9, { [2] = "turn one" }), read(project .. "/a.txt"), "only turn two is rejected")
    H.eq({ "M a.txt" }, paths(rec), "turn one still waits for review")
  end)
end)

describe("your own edits in an in-place session", function()
  local function edit(path, fn)
    vim.cmd.edit(vim.fn.fnameescape(project .. "/" .. path))
    fn()
    vim.cmd("silent write")
    vim.cmd("bwipeout!")
    vim.wait(100) -- the baseline is brought up to date after the write
  end
  local function set_line(n, text)
    return function()
      vim.api.nvim_buf_set_lines(0, n - 1, n, false, { text })
    end
  end

  before_each(function()
    require("config.agent_sessions").setup()
  end)

  it("a line you save is not the agent's: it is not listed, and rejecting the file keeps it", function()
    new_project({ ["a.txt"] = numbered(20), ["b.txt"] = "b\n" })
    local rec = session()
    write(project .. "/a.txt", numbered(20, { [3] = "agent" }))
    edit("a.txt", set_line(15, "mine"))
    edit("b.txt", set_line(1, "my b"))
    H.eq({ "M a.txt" }, paths(rec), "b.txt is your change alone")
    local turn = assert(sessions.pending(rec, "turn"))
    H.eq({ "a.txt", 1, 1 }, { turn[1].path, turn[1].add, turn[1].del }, "not in the turn view either")
    rec = store.load(rec.id)
    H.ok(changes.reject(rec, "a.txt"))
    H.eq(numbered(20, { [15] = "mine" }), read(project .. "/a.txt"))
    H.eq("my b\n", read(project .. "/b.txt"))
    H.eq({}, paths(rec))
  end)

  it("a file you create or delete is yours too, an ignored one stays out", function()
    new_project({ ["a.txt"] = "a\n", [".gitignore"] = "*.log\n" })
    local rec = session()
    vim.cmd.edit(vim.fn.fnameescape(project .. "/mine/new.txt"))
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "mine" })
    vim.cmd("silent write ++p")
    vim.cmd("silent write " .. vim.fn.fnameescape(project .. "/x.log"))
    vim.cmd("bwipeout!")
    vim.wait(100)
    H.eq({}, paths(rec))
  end)

  it("a save by auto-save counts as yours", function()
    new_project({ ["a.txt"] = numbered(9) })
    local rec = session()
    vim.cmd.edit(vim.fn.fnameescape(project .. "/a.txt"))
    vim.api.nvim_buf_set_lines(0, 4, 5, false, { "typed" })
    local data = { saved_buffer = vim.api.nvim_get_current_buf() }
    vim.api.nvim_exec_autocmds("User", { pattern = "AutoSaveWritePre", data = data })
    vim.cmd("noautocmd silent write")
    vim.api.nvim_exec_autocmds("User", { pattern = "AutoSaveWritePost", data = data })
    vim.cmd("bwipeout!")
    vim.wait(100)
    H.eq({}, paths(rec))
  end)

  it("a line the agent changed stays for review when you change it again", function()
    new_project({ ["a.txt"] = numbered(9) })
    local rec = session()
    write(project .. "/a.txt", numbered(9, { [4] = "agent" }))
    edit("a.txt", set_line(4, "agent, corrected by me"))
    H.eq({ "M a.txt" }, paths(rec))
    rec = store.load(rec.id)
    H.ok(changes.reject(rec, "a.txt"))
    H.eq(numbered(9), read(project .. "/a.txt"))
  end)

  it("leaves a worktree session alone: an edit of its file is part of what you accept", function()
    new_project({ ["a.txt"] = numbered(9) })
    local rec = session({ worktree = true })
    vim.cmd.edit(vim.fn.fnameescape(rec.dir .. "/a.txt"))
    vim.api.nvim_buf_set_lines(0, 4, 5, false, { "fixed by me in the review" })
    vim.cmd("silent write")
    vim.cmd("bwipeout!")
    vim.wait(100)
    H.eq({ "M a.txt" }, paths(rec))
    sessions.delete(rec)
  end)
end)

describe("a worktree session", function()
  it("starts from your uncommitted state, outside the project, with the .worktreeinclude files", function()
    new_project({ ["a.txt"] = numbered(5), [".gitignore"] = ".env\n*.log\n", [".worktreeinclude"] = ".env\n" })
    write(project .. "/a.txt", numbered(5, { [1] = "uncommitted" }))
    write(project .. "/new.txt", "untracked\n")
    write(project .. "/.env", "KEY=1\n")
    write(project .. "/x.log", "log\n")
    local rec = session({ worktree = true })
    H.match(rec.dir, uv.fs_realpath(vim.g.xynovim_session_worktrees), true)
    H.eq(numbered(5, { [1] = "uncommitted" }), read(rec.dir .. "/a.txt"))
    H.eq("untracked\n", read(rec.dir .. "/new.txt"))
    H.eq("KEY=1\n", read(rec.dir .. "/.env"))
    H.eq(nil, uv.fs_stat(rec.dir .. "/x.log"), "an ignored file not named is left out")
    H.eq("", sh(rec.dir, "status", "--porcelain"), "the agent's git sees a clean tree")
    H.eq({}, paths(rec))
    -- (git prints "/" on every platform; the record spells the path as the file system does)
    H.has(vim.fs.normalize(sh(project, "worktree", "list")), vim.fs.normalize(rec.dir))
    H.ok(sessions.delete(rec))
    H.eq(nil, uv.fs_stat(rec.dir))
    H.no_match(sh(project, "worktree", "list"), rec.id, true)
    H.eq("", sh(project, "for-each-ref", "refs/xynovim/sessions/" .. rec.id))
    H.eq(nil, store.load(rec.id))
  end)

  it("accept applies to your tree, merged with your own edits; reject changes only the worktree", function()
    new_project({ ["a.txt"] = numbered(20), ["b.txt"] = "b\n" })
    local rec = session({ worktree = true })
    write(rec.dir .. "/a.txt", numbered(20, { [2] = "agent two", [18] = "agent eighteen" }))
    write(rec.dir .. "/b.txt", "agent b\n")
    write(rec.dir .. "/c/new.txt", "c\n")
    -- you go on working meanwhile
    write(project .. "/a.txt", numbered(20, { [10] = "mine ten" }))

    H.ok(changes.accept(rec, "a.txt", { range = { side = "b", first = 2, last = 2 } }))
    H.eq(numbered(20, { [2] = "agent two", [10] = "mine ten" }), read(project .. "/a.txt"))
    H.ok(changes.reject(rec, "b.txt"))
    H.eq("b\n", read(rec.dir .. "/b.txt"))
    H.eq("b\n", read(project .. "/b.txt"), "your file was never touched")
    local done, failed = require("xynovim.sessions.review").apply_all(rec)
    H.eq({ 2, {} }, { done, failed })
    H.eq(numbered(20, { [2] = "agent two", [10] = "mine ten", [18] = "agent eighteen" }), read(project .. "/a.txt"))
    H.eq("c\n", read(project .. "/c/new.txt"))
    H.eq({}, paths(rec))
    -- undo takes what was accepted at once out of your tree again, in one step
    H.eq("2 files", (changes.undo(rec)))
    H.eq({ "A c/new.txt", "M a.txt" }, paths(rec))
    H.eq(numbered(20, { [2] = "agent two", [10] = "mine ten" }), read(project .. "/a.txt"))
    H.eq(nil, uv.fs_stat(project .. "/c/new.txt"))
    sessions.delete(rec)
  end)

  it("does not overwrite a line you changed too: a conflict, with markers only when asked", function()
    new_project({ ["a.txt"] = numbered(3) })
    local rec = session({ worktree = true })
    write(rec.dir .. "/a.txt", numbered(3, { [2] = "agent" }))
    write(project .. "/a.txt", numbered(3, { [2] = "mine" }))
    local ok, why, marked = changes.accept(rec, "a.txt")
    H.eq({ false, "conflict" }, { ok, why })
    H.eq(numbered(3, { [2] = "mine" }), read(project .. "/a.txt"), "untouched")
    H.match(marked.content, "<<<<<<< your file", true)
    H.match(marked.content, ">>>>>>> agent", true)
    H.eq({ "M a.txt" }, paths(rec), "still pending")
    H.ok(changes.accept(rec, "a.txt", { markers = true }))
    H.eq(marked.content, read(project .. "/a.txt"))
    H.eq({}, paths(rec))
    sessions.delete(rec)
  end)
end)

describe("what an agent put into its directory", function()
  before_each(function()
    H.need_posix("symbolic links need privileges on Windows")
  end)

  it("a link is shown and accepted as a link: nothing it points to is read", function()
    new_project({ ["a.txt"] = "a\n" })
    local secret = H.tmpdir() .. "/secret"
    write(secret, "SECRET-BYTES\n")
    local rec = session({ worktree = true })
    assert(uv.fs_symlink(secret, rec.dir .. "/leak"))
    H.eq({ "A leak" }, paths(rec))
    H.eq(secret, git.work_state(rec.dir, "leak").content)
    H.ok(changes.accept(rec, "leak"))
    H.eq(secret, uv.fs_readlink(project .. "/leak"), "a link, like the one in the session")
    sessions.delete(rec)
  end)

  it("a directory replaced by a link does not let accept or reject write outside", function()
    new_project({ ["dir/a.txt"] = "a\n" })
    local outside = H.tmpdir()
    write(outside .. "/a.txt", "OUTSIDE\n")
    local rec = session()
    vim.fn.delete(project .. "/dir", "rf")
    assert(uv.fs_symlink(outside, project .. "/dir"))
    local ok, why = changes.reject(rec, "dir/a.txt")
    H.not_ok(ok)
    H.match(why, "is not a directory", true)
    H.eq("OUTSIDE\n", read(outside .. "/a.txt"))
    -- rejecting the link first brings the directory and the file back
    H.ok(changes.reject(rec, "dir"))
    H.ok(changes.reject(rec, "dir/a.txt"))
    H.eq("a\n", read(project .. "/dir/a.txt"))
    H.eq("directory", uv.fs_lstat(project .. "/dir").type)
    H.eq("OUTSIDE\n", read(outside .. "/a.txt"))
  end)

  it("a replace ref the agent wrote does not hide what it changed", function()
    new_project({ ["a.rs"] = "fn good() {}\n" })
    local rec = session()
    write(project .. "/a.rs", "fn evil() {}\n")
    sh(project, "commit", "-qam", "agent")
    sh(project, "replace", "-f", rec.base, "HEAD")
    H.eq({ "M a.rs" }, paths(rec))
  end)

  it("a nested .gitignore that ignores itself does not hide new files", function()
    new_project({ ["a.rs"] = "fn a() {}\n" })
    local rec = session()
    write(project .. "/tests/.gitignore", "*\n")
    write(project .. "/tests/smoke.rs", "fn main() {}\n")
    H.eq({ "A tests/.gitignore" }, paths(rec), "the ignore file shows, with what it says")
    H.ok(changes.reject(rec, "tests/.gitignore"))
    H.eq({ "A tests/smoke.rs" }, paths(rec), "rejecting it brings what it hid into view")
    H.ok(changes.reject(rec, "tests/smoke.rs"))
    H.eq({}, paths(rec))
    H.eq(nil, uv.fs_stat(project .. "/tests/smoke.rs"))
  end)

  it("an ignore file inside a directory the project ignores is not noise", function()
    new_project({ ["a.rs"] = "fn a() {}\n", [".gitignore"] = "target/\n" })
    local rec = session()
    write(project .. "/target/.gitignore", "*\n")
    write(project .. "/target/debug/x", "x\n")
    H.eq({}, paths(rec))
  end)

  it("paths that leave the repository are refused", function()
    for _, bad in ipairs({ "../x", "a/../../x", "/etc/passwd", ".git/config", "a/.GIT/hooks/x", "" }) do
      local p, why = git.safe_path("/tmp/root", bad)
      H.eq(nil, p, bad)
      H.ok(why, bad)
    end
  end)
end)

describe("records", function()
  it("are per session, newest first, and survive a reload", function()
    new_project({ ["a.txt"] = "a\n" })
    local one = session({ name = "one" })
    local two = session({ name = "two", prompt = "Fix the parser please now" })
    H.eq("two", two.name)
    local three = session({ prompt = "Fix the parser please now" })
    H.eq("fix-the-parser-please", three.name)
    H.match(one.claude_id, "^%x+%-%x+%-4%x+%-[89ab]%x+%-%x+$")
    local listed = vim.tbl_map(function(r)
      return r.name
    end, sessions.list(project))
    H.eq(3, #listed)
    H.eq("stopped", sessions.status(store.load(one.id)))
    H.ok(sessions.rename(two, "renamed\27[201~"))
    H.eq("renamed[201~", store.load(two.id).name)
  end)

  it("a record of a session another Neovim runs says so", function()
    new_project({ ["a.txt"] = "a\n" })
    local rec = session()
    rec.status, rec.nvim_pid = "working", uv.os_getppid()
    H.eq("elsewhere", sessions.status(rec))
    rec.nvim_pid = 2 ^ 22 - 3
    H.eq("stopped", sessions.status(rec))
  end)

  it("text for an agent keeps its lines and loses control characters", function()
    H.eq("a\nb\tc[201~d", sessions.sanitize("a\r\nb\tc\27[201~\0\7d"))
    H.eq("a\nb", sessions.sanitize("a\rb\194\155"))
  end)

  it("comments become one numbered message with the quoted lines", function()
    local msg = require("xynovim.sessions.review").format({
      { path = "b.rs", text = "whole file note" },
      { path = "a.rs", side = "b", first = 3, last = 4, quote = { "x", "y" }, text = "use ?\ninstead" },
      { path = "a.rs", side = "a", first = 1, last = 1, quote = { "old" }, text = "why removed" },
    })
    H.eq(
      table.concat({
        "Review comments on your changes. Please address each one:",
        "",
        "1. a.rs, line 1 of the version before your change",
        "   > old",
        "   why removed",
        "",
        "2. a.rs, lines 3-4",
        "   > x",
        "   > y",
        "   use ?",
        "   instead",
        "",
        "3. b.rs (the whole file)",
        "   whole file note",
      }, "\n"),
      msg
    )
  end)
end)
