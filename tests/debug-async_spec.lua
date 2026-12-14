-- xyno-timeout: 600
-- The async task view (:AsyncTasks, config/dap_async.lua + scripts/lldb/xyno_async.py): drawing and
-- parsing, then REAL codelldb sessions on a real tokio program (tests/fixtures/async-tasks): every task's
-- await chain with its source lines, the running ones with their stacks, a snapshot of a running program,
-- both runtime flavours, jumping to the source. The session tests skip without codelldb / cargo.
local H = require("xynotest.helpers")
local A = require("config.dap_async")

local undo = {}
after_each(function()
  for i = #undo, 1, -1 do
    pcall(undo[i])
  end
  undo = {}
  pcall(function()
    A.close()
  end)
  pcall(function()
    local dap = require("dap")
    if dap.session() then
      dap.terminate()
      vim.wait(15000, function()
        return dap.session() == nil
      end, 20)
    end
    require("dap.breakpoints").clear()
  end)
end)

-- ---------------------------------------------------------------- pure

describe("async view: data and drawing", function()
  it("reads the marker line out of the adapter's output", function()
    local data = A.parse('noise\nXYNO_ASYNC_JSON {"ok":true,"tasks":[],"warnings":[]}\n')
    H.eq(true, data.ok)
    H.eq({}, data.tasks)
    H.is_nil(A.parse("error: 'xyno-async' is not a valid command."))
    H.is_nil(A.parse(nil))
  end)

  it("draws tasks, chains, stacks and states, with a jump target per source line", function()
    local lines, marks, jumps = A.render({
      ok = true,
      tasks = {
        {
          kind = "spawned",
          id = 7,
          state = "running",
          thread = 3,
          thread_name = "tokio-rt-worker",
          stack = { { name = "app::spin", file = "/w/app/src/main.rs", line = 12 } },
          tree = { kind = "async", name = "app::busy", state = "running", children = {} },
        },
        {
          kind = "spawned",
          id = 8,
          state = "waiting",
          tree = {
            kind = "async",
            name = "app::waits",
            state = "await",
            file = "/w/app/src/main.rs",
            line = 30,
            locals = { { name = "id", value = "1" } },
            children = { { kind = "join", name = "JoinHandle", waits_on = 7, children = {} } },
          },
        },
      },
    })
    local text = table.concat(lines, "\n")
    H.has(text, "tokio: 2 tasks")
    H.has(text, "● task 7  running  thread 3 tokio-rt-worker")
    H.has(text, "at app::spin")
    H.has(text, "○ task 8  waiting")
    H.has(text, "JoinHandle waits for task 7")
    H.has(text, "{id=1}")
    local n = 0
    for row, target in pairs(jumps) do
      n = n + 1
      -- a task header jumps to its first frame, every other row names its line
      if not (lines[row]:find("●", 1, true) or lines[row]:find("○", 1, true)) then
        H.has(lines[row], ":" .. target.line)
      end
    end
    H.ok(n >= 3, "jump targets: " .. vim.inspect(jumps))
    H.ok(#marks > 0, "highlights")
  end)

  it("says why it has nothing to show", function()
    local lines = A.render({ ok = false, error = "the program is not stopped" })
    H.has(table.concat(lines, "\n"), "the program is not stopped")
  end)

  it("knows dependency code in the default cargo home and in a moved one", function()
    for _, home in ipairs({ "/home/u/.cargo", "/opt/sdk/cargo", "C:\\Users\\u\\.cargo" }) do
      local path = home .. "/registry/src/index.crates.io-1/tokio-1.0.0/src/a.rs"
      local lines, marks = A.render({
        ok = true,
        tasks = {
          {
            kind = "spawned",
            id = 1,
            state = "waiting",
            tree = { kind = "async", name = "dep::f", state = "await", file = path, line = 3, children = {} },
          },
        },
      })
      local dim = false
      for _, m in ipairs(marks) do
        dim = dim or (m.group == "Comment" and lines[m.line + 1]:sub(m.col + 1, m.end_col) == "dep::f")
      end
      H.ok(dim, "a dependency frame is dimmed: " .. path)
    end
  end)

  it("shortens dependency and std paths", function()
    H.eq(
      "tokio-1.54.2/src/sync/mutex.rs",
      A.short_path("/c/registry/src/index.crates.io-1949/tokio-1.54.2/src/sync/mutex.rs")
    )
    H.eq("src/main.rs", A.short_path(vim.fn.getcwd() .. "\\src\\main.rs"))
    H.eq("library/core/src/a.rs", A.short_path("/rustc/abc123/library/core/src/a.rs"))
  end)

  it("tells the stop its own pause made from a stop of the program's own", function()
    -- what CodeLLDB reports for a pause differs between runs: "pause", "exception" or "signal" with
    -- SIGSTOP, "unknown" when no thread carries a stop reason
    for _, body in ipairs({
      { reason = "pause" },
      { reason = "unknown" },
      { reason = "exception", description = "signal SIGSTOP" },
      { reason = "signal", description = "SIGSTOP" },
      -- macOS (arm64, CI run 49052033838): the pause arrives as "step" although nothing was stepping
      { reason = "step" },
    }) do
      H.eq(true, A.is_own_pause(body), vim.inspect(body))
    end
    for _, body in ipairs({
      { reason = "breakpoint", hitBreakpointIds = { 1 } },
      { reason = "breakpoint" },
      { reason = "function breakpoint" },
      { reason = "data breakpoint" },
      { reason = "exception", description = "signal SIGSEGV: invalid address" },
      { reason = "exception", description = "signal SIGABRT" },
    }) do
      H.eq(false, A.is_own_pause(body), vim.inspect(body))
    end
    H.eq(false, A.is_own_pause({ reason = "step" }, true), "a step that was under way finishing")
  end)

  it("pauses a running program for which the adapter lists no thread (CodeLLDB on macOS)", function()
    local dap = require("dap")
    local orig, paused, got = dap.session, nil, nil
    local session = { config = { type = "codelldb" }, threads = { [5] = { id = 5, name = "main" } } }
    function session.request(_, command, args, cb)
      if command == "threads" then
        cb(nil, { threads = {} })
      elseif command == "pause" then
        paused = args.threadId
        cb({ message = "stand-in: not paused" })
      end
    end
    dap.session = function()
      return session
    end
    A.fetch(function(d)
      got = d
    end)
    dap.session = orig
    dap.listeners.after.event_stopped["xyno_async_snapshot"] = nil
    H.eq(5, paused, "the pause names a thread of the last stop")
    H.has(got.error, "cannot pause: stand-in")
  end)

  it("without a session the command says so", function()
    local got
    A.fetch(function(d)
      got = d
    end)
    H.wait_for(function()
      return got
    end, 5000, "an answer")
    H.eq(false, got.ok)
    H.has(got.error, "no debug session")
  end)

  it("hints once per project, only in a tokio entry file", function()
    local dir = H.tmpdir()
    vim.fn.writefile({ "[package]" }, dir .. "/Cargo.toml")
    local buf = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_buf_set_name(buf, dir .. "/main.rs")
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "fn main() {}" })
    H.not_ok(A.hint(buf))
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "#[tokio::main]", "async fn main() {}" })
    H.ok(A.hint(buf))
    H.not_ok(A.hint(buf))
    vim.api.nvim_buf_delete(buf, { force = true })
  end)

  -- lldb gives line 0 to instructions the compiler made; a spinning thread can be paused on one (macOS)
  it("a frame on an instruction without a line takes the line of the statement it follows", function()
    local python = H.is_win and "python" or "python3"
    if vim.fn.executable(python) == 0 then
      H.skip_file("no " .. python)
    end
    local script = [[
import sys, types
sys.path.insert(0, sys.argv[1])
sys.modules["lldb"] = types.ModuleType("lldb")
import xyno_async as A
NS = types.SimpleNamespace
def entry(line, file="main.rs"):
    return NS(GetLine=lambda: line, GetFileSpec=lambda: file)
def frame(table, pc):
    target = NS(ResolveLoadAddress=lambda a: NS(GetLineEntry=lambda: table.get(a, entry(0))))
    thread = NS(GetProcess=lambda: NS(GetTarget=lambda: target))
    start = NS(GetLoadAddress=lambda t: 100)
    return NS(GetLineEntry=lambda: table.get(pc, entry(0)), GetPC=lambda: pc,
              GetSymbol=lambda: NS(GetStartAddress=lambda: start), GetThread=lambda: thread)
print(A.line_of(frame({130: entry(42)}, 130)),
      A.line_of(frame({120: entry(42), 110: entry(7)}, 130)),
      A.line_of(frame({125: entry(9, "inlined.rs"), 120: entry(42)}, 130)),
      A.line_of(frame({90: entry(3)}, 130)))
]]
    local o = vim.system({ python, "-I", "-B", "-c", script, H.repo .. "/scripts/lldb" }, { text = true }):wait(60000)
    H.eq(0, o.code, o.stderr)
    H.eq("42 42 42 0", vim.trim(o.stdout))
  end)

  it("the command and the key exist", function()
    H.very_lazy()
    H.eq(2, vim.fn.exists(":AsyncTasks"))
    require("lazy").load({ plugins = { "nvim-dap" } })
    local map = vim.fn.maparg(vim.g.mapleader .. "dT", "n", false, true)
    H.has(map.desc or "", "Async tasks")
  end)
