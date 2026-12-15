-- Agent sessions: several coding agents at once, each in its own terminal and its own sandbox,
-- optionally in its own git worktree; their changes are reviewed in diffview (review.lua) and picked
-- from the sessions panel (panel.lua).
--
-- A session starts the way the claude terminal does (config/claude_sandbox.lua): through
-- xyno-sandbox.nvim after its policy preview, not at all where no sandbox exists (the same two
-- opt-outs), after a checkpoint of the worktree, with auto-save paused while an agent works in your
-- own tree. A worktree session works in its own directory, so your auto-save keeps running.
local git = require("xynovim.sessions.git")
local store = require("xynovim.sessions.store")
local agents = require("xynovim.sessions.agents")
local changes = require("xynovim.sessions.changes")

local M = {}

local uv = vim.uv
local running = {} -- id -> { rec, chan, buf, handle, release, unregister, status_file, offset, ... }
local launching = {} -- id -> true
local timer
local term_win
local focused = true
-- an agent with hooks that reported nothing for this long is not expected to any more (hooks switched
-- off by a managed setting): a message is then sent only when you say so
M.ready_timeout_ms = 30000

local function notify(msg, level)
  vim.notify("Agent: " .. msg, level or vim.log.levels.INFO)
end
M.notify = notify

local function changed()
  vim.api.nvim_exec_autocmds("User", { pattern = "XynovimSessionsChanged", modeline = false })
end

local spelled = require("xynovim.sessions.paths")
M.worktree_base = spelled.worktree_base

--- The repository (or directory) a command acts on: of the current file, else of the working directory.
function M.here()
  local name = vim.bo.buftype == "" and vim.api.nvim_buf_get_name(0) or ""
  local dir = name ~= "" and not name:match("^%a[%w+.-]*://") and vim.fs.dirname(name) or vim.fn.getcwd()
  if not uv.fs_stat(dir) then
    dir = vim.fn.getcwd()
  end
  local root = git.root(dir)
  if root then
    -- a file of a session's worktree: the commands mean the project it belongs to
    for _, rec in ipairs(store.list()) do
      if rec.worktree and rec.dir == root then
        return rec.root, true
      end
    end
    return root, true
  end
  return uv.fs_realpath(vim.fn.getcwd()) or vim.fn.getcwd(), false
end

-- ------------------------------------------------------------------ status

local RUNNING = { starting = true, idle = true, working = true, waiting = true }

local function pid_alive(pid)
  return type(pid) == "number" and pid > 0 and uv.kill(pid, 0) == 0
end

--- "starting" | "working" | "waiting" (for your answer) | "idle" (turn over) | "elsewhere" (run by
--- another Neovim) | "stopped" | "exited".
function M.status(rec)
  local r = running[rec.id]
  if r then
    return r.rec.status
  end
  if RUNNING[rec.status] then
    if rec.nvim_pid ~= uv.os_getpid() and pid_alive(rec.nvim_pid) then
      return "elsewhere"
    end
    return "stopped"
  end
  return rec.status or "stopped"
end

function M.running(id)
  return running[id]
end

--- The record, the live one while the session runs here.
function M.get(id)
  changes.settle()
  return running[id] and running[id].rec or store.load(id)
end

