-- xyno-os: linux (bubblewrap)
-- xyno-timeout: 400
-- Agent sessions with an agent running (lua/xynovim/sessions): each in its own sandbox and terminal, two at
-- once, one in its own git worktree; the status from claude's hooks; a message and the review comments
-- typed into it; resume, stop, delete; and the review in diffview with its keys. The agent is a
-- deterministic stand-in (tests/fixtures/fake-agent.py), no model is called.
local H = require("xynotest.helpers")
local uv = vim.uv

local python = uv.fs_stat("/usr/bin/python3") and "/usr/bin/python3" or vim.fn.exepath("python3")
if python == "" then
  H.skip_file("python3 is needed for the stand-in agent")
end

-- A $HOME of its own, set before anything reads it (the sandbox module fixes it at load time). Not under
-- /tmp: the sandbox has its own /tmp.
local real_home = uv.os_homedir()
vim.fn.mkdir(real_home .. "/.cache", "p")
local home = uv.fs_realpath(assert(uv.fs_mkdtemp(real_home .. "/.cache/xynovim-sessions-spec-XXXXXX")))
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
write(home .. "/.ssh/id_rsa", "SSH-SECRET-BYTES\n")
local script = assert(read(H.repo .. "/tests/fixtures/fake-agent.py"))
write(home .. "/.local/bin/claude", "#!" .. python .. "\n" .. script)
uv.fs_chmod(home .. "/.local/bin/claude", tonumber("755", 8))
vim.env.HOME = home
vim.env.CLAUDE_CONFIG_DIR = nil
vim.env.XDG_DATA_HOME_FOR_SPEC = nil
vim.env.PATH = home .. "/.local/bin:" .. vim.env.PATH
vim.env.GITHUB_TOKEN = "ghp_not-for-the-agent"
vim.g.xynovim_99_sandbox = nil
vim.g.xynovim_99_allow_unsandboxed = nil
vim.g.xynovim_session_worktrees = home .. "/worktrees"
vim.o.columns, vim.o.lines = 160, 45

vim.api.nvim_create_autocmd("VimLeavePre", {
  callback = function()
    vim.fn.delete(home, "rf")
  end,
})

local sessions, review, panel, git, changes

local function sh(dir, ...)
  local r = vim.system({ "git", "-C", dir, ... }, { text = true }):wait(30000)
  assert(r.code == 0, "git " .. table.concat({ ... }, " ") .. ": " .. (r.stderr or ""))
  return r.stdout
end

local function numbered(n, changed)
  local out = {}
  for i = 1, n do
    out[i] = (changed and changed[i]) or ("line %d"):format(i)
  end
  return table.concat(out, "\n") .. "\n"
end

local project, nth
local function new_project()
  nth = (nth or 0) + 1
  project = home .. "/work/project" .. nth
  write(project .. "/a.txt", numbered(20))
  write(project .. "/sub/b.txt", "b\n")
  sh(project, "init", "-q")
  sh(project, "config", "user.email", "t@example.com")
  sh(project, "config", "user.name", "t")
  write(project .. "/.git/info/exclude", ".fake-agent/\n")
  sh(project, "add", "-A")
  sh(project, "commit", "-qm", "init")
end

local function json(path)
  local t = read(path)
  local ok, v = pcall(vim.json.decode, t or "")
  return ok and v or nil
end

local function wait_json(path, what)
  return H.wait_for(function()
    return json(path)
  end, 40000, what .. ": " .. vim.inspect(vim.fn.execute("messages")))
end

local function box(rec)
  return rec.dir .. "/.fake-agent"
end

local function run_of(rec, n)
  return wait_json(("%s/run-%d.json"):format(box(rec), n or 1), "the agent of " .. rec.name .. " to start")
end

local function inbox(rec, n)
  return wait_json(("%s/inbox-%d.json"):format(box(rec), n), "a message in " .. rec.name).text
end

