-- xyno-timeout: 300
-- Debug keys and the step bar (config/dap_controls.lua): the standard keys (F5 F9 F10 F11 S-F11 S-F5, JetBrains
-- F7 F8) drive a REAL codelldb session through nvim's own input, and the winbar shows the controls while the
-- session lives, fits a narrow window and is clickable.
local H = require("xynotest.helpers")
local C = require("config.dap_controls")

local KEYS = { "<F5>", "<S-F5>", "<F6>", "<F7>", "<F8>", "<S-F8>", "<F9>", "<F10>", "<F11>", "<S-F11>" }
-- what a terminal without the kitty keyboard protocol sends for Shift-F<n>
local ALIASES = { ["<S-F5>"] = "<F17>", ["<S-F11>"] = "<F23>", ["<S-F8>"] = "<F20>" }

describe("debug keys", function()
  it("are mapped from the start, in both spellings a terminal can send", function()
    H.very_lazy()
    for _, key in ipairs(KEYS) do
      for _, lhs in ipairs({ key, ALIASES[key] }) do
        local map = vim.fn.maparg(lhs, "n", false, true)
        H.match(map.desc or "", "^Debug: ", false, lhs .. " is not mapped")
        H.match(vim.fn.maparg(lhs, "i", false, true).desc or "", "^Debug: ", false, lhs .. " in insert mode")
      end
    end
  end)
end)