function M.list(root)
  changes.settle()
  local out = {}
  for _, rec in ipairs(store.list(root)) do
    out[#out + 1] = running[rec.id] and running[rec.id].rec or rec
  end
  return out
end

local function term_focused(r)
  return focused and r.buf and vim.api.nvim_get_current_buf() == r.buf
end

local function announce(r, msg, level)
  if term_focused(r) then
    return
  end
  notify(("%s: %s"):format(r.rec.name, msg), level)
  if not focused then
    pcall(vim.api.nvim_ui_send, "\27]9;xynovim agent " .. r.rec.name:gsub("%c", "") .. ": " .. msg .. "\7")
  end
end

local function snapshot_commit(rec, label)
  if not rec.base or not uv.fs_stat(rec.dir) then
    return nil
  end
  local tree = git.snapshot(rec.dir)
  return tree and git.commit(rec.dir, tree, rec.initial, label)
end

--- The next turn starts from `commit`: what "last turn" compares with.
local function start_turn(rec, commit)
  if commit and git.set_ref(rec.dir, changes.ref(rec, "turn"), commit) then
    rec.turn = commit
  end
end

-- ------------------------------------------------------------------ your own edits
-- What you write is not the agent's work: it goes into the baseline, so the review does not list it and
-- "reject" does not take it back. That is certain in two cases: a write of this Neovim (:w and
-- auto-save), and what changed while the agent of the session was not running (its sandbox ends with
-- it). In your own tree only: an edit in a session's worktree is part of what you accept into your tree.

local writing = {} -- path being written -> the sessions concerned, with the content before

local function in_place(rec)
  return rec.base ~= nil and not rec.worktree
end

function M.before_write(path)
  -- the directory, not the file: a link that is the last part stays a link (git.work_state)
  local real = spelled.resolved(vim.fs.dirname(path)) .. "/" .. vim.fs.basename(path)
  local list
  for _, stored in ipairs(store.list()) do
    local rec = running[stored.id] and running[stored.id].rec or stored
    -- a session that has ended takes it in when it is next looked at (M.absorb): nothing to do now
    local now = running[rec.id] or not rec.final
    local rel = now and in_place(rec) and M.status(rec) ~= "elsewhere" and spelled.below(real, rec.dir)
    if rel then
      local state = git.work_state(rec.dir, rel)
      if state ~= nil then
        list = list or {}
        list[#list + 1] = { id = rec.id, dir = rec.dir, rel = rel, before = state }
      end
    end
  end
  writing[path] = list
end

function M.after_write(path)
  local list = writing[path]
  writing[path] = nil
  for _, w in ipairs(list or {}) do
    local state = git.work_state(w.dir, w.rel)
    if state ~= nil and not git.same(state, w.before) then
      changes.later(function()
        local rec = running[w.id] and running[w.id].rec or store.load(w.id)
        if rec then
          assert(changes.yours(rec, w.rel, w.before, state))
        end
      end)
    end
  end
end

--- What changed in your tree since the agent of `rec` ended is not its work. Returns the tree of the
--- files as they are when it had to read them.
function M.absorb(rec)
  if not (in_place(rec) and rec.final) or running[rec.id] or launching[rec.id] or M.status(rec) == "elsewhere" then
    return
  end
  changes.settle(rec)
  local tree = uv.fs_stat(rec.dir) and git.snapshot(rec.dir)
  local files = tree and git.changes(rec.dir, rec.final, tree)
  if not files or #files == 0 then
    return tree
  end
  local was = rec.final
  rec.final = git.commit(rec.dir, tree, rec.initial, "xynovim: since the session ended")
  for _, f in ipairs(files) do
    local before, after = git.tree_state(rec.dir, was, f.path), git.tree_state(rec.dir, tree, f.path)
    if not f.gitlink and before ~= nil and after ~= nil then
      changes.yours(rec, f.path, before, after)
    end
  end
  rec.last_idle = rec.final -- the next turn starts from your tree as it is now
  store.save(rec)
  return tree
end

--- The agent is gone: the tree as it left it. Only a sandbox guarantees that nothing of it still runs.
local function last_state(r)
  local rec = r.rec
  local commit = snapshot_commit(rec, "xynovim: end of a session")
  rec.last_idle = commit or rec.last_idle
  rec.final = r.boxed and commit or nil
end

local last_trust = 0

local function recheck(rec)
  pcall(vim.cmd, "silent! checktime")
  -- an agent in your own tree may have rewritten what rust-analyzer runs (Cargo.toml, build.rs):
  -- a trusted workspace is asked about again before it does (config/workspace_trust.lua)
  if not rec.worktree then
    local ok, trust = pcall(require, "config.workspace_trust")
    if ok then
      pcall(trust.recheck)
    end
  end
end

local set_status -- (M.send, defined below, is used by it)

function set_status(r, status)
  local rec, prev = r.rec, r.rec.status
  if prev == status then
    return
  end
  rec.status = status
  if status == "working" then
    rec.conversed = true
    if prev == "idle" then
      start_turn(rec, rec.last_idle)
    end
  elseif status == "idle" and (prev == "working" or prev == "waiting") then
    rec.last_idle = snapshot_commit(rec, "xynovim: end of a turn") or rec.last_idle
    recheck(rec)
    announce(r, "done, ready for review")
  elseif status == "waiting" then
    announce(r, "waiting for your answer", vim.log.levels.WARN)
  end
  store.save(rec)
  changed()
  if prev == "starting" and r.queue then
    local queue = r.queue
    r.queue = nil
    local texts = vim.tbl_map(function(q)
      return q.text
    end, queue)
    M.send(rec, table.concat(texts, "\n\n"), function(sent)
      for _, q in ipairs(queue) do
        q.cb(sent)
      end
    end)
  end
end

local WORDS = { idle = true, working = true, waiting = true }

--- What the hooks appended since the last look. The file is the agent's to write: only a plain file
--- is read, bounded, and only the three words count.
local function read_status(r)
  local st = uv.fs_lstat(r.status_file)
  if not st or st.type ~= "file" then
    return
  end
  local nonblock = uv.constants.O_NONBLOCK
  local fd = uv.fs_open(r.status_file, nonblock and bit.bor(uv.constants.O_RDONLY, nonblock) or "r", 0)
  if not fd then
    return
  end
  local fst = uv.fs_fstat(fd)
  if fst and fst.type == "file" then
    if fst.size < r.offset then
      r.offset = 0
    end
    local data = fst.size > r.offset and uv.fs_read(fd, math.min(fst.size - r.offset, 65536), r.offset)
    local whole = data and data:match("^.*\n")
    if whole then
      r.offset = r.offset + #whole
      for word in whole:gmatch("[^\n]*\n") do
        word = word:sub(1, -2)
        if WORDS[word] then
          set_status(r, word)
        end
      end
    elseif data and #data == 65536 then
      r.offset = r.offset + #data
    end
  end
  uv.fs_close(fd)
end

local function poll()
  for _, r in pairs(running) do
    if r.hooks then
      read_status(r)
    else
      -- no hooks: output in the last few seconds means it works
      local busy = r.last_output and uv.now() - r.last_output < 3000
      set_status(r, busy and "working" or "idle")
    end
  end
  -- an agent in your own tree: workspace trust is looked at while it works, not only when a turn ends
  local interval = tonumber(vim.g.xynovim_trust_poll_ms) or 1000
  if uv.now() - last_trust >= interval then
    last_trust = uv.now()
    for _, r in pairs(running) do
      if not r.rec.worktree then
        recheck(r.rec)
        break
      end
    end
  end
  if next(running) == nil and timer then
    timer:stop()
    timer:close()
    timer = nil
  end
end

local function watch()
  if not timer then
    timer = assert(uv.new_timer())
    timer:start(200, 200, vim.schedule_wrap(poll))
  end
end

-- ------------------------------------------------------------------ terminal

local function window_for_terminal()
  if term_win and vim.api.nvim_win_is_valid(term_win) then
    if vim.api.nvim_win_get_tabpage(term_win) == vim.api.nvim_get_current_tabpage() then
      return term_win
    end
  end
  vim.cmd("botright vsplit")
  term_win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_width(term_win, math.max(40, math.floor(vim.o.columns * 0.45)))
  return term_win
end

--- Show the session's terminal (and type into it).
function M.show(rec)
  local r = running[rec.id]
  local buf = r and r.buf or (M.buffers or {})[rec.id]
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    notify(rec.name .. " has no terminal in this Neovim (resume it)", vim.log.levels.WARN)
    return false
  end
  local win = vim.fn.bufwinid(buf)
  if win == -1 then
    win = window_for_terminal()
    vim.api.nvim_win_set_buf(win, buf)
  end
  vim.api.nvim_set_current_win(win)
  if r then
    vim.cmd.startinsert()
  end
  return true
end

-- ------------------------------------------------------------------ launch

local function ide_bridge()
  local cc = package.loaded["claudecode"]
  local port = cc and cc.state and cc.state.server and cc.state.port
  if not port then
    return nil
  end
  return { port = port, lock = require("claudecode.lockfile").lock_dir .. "/" .. port .. ".lock" }
end

local function finish(r, code)
  if r.over then
    return
  end
  r.over = true
  local rec = r.rec
  if r.hooks then
    read_status(r)
  end
  if r.unregister then
    r.unregister()
  end
  if r.handle then
    pcall(r.handle.release)
  end
  if r.release then
    r.release()
  end
  running[rec.id] = nil
  if r.queue then
    notify(rec.name .. " ended: your message was not sent", vim.log.levels.WARN)
    for _, q in ipairs(r.queue) do
      q.cb(false)
    end
    r.queue = nil
  end
  rec.status = r.stopping and "stopped" or "exited"
  rec.exit_code = code
  last_state(r)
  store.save(rec)
  recheck(rec)
  if not r.stopping then
    local ok = code == 0 or code == 129 or code == 143
    announce(
      r,
      ok and "the agent ended" or ("the agent exited with code " .. tostring(code)),
      ok and vim.log.levels.INFO or vim.log.levels.WARN
    )
  end
  changed()
end

local function refuse(rec, why)
  launching[rec.id] = nil
  notify(
    "not started: "
      .. why
      .. ". The agent only runs sandboxed (Linux with bubblewrap, or WSL2 with bubblewrap). To run it anyway set"
      .. " vim.g.xynovim_99_allow_unsandboxed = true: it then runs with your full privileges.",
    vim.log.levels.ERROR
  )
  changed()
end

local function open_terminal(rec, cmd, env)
  local back = vim.api.nvim_get_current_win()
  local win = window_for_terminal()
  vim.api.nvim_set_current_win(win)
  local buf = vim.api.nvim_create_buf(false, false)
  vim.api.nvim_win_set_buf(win, buf)
  local r = { rec = rec, buf = buf, offset = 0 }
  local ok, chan = pcall(vim.fn.jobstart, cmd, {
    term = true,
    cwd = rec.dir,
    env = env,
    on_stdout = function()
      r.last_output = uv.now()
    end,
    on_exit = function(_, code)
      vim.schedule(function()
        finish(r, code)
      end)
    end,
  })
  if not ok or chan <= 0 then
    vim.api.nvim_set_current_win(back)
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
    return nil, ok and "the command could not be run" or tostring(chan)
  end
  r.chan = chan
  -- the buffer is named after the whole command line, with the environment and every mount
  local old = vim.api.nvim_buf_get_name(buf)
  if pcall(vim.api.nvim_buf_set_name, buf, ("term://agent//%d/%s"):format(chan, rec.id)) then
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
      if b ~= buf and vim.api.nvim_buf_get_name(b) == old then
        pcall(vim.api.nvim_buf_delete, b, { force = true })
      end
    end
  end
  vim.b[buf].term_title = "agent: " .. rec.name
  M.buffers = M.buffers or {}
  local prev = M.buffers[rec.id]
  if prev and prev ~= buf and vim.api.nvim_buf_is_valid(prev) then
    pcall(vim.api.nvim_buf_delete, prev, { force = true })
  end
  M.buffers[rec.id] = buf
  vim.cmd.startinsert()
  return r
end

--- Start the agent of a session. opts: resume (take the conversation up again), prompt, cb(started).
function M.launch(rec, opts)
  opts = opts or {}
  local done = opts.cb or function() end
  if running[rec.id] then
    M.show(rec)
    return done(true)
  end
  if launching[rec.id] then
    notify(rec.name .. " is already starting (answer the sandbox preview, or wait for the checkpoint)")
    return done(false)
  end
  if M.status(rec) == "elsewhere" then
    notify(rec.name .. " is running in another Neovim", vim.log.levels.WARN)
    return done(false)
  end
  local agent = agents.get(rec.agent)
  if not agent then
    notify("unknown agent " .. tostring(rec.agent) .. " (vim.g.xynovim_agents)", vim.log.levels.ERROR)
    return done(false)
  end
  if not uv.fs_stat(rec.dir) then
    notify("the session's directory is gone: " .. rec.dir, vim.log.levels.ERROR)
    return done(false)
  end
  local ok, sandbox = pcall(require, "xyno_sandbox")
  if not ok then
    refuse(rec, "xyno-sandbox.nvim could not be loaded")
    return done(false)
  end
  local st = sandbox.status()
  if st.mode == "refused" then
    refuse(rec, st.reason .. (st.hint and (" (" .. st.hint .. ")") or ""))
    return done(false)
  end
  local boxed = st.mode == "bwrap"

  local tmp_dir = vim.fn.stdpath("cache") .. "/agent-sessions/" .. rec.id
  vim.fn.mkdir(tmp_dir, "p")
  local status_file = tmp_dir .. "/status"
  uv.fs_unlink(status_file)
  local resume = opts.resume == true and rec.conversed == true
  local argv = agents.argv(agent, rec, { resume = resume, prompt = opts.prompt, status_file = status_file })
  if vim.fn.executable(argv[1]) ~= 1 then
    notify("could not start " .. argv[1] .. ": no such executable", vim.log.levels.ERROR)
    return done(false)
  end

  -- the editor integration only where the agent works on the files open here
  local bridge = not rec.worktree and rec.agent == "claude" and ide_bridge() or nil
  local env = { TERM = "xterm-256color" }
  if bridge then
    env.ENABLE_IDE_INTEGRATION = "true"
    env.CLAUDE_CODE_SSE_PORT = tostring(bridge.port)
  end
  -- approvals you gave the project hold for its session worktrees too
  local sbox_opts = { env = env, cwd = rec.dir, bridge = bridge, identity = rec.worktree and rec.root or nil }
  launching[rec.id] = true

  local function start(plan)
    if not launching[rec.id] then
      return done(false)
    end
    launching[rec.id] = nil
    M.absorb(rec) -- the last moment before the agent can write (and before the sandbox's placeholders)
    local wrapped, handle = argv, nil
    if boxed then
      local err
      wrapped, err, handle = sandbox.wrap(argv, rec.dir, tmp_dir, vim.tbl_extend("force", sbox_opts, { plan = plan }))
      if not wrapped then
        refuse(rec, tostring(err))
        return done(false)
      end
    end
    local release = not rec.worktree and require("config.agent_guard").hold() or nil
    local unregister
    if handle and bridge then
      unregister = require("config.claude_ide").register(handle)
    end
    rec.status, rec.nvim_pid, rec.exit_code = "starting", uv.os_getpid(), nil
    local r, why = open_terminal(rec, wrapped, env)
    if not r then
      if unregister then
        unregister()
      end
      if handle then
        handle.release()
      end
      if release then
        release()
      end
      rec.status = "exited"
      store.save(rec)
      notify("could not start " .. rec.name .. ": " .. tostring(why), vim.log.levels.ERROR)
      return done(false)
    end
    r.handle, r.release, r.unregister = handle, release, unregister
    r.boxed, rec.final = boxed, nil
    r.status_file, r.hooks = status_file, agent.hooks == true
    r.launched = uv.now()
    if opts.prompt and opts.prompt ~= "" then
      rec.conversed = true
    end
    running[rec.id] = r
    store.save(rec)
    watch()
    changed()
    done(true)
  end

  local function checkpoint(plan)
    if rec.worktree or not rec.base then
      return start(plan)
    end
    require("config.agent_guard").checkpoint(
      rec.dir,
      "before agent session",
      vim.g.xynovim_99_checkpoint_timeout_ms,
      function()
        start(plan)
      end,
      function()
        launching[rec.id] = nil
        notify("not started: the checkpoint did not finish (:checkhealth xyno_history)", vim.log.levels.ERROR)
        done(false)
      end
    )
  end

  if not boxed then
    notify(
      "running WITHOUT a sandbox (" .. st.reason .. "): the whole filesystem, credentials and network are reachable.",
      vim.log.levels.WARN
    )
    return checkpoint(nil)
  end
  sandbox.confirm(argv, rec.dir, tmp_dir, function(go, plan)
    if not launching[rec.id] then
      return done(false)
    end
    if not go then
      launching[rec.id] = nil
      if plan == "cancelled" then
        notify("cancelled, nothing was started")
      else
        refuse(rec, tostring(plan))
      end
      return done(false)
    end
    checkpoint(plan)
  end, sbox_opts)
end

-- ------------------------------------------------------------------ creating

--- Copy the ignored files .worktreeinclude names (the convention of claude: .env and the like).
local function copy_included(root, dir)
  if not uv.fs_stat(root .. "/.worktreeinclude") then
    return
  end
  local out = git.run(root, { "ls-files", "-z", "--others", "--ignored", "--exclude-from=.worktreeinclude" })
  for rel in (out or ""):gmatch("[^%z]+") do
    local state = git.work_state(root, rel)
    if state and state.mode ~= "120000" and git.work_state(dir, rel) == false then
      git.write_state(dir, rel, state)
    end
  end
end

local function name_from(prompt)
  local words = {}
  for w in (prompt or ""):lower():gmatch("[%w_]+") do
    words[#words + 1] = w
    if #words == 4 then
      break
    end
  end
  return #words > 0 and table.concat(words, "-"):sub(1, 32) or nil
end

--- A new session for the repository of the current file. opts: worktree, prompt, name, agent, root.
--- Returns the record, or nil and why.
function M.create(opts)
  opts = opts or {}
  local root, is_git = M.here()
  if opts.root then
    root, is_git = opts.root, git.root(opts.root) ~= nil
  end
  if opts.worktree and not is_git then
    return nil, "a worktree session needs a git repository"
  end
  local agent = opts.agent or agents.default()
  if not agents.get(agent) then
    return nil, "unknown agent " .. agent
  end
  local id = store.new_id()
  local rec = {
    id = id,
    name = opts.name or name_from(opts.prompt) or ("session-" .. id:sub(-6)),
    created = os.time(),
    root = root,
    dir = root,
    worktree = opts.worktree == true,
    agent = agent,
    claude_id = store.uuid(),
    status = "stopped",
    comments = {},
    conversed = false,
  }
  if is_git then
    local tree, err = git.snapshot(root)
    if not tree then
      return nil, err
    end
    local base
    base, err = git.commit(root, tree, git.head(root), "xynovim: agent session base")
    if not base then
      return nil, err
    end
    rec.initial, rec.base, rec.turn = base, base, base
    for _, name in ipairs({ "start", "base", "turn" }) do
      local ok
      ok, err = git.set_ref(root, changes.ref(rec, name), base)
      if not ok then
        return nil, err
      end
    end
    if rec.worktree then
      local parent = ("%s/%s-%s"):format(M.worktree_base(), vim.fs.basename(root), vim.fn.sha256(root):sub(1, 8))
      vim.fn.mkdir(parent, "p")
      local dir = uv.fs_realpath(parent) .. "/" .. id
      local _, why = git.run(root, { "worktree", "add", "--quiet", "--detach", dir, base })
      if why then
        git.delete_refs(root, "refs/xynovim/sessions/" .. id)
        return nil, why
      end
      rec.dir = uv.fs_realpath(dir) or dir -- one spelling: the one M.root gives for a file of it
      copy_included(root, rec.dir)
    end
  end
  store.save(rec)
  changed()
  return rec
end

--- Create a session and start its agent. Returns the record, or nil (the reason is notified).
function M.new(opts)
  opts = opts or {}
  local rec, err = M.create(opts)
  if not rec then
    notify(tostring(err), vim.log.levels.ERROR)
    return nil
  end
  M.launch(rec, { prompt = opts.prompt, cb = opts.cb })
  return rec
end

--- What the statusline says about the agents running here ("" when there is nothing to say).
function M.statusline()
  local waiting, working = 0, 0
  for _, r in pairs(running) do
    if r.rec.status == "waiting" then
      waiting = waiting + 1
    elseif r.rec.status == "working" then
      working = working + 1
    end
  end
  if waiting > 0 then
    return waiting == 1 and "agent needs you" or waiting .. " agents need you"
  end
  if working > 0 then
    return working == 1 and "agent working" or working .. " agents working"
  end
  return ""
end

-- ------------------------------------------------------------------ controls

function M.stop(rec)
  local r = running[rec.id]
  if not r then
    launching[rec.id] = nil
    return false
  end
  r.stopping = true
  vim.fn.jobstop(r.chan)
  return true
end

--- Text for an agent's input: no control characters (an escape sequence in a quoted line of a file the
--- agent wrote would end the paste early and type into its prompt), carriage returns as line breaks.
function M.sanitize(text)
  text = tostring(text):gsub("\r\n", "\n"):gsub("\r", "\n")
  text = text:gsub("\194[\128-\159]", ""):gsub("[%z\1-\8\11-\31\127]", "")
  return text
end

--- Send `text` to the session's agent as one message: typed into it when it runs, else the
--- conversation is resumed with it. cb(sent).
function M.send(rec, text, cb)
  cb = cb or function() end
  text = vim.trim(M.sanitize(text))
  if text == "" then
    return cb(false)
  end
  local r = running[rec.id]
  if not r then
    return M.launch(rec, { resume = true, prompt = text, cb = cb })
  end
  -- before its first hook the agent may be showing a question (claude's folder trust, with "No, exit"
  -- preselected): nothing is typed until it says it is ready
  local starting = r.hooks and r.rec.status == "starting"
  if starting and (r.queue or uv.now() - r.launched < M.ready_timeout_ms) then
    r.queue = r.queue or {}
    r.queue[#r.queue + 1] = { text = text, cb = cb }
    notify(rec.name .. " is still starting: the message is sent once it is ready (answer what it asks first)")
    return
  end
  local function deliver()
    if not running[rec.id] then
      notify(rec.name .. " ended: not sent", vim.log.levels.WARN)
      return cb(false)
    end
    -- the state before the agent acts on it: what "last turn" compares with
    local before = snapshot_commit(r.rec, "xynovim: before a message")
    if r.rec.status == "idle" then
      start_turn(r.rec, before)
      r.rec.last_idle = before or r.rec.last_idle
    end
    r.rec.conversed = true
    store.save(r.rec)
    vim.api.nvim_chan_send(r.chan, "\27[200~" .. text .. "\27[201~")
    vim.defer_fn(function()
      if running[rec.id] == r then
        vim.api.nvim_chan_send(r.chan, "\r")
      end
      cb(running[rec.id] == r)
    end, 250)
  end
  if starting or r.rec.status == "waiting" then
    -- Enter would answer the question on its screen (a permission dialog), not send a message
    local what = starting and " has not reported that it is ready and may be asking a question"
      or " is waiting for an answer in its terminal"
    return vim.ui.select({ "Cancel", "Send anyway" }, {
      prompt = rec.name .. what .. ": Enter would answer that question.",
    }, function(choice)
      if choice == "Send anyway" then
        deliver()
      else
        cb(false)
      end
    end)
  end
  deliver()
end

function M.rename(rec, name)
  name = vim.trim(M.sanitize(name or "")):gsub("\n", " ")
  if name == "" then
    return false
  end
  rec.name = name:sub(1, 60)
  store.save(rec)
  if running[rec.id] then
    vim.b[running[rec.id].buf].term_title = "agent: " .. rec.name
  end
  changed()
  return true
end

local function is_worktree_of(root, dir)
  local out = git.run(root, { "worktree", "list", "--porcelain", "-z" })
  -- git writes "/" on every platform, the record the platform's separators
  local want = "worktree " .. vim.fs.normalize(dir)
  for entry in (out or ""):gmatch("[^%z]+") do
    if vim.startswith(entry, "worktree ") and "worktree " .. vim.fs.normalize(entry:sub(10)) == want then
      return true
    end
  end
  return false
end

--- Stop and forget a session: its record, refs, terminal and (a worktree session) its worktree.
--- Changes not accepted are lost with the worktree: the caller asks first.
function M.delete(rec)
  local r = running[rec.id]
  if r then
    M.stop(rec)
    vim.fn.jobwait({ r.chan }, 5000)
    finish(r, 143)
  end
  if M.status(rec) == "elsewhere" then
    notify(rec.name .. " is running in another Neovim", vim.log.levels.WARN)
    return false
  end
  if rec.worktree and rec.dir ~= rec.root and uv.fs_stat(rec.root) then
    if is_worktree_of(rec.root, rec.dir) then
      for _, b in ipairs(vim.api.nvim_list_bufs()) do
        if spelled.below(vim.api.nvim_buf_get_name(b), rec.dir) then
          pcall(vim.api.nvim_buf_delete, b, { force = true })
        end
      end
      local _, err = git.run(rec.root, { "worktree", "remove", "--force", rec.dir })
      if err then
        notify("the worktree was not removed: " .. err, vim.log.levels.ERROR)
        return false
      end
      uv.fs_rmdir(vim.fs.dirname(rec.dir))
    else
      git.run(rec.root, { "worktree", "prune" })
    end
  end
  if uv.fs_stat(rec.root) then
    git.delete_refs(rec.root, "refs/xynovim/sessions/" .. rec.id)
  end
  local buf = (M.buffers or {})[rec.id]
  if buf and vim.api.nvim_buf_is_valid(buf) then
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
  end
  vim.fn.delete(vim.fn.stdpath("cache") .. "/agent-sessions/" .. rec.id, "rf")
  store.remove(rec.id)
  changed()
  return true
end

--- The files the running sandbox created as placeholders (removed when it ends): not the agent's work.
function M.placeholders(rec)
  local r = running[rec.id]
  local out = {}
  local plan = r and r.handle and r.handle.plan
  if not plan then
    return out
  end
  for _, list in ipairs({ plan.guard_files or {}, plan.masks or {} }) do
    for _, g in ipairs(list) do
      if g.cleanup and g.path and vim.startswith(g.path, rec.dir .. "/") then
        out[g.path:sub(#rec.dir + 2)] = true
      end
    end
  end
  return out
end

--- The pending changes of a session, without the sandbox's placeholders.
function M.pending(rec, mode)
  local files, err = changes.pending(rec, mode, M.absorb(rec))
  if not files then
    return nil, err
  end
  local skip = M.placeholders(rec)
  return vim.tbl_filter(function(f)
    for p in pairs(skip) do
      if f.path == p or vim.startswith(f.path, p .. "/") then
        return false
      end
    end
    return true
  end, files)
end

local set_up = false

function M.setup()
  if set_up then
    return
  end
  set_up = true
  local group = vim.api.nvim_create_augroup("xynovim_agent_sessions", { clear = true })
  vim.api.nvim_create_autocmd({ "FocusGained", "FocusLost" }, {
    group = group,
    callback = function(ev)
      focused = ev.event == "FocusGained"
    end,
  })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = function()
      changes.settle()
      for _, r in pairs(running) do
        r.stopping, r.over = true, true
        vim.fn.jobstop(r.chan)
      end
      for _, r in pairs(running) do
        r.rec.status = "stopped"
        -- the state it left, so that what changes before the next resume counts as yours
        if vim.fn.jobwait({ r.chan }, 3000)[1] ~= -1 then
          if r.handle then
            pcall(r.handle.release)
          end
          pcall(last_state, r)
        end
        pcall(store.save, r.rec)
      end
    end,
  })
end

M.setup()

return M