end)

-- ---------------------------------------------------------------- real codelldb

local S -- { dir, bin, main, line = { TAG = n }, tag = { n = TAG } }

-- The view reads DWARF. Windows' MSVC toolchain writes PDB files, which hold no line for an `.await`; the GNU
-- toolchain's target writes DWARF, so on Windows the fixture is built for it.
local GNU = "x86_64-pc-windows-gnu"

local function session_setup()
  H.need_rust()
  if H.is_win then
    local o = vim.system({ "rustup", "target", "list", "--installed" }, { text = true }):wait(60000)
    if o.code ~= 0 or not o.stdout:find(GNU, 1, true) then
      H.skip_file("needs the " .. GNU .. " target (`rustup target add " .. GNU .. "`): MSVC writes PDB, not DWARF")
    end
  end
  if not H.mason_bin("codelldb") then
    H.skip_file("Mason's codelldb is not installed")
  end
  if not S then
    local dir = vim.uv.fs_realpath(H.tmpdir())
    H.copy_tree(H.fixtures .. "/async-tasks", dir)
    H.very_lazy()
    -- dependencies live under `~/.cargo` unless CARGO_HOME says otherwise: build from a home spelled that
    -- way wherever this machine keeps it, so library frames are told apart in the layout most people have
    local env
    if vim.fn.has("win32") ~= 1 then
      local home = vim.env.CARGO_HOME or (vim.env.HOME .. "/.cargo")
      local link = vim.uv.fs_realpath(H.tmpdir()) .. "/.cargo"
      H.ok(vim.uv.fs_symlink(vim.uv.fs_realpath(home), link), "link " .. link .. " to " .. home)
      env = { CARGO_HOME = link }
    end
    local build = H.is_win and { "cargo", "build", "--target", GNU } or { "cargo", "build" }
    local b = vim.system(build, { cwd = dir, text = true, env = env }):wait(400000)
    H.eq(0, b.code, "building the fixture: " .. (b.stderr or ""))
    local line, tag = {}, {}
    for i, l in ipairs(vim.fn.readfile(dir .. "/src/main.rs")) do
      local name = l:match("// ([A-Z_]+)$")
      if name then
        line[name], tag[i] = i, name
      end
    end
    local ext = vim.fn.has("win32") == 1 and ".exe" or ""
    S = {
      dir = dir,
      bin = dir .. "/target/" .. (H.is_win and (GNU .. "/") or "") .. "debug/async-tasks" .. ext,
      main = dir .. "/src/main.rs",
      line = line,
      tag = tag,
    }
  end
  vim.cmd.cd(vim.fn.fnameescape(S.dir))
  vim.cmd.edit(vim.fn.fnameescape(S.main))
  return S