describe("step bar (pure)", function()
  local function text(parts)
    local t = {}
    for _, p in ipairs(parts) do
      t[#t + 1] = p[1]
    end
    return table.concat(t)
  end

  it("names every control with its key, and drops words before controls in a narrow window", function()
    local full = text(C.parts("stopped", "breakpoint", 200))
    for _, want in ipairs({ "Stopped: breakpoint", "F5 Continue", "F10 Over", "F11 Into", "S-F11 Out", "S-F5 Stop" }) do
      H.match(full, want, true)
    end
    -- a Ghostty window opens at 93 columns: every control keeps its name there
    local ghostty = text(C.parts("stopped", "breakpoint", 93))
    for _, want in ipairs({ "breakpoint", "F5 Continue", "F10 Over", "F11 Into", "S-F11 Out", "Restart", "S-F5 Stop" }) do
      H.match(ghostty, want, true)
    end
    H.ok(vim.api.nvim_strwidth(ghostty) <= 93)
    for _, width in ipairs({ 80, 60, 40, 24 }) do
      local parts = C.parts("stopped", "breakpoint", width)
      local shown, actions = text(parts), 0
      H.ok(vim.api.nvim_strwidth(shown) <= width, width .. " columns: " .. shown)
      for _, p in ipairs(parts) do
        actions = actions + (p[2] and 1 or 0)
      end
      H.eq(6, actions, "every control stays at " .. width)
    end
    H.match(text(C.parts("running", nil, 200)), "F6 Pause", true)
  end)
end)

describe("step over on an MSVC build (pure)", function()
  local C2 = require("config.dap_controls")
  local function session(line, reason)
    local stepped = {}
    local s = {
      stopped_thread_id = 1,
      xyno_stop_reason = reason or "step",
      current_frame = { name = "a::count", line = line, source = { path = "main.rs" } },
      _step = function(self, what)
        stepped[#stepped + 1] = what
        C2.note_step(self, {}, true) -- what the request wrapper does
        self.current_frame = vim.deepcopy(self.current_frame) -- the next stop: a new frame, the same line
      end,
    }
    return s, stepped
  end

  --- A step from line 6 that ends on `line`: how often it is repeated (the adapter stops there every time).
  local function repeats(line, reason, arguments, windows)
    local s, stepped = session(6, reason)
    C2.note_step(s, arguments or {}, windows ~= false)
    s.current_frame = { name = "a::count", line = line, source = { path = "main.rs" } }
    for _ = 1, 500 do
      local before = #stepped
      C2.finish_line_step(s)
      vim.wait(20, function()
        return #stepped > before
      end, 1)
      if #stepped == before then
        break
      end
    end
    return #stepped, stepped
  end

  it("goes on while the step ends on the line it started on, and not for ever", function()
    local n, stepped = repeats(6)
    H.eq(100, n)
    H.eq("next", stepped[1])
  end)

  -- F10 pressed again before the last stop's scopes are answered: that answer is not the step's
  it("waits for the step's own stop when the answer for the one before arrives first", function()
    local s, stepped = session(6, "breakpoint")
    C2.note_step(s, {}, true)
    C2.finish_line_step(s) -- the scopes of the stop the step started from
    s.xyno_stop_reason = "step"
    s.current_frame = { name = "a::count", line = 6, source = { path = "main.rs" } }
    C2.finish_line_step(s)
    vim.wait(200, function()
      return #stepped > 0
    end, 1)
    H.eq({ "next" }, stepped)
  end)

  it("stops on another line, a breakpoint, an instruction step, and where lines are stepped whole", function()
    H.eq(0, repeats(7))
    H.eq(0, repeats(6, "breakpoint"))
    H.eq(0, repeats(6, "step", { granularity = "instruction" }))
    H.eq(0, repeats(6, "step", {}, false))
  end)
end)

describe("the debuggee's terminal on Windows (pure)", function()
  -- nvim-dap hands a finished terminal buffer to the next session, and Neovim on Windows dies starting a job
  -- in one (3 runs of 3 on windows-latest, never with a new buffer)
  it("the debuggee terminals of ended sessions are dropped before a launch, others are kept", function()
    local DV = require("config.dap_values")
    H.very_lazy()
    require("lazy").load({ plugins = { "nvim-dap" } })
    local dap = require("dap")
    local function terminal(cmd, dap_type)
      local buf = vim.api.nvim_create_buf(false, true)
      local job = vim.api.nvim_buf_call(buf, function()
        return vim.fn.jobstart(cmd, { term = true })
      end)
      vim.b[buf]["dap-type"] = dap_type
      return buf, job
    end
    local quick = H.is_win and { "cmd.exe", "/c", "echo done" } or { "true" }
    local slow = H.is_win and { "cmd.exe", "/c", "ping -n 30 127.0.0.1" } or { "sleep", "30" }
    local done, done_job = terminal(quick, "codelldb")
    local other = terminal(quick, nil)
    -- a session that has ended, its program not seen to exit yet; and one that is still debugging
    local ending = terminal(slow, "codelldb")
    local running, job = terminal(slow, "codelldb")
    vim.fn.jobwait({ done_job }, 10000)
    local sessions = dap.sessions
    dap.sessions = function()
      return { { term_buf = nil, children = { { term_buf = running, children = {} } } } }
    end
    DV.drop_old_terminals(false)
    local untouched = vim.api.nvim_buf_is_valid(done)
    DV.drop_old_terminals(true)
    dap.sessions = sessions
    H.ok(untouched, "where reuse works the buffer stays")
    H.not_ok(vim.api.nvim_buf_is_valid(done), "the terminal of an ended session")
    H.not_ok(vim.api.nvim_buf_is_valid(ending), "the one whose program is still going down")
    H.ok(vim.api.nvim_buf_is_valid(other), "not a debuggee's")
    H.ok(vim.api.nvim_buf_is_valid(running), "a live session's")
    vim.fn.jobstop(job)
    vim.fn.jobwait({ job }, 10000)
    vim.api.nvim_buf_delete(running, { force = true })
    vim.api.nvim_buf_delete(other, { force = true })
  end)
end)

local S

local function need()
  H.need_rust()
  if not H.mason_bin("codelldb") then
    H.skip_file("Mason's codelldb is not installed")
  end
end

local MAIN = table.concat({
  "fn double(v: u32) -> u32 {",
  "    let twice = v * 2;", -- 2
  "    twice",
  "}",
  "",
  "fn main() {",
  "    let a = 1;", -- 7
  "    let b = double(a);", -- 8
  "    let c = b + 1;", -- 9
  "    let d = c + 1;", -- 10
  -- two threads: a pause must not ask which one is meant
  -- the second thread has run by the time line 12 is reached: it reported in
  "    let (up, ready) = std::sync::mpsc::channel(); std::thread::spawn(move || { up.send(()).unwrap(); std::thread::park() }); ready.recv().unwrap();", -- 11
  "    std::thread::sleep(std::time::Duration::from_secs(30));", -- 12
  '    println!("{d}");',
  "}",
  "",
}, "\n")

local function session_setup()
  need()
  if not S then
    local dir = vim.uv.fs_realpath(H.tmpdir())
    vim.fn.mkdir(dir .. "/src", "p")
    vim.fn.writefile({ "[package]", 'name = "keys"', 'version = "0.1.0"', 'edition = "2021"' }, dir .. "/Cargo.toml")
    vim.fn.writefile(vim.split(MAIN, "\n"), dir .. "/src/main.rs")
    local b = vim.system({ "cargo", "build" }, { cwd = dir, text = true }):wait(180000)
    H.eq(0, b.code, "building: " .. (b.stderr or ""))
    S = { dir = dir, main = dir .. "/src/main.rs", bin = dir .. "/target/debug/keys" .. (H.is_win and ".exe" or "") }
  end
  vim.cmd("silent! only")
  vim.o.columns, vim.o.lines = 200, 40
  vim.cmd.cd(vim.fn.fnameescape(S.dir))
  vim.cmd.edit(vim.fn.fnameescape(S.main))
  H.very_lazy()
  return S
end

local function press(keys)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), "mx", false)
end

