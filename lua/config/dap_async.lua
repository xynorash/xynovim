-- The async task view of a debug session (`:AsyncTasks`, `<leader>dT`): every tokio task of the program
-- with its await chain, the future given to `block_on`, and the real stack of whatever is being polled.
-- The work is done inside the debugger by scripts/lldb/xyno_async.py (CodeLLDB runs it); this module asks
-- for the data, draws the panel and jumps to the lines.
--
-- Stopped: the panel reads the current stop and follows later stops while it is open. Running: asking
-- pauses the program, reads it and continues it (one snapshot, the program is stopped for that moment).
local M = {}

local root = vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, "S").source:sub(2))))
local MARKER = "XYNO_ASYNC_JSON "
local BUFNAME = "xyno://async-tasks"
local ns = vim.api.nvim_create_namespace("xyno_async")

local state = { buf = nil, data = nil, jumps = {}, busy = false }

local function notify(msg, level)
  vim.notify(msg, level or vim.log.levels.INFO, { title = "async tasks" })
end

--- Absolute path of the lldb script, nil when the checkout lacks it.
function M.script()
  local p = root .. "/scripts/lldb/xyno_async.py"
  return vim.uv.fs_stat(p) and p or nil
end

-- ------------------------------------------------------------------ data

--- The result table inside the output of `xyno-async --json`, or nil.
function M.parse(output)
  for line in (output or ""):gmatch("[^\n]+") do
    local at = line:find(MARKER, 1, true)
    if at then
      local ok, data = pcall(vim.json.decode, line:sub(at + #MARKER), { luanil = { object = true, array = true } })
      if ok and type(data) == "table" then
        return data
      end
    end
  end
  return nil
end

local function failure(message)
  return { ok = false, error = message }
end

--- Run one lldb command in the adapter: cb(output) or cb(nil, error message).
local function lldb(session, command, cb)
  -- CodeLLDB's console takes commands as they are, or behind a backtick when the launch configuration
  -- turns it into an expression console. plugins/dap.lua sets that in `_adapterSettings` (where codelldb
  -- reads it); a launch.json may still say it at the top level.
  local settings = session.config._adapterSettings or {}
  local prefix = (settings.consoleMode or session.config.consoleMode) == "evaluate" and "`" or ""
  session:request("evaluate", { expression = prefix .. command, context = "repl" }, function(err, resp)
    if err then
      return cb(nil, err.message or vim.inspect(err))
    end
    cb(resp and resp.result or "")
  end)
end

local function read_stopped(session, cb)
  local script = M.script()
  if not script then
    return cb(failure("scripts/lldb/xyno_async.py is missing"))
  end
  local function query()
    -- through a file: the adapter would print the command's output into the debug console, in pieces
    local file = vim.fn.tempname()
    -- forward slashes: the command line is split like a shell's, a backslash would be eaten
    lldb(session, ('xyno-async --out "%s"'):format((file:gsub("\\", "/"))), function(out, err)
      local fd = io.open(file, "rb")
      local text = fd and fd:read("*a")
      if fd then
        fd:close()
        os.remove(file)
      end
      cb(M.parse(text) or failure(err or ("the debugger did not answer: " .. vim.trim(out or ""))))
    end)
  end
  if session.xyno_async_loaded then
    return query()
  end
  lldb(session, ('command script import "%s"'):format(script), function(_, err)
    if err then
      return cb(failure("cannot load the script: " .. err))
    end
    session.xyno_async_loaded = true
    query()
  end)
end

local function remember_view()
  local win = vim.api.nvim_get_current_win()
  return { win = win, buf = vim.api.nvim_win_get_buf(win), view = vim.fn.winsaveview() }
end

local function restore_view(v)
  if not (vim.api.nvim_win_is_valid(v.win) and vim.api.nvim_buf_is_valid(v.buf)) then
    return
  end
  if vim.api.nvim_get_current_win() ~= v.win then
    vim.api.nvim_set_current_win(v.win)
  end
  if vim.api.nvim_win_get_buf(v.win) ~= v.buf then
    vim.api.nvim_win_set_buf(v.win, v.buf)
  end
  vim.fn.winrestview(v.view)
end

--- Note which sessions have a step under way (a step over a long call keeps the program running).
function M.setup()
  local listeners = require("dap").listeners
  for _, command in ipairs({ "next", "stepIn", "stepOut", "stepBack" }) do
    listeners.before[command]["xyno_async_step"] = function(session)
      session.xyno_stepping = true
    end
  end
  listeners.after.event_stopped["xyno_async_step"] = function(session)
    vim.schedule(function()
      session.xyno_stepping = nil
    end)
  end
end

--- Is this `stopped` event the answer to our pause, so that continuing undoes only what we did? A
--- breakpoint, the end of a step the user started, or a fault of the program (any signal but SIGSTOP) is
--- the program's own stop. The reason CodeLLDB gives a pause varies ("pause", "exception" with SIGSTOP,
--- "step" on macOS), so it decides nothing by itself.
function M.is_own_pause(body, stepping)
  local reason = body.reason or ""
  if body.hitBreakpointIds or reason:find("breakpoint", 1, true) or (reason == "step" and stepping) then
    return false
  end
  local signal = (body.description or ""):match("SIG%u+")
  return signal == nil or signal == "SIGSTOP"
end

--- Pause a running program, read it, continue it.
local function snapshot_running(dap, session, cb)
  local key = "xyno_async_snapshot"
  local view = remember_view()
  local finished = false
  local function done(data)
    if finished then
      return
    end
    finished = true
    dap.listeners.after.event_stopped[key] = nil
    cb(data)
  end
  dap.listeners.after.event_stopped[key] = function(s, body)
    if s ~= session then
      return
    end
    dap.listeners.after.event_stopped[key] = nil
    -- only our own pause is undone: a breakpoint hit at the same moment stays stopped
    local ours = M.is_own_pause(body, session.xyno_stepping)
    read_stopped(session, function(data)
      data.snapshot = ours or nil
      data.stop = { reason = body.reason, description = body.description }
      if not ours then
        return done(data)
      end
      -- nvim-dap finishes handling the stop (threads, stack, cursor) before it can continue
      local tries = 0
      local function resume()
        tries = tries + 1
        if not session.current_frame and tries < 100 then
          return vim.defer_fn(resume, 20)
        end
        session:request("continue", { threadId = body.threadId }, function(err)
          if err then
            data.warnings = { "could not continue the program: " .. (err.message or "?") }
          else
            session:event_continued({ threadId = body.threadId, allThreadsContinued = true })
          end
          restore_view(view)
          done(data)
        end)
      end
      resume()
    end)
  end
  session:request("threads", nil, function(err, resp)
    -- CodeLLDB on macOS lists no threads for a running program (`{ threads = {} }`, 6 of 8 sessions on a
    -- macos-latest runner). The ids nvim-dap kept from the last stop are still this process's, and
    -- CodeLLDB's pause stops the whole process whichever one is named.
    local thread = not err and resp and resp.threads and resp.threads[1]
    local id = thread and thread.id or next(session.threads or {})
    if not id then
      return done(failure("no thread to pause" .. (err and (": " .. (err.message or "?")) or "")))
    end
    session:request("pause", { threadId = id }, function(perr)
      if perr then
        done(failure("cannot pause: " .. (perr.message or "?")))
      end
    end)
  end)
  vim.defer_fn(function()
    done(failure("the program did not stop within 20 s"))
  end, 20000)
end

--- The tasks of the current session: cb(data) with data.ok / data.tasks, or data.error.
function M.fetch(cb)
  local ok, dap = pcall(require, "dap")
  local session = ok and dap.session()
  if not session then
    return cb(failure("no debug session (start one, then ask again)"))
  end
  if session.config.type ~= "codelldb" then
    return cb(failure("the task view needs a codelldb session, this one is " .. tostring(session.config.type)))
  end
  if session.stopped_thread_id then
    return read_stopped(session, cb)
  end
  snapshot_running(dap, session, cb)
end

-- ------------------------------------------------------------------ drawing

--- A source path as short as it stays unambiguous.
function M.short_path(path)
  local p = (path or ""):gsub("\\", "/")
  local crate = p:match("/registry/src/[^/]+/(.+)$") or p:match("/git/checkouts/(.+)$")
  if crate then
    return crate
  end
  local std = p:match("^/rustc/[^/]+/(.+)$") or p:match("/lib/rustlib/src/rust/(.+)$")
  if std then
    return std
  end
  -- one spelling everywhere: Windows' `:.` answers with backslashes (seen with Neovim 0.12)
  return (vim.fn.fnamemodify(p, ":."):gsub("\\", "/"))
end

local function is_library(path)
  local p = (path or ""):gsub("\\", "/")
  -- by the layout below CARGO_HOME, not its name (`~/.cargo` by default)
  return p:find("/registry/src/", 1, true) ~= nil
    or p:find("/git/checkouts/", 1, true) ~= nil
    or p:find("^/rustc/") ~= nil
    or p:find("/lib/rustlib/", 1, true) ~= nil
end

local ICONS = { running = "●", waiting = "○", scheduled = "◐", finished = "✓" }
local STATE_HL = { running = "DiagnosticOk", waiting = "DiagnosticInfo", scheduled = "DiagnosticWarn" }

--- Lines, highlights and jump targets of a result table. Pure: no window, no session.
---@return string[] lines, table[] marks, table<integer, {file: string, line: integer}> jumps
function M.render(data)
  local lines, marks, jumps = {}, {}, {}
  local function push(parts, jump)
    local text = ""
    for _, part in ipairs(parts) do
      if part[2] then
        marks[#marks + 1] = { line = #lines, col = #text, end_col = #text + #part[1], group = part[2] }
      end
      text = text .. part[1]
    end
    lines[#lines + 1] = (text:gsub("\n", " "))
    if jump then
      jumps[#lines] = jump
    end
  end
  if not data.ok then
    push({ { "Async tasks: not available", "DiagnosticWarn" } })
    push({ { data.error or "unknown error" } })
    return lines, marks, jumps
  end
  local n = 0
  for _, t in ipairs(data.tasks) do
    n = n + (t.kind == "block_on" and 0 or 1)
  end
  push({
    { ("tokio: %d task%s"):format(n, n == 1 and "" or "s"), "Title" },
    { data.snapshot and "  snapshot of the running program" or "", "Comment" },
    { "   r refresh  <CR> source  q close", "Comment" },
  })

  local function where(file, line)
    return file and line and ("%s:%d"):format(M.short_path(file), line) or ""
  end

  local function node(entry, indent)
    local lib = entry.file and is_library(entry.file)
    local parts = { { string.rep("  ", indent) }, { entry.name, lib and "Comment" or "Function" } }
    if entry.macro then
      parts[#parts + 1] = { " [" .. entry.macro .. "]", "Macro" }
    end
    if entry.waits_on then
      parts[#parts + 1] = { " waits for task " .. entry.waits_on, "Special" }
    elseif entry.state and entry.state ~= "await" then
      parts[#parts + 1] = { " (" .. entry.state .. ")", "Comment" }
    end
    if entry.file and entry.line then
      parts[#parts + 1] = { "  " .. where(entry.file, entry.line), lib and "Comment" or "Directory" }
    end
    if entry.locals and #entry.locals > 0 and not lib then
      local shown = {}
      for _, l in ipairs(entry.locals) do
        shown[#shown + 1] = l.name .. "=" .. l.value
      end
      local text = table.concat(shown, ", ")
      if vim.fn.strchars(text) > 60 then
        text = vim.fn.strcharpart(text, 0, 59) .. "…"
      end
      parts[#parts + 1] = { "  {" .. text .. "}", "Comment" }
    end
    push(parts, entry.file and entry.line and { file = entry.file, line = entry.line } or nil)
    for _, child in ipairs(entry.children or {}) do
      node(child, indent + 1)
    end
  end

  for _, t in ipairs(data.tasks) do
    push({ { "" } })
    local label = t.kind == "block_on" and "block_on" or ("task " .. t.id)
    local state_text = t.state .. (t.cancelled and ", cancelled" or "")
    local parts = {
      { (ICONS[t.state] or "·") .. " ", STATE_HL[t.state] or "Comment" },
      { label, "Identifier" },
      { "  " .. state_text, STATE_HL[t.state] or "Comment" },
    }
    if t.thread then
      parts[#parts + 1] = { ("  thread %d%s"):format(t.thread, t.thread_name and (" " .. t.thread_name) or "") }
    end
    if t.kind == "local" then
      parts[#parts + 1] = { "  LocalSet", "Comment" }
    end
    -- the first frame of this task a jump can go to
    local first = (t.stack and t.stack[1]) or (t.tree and t.tree.file and t.tree) or nil
    push(parts, first and { file = first.file, line = first.line } or nil)
    for _, f in ipairs(t.stack or {}) do
      push({ { "    at " }, { f.name, "Function" }, { "  " .. where(f.file, f.line), "Directory" } }, {
        file = f.file,
        line = f.line,
      })
    end
    node(t.tree, 2)
  end
  return lines, marks, jumps
end

local function panel_win()
  if not (state.buf and vim.api.nvim_buf_is_valid(state.buf)) then
    return nil
  end
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_get_buf(w) == state.buf then
      return w
    end
  end
  return nil
end

local function paint(lines, marks, jumps)
  if not (state.buf and vim.api.nvim_buf_is_valid(state.buf)) then
    return
  end
  state.jumps = jumps
  vim.bo[state.buf].modifiable = true
  vim.api.nvim_buf_set_lines(state.buf, 0, -1, false, lines)
  vim.bo[state.buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(state.buf, ns, 0, -1)
  for _, m in ipairs(marks) do
    pcall(vim.api.nvim_buf_set_extmark, state.buf, ns, m.line, m.col, { end_col = m.end_col, hl_group = m.group })
  end
end

local function message(text)
  paint({ text }, { { line = 0, col = 0, end_col = #text, group = "Comment" } }, {})
end

--- Draw a fetched result into the panel buffer.
function M.show(data)
  state.data = data
  paint(M.render(data))
end

--- Read the program again and redraw.
function M.refresh(cb)
  if state.busy then
    return
  end
  state.busy = true
  M.fetch(vim.schedule_wrap(function(data)
    state.busy = false
    M.show(data)
    if cb then
      cb(data)
    end
  end))
end

--- Open the source of the panel line under the cursor in another window.
function M.jump()
  local panel = vim.api.nvim_get_current_win()
  local target = state.jumps[vim.api.nvim_win_get_cursor(panel)[1]]
  if not target then
    return
  end
  if not vim.uv.fs_stat(target.file) then
    return notify("the source file is not on this machine: " .. target.file, vim.log.levels.WARN)
  end
  local code
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    local b = vim.api.nvim_win_get_buf(w)
    if w ~= panel and vim.bo[b].buftype == "" and vim.api.nvim_win_get_config(w).relative == "" then
      code = w
      break
    end
  end
  if code then
    vim.api.nvim_set_current_win(code)
  else
    vim.cmd("aboveleft split")
  end
  vim.cmd.edit(vim.fn.fnameescape(target.file))
  vim.api.nvim_win_set_cursor(0, { math.min(target.line, vim.api.nvim_buf_line_count(0)), 0 })
  vim.cmd("normal! zz^")
end

local function ensure_buffer()
  if state.buf and vim.api.nvim_buf_is_valid(state.buf) then
    return
  end
  state.buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(state.buf, BUFNAME)
  vim.bo[state.buf].bufhidden = "hide"
  vim.bo[state.buf].filetype = "xynoasync"
  vim.bo[state.buf].modifiable = false
  local function map(lhs, rhs, desc)
    vim.keymap.set("n", lhs, rhs, { buffer = state.buf, silent = true, nowait = true, desc = desc })
  end
  map("r", function()
    M.refresh()
  end, "Refresh the tasks")
  map("<CR>", M.jump, "Go to the source line")
  map("<2-LeftMouse>", M.jump, "Go to the source line")
  map("q", M.close, "Close the task view")
end

local function follow_session()
  local dap = require("dap")
  local key = "xyno_async_panel"
  local timer
  dap.listeners.after.event_stopped[key] = function()
    -- a snapshot's own pause draws itself (state.busy); any other stop, the user's pause included, is read
    if state.busy or not panel_win() then
      return
    end
    timer = timer or assert(vim.uv.new_timer())
    timer:stop()
    timer:start(
      250,
      0,
      vim.schedule_wrap(function()
        if panel_win() and dap.session() and dap.session().stopped_thread_id then
          M.refresh()
        end
      end)
    )
  end
  local function over()
    vim.schedule(function()
      if panel_win() then
        state.data = nil
        message("The debug session ended.")
      end
    end)
  end
  dap.listeners.after.event_terminated[key] = over
  dap.listeners.after.event_exited[key] = over
end

function M.close()
  local w = panel_win()
  if w then
    if #vim.api.nvim_tabpage_list_wins(0) > 1 then
      vim.api.nvim_win_close(w, true)
    else
      vim.api.nvim_win_set_buf(w, vim.api.nvim_create_buf(true, false))
    end
  end
end

local told = {}

--- Once per project and editor session: a debug session started in a file with `#[tokio::main]` /
--- `#[tokio::test]` says where the tasks are. Returns whether it spoke.
function M.hint(buf)
  buf = buf or vim.api.nvim_get_current_buf()
  local found = false
  for _, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
    if line:match("^%s*#%[tokio::main") or line:match("^%s*#%[tokio::test") then
      found = true
      break
    end
  end
  local file = vim.api.nvim_buf_get_name(buf)
  local project = found and (vim.fs.root(file, "Cargo.toml") or vim.fs.dirname(file))
  if not project or told[project] then
    return false
  end
  told[project] = true
  notify("async program: <leader>dT (:AsyncTasks) lists every tokio task with the line it is waiting at")
  return true
end

--- Open (or refresh) the panel; the cursor stays in the code window.
function M.open(cb)
  local ok = pcall(require, "dap")
  if not ok then
    return notify("nvim-dap is not installed", vim.log.levels.ERROR)
  end
  ensure_buffer()
  if not panel_win() then
    local back = vim.api.nvim_get_current_win()
    if require("config.narrow").is_narrow() then
      vim.cmd(("botright %dsplit"):format(math.max(10, math.floor(vim.o.lines * 0.4))))
    else
      vim.cmd(("botright %dvsplit"):format(math.max(50, math.min(90, math.floor(vim.o.columns * 0.45)))))
    end
    local w = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(w, state.buf)
    local wo = vim.wo[w][0]
    wo.number, wo.relativenumber, wo.wrap, wo.spell, wo.list = false, false, false, false, false
    wo.signcolumn, wo.foldcolumn, wo.statuscolumn, wo.cursorline = "no", "0", "", true
    vim.api.nvim_set_current_win(back)
    message("Reading the program's tasks…")
  end
  follow_session()
  M.refresh(cb)
end

return M