end

local function launch(args, bp_tag)
  local s = session_setup()
  require("lazy.core.config").plugins["mason-nvim-dap.nvim"].opts.handlers.codelldb({
    name = "codelldb",
    adapters = require("mason-nvim-dap.mappings.adapters").codelldb,
    configurations = require("mason-nvim-dap.mappings.configurations").codelldb,
    filetypes = require("mason-nvim-dap.mappings.filetypes").codelldb,
  })
  local dap = require("dap")
  if bp_tag then
    require("dap.breakpoints").set({}, vim.api.nvim_get_current_buf(), s.line[bp_tag])
  end
  local cfg = vim.deepcopy(dap.configurations.rust[1])
  cfg.program = s.bin
  cfg.args = args or {}
  dap.run(cfg)
  return s
end

local function stopped()
  local dap = require("dap")
  return H.wait_for(function()
    local x = dap.session()
    return x and x.stopped_thread_id and x.current_frame and x
  end, 120000, "the debugger to stop")
end

local function fetch()
  local got
  A.fetch(function(d)
    got = d
  end)
  H.wait_for(function()
    return got
  end, 90000, "the task list")
  H.ok(got.ok, "xyno-async: " .. vim.inspect(got))
  H.eq({}, got.warnings, "no decoding warnings")
  return got