local function at(line, timeout)
  local dap = require("dap")
  H.wait_for(function()
    local s = dap.session()
    return s and s.stopped_thread_id and s.current_frame and s.current_frame.line == line
  end, timeout or 30000, "a stop on line " .. line)
  return dap.session()
end

local function bar_windows()
  return vim.tbl_filter(C.has_bar, vim.api.nvim_list_wins())
end

local function bar_text(win)
  return vim.api.nvim_eval_statusline(C.winbar(), { winid = win, use_winbar = true }).str
end

after_each(function()
  local ok, dap = pcall(require, "dap")
  if ok then
    pcall(function()
      dap.terminate()
      require("dap.breakpoints").clear()
      H.wait_for(function()
        return dap.session() == nil
      end, 15000, "the session to end")
    end)
  end
end)

describe("debug keys and step bar (real codelldb)", function()
  local function start()
    local s0 = session_setup()
    require("lazy").load({ plugins = { "nvim-dap", "mason-nvim-dap.nvim" } })
    require("lazy.core.config").plugins["mason-nvim-dap.nvim"].opts.handlers.codelldb({
      name = "codelldb",
      adapters = require("mason-nvim-dap.mappings.adapters").codelldb,
      configurations = require("mason-nvim-dap.mappings.configurations").codelldb,
      filetypes = require("mason-nvim-dap.mappings.filetypes").codelldb,
    })
    local dap = require("dap")
    -- F5 without a session starts the first launch configuration the user picks
    local select = vim.ui.select
    local program = vim.fn.input
    vim.ui.select = function(items, _, on_choice)
      on_choice(items[1])
    end
    vim.fn.input = function()
      return s0.bin
    end
    vim.api.nvim_win_set_cursor(0, { 7, 0 })
    press("<F9>")
    H.eq(1, vim.tbl_count(require("dap.breakpoints").get()), "F9 sets a breakpoint")
    press("<F5>")
    local ok, err = pcall(at, 7, 90000)
    vim.ui.select, vim.fn.input = select, program
    assert(ok, err)
    return dap
  end

  it("F5 F9 F10 F11 S-F11 drive the program; the bar is there while stopped", function()
    start()
    press("<F10>")
    at(8)
    local win = vim.api.nvim_get_current_win()
    H.wait_for(function()
      return #bar_windows() == 1
    end, 5000, "no step bar")
    win = bar_windows()[1]
    H.eq(S.main, vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(win)))
    H.match(bar_text(win), "F10", true)
    H.match(bar_text(win), "Stopped", true)
    -- the grid shows it (the first row of the window)
    vim.cmd("redraw!")
    local pos = vim.api.nvim_win_get_position(win)
    local row = {}
    for col = 1, vim.api.nvim_win_get_width(win) do
      row[#row + 1] = vim.fn.screenstring(pos[1] + 1, pos[2] + col)
    end
    H.match(table.concat(row), "F5 Continue", true)
    press("<F11>")
    at(2)
    press("<S-F11>")
    at(8)
    press("<F8>") -- JetBrains step over
    at(9)
    -- a click on "Over" in the bar (the handler the winbar names)
    _G.XynoDapClick(2, 1, "l", "")
    at(10)
  end)

  it("F6 pauses a running program, S-F5 stops it and the bar goes", function()
    local dap = start()
    -- stop once with both threads alive: the session then knows two, and must still not ask which to pause
    vim.api.nvim_win_set_cursor(0, { 12, 0 })
    press("<F9>")
    press("<F5>")
    at(12)
    local listing
    H.wait_for(function()
      if vim.tbl_count(dap.session().threads) > 1 then
        return true
      end
      if not listing then
        listing = true
        dap.session():update_threads(function() -- what the stack panel does when it lists them
          listing = false
        end)
      end
    end, 10000, "two threads")
    press("<F5>") -- runs into the 30 s sleep
    H.wait_for(function()
      local s = dap.session()
      return s and not s.stopped_thread_id
    end, 20000, "the program to run")
    local win
    H.wait_for(function()
      win = bar_windows()[1]
      return win and bar_text(win):find("Running", 1, true)
    end, 5000, "no running bar")
    vim.wait(500) -- the second thread is up
    local asked
    local select = vim.ui.select
    vim.ui.select = function(_, opts)
      asked = opts.prompt or true
    end
    press("<F6>")
    local ok, err = pcall(H.wait_for, function()
      local s = dap.session()
      return s and s.stopped_thread_id
    end, 20000, "F6 to pause")
    vim.ui.select = select
    H.eq(nil, asked, "F6 asked a question")
    assert(ok, err)
    press("<S-F5>")
    H.wait_for(function()
      return dap.session() == nil
    end, 20000, "S-F5 to end the session")
    H.wait_for(function()
      return #bar_windows() == 0
    end, 5000, "the bar stayed after the session")
  end)

  -- Neovim on Windows died with an access violation when the debugger's windows closed just before the
  -- program in its terminal ended (config/dap_values.lua, `settle_terminal`): 4 runs of 4 on windows-latest
  it("ends session after session with the debugger open, and Neovim lives", function()
    for i = 1, 6 do
      local dap = start()
      H.ok(dap.session().term_buf, "the program runs in a terminal")
      H.wait_for(function()
        return #vim.fn.win_findbuf(dap.session().term_buf) > 0
      end, 5000, "the terminal on screen in round " .. i)
      dap.terminate()
      H.wait_for(function()
        return dap.session() == nil
      end, 20000, "session " .. i .. " to end")
      require("dap.breakpoints").clear()
      vim.wait(300)
    end
  end)

  it("keeps a winbar the window had before", function()
    start()
    H.wait_for(function()
      return #bar_windows() == 1
    end, 5000, "no step bar")
    local win = bar_windows()[1]
    require("dap").terminate()
    H.wait_for(function()
      return #bar_windows() == 0
    end, 10000, "bar stayed")
    vim.api.nvim_set_option_value("winbar", "mine", { win = win, scope = "local" })
    C.refresh()
    H.eq("mine", vim.api.nvim_get_option_value("winbar", { win = win, scope = "local" }))
    vim.api.nvim_set_option_value("winbar", "", { win = win, scope = "local" })
  end)
end)