local seq = 0
local function ask(rec, cmd)
  seq = seq + 1
  write(("%s/cmd-%d.tmp"):format(box(rec), seq), vim.json.encode(cmd))
  assert(uv.fs_rename(("%s/cmd-%d.tmp"):format(box(rec), seq), ("%s/cmd-%d.json"):format(box(rec), seq)))
  return wait_json(("%s/out-%d.json"):format(box(rec), seq), "an answer to " .. vim.inspect(cmd))
end

local function status_is(rec, want)
  H.wait_for(function()
    return sessions.status(rec) == want
  end, 30000, rec.name .. " to be " .. want .. ", is " .. sessions.status(rec) .. ": " .. H.messages())
end

local function start(opts)
  local started
  local rec = sessions.new(vim.tbl_extend("force", {
    root = project,
    cb = function(ok)
      started = ok
    end,
  }, opts or {}))
  H.ok(rec, H.messages())
  H.wait_for(function()
    return started ~= nil
  end, 60000, "the launch: " .. H.messages())
  H.eq(true, started, H.messages())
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

local patched = {}
local function patch(tbl, key, value)
  patched[#patched + 1] = { tbl, key, rawget(tbl, key) }
  rawset(tbl, key, value)
end

local notes
before_each(function()
  H.need_sandbox()
  require("lazy").load({ plugins = { "auto-save.nvim", "diffview.nvim" } })
  require("auto-save").on()
  H.settle_notify()
  notes = H.capture_notify()
  sessions = require("xynovim.sessions")
  review = require("xynovim.sessions.review")
  panel = require("xynovim.sessions.panel")
  git = require("xynovim.sessions.git")
  changes = require("xynovim.sessions.changes")
  require("config.agent_sessions").setup()
  vim.cmd("silent! %bwipeout!")
  new_project()
  vim.cmd.cd(vim.fn.fnameescape(project))
end)

after_each(function()
  if not sessions then
    return
  end
  panel.close()
  review.close()
  for _, rec in ipairs(sessions.list()) do
    pcall(sessions.delete, rec)
  end
  for i = #patched, 1, -1 do
    rawset(patched[i][1], patched[i][2], patched[i][3])
  end
  patched = {}
  notes.restore()
  vim.cmd("silent! tabonly")
  vim.cmd("silent! only")
end)

local function noted(text)
  for _, n in ipairs(notes.list) do
    if tostring(n.msg):find(text, 1, true) then
      return true
    end
  end
  return false
end

describe("a session in your tree", function()
  it("runs sandboxed with auto-save paused, reports its state through the hooks and ends cleanly", function()
    local rec = start({ prompt = "Fix the parser" })
    local run = run_of(rec)
    H.eq("bwrap", run.pid1)
    H.match(run.secret, "^ERR", false, "$HOME is not readable")
    H.eq(nil, run.env.GITHUB_TOKEN ~= vim.NIL and run.env.GITHUB_TOKEN or nil)
    H.eq({ "--session-id", rec.claude_id, "--settings" }, vim.list_slice(run.argv, 1, 3))
    H.eq("Fix the parser", run.prompt)
    H.eq(0, run.git_status.code, "git works inside: " .. run.git_status.err)
    H.eq(false, require("auto-save").enabled(), "auto-save is paused while it works in your tree")
    status_is(rec, "working") -- the UserPromptSubmit hook, run inside the sandbox

    ask(rec, { ["do"] = "write", files = { ["a.txt"] = numbered(20, { [3] = "agent" }) } })
    H.eq({ "M a.txt" }, paths(rec), "the sandbox's placeholders are not listed")
    H.eq(sessions.running(rec.id).buf, vim.api.nvim_get_current_buf(), "the launch opens its terminal")
    vim.cmd.stopinsert()
    vim.cmd("wincmd p") -- away from it: now it has to say so
    ask(rec, { ["do"] = "hook", event = "Stop" })
    status_is(rec, "idle")
    H.ok(noted("done, ready for review"), vim.inspect(notes.list))
    ask(rec, { ["do"] = "hook", event = "PermissionRequest" })
    status_is(rec, "waiting")
    ask(rec, { ["do"] = "hook", event = "Notification", subject = "idle_prompt" })
    status_is(rec, "idle")

    ask(rec, { ["do"] = "exit", code = 0 })
    status_is(rec, "exited")
    H.eq(true, require("auto-save").enabled(), "auto-save is on again")
    H.eq(nil, uv.fs_stat(project .. "/.envrc"), "the guard placeholders are gone")
    H.eq(nil, sessions.running(rec.id))
  end)

  it("looks at workspace trust while it works in your tree, not only when a turn ends", function()
    local trust = require("config.workspace_trust")
    local recheck, calls = trust.recheck, 0
    trust.recheck = function()
      calls = calls + 1
    end
    vim.g.xynovim_trust_poll_ms = 100
    local rec = start({ prompt = "go" })
    status_is(rec, "working")
    H.wait_for(function()
      return calls >= 2
    end, 5000, "trust to be looked at while the agent works")
    ask(rec, { ["do"] = "exit", code = 0 })
    status_is(rec, "exited")
    trust.recheck = recheck
    vim.g.xynovim_trust_poll_ms = nil
  end)

  it("what changed after it ended is not the agent's: a reject keeps it", function()
    local rec = start({ prompt = "go" })
    run_of(rec)
    ask(rec, { ["do"] = "write", files = { ["a.txt"] = numbered(20, { [3] = "agent" }) } })
    sessions.stop(rec)
    status_is(rec, "stopped")
    -- another editor, or git: no write of this Neovim
    write(project .. "/a.txt", numbered(20, { [3] = "agent", [15] = "mine, later" }))
    write(project .. "/later.txt", "mine\n")
    rec = sessions.get(rec.id)
    H.eq({ "M a.txt" }, paths(rec))
    H.ok(changes.reject(rec, "a.txt"))
    H.eq(numbered(20, { [15] = "mine, later" }), read(project .. "/a.txt"))
    H.eq("mine\n", read(project .. "/later.txt"))
    -- and the same when it is resumed: the next turn starts from your state
    write(project .. "/later.txt", "mine, again\n")
    sessions.send(rec, "carry on")
    run_of(rec, 2)
    H.eq({}, paths(sessions.get(rec.id)))
  end)

  it("says in the statusline when a session waits for you", function()
    H.eq("", sessions.statusline())
    local rec = start({ prompt = "go" })
    run_of(rec)
    status_is(rec, "working")
    H.eq("agent working", sessions.statusline())
    ask(rec, { ["do"] = "hook", event = "PermissionRequest" })
    status_is(rec, "waiting")
    H.eq("agent needs you", sessions.statusline())
    require("lazy").load({ plugins = { "lualine.nvim" } })
    local shown
    for _, c in ipairs(require("lualine").get_config().sections.lualine_x) do
      if type(c) == "table" and type(c[1]) == "function" and c.cond and c.cond() and c[1]() == "agent needs you" then
        shown = c
      end
    end
    H.ok(shown, "lualine has the component")
    sessions.stop(rec)
    status_is(rec, "stopped")
    H.eq("", sessions.statusline())
  end)

  it("resumes an agent of your own, without hooks, with its resume arguments", function()
    vim.g.xynovim_agents = {
      plain = { cmd = { "claude" }, new = { "--session-id", "{id}" }, resume = { "--resume", "{id}" } },
    }
    local rec = start({ agent = "plain" })
    run_of(rec)
    H.wait_for(function()
      return sessions.get(rec.id).conversed
    end, 10000, "its output counts as work")
    sessions.stop(rec)
    status_is(rec, "stopped")
    sessions.launch(sessions.get(rec.id), { resume = true })
    H.eq(true, run_of(rec, 2).resume)
    vim.g.xynovim_agents = nil
  end)

  it("is refused where no sandbox is: nothing is started", function()
    local sandbox = require("xyno_sandbox")
    patch(sandbox, "status", function()
      return { mode = "refused", reason = "no bwrap here" }
    end)
    local rec = sessions.new({ root = project, prompt = "x" })
    H.ok(rec)
    vim.wait(1000, function()
      return uv.fs_stat(box(rec)) ~= nil
    end)
    H.eq(nil, uv.fs_stat(box(rec)), "an agent ran")
    H.ok(noted("not started: no bwrap here"), vim.inspect(notes.list))
    H.eq(true, require("auto-save").enabled())
  end)
end)

describe("a session in its own worktree", function()
  it("works beside another one; your tree and your auto-save are left alone", function()
    local here = start({ name = "here" })
    run_of(here)
    local wt = start({ name = "apart", worktree = true, prompt = "Try another way" })
    local run = run_of(wt)
    H.eq(uv.fs_realpath(wt.dir), run.cwd)
    H.eq("bwrap", run.pid1)
    H.eq(0, run.git_status.code, "git works in the linked worktree: " .. run.git_status.err)
    H.eq("xynovim: agent session base\n", run.git_log.out)
    H.match(ask(wt, { ["do"] = "read", path = project .. "/a.txt" }).text, "^ERR", false, "your tree is not visible")

    ask(wt, { ["do"] = "write", files = { ["a.txt"] = numbered(20, { [2] = "two", [15] = "fifteen" }) } })
    ask(wt, { ["do"] = "write", files = { ["new.txt"] = "new\n" } })
    H.eq({ "A new.txt", "M a.txt" }, paths(wt))
    H.eq({}, paths(here))
    H.eq(numbered(20), read(project .. "/a.txt"))
    H.ok(sessions.running(here.id) and sessions.running(wt.id), "both run")

    sessions.stop(here)
    status_is(here, "stopped")
    H.eq(true, require("auto-save").enabled(), "only the session in your tree had paused it")
    H.ok(sessions.running(wt.id))
    H.ok(sessions.delete(wt))
    H.eq(nil, uv.fs_stat(wt.dir))
    H.eq(numbered(20), read(project .. "/a.txt"), "your tree never changed")
  end)

  it("gets messages typed in, asks before answering a question, and resumes with its conversation", function()
    local rec = start({ worktree = true, prompt = "first task" })
    run_of(rec)
    status_is(rec, "working")
    local sent
    sessions.send(rec, "please also\nrename it\27[201~\r/clear", function(ok)
      sent = ok
    end)
    H.eq("please also\nrename it[201~\n/clear", inbox(rec, 1), "one message, no control characters")
    H.wait_for(function()
      return sent ~= nil
    end, 10000, "sent")

    ask(rec, { ["do"] = "hook", event = "PermissionRequest" })
    status_is(rec, "waiting")
    local asked
    patch(vim.ui, "select", function(_, opts, cb)
      asked = opts.prompt
      cb("Cancel")
    end)
    sessions.send(rec, "do not send me", function(ok)
      sent = ok
    end)
    H.match(asked, "waiting for an answer", true)
    H.eq(false, sent)
    vim.wait(600)
    H.eq(nil, uv.fs_stat(box(rec) .. "/inbox-2.json"), "Enter would have answered the dialog")
    ask(rec, { ["do"] = "hook", event = "PostToolUse", subject = "Bash" })
    status_is(rec, "working")

    sessions.stop(rec)
    status_is(rec, "stopped")
    sessions.send(rec, "carry on")
    local run = run_of(rec, 2)
    H.eq(true, run.resume)
    H.eq(rec.claude_id, run.session)
    H.eq({ "first task", "please also\nrename it[201~\n/clear" }, run.history, "the transcript persisted")
    H.eq("carry on", run.prompt)
  end)
end)

describe("before the agent is ready", function()
  -- claude asks whether it may trust a folder before any hook runs, with "No, exit" preselected: a
  -- message typed then would end it (seen with claude 2.1.346)
  it("a message waits until the agent says it is ready, then goes in", function()
    local rec = assert(sessions.create({ root = project, worktree = true }))
    write(box(rec) .. "/trust-gate", "")
    local started
    sessions.launch(rec, {
      cb = function(ok)
        started = ok
      end,
    })
    H.wait_for(function()
      return started
    end, 60000, H.messages())
    local r = sessions.running(rec.id)
    H.wait_for(function()
      return table.concat(vim.api.nvim_buf_get_lines(r.buf, 0, -1, false), "\n"):find("trust this folder", 1, true)
    end, 30000, "the question")
    local sent
    sessions.send(rec, "hello", function(ok)
      sent = ok
    end)
    vim.wait(800)
    H.eq(nil, sent)
    H.eq(nil, uv.fs_stat(box(rec) .. "/refused-1.json"), "nothing was typed into the question")
    H.ok(noted("sent once it is ready"), vim.inspect(notes.list))
    vim.api.nvim_chan_send(r.chan, "y\r") -- you answer it in the terminal
    H.eq("hello", inbox(rec, 1))
    H.wait_for(function()
      return sent
    end, 10000, "sent")
  end)
end)

describe("reviewing in diffview", function()
  local function right(view)
    return view.cur_layout and view.cur_layout.b and view.cur_layout.b.file
  end
  local function open_review(rec, path, mode)
    local view = review.open(rec, mode)
    H.ok(view, H.messages())
    H.wait_for(function()
      local f = right(view)
      return view.cur_entry
        and view.cur_entry.path == path
        and f
        and f.bufnr
        and vim.api.nvim_buf_is_loaded(f.bufnr)
        and vim.fn.bufwinid(f.bufnr) ~= -1
    end, 30000, "the diff of " .. path .. ": " .. H.messages())
    vim.wait(300)
    return view
  end
  local function in_right(view, line)
    local win = vim.fn.bufwinid(right(view).bufnr)
    vim.api.nvim_set_current_win(win)
    vim.api.nvim_win_set_cursor(win, { line, 0 })
  end
  local function left_text(view)
    return table.concat(vim.api.nvim_buf_get_lines(view.cur_layout.a.file.bufnr, 0, -1, false), "\n") .. "\n"
  end

  it("accepts and rejects the change under the cursor, comments on lines and sends the comments", function()
    local rec = start({ worktree = true })
    run_of(rec)
    ask(rec, { ["do"] = "write", files = { ["a.txt"] = numbered(20, { [2] = "two", [15] = "fifteen" }) } })
    ask(rec, { ["do"] = "hook", event = "Stop" })
    status_is(rec, "idle")
    rec = sessions.get(rec.id)
    local view = open_review(rec, "a.txt")
    H.eq(numbered(20), left_text(view), "the left side is the baseline")

    in_right(view, 15)
    H.feed("\\a")
    H.eq(numbered(20, { [15] = "fifteen" }), read(project .. "/a.txt"), "only that change is applied to your tree")
    H.eq(numbered(20, { [15] = "fifteen" }), left_text(view), "the left side shows the new baseline")
    in_right(view, 2)
    H.feed("\\x")
    H.wait_for(function()
      return vim.api.nvim_buf_get_lines(right(view).bufnr, 1, 2, false)[1] == "line 2"
    end, 10000, "the right side reloads")
    H.eq(numbered(20, { [15] = "fifteen" }), read(rec.dir .. "/a.txt"))
    H.feed("\\u")
    H.eq(numbered(20, { [2] = "two", [15] = "fifteen" }), read(rec.dir .. "/a.txt"), "undone")

    -- a comment on the line, written in the small editor
    H.wait_for(function()
      return vim.api.nvim_buf_get_lines(right(view).bufnr, 1, 2, false)[1] == "two"
    end, 10000)
    in_right(view, 2)
    H.feed("\\c")
    H.feed("iuse a word here<Esc><CR>")
    local saved = sessions.get(rec.id).comments
    H.eq(1, #saved, H.messages())
    H.eq({ "a.txt", "b", 2, 2, { "two" } }, {
      saved[1].path,
      saved[1].side,
      saved[1].first,
      saved[1].last,
      saved[1].quote,
    })
    local marks = vim.api.nvim_buf_get_extmarks(
      right(view).bufnr,
      vim.api.nvim_get_namespaces().xynovim_review_comments,
      0,
      -1,
      { details = true }
    )
    H.ok(#marks >= 2, "the comment is shown next to the line: " .. vim.inspect(marks))
    in_right(view, 2)
    H.feed("\\s")
    H.eq(
      "Review comments on your changes. Please address each one:\n\n1. a.txt, line 2\n   > two\n   use a word here",
      inbox(rec, 1)
    )
    H.wait_for(function()
      return #sessions.get(rec.id).comments == 0
    end, 10000, "the sent comments are cleared")
  end)

  it("uses diffview's stage and restore keys for accept and reject, never the git index", function()
    local rec = start({})
    run_of(rec)
    ask(rec, { ["do"] = "write", files = { ["a.txt"] = numbered(20, { [1] = "one" }), ["sub/b.txt"] = "agent\n" } })
    local index = sh(project, "ls-files", "--stage")
    local view = open_review(rec, "a.txt")
    view.panel:focus()
    local function on(path)
      for line = 1, vim.api.nvim_buf_line_count(view.panel.bufid) do
        vim.api.nvim_win_set_cursor(0, { line, 0 })
        local item = view.panel:get_item_at_cursor()
        if item and item.path == path then
          return
        end
      end
      error("not in the file list: " .. path)
    end
    on("sub/b.txt")
    H.feed("X") -- diffview: restore_entry
    H.eq("b\n", read(project .. "/sub/b.txt"), "rejected")
    on("a.txt")
    H.feed("-") -- diffview: toggle_stage_entry
    H.eq(index, sh(project, "ls-files", "--stage"), "nothing was staged")
    H.eq({}, paths(sessions.get(rec.id)), "accepted")
    H.ok(noted("every change is reviewed"), vim.inspect(notes.list))
    -- nothing is left to show: undo still works, from the empty diff windows too
    H.wait_for(function()
      return view.nulled
    end, 10000, "the empty view")
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(view.tabpage)) do
      if vim.api.nvim_win_get_buf(win) ~= view.panel.bufid then
        vim.api.nvim_set_current_win(win)
        break
      end
    end
    H.feed("\\u")
    H.eq({ "M a.txt" }, paths(sessions.get(rec.id)), "undone")
    H.wait_for(function()
      return view.cur_entry and view.cur_entry.path == "a.txt" and not view.nulled
    end, 10000, "the file is shown again")
  end)

  it("rejects everything after asking, and one undo brings it back", function()
    local rec = start({})
    run_of(rec)
    ask(rec, { ["do"] = "write", files = { ["a.txt"] = numbered(20, { [1] = "one" }), ["new.txt"] = "agent\n" } })
    local view = open_review(rec, "a.txt")
    local answer, asked = "Cancel", nil
    patch(vim.ui, "select", function(_, opts, cb)
      asked = opts.prompt
      cb(answer)
    end)
    in_right(view, 1)
    H.feed("\\R")
    H.match(asked, "Reject the changes in all 2 files", true)
    H.eq({ "A new.txt", "M a.txt" }, paths(sessions.get(rec.id)), "cancelled")
    answer = "Reject all"
    H.feed("\\R")
    H.eq(numbered(20), read(project .. "/a.txt"))
    H.eq(nil, uv.fs_stat(project .. "/new.txt"))
    H.wait_for(function()
      return view.nulled
    end, 10000, "the empty view")
    view.panel:focus()
    H.feed("\\u")
    H.eq({ "A new.txt", "M a.txt" }, paths(sessions.get(rec.id)), "undone in one step")
  end)

  it("shows the last turn alone", function()
    local rec = start({ worktree = true, prompt = "turn one" })
    run_of(rec)
    status_is(rec, "working")
    ask(rec, { ["do"] = "write", files = { ["a.txt"] = numbered(20, { [2] = "one" }) } })
    ask(rec, { ["do"] = "hook", event = "Stop" })
    status_is(rec, "idle")
    sessions.send(rec, "turn two")
    inbox(rec, 1)
    status_is(rec, "working")
    ask(rec, { ["do"] = "write", files = { ["a.txt"] = numbered(20, { [2] = "one", [18] = "two" }) } })
    ask(rec, { ["do"] = "hook", event = "Stop" })
    status_is(rec, "idle")
    rec = sessions.get(rec.id)
    local view = open_review(rec, "a.txt", "turn")
    H.eq(numbered(20, { [2] = "one" }), left_text(view))
    local turn = assert(sessions.pending(rec, "turn"))
    H.eq({ 1, 1 }, { turn[1].add, turn[1].del })
    H.eq({ "M a.txt" }, paths(rec))
  end)
end)

describe("the sessions panel", function()
  it("lists each session with its state and changes, and acts on the one under the cursor", function()
    local one = start({ name = "first-one" })
    run_of(one)
    local two = start({ name = "second-one", worktree = true, prompt = "p" })
    run_of(two)
    ask(two, { ["do"] = "write", files = { ["a.txt"] = numbered(20, { [1] = "x" }) } })
    ask(two, { ["do"] = "hook", event = "PermissionRequest" })
    status_is(two, "waiting")
    status_is(one, "idle")

    vim.cmd("AgentSessions")
    local state = panel.state()
    H.ok(state and vim.api.nvim_win_is_valid(state.win))
    local function lines()
      return table.concat(vim.api.nvim_buf_get_lines(state.buf, 0, -1, false), "\n")
    end
    H.match(lines(), "needs you%s+second%-one%s+worktree%s+1 file %+1 %-1")
    H.match(lines(), "idle%s+first%-one%s+this tree%s+no changes")
    local function on(name)
      for i, l in ipairs(vim.api.nvim_buf_get_lines(state.buf, 0, -1, false)) do
        if l:find(name, 1, true) then
          vim.api.nvim_win_set_cursor(state.win, { i, 0 })
          return
        end
      end
      error("not listed: " .. name)
    end
    on("first-one")
    H.feed("s")
    status_is(one, "stopped")
    H.wait_for(function()
      return lines():find("stopped%s+first%-one") ~= nil
    end, 10000, "the panel updates: " .. lines())
    on("second-one")
    H.feed("<CR>")
    H.eq(sessions.running(two.id).buf, vim.api.nvim_get_current_buf(), "its terminal is opened")
    H.eq(nil, panel.state())
    vim.cmd.stopinsert()

    vim.cmd("AgentSessions")
    state = panel.state()
    on("first-one")
    H.feed("<CR>") -- resume: the conversation was never used, so it starts anew under the same id
    local run = run_of(one, 2)
    H.eq(one.claude_id, run.session)

    vim.cmd("AgentSessions")
    state = panel.state()
    on("second-one")
    patch(vim.ui, "select", function(items, opts, cb)
      H.match(opts.prompt, "1 file not accepted would be lost", true)
      cb(items[2])
    end)
    H.feed("D")
    H.wait_for(function()
      return uv.fs_stat(two.dir) == nil
    end, 10000, "the worktree is removed")
    H.wait_for(function()
      return not lines():find("second%-one")
    end, 10000)
  end)
end)