end

--- "name@TAG(child,child)" of a node: the fixture's lines by tag, dependency lines left out.
local function signature(s, node)
  local out = node.name
  if node.line and node.file:find("async%-tasks") == nil and vim.startswith(node.file, s.dir) then
    out = out .. "@" .. (s.tag[node.line] or node.line)
  end
  if node.waits_on then
    out = out .. ">task"
  end
  if node.state and node.state ~= "await" then
    out = out .. "!" .. node.state
  end
  if node.children and #node.children > 0 then
    local kids = {}
    for _, c in ipairs(node.children) do
      kids[#kids + 1] = signature(s, c)
    end
    out = out .. "(" .. table.concat(kids, ",") .. ")"
  end
  return out
end

local SLEEP = "tokio::time::sleep::Sleep"
local LEAF = "async_tasks::leaf@AWAIT_LEAF(" .. SLEEP .. ")"
local MIDDLE = "async_tasks::middle@AWAIT_MIDDLE(" .. LEAF .. ")"

--- What every task of the fixture is doing once they have all reached their `.await`.
local SPAWNED = {
  MIDDLE,
  "async_tasks::consumer@AWAIT_RECV(Receiver::recv)",
  "async_tasks::locker@AWAIT_LOCK(Mutex::lock(Mutex::lock {async block}(Mutex::acquire(tokio::sync::batch_semaphore::Acquire))))",
  "async_tasks::scenario {async block}@AWAIT_SERVE(Service::serve@AWAIT_BLOCK(Service::serve {async block}@AWAIT_IN_BLOCK("
    .. LEAF
    .. ")))",
  "async_tasks::waits_on_task@AWAIT_JOIN_HANDLE(JoinHandle>task)",
  "async_tasks::selecting@AWAIT_SELECT(" .. LEAF .. ",tokio::sync::oneshot::Receiver)",
  "async_tasks::joining@AWAIT_JOIN(" .. LEAF .. "," .. MIDDLE .. ")",
  "async_tasks::dynamic@AWAIT_DYN(async_tasks::boxed {async block}@AWAIT_IN_BOXED(" .. LEAF .. "))",
  "async_tasks::unordered@AWAIT_UNORDERED(futures_util::stream::stream::next::Next(FuturesUnordered("
    .. LEAF
    .. ","
    .. LEAF
    .. ")))",
  "async_tasks::timed@AWAIT_TIMEOUT(tokio::time::timeout::Timeout(" .. MIDDLE .. "))",
}
local LOCAL = "async_tasks::scenario {async block}@AWAIT_LOCAL(" .. LEAF .. ")"

local function by_kind(s, data)
  local out = { spawned = {}, ["local"] = {}, block_on = {} }
  for _, t in ipairs(data.tasks) do
    table.insert(out[t.kind], signature(s, t.tree))
  end
  for _, list in pairs(out) do
    table.sort(list)
  end
  return out
end

local function sorted(list)
  local copy = vim.deepcopy(list)
  table.sort(copy)
  return copy
end

local function all_tasks_as_expected(s, data)
  local got = by_kind(s, data)
  H.eq(sorted(SPAWNED), got.spawned)
  H.eq({ LOCAL }, got["local"])
end

local function main_task(data)
  for _, t in ipairs(data.tasks) do
    if t.kind == "block_on" then
      return t
    end
  end
  error("no block_on future in " .. vim.inspect(data.tasks))
end

local function stack_tags(s, task)
  local out = {}
  for _, f in ipairs(task.stack or {}) do
    out[#out + 1] = s.tag[f.line] or (f.name .. ":" .. f.line)
  end
  return out
end

local function panel()
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    local b = vim.api.nvim_win_get_buf(w)
    if vim.bo[b].filetype == "xynoasync" then
      return w, b, table.concat(vim.api.nvim_buf_get_lines(b, 0, -1, false), "\n")
    end
  end
end

local function wait_panel(needle, timeout)
  return H.wait_for(function()
    local _, _, text = panel()
    return text and text:find(needle, 1, true) and text
  end, timeout or 90000, "the panel to show " .. needle)
end

describe("async view (real codelldb, multi-thread runtime)", function()
  it("shows every task with its await chain down to the leaf, and main's stack", function()
    local s = launch({}, "STOP")
    stopped()
    local data = fetch()
    all_tasks_as_expected(s, data)
    local function locals_of(name)
      for _, t in ipairs(data.tasks) do
        if t.tree.name == name then
          local out = {}
          for _, v in ipairs(t.tree.locals) do
            out[v.name] = v.value
          end
          return out
        end
      end
    end
    -- what a suspended task holds, by value where it is a scalar or a string
    local middle = locals_of("async_tasks::middle")
    H.eq("1", middle.id)
    H.eq('"task 1"', middle.label)
    H.is_nil(locals_of("async_tasks::selecting").disabled, "no macro bookkeeping")
    local main = main_task(data)
    H.eq("running", main.state)
    H.eq({ "STOP", "MAIN_CALL", "AWAIT_RUN_UNTIL" }, stack_tags(s, main))
    -- the join handle names the task it waits for, which is in the list
    local waited
    for _, t in ipairs(data.tasks) do
      if t.tree.name == "async_tasks::waits_on_task" then
        waited = t.tree.children[1].waits_on
      end
    end
    local found = false
    for _, t in ipairs(data.tasks) do
      found = found or (t.id == waited and signature(s, t.tree) == MIDDLE)
    end
    H.ok(found, "the awaited task " .. tostring(waited) .. " is middle(1)")
  end)

  it("a task that is running gets the real stack of its thread", function()
    local s = launch({ "spin" }, "STOP")
    stopped()
    local data = fetch()
    local busy
    for _, t in ipairs(data.tasks) do
      if t.tree.name == "async_tasks::busy" then
        busy = t
      end
    end
    H.ok(busy, "the busy task is listed")
    H.eq("running", busy.state)
    H.eq("running", busy.tree.state)
    local tags = stack_tags(s, busy)
    H.eq("RUNNING_CALL", tags[#tags])
    -- another thread is stopped at whatever instruction it was on: any line of the spin loop
    local top = busy.stack[1]
    H.eq("async_tasks::spin", top.name)
    H.ok(top.line >= s.line.SPIN - 2 and top.line <= s.line.SPIN, "inside fn spin: " .. top.line)
    H.ok(busy.thread and busy.thread ~= main_task(data).thread, "on its own thread")
  end)

  it("the panel draws it, <CR> goes to the source line, a later stop redraws", function()
    local s = launch({}, "STOP")
    local session = stopped()
    local code = vim.api.nvim_get_current_win()
    A.open()
    H.eq(code, vim.api.nvim_get_current_win(), "the cursor stays in the code")
    local text = wait_panel("async_tasks::joining [join!]")
    H.has(text, "src/main.rs:" .. s.line.AWAIT_LEAF)
    H.has(text, "waits for task")
    H.has(text, "LocalSet")

    local win, buf = panel()
    local row
    for i, l in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
      if l:find("async_tasks::dynamic", 1, true) and l:find("src/main.rs", 1, true) then
        row = i
      end
    end
    H.ok(row, "the dynamic task has a source line")
    vim.api.nvim_set_current_win(win)
    vim.api.nvim_win_set_cursor(win, { row, 0 })
    H.feed("<CR>")
    H.wait_for(function()
      return vim.api.nvim_get_current_win() ~= win
    end, 5000, "a code window")
    H.eq(s.main, vim.api.nvim_buf_get_name(0))
    H.eq(s.line.AWAIT_DYN, vim.api.nvim_win_get_cursor(0)[1])

    -- a step is a new stop: the open panel follows it
    local before = vim.api.nvim_buf_get_changedtick(buf)
    require("dap").step_out()
    H.wait_for(function()
      return session.stopped_thread_id and vim.api.nvim_buf_get_changedtick(buf) > before
    end, 90000, "the panel to redraw after a step")
    H.has(select(3, panel()), "async_tasks::consumer")
  end)

  it("a running program is paused, read and continued", function()
    local s = launch({}, "STOP")
    local session = stopped()
    require("dap.breakpoints").clear()
    session:set_breakpoints(require("dap.breakpoints").get())
    require("dap").continue()
    H.wait_for(function()
      return session.stopped_thread_id == nil
    end, 20000, "the program to run")
    local win = vim.api.nvim_get_current_win()
    -- "Continued" does not mean main is back at its await: a pause that lands between the breakpoint and
    -- the await finds the block_on future being polled, and says so (seen on macOS; on Linux with a delay
    -- before the await in the fixture). Read until main has parked; every read is checked the same way.
    local data, main
    local deadline = vim.uv.now() + 30000
    while true do
      data = fetch()
      H.eq(true, data.snapshot, "our pause, stop event: " .. vim.inspect(data.stop))
      all_tasks_as_expected(s, data)
      main = main_task(data)
      if main.state == "waiting" or vim.uv.now() > deadline then
        break
      end
      H.wait_for(function()
        return session.stopped_thread_id == nil
      end, 20000, "continued after the snapshot")
      vim.wait(200)
    end
    H.eq("waiting", main.state, vim.inspect(main.stack))
    H.eq(win, vim.api.nvim_get_current_win(), "the window the user was in")
    vim.wait(1000)
    H.is_nil(session.stopped_thread_id, "running again")
    H.ok(require("dap").session(), "the session is alive")

    -- the panel on a running program, then the user's own pause: the panel follows that stop
    A.open()
    wait_panel("snapshot of the running program")
    H.wait_for(function()
      return session.stopped_thread_id == nil
    end, 20000, "continued after the snapshot")
    session:request("threads", nil, function(_, resp)
      -- (none listed for a running program on macOS: the ids of the last stop, as dap.pause() uses them)
      local id = resp.threads[1] and resp.threads[1].id or next(session.threads)
      session:request("pause", { threadId = id }, function() end)
    end)
    H.wait_for(function()
      local _, _, text = panel()
      return session.stopped_thread_id and text and text:find("tokio: ", 1, true) and not text:find("snapshot", 1, true)
    end, 30000, "the panel to redraw for the user's pause")
  end)
end)

-- Rust's own lldb formatters (the toolchain's lldb_providers.py) loop forever on an `Arc` that is not
-- initialized yet, which a step out of an async fn produces: the variables never arrived and every later
-- request of the session waited behind them. scripts/lldb/xyno_rust_preview.py bounds that loop.
describe("variables after a step (real codelldb)", function()
  it("the locals of the frame still arrive", function()
    launch({}, "STOP")
    local session = stopped()
    local dap = require("dap")
    local before = session.current_frame.name
    dap.step_out()
    H.wait_for(function()
      return session.stopped_thread_id and session.current_frame and session.current_frame.name ~= before
    end, 60000, "the step")
    local function request(cmd, args)
      local res
      session:request(cmd, args, function(err, body)
        res = { err = err, body = body }
      end)
      H.wait_for(function()
        return res
      end, 30000, "dap " .. cmd .. " after the step")
      H.is_nil(res.err and res.err.message, "dap " .. cmd)
      return res.body
    end
    local scopes = request("scopes", { frameId = session.current_frame.id }).scopes
    for _, scope in ipairs(scopes) do
      if scope.name:find("Local") then
        H.ok(#request("variables", { variablesReference = scope.variablesReference }).variables > 0, "locals")
      end
    end
  end)
end)

describe("async view (real codelldb, current_thread runtime)", function()
  it("lists the same tasks when one thread runs them all", function()
    local s = launch({ "current" }, "STOP")
    stopped()
    local data = fetch()
    all_tasks_as_expected(s, data)
    H.eq("running", main_task(data).state)
    local mains = 0
    for _, t in ipairs(data.tasks) do
      mains = mains + (t.kind == "block_on" and 1 or 0)
    end
    H.eq(1, mains, "one block_on future")
  end)
end)
