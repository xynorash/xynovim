-- Line numbers (lua/config/line_numbers.lua): every mode read back from the screen grid, the smart switching in
-- insert mode and unfocused windows, wrapped / virtual lines, folds and the fold click, the signs that share the
-- gutter, the fixed column widths, special windows left alone, the command and keys, persistence, colours.
--
-- The grid tests run in an embedded child Neovim with the full config (real input, real mode changes, the real
-- event loop); the runner's own editor cannot enter insert mode from inside a test.
local H = require("xynotest.helpers")

local state_file = vim.fn.stdpath("state") .. "/xynovim/line_numbers.json"

-- ------------------------------------------------------------------ the child editor

local Child = {}
Child.__index = Child

local children = {}

--- opts: cmd = list of --cmd arguments, cols, lines, keep_state
local function start(opts)
  opts = opts or {}
  if not opts.keep_state then
    os.remove(state_file)
  end
  local cmd = { vim.v.progpath, "--embed", "--headless" }
  for _, c in ipairs(opts.cmd or {}) do
    vim.list_extend(cmd, { "--cmd", c })
  end
  local chan = vim.fn.jobstart(cmd, { rpc = true, cwd = H.tmpdir() })
  H.ok(chan > 0, "child started")
  local c = setmetatable({ chan = chan }, Child)
  children[#children + 1] = c
  c:lua(
    [[
    vim.o.columns, vim.o.lines = ...
    vim.wait(100)
    vim.api.nvim_exec_autocmds("User", { pattern = "VeryLazy", modeline = false })
    vim.wait(2000, function() return package.loaded["which-key"] ~= nil end, 20)
    vim.wait(200)
    vim.o.swapfile = false
    -- satellite.nvim's scrollbar floats draw marks on the right edge of each window: not the gutter
    pcall(vim.cmd, "SatelliteDisable")
  ]],
    opts.cols or 80,
    opts.lines or 24
  )
  return c
end

function Child:lua(code, ...)
  return vim.rpcrequest(self.chan, "nvim_exec_lua", code, { ... })
end

function Child:cmd(c)
  self:lua("vim.cmd(...)", c)
end

function Child:input(keys)
  vim.rpcrequest(self.chan, "nvim_input", keys)
end

function Child:mode()
  return vim.rpcrequest(self.chan, "nvim_get_mode").mode
end

function Child:wait_mode(prefix)
  H.wait_for(function()
    return vim.startswith(self:mode(), prefix)
  end, 5000, "mode " .. prefix)
end

function Child:stop()
  pcall(vim.fn.jobstop, self.chan)
end

--- Open a file of `n` lines "fn f<i>() {}" (or the given lines) with the cursor on line `at`.
function Child:file(n, at, name)
  local dir = H.tmpdir()
  local lines = n
  if type(n) == "number" then
    lines = {}
    for i = 1, n do
      lines[i] = "fn f" .. i .. "() {}"
    end
  end
  -- .conf: no language server, so no float of it can sit on the cells that are read back
  local path = dir .. "/" .. (name or "a.conf")
  vim.fn.writefile(lines, path)
  self:lua(
    [[
    local path, at = ...
    vim.cmd.edit(vim.fn.fnameescape(path))
    vim.wait(100)
    vim.api.nvim_win_set_cursor(0, { at, 0 })
  ]],
    path,
    at or 1
  )
  return path
end

--- The gutter (the first `textoff` cells) of screen rows 1..n of the window `win` (0 = current).
function Child:gutter(n, win)
  return self:lua(
    [[
    local n, win = ...
    vim.wait(30)
    vim.cmd("redraw!")
    win = win == 0 and vim.api.nvim_get_current_win() or win
    local info = vim.fn.getwininfo(win)[1]
    local out = {}
    for r = 0, n - 1 do
      local s = {}
      for c = 0, info.textoff - 1 do
        s[#s + 1] = vim.fn.screenstring(info.winrow + r, info.wincol + c)
      end
      out[#out + 1] = table.concat(s)
    end
    return out
  ]],
    n,
    win or 0
  )
end

function Child:textoff()
  return self:lua([[vim.cmd("redraw!"); return vim.fn.getwininfo(vim.api.nvim_get_current_win())[1].textoff]])
end

function Child:rnu(win)
  return self:lua(
    "local w = ...; return vim.wo[w == 0 and vim.api.nvim_get_current_win() or w].relativenumber",
    win or 0
  )
end

local function padl(s, w)
  return string.rep(" ", w - vim.api.nvim_strwidth(tostring(s))) .. s
end

--- gutter of "both": 2 sign cells, number (6), space, distance (2), space, git (2)
local function both(abs, rel, sign, git, width)
  return (sign or "  ") .. padl(abs, width or 6) .. " " .. padl(rel, 2) .. " " .. (git or "  ")
end

--- gutter of the single-column modes; `width` = 4 in windows narrower than 70 columns
local function one(n, sign, git, width)
  return (sign or "  ") .. padl(n, width or 6) .. " " .. (git or "  ")
end

--- expected rows for lines 1..count with the cursor on `at`
local function rows(mode, count, at, width)
  local out = {}
  for i = 1, count do
    local d = math.abs(i - at)
    if mode == "both" then
      out[i] = both(i, d == 0 and "▸" or d, nil, nil, width)
    elseif mode == "hybrid" then
      out[i] = one(d == 0 and i or d, nil, nil, width)
    elseif mode == "relative" then
      out[i] = one(d, nil, nil, width)
    elseif mode == "absolute" then
      out[i] = one(i, nil, nil, width)
    elseif mode == "interval" then
      out[i] = one((i % 10 == 0 or d == 0) and i or "", nil, nil, width)
    elseif mode == "off" then
      out[i] = "      "
    end
  end
  return out
end

after_each(function()
  for _, c in ipairs(children) do
    c:stop()
  end
  children = {}
  os.remove(state_file)
end)

-- ------------------------------------------------------------------ modes

describe("modes on the screen grid", function()
  it("'both' is the default: position and distance on every line, the cursor line marked", function()
    local c = start()
    c:file(200, 6)
    H.eq(rows("both", 12, 6), c:gutter(12))
    H.ok(c:rnu(), "the code window has 'relativenumber' (so cursor moves redraw the column)")
    H.eq(false, c:lua("return vim.go.relativenumber"), "the global option is left off")
    H.eq("both", c:lua("return require('config.line_numbers').mode()"))
    -- moving the cursor updates every distance and never moves the text
    c:input("4j")
    H.wait_for(function()
      return c:lua("return vim.api.nvim_win_get_cursor(0)[1]") == 10
    end)
    H.eq(rows("both", 12, 10), c:gutter(12))
    H.eq(14, c:textoff())
  end)

  it("hybrid, relative, absolute, interval and off", function()
    local c = start()
    c:file(200, 6)
    for _, mode in ipairs({ "hybrid", "relative", "absolute", "interval", "off" }) do
      c:cmd("XynoLineNumbers " .. mode)
      c:lua("vim.api.nvim_win_set_cursor(0, { 6, 0 })")
      H.eq(rows(mode, 12, 6), c:gutter(12), mode)
      H.eq(mode ~= "absolute" and mode ~= "off", c:rnu(), mode .. ": 'relativenumber'")
    end
    c:cmd("XynoLineNumbers both")
    H.eq(rows("both", 12, 6), c:gutter(12), "and back")
  end)

  it("interval follows the cursor and its step is configurable", function()
    local c = start({ cmd = { "let g:xynovim_line_numbers = { 'mode': 'interval', 'interval': 5 }" } })
    c:file(200, 7)
    local want = {}
    for i = 1, 12 do
      want[i] = one((i % 5 == 0 or i == 7) and i or "")
    end
    H.eq(want, c:gutter(12))
    c:input("j")
    want[7], want[8] = one(""), one(8)
    H.wait_for(function()
      return vim.deep_equal(want, c:gutter(12))
    end, 3000, "the old cursor line loses its number")
  end)

  it("interval also numbers the last line (as VS Code does)", function()
    local c = start({ cmd = { "let g:xynovim_line_numbers = 'interval'" } })
    c:file(13, 1)
    local g = c:gutter(13)
    H.eq(one(13), g[13])
    H.eq(one(""), g[12])
  end)

  it("wrapped and virtual lines get no number", function()
    local c = start()
    c:file({ "fn a() {}", "// " .. string.rep("w", 150), "fn b() {}", "fn c() {}" }, 1)
    c:lua([[
      vim.wo.wrap = true
      local ns = vim.api.nvim_create_namespace("virt_spec")
      vim.api.nvim_buf_set_extmark(0, ns, 2, 0, { virt_lines = { { { "virtual line", "Comment" } } } })
    ]])
    local blank = string.rep(" ", 14)
    H.eq({
      both(1, "▸"),
      both(2, 1),
      blank, -- wrapped part of line 2
      blank,
      both(3, 2),
      blank, -- virtual line
      both(4, 3),
    }, c:gutter(7))
  end)

  it("a closed fold counts as one line, shows its icon, and clicking the column toggles it", function()
    local c = start()
    c:file(30, 1)
    c:lua([[
      vim.wo.foldmethod = "manual"
      vim.cmd("3,6fold")
      vim.api.nvim_win_set_cursor(0, { 9, 0 })
      vim.o.mouse = "a"
    ]])
    local g = c:gutter(7)
    H.eq(both(1, 5), g[1])
    H.eq(both(2, 4), g[2])
    H.eq("       3  3 ", g[3]:sub(1, #"       3  3 "), "line 3 is 3 lines up, the fold counts as one")
    H.ok(g[3]:sub(-6) ~= "      " and g[3] ~= both(3, 3), "fold icon beside the closed fold: " .. vim.inspect(g[3]))
    H.eq(both(7, 2), g[4])
    H.eq(both(8, 1), g[5])
    -- a click on the gutter of the folded row opens the fold (snacks' click handler is kept)
    vim.rpcrequest(c.chan, "nvim_input_mouse", "left", "press", "", 0, 2, 4)
    vim.rpcrequest(c.chan, "nvim_input_mouse", "left", "release", "", 0, 2, 4)
    H.wait_for(function()
      return c:lua("return vim.fn.foldclosed(3)") == -1
    end, 3000, "the click opens the fold")
  end)
end)

-- ------------------------------------------------------------------ the rest of the gutter

describe("what shares the gutter keeps working", function()
  it("diagnostic, breakpoint, stopped line, mark and git signs beside the numbers", function()
    local c = start()
    local dir = H.tmpdir()
    local lines = {}
    for i = 1, 20 do
      lines[i] = "fn f" .. i .. "() {}"
    end
    vim.fn.writefile(lines, dir .. "/s.rs")
    H.git(dir, "init", "-q")
    H.git(dir, "add", "s.rs")
    H.git(dir, "-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-qm", "i")
    lines[9] = "fn changed() {}"
    vim.fn.writefile(lines, dir .. "/s.rs")
    c:lua(
      [[
      local path = ...
      vim.cmd.edit(path)
      vim.wait(100)
      vim.api.nvim_win_set_cursor(0, { 1, 0 })
      local ns = vim.api.nvim_create_namespace("signs_spec")
      vim.diagnostic.set(ns, 0, { { lnum = 2, col = 0, message = "boom", severity = vim.diagnostic.severity.ERROR } })
      require("lazy").load({ plugins = { "nvim-dap" } })
      vim.api.nvim_win_set_cursor(0, { 5, 0 })
      require("dap").toggle_breakpoint()
      vim.fn.sign_place(0, "dap_pos", "DapStopped", vim.api.nvim_get_current_buf(), { lnum = 7, priority = 22 })
      vim.api.nvim_buf_set_mark(0, "a", 11, 0, {})
      vim.api.nvim_win_set_cursor(0, { 1, 0 })
    ]],
      dir .. "/s.rs"
    )
    local want = function(g)
      for _, i in ipairs({ 3, 5, 7, 11 }) do
        if not g[i]:sub(1, 8):match("%S") then
          return false
        end
      end
      return g[9]:find("▎", 1, true) ~= nil
    end
    local g
    H.wait_for(function()
      g = c:gutter(12)
      return want(g)
    end, 8000, "all signs drawn: " .. vim.inspect(g))
    for i = 1, 12 do
      -- number and distance are the same with and without a sign on the line
      H.eq(both(i, i == 1 and "▸" or i - 1):sub(3, -3), vim.fn.strcharpart(g[i], 2, 10), "numbers of line " .. i)
    end
    H.eq("a", vim.trim(vim.fn.strcharpart(g[11], 0, 2)), "mark letter")
    H.eq(14, c:textoff())
  end)

  it("the numbers of the debugger's stopped line are readable on its band", function()
    local c = start()
    c:file(20, 1)
    c:lua([[
      require("lazy").load({ plugins = { "nvim-dap" } })
      -- the sign is redefined after nvim-dap loads (LazyVim): a redraw in between must not stick
      local def = vim.fn.sign_getdefined("DapStopped")[1]
      vim.fn.sign_define("DapStopped", { text = "->", texthl = def.texthl, linehl = def.linehl, numhl = def.numhl })
      vim.cmd("redraw!")
      vim.api.nvim_eval_statusline(vim.wo.statuscolumn, { winid = 0, use_statuscol_lnum = 7 })
      vim.fn.sign_define("DapStopped", def)
      vim.fn.sign_place(0, "dap_pos", "DapStopped", vim.api.nvim_get_current_buf(), { lnum = 7, priority = 22 })
    ]])
    local r = c:lua([[
      vim.wait(200)
      local function eval(lnum)
        local e = vim.api.nvim_eval_statusline(vim.wo.statuscolumn, { winid = 0, use_statuscol_lnum = lnum, highlights = true })
        return vim.tbl_map(function(h) return h.group end, e.highlights)
      end
      local hl = function(n) return vim.api.nvim_get_hl(0, { name = n, link = false }) end
      return { stopped = eval(7), plain = eval(8), fg = hl("XynoLineNrStopped").fg, band = hl("DapStoppedLine").bg }
    ]])
    H.has(r.stopped, "XynoLineNrStopped")
    H.not_ok(vim.tbl_contains(r.stopped, "XynoLineNrAbs"))
    H.has(r.plain, "XynoLineNrAbs")
    local ratio = require("island").ratio(("#%06x"):format(r.fg), ("#%06x"):format(r.band))
    H.ok(ratio >= 4.5, ("on the stopped band: %.2f:1"):format(ratio))
  end)

  it("coverage signs", function()
    local c = start()
    local dir = H.tmpdir()
    vim.fn.mkdir(dir .. "/src", "p")
    vim.fn.mkdir(dir .. "/target", "p")
    vim.fn.writefile({ "[package]", 'name = "cov"', 'version = "0.1.0"' }, dir .. "/Cargo.toml")
    vim.fn.writefile({ "fn a() {}", "fn b() {}", "fn c() {}" }, dir .. "/src/lib.rs")
    local file = vim.uv.fs_realpath(dir .. "/src/lib.rs")
    vim.fn.writefile({ "SF:" .. file, "DA:1,1", "DA:2,0", "end_of_record" }, dir .. "/target/lcov.info")
    c:lua(
      [[
      local dir = ...
      vim.cmd.cd(dir)
      vim.cmd.edit(dir .. "/src/lib.rs")
      vim.wait(200)
      vim.cmd("CoverageLoad")
      vim.wait(200)
      vim.cmd("CoverageShow")
      vim.api.nvim_win_set_cursor(0, { 3, 0 })
    ]],
      dir
    )
    local g
    H.wait_for(function()
      g = c:gutter(3)
      return g[1]:sub(1, 6):match("%S") and g[2]:sub(1, 6):match("%S")
    end, 8000, "coverage signs: " .. vim.inspect(g))
    H.match(g[1], "1  2", true)
    H.match(g[2], "2  1", true)
  end)
end)

-- ------------------------------------------------------------------ widths

describe("fixed column widths", function()
  it("9, 99, 999, 9999 and 100000 lines: the same text column in every numbered mode", function()
    local c = start()
    local seen = {}
    for _, n in ipairs({ 9, 99, 999, 9999, 100000 }) do
      c:file(n, math.min(n, 5), "f" .. n .. ".conf")
      for mode, width in pairs({ both = 14, hybrid = 11, absolute = 11, interval = 11, relative = 11 }) do
        c:cmd("XynoLineNumbers " .. mode)
        H.eq(width, c:textoff(), n .. " lines, " .. mode)
      end
      c:cmd("XynoLineNumbers both")
      c:lua("vim.cmd('normal! G')")
      H.eq(14, c:textoff(), n .. " lines, at the end")
      seen[#seen + 1] = c:gutter(1)[1]
    end
    H.match(seen[5], "  99979 21 ", true, "the last screen of 100000 lines shows six digits")
  end)

  it("a tall window gets a wider distance column, and a narrower gutter is used when it shrinks", function()
    local c = start({ lines = 130 })
    c:file(500, 1)
    H.eq(15, c:textoff())
    H.eq("       1   ▸   ", c:gutter(1)[1])
    c:lua("vim.o.lines = 24")
    H.wait_for(function()
      return c:textoff() == 14
    end, 3000, "shrinks back after the resize")
  end)

  it("min_digits narrows the gutter; longer files widen it", function()
    local c = start({ cmd = { "let g:xynovim_line_numbers = { 'min_digits': 3 }" } })
    c:file(99, 1)
    H.eq(11, c:textoff())
    c:file(12345, 1, "b.conf")
    H.eq(13, c:textoff())
  end)
end)

-- ------------------------------------------------------------------ narrow windows

describe("startup", function()
  it("a file given on the command line starts with the numbers, and one opened from the dashboard too", function()
    local dir = H.tmpdir()
    local lines = {}
    for i = 1, 40 do
      lines[i] = "fn f" .. i .. "() {}"
    end
    vim.fn.writefile(lines, dir .. "/arg.conf")
    os.remove(state_file)
    local chan = vim.fn.jobstart({ vim.v.progpath, "--embed", "--headless", dir .. "/arg.conf" }, { rpc = true })
    local c = setmetatable({ chan = chan }, Child)
    children[#children + 1] = c
    c:lua([[vim.wait(200); pcall(vim.cmd, "SatelliteDisable")]])
    H.eq(rows("both", 5, 1), c:gutter(5))

    local d = start()
    d:lua("Snacks.dashboard({ buf = 0, win = 0 })") -- what Snacks does on a start without a file
    H.eq("snacks_dashboard", d:lua("return vim.bo.filetype"))
    H.eq(false, d:rnu())
    d:cmd("edit " .. dir .. "/arg.conf")
    H.wait_for(function()
      return d:rnu()
    end, 3000, "numbers after the dashboard")
    H.eq(14, d:textoff())
  end)
end)

-- ------------------------------------------------------------------ narrow windows

describe("narrow windows", function()
  it("a narrow window keeps room for the code: at most four number cells", function()
    local c = start({ cols = 60 })
    c:file(200, 6)
    H.eq(rows("both", 8, 6, 4), c:gutter(8))
    H.eq(12, c:textoff())
  end)

  it("'both' shows hybrid below min_width and comes back", function()
    local c = start()
    c:file(200, 6)
    c:cmd("vsplit")
    H.wait_for(function()
      return vim.deep_equal(rows("hybrid", 8, 6, 4), c:gutter(8))
    end, 3000, "hybrid in a 40-column window: " .. vim.inspect(c:gutter(8)))
    c:cmd("only")
    H.wait_for(function()
      return vim.deep_equal(rows("both", 8, 6), c:gutter(8))
    end, 3000, "both again at 80 columns")
  end)

  it("min_width = 0 keeps 'both' in a narrow window", function()
    local c = start({ cmd = { "let g:xynovim_line_numbers = { 'min_width': 0 }" } })
    c:file(200, 6)
    c:cmd("vsplit")
    H.eq(rows("both", 8, 6, 4), c:gutter(8))
  end)
end)

-- ------------------------------------------------------------------ smart switching

describe("smart switching", function()
  it("hybrid and relative show absolute numbers in insert and replace mode", function()
    local c = start()
    c:file(200, 6)
    for _, mode in ipairs({ "hybrid", "relative" }) do
      c:cmd("XynoLineNumbers " .. mode)
      for _, key in ipairs({ "i", "R" }) do
        c:input(key)
        c:wait_mode(key)
        H.eq(rows("absolute", 8, 6), c:gutter(8), mode .. " in " .. key)
        H.eq(11, c:textoff())
        c:input("<Esc>")
        c:wait_mode("n")
        H.eq(rows(mode, 8, 6), c:gutter(8), mode .. " after " .. key)
      end
      -- <C-c> leaves insert mode without InsertLeave
      c:input("i")
      c:wait_mode("i")
      c:input("<C-c>")
      c:wait_mode("n")
      H.eq(rows(mode, 8, 6), c:gutter(8), mode .. " after CTRL-C")
    end
  end)

  it("'both' does not switch (the position is already there)", function()
    local c = start()
    c:file(200, 6)
    c:input("i")
    c:wait_mode("i")
    H.eq(rows("both", 8, 6), c:gutter(8))
    c:input("<Esc>")
  end)

  it("unfocused windows and an unfocused terminal show absolute numbers", function()
    local c = start({ cols = 150 }) -- two windows of 70+ columns
    c:file(200, 6)
    c:cmd("XynoLineNumbers hybrid")
    local first = c:lua("return vim.api.nvim_get_current_win()")
    c:cmd("vsplit")
    local second = c:lua("return vim.api.nvim_get_current_win()")
    H.eq(rows("absolute", 8, 6), c:gutter(8, first), "the other window")
    H.eq(rows("hybrid", 8, 6), c:gutter(8, second), "the focused one")
    c:cmd("wincmd p")
    H.eq(rows("hybrid", 8, 6), c:gutter(8, first), "after moving")
    H.eq(rows("absolute", 8, 6), c:gutter(8, second))
    c:cmd("doautocmd FocusLost")
    H.eq(rows("absolute", 8, 6), c:gutter(8, first), "terminal lost focus")
    c:cmd("doautocmd FocusGained")
    H.eq(rows("hybrid", 8, 6), c:gutter(8, first))
  end)

  it("smart_cmdline (off by default): absolute while a ':' command is typed", function()
    local c = start({ cmd = { "let g:xynovim_line_numbers = { 'mode': 'hybrid', 'smart_cmdline': v:true }" } })
    c:file(200, 6)
    c:input(":")
    c:wait_mode("c")
    H.wait_for(function()
      return c:rnu() == false
    end, 3000, "absolute in the command line")
    c:input("<Esc>")
    c:wait_mode("n")
    H.eq(rows("hybrid", 8, 6), c:gutter(8))
    local d = start({ cmd = { "let g:xynovim_line_numbers = 'hybrid'" } })
    d:file(200, 6)
    d:input(":")
    d:wait_mode("c")
    H.eq(true, d:rnu(), "off by default")
    d:input("<Esc>")
  end)

  it("both switches are configurable", function()
    local c = start({
      cols = 150,
      cmd = { "let g:xynovim_line_numbers = { 'mode': 'hybrid', 'smart_insert': v:false, 'smart_unfocused': v:false }" },
    })
    c:file(200, 6)
    local first = c:lua("return vim.api.nvim_get_current_win()")
    c:cmd("vsplit")
    H.eq(rows("hybrid", 8, 6), c:gutter(8, first))
    c:input("i")
    c:wait_mode("i")
    H.eq(rows("hybrid", 8, 6), c:gutter(8))
  end)
end)

-- ------------------------------------------------------------------ special windows

describe("special windows keep their look", function()
  --- what the window's gutter renders must be what LazyVim alone renders there
  local CHECK = [[
    local win = vim.api.nvim_get_current_win()
    local stc = vim.wo[win].statuscolumn
    if stc == "" or vim.wo[win].relativenumber then
      return { stc = stc, rnu = vim.wo[win].relativenumber }
    end
    local function eval(s)
      return vim.api.nvim_eval_statusline(s, { winid = win, use_statuscol_lnum = 1 }).str
    end
    return { stc = stc, rnu = false, ours = eval(stc), lazyvim = eval("%!v:lua.LazyVim.statuscolumn()") }
  ]]

  local function untouched(c, what)
    local r = c:lua(CHECK)
    H.eq(false, r.rnu, what .. ": 'relativenumber'")
    if r.ours then
      H.eq(r.lazyvim, r.ours, what .. ": gutter")
    end
  end

  it("help, quickfix, terminal, neo-tree, a float and a scratch buffer", function()
    local c = start({ cols = 140, lines = 40 })
    c:file(200, 6)
    c:cmd("help options")
    untouched(c, "help")
    c:cmd("close")
    c:cmd("call setqflist([{'filename': expand('%:p'), 'lnum': 3, 'text': 'x'}]) | copen")
    untouched(c, "quickfix")
    c:cmd("cclose")
    c:cmd("split | terminal")
    untouched(c, "terminal")
    c:cmd("close!")
    c:cmd("cd %:p:h") -- or neo-tree asks whether to change the directory
    c:cmd("Neotree focus")
    H.wait_for(function()
      return c:lua("return vim.bo.filetype") == "neo-tree"
    end, 8000, "neo-tree open")
    untouched(c, "neo-tree")
    c:cmd("Neotree close")
    c:lua([[
      local buf = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "a", "b", "c" })
      vim.api.nvim_open_win(buf, true, { relative = "editor", row = 2, col = 2, width = 20, height = 5 })
    ]])
    untouched(c, "float without style=minimal")
    c:cmd("close")
    c:lua(
      "local buf = vim.api.nvim_get_current_buf(); vim.api.nvim_open_win(buf, true, { relative = 'editor', row = 2, col = 2, width = 30, height = 5 })"
    )
    untouched(c, "float showing a code buffer")
    c:cmd("close")
    c:cmd("enew | setlocal buftype=nofile")
    H.wait_for(function()
      return c:rnu() == false
    end, 3000, "a scratch buffer loses the inherited option")
    untouched(c, "scratch buffer")
    c:cmd("buffer #")
    H.wait_for(function()
      return c:rnu()
    end, 3000, "the code buffer gets it back")
  end)

  it("treesitter-context's line numbers follow the gutter", function()
    local c = start()
    c:file(200, 50)
    local s =
      c:lua("return vim.api.nvim_eval_statusline(vim.wo.statuscolumn, { winid = 0, use_statuscol_lnum = 3 }).str")
    H.eq(both(3, 47), s)
  end)

  it("a big file (native column) follows the mode too", function()
    local c = start()
    local lines = {}
    for i = 1, 30000 do
      lines[i] = "// " .. string.rep("x", 70) .. i
    end
    c:file(lines, 5, "big.rs")
    H.eq("bigfile", c:lua("return vim.bo.filetype"))
    H.ok(c:rnu())
    c:cmd("XynoLineNumbers absolute")
    H.not_ok(c:rnu())
    c:cmd("XynoLineNumbers off")
    H.eq(false, c:lua("return vim.wo.number"))
    c:cmd("XynoLineNumbers both")
    H.eq(true, c:lua("return vim.wo.number"))
    H.ok(c:rnu())
  end)

  it("'nonumber' set by hand stays", function()
    local c = start()
    c:file(200, 6)
    c:cmd("setlocal nonumber")
    c:cmd("doautocmd WinEnter")
    H.not_ok(c:rnu())
    H.eq("    ", c:gutter(1)[1]:sub(1, 4))
    H.eq(false, c:lua("return vim.wo.number"))
  end)
end)

-- ------------------------------------------------------------------ command, keys, persistence

describe("command and keys", function()
  it(":XynoLineNumbers completes, reports, cycles, toggles and rejects a wrong mode", function()
    local c = start()
    c:file(200, 6)
    H.eq(
      { "both", "hybrid", "relative", "absolute", "interval", "off", "cycle", "toggle", "status", "reset" },
      c:lua("return vim.fn.getcompletion('XynoLineNumbers ', 'cmdline')")
    )
    H.eq({ "relative", "reset" }, c:lua("return vim.fn.getcompletion('XynoLineNumbers re', 'cmdline')"))
    local text = c:lua("return require('config.line_numbers').describe()")
    H.match(text, "mode: both (from the config; configured: both)", true)
    H.match(text, "this window: shows both; column widths: number 6, relative 2", true)
    H.match(text, state_file, true)
    local mode = function()
      return c:lua("return require('config.line_numbers').mode()")
    end
    local seen = {}
    for _ = 1, 5 do
      c:cmd("XynoLineNumbers cycle")
      seen[#seen + 1] = mode()
    end
    H.eq({ "hybrid", "relative", "absolute", "interval", "both" }, seen)
    c:cmd("XynoLineNumbers relative")
    c:cmd("XynoLineNumbers toggle")
    H.eq("off", mode())
    c:cmd("XynoLineNumbers toggle")
    H.eq("relative", mode())
    c:cmd("XynoLineNumbers sideways")
    H.eq("relative", mode())
    H.wait_for(function()
      return c:lua([[
        local out = { vim.api.nvim_exec2("messages", { output = true }).output }
        for _, n in ipairs(Snacks.notifier.get_history()) do out[#out + 1] = n.msg end
        return table.concat(out, "\n")
      ]]):find("unknown mode sideways", 1, true)
    end, 5000, "the error")
  end)

  it("<leader>uL cycles and <leader>ul switches off and back, labelled in which-key", function()
    local c = start({ cols = 120, lines = 40 })
    c:file(200, 6)
    local mode = function()
      return c:lua("return require('config.line_numbers').mode()")
    end
    c:input(" uL")
    H.wait_for(function()
      return mode() == "hybrid"
    end, 5000, "<leader>uL: " .. mode())
    c:input(" ul")
    H.wait_for(function()
      return mode() == "off"
    end, 5000, "<leader>ul off")
    c:input(" ul")
    H.wait_for(function()
      return mode() == "hybrid"
    end, 5000, "<leader>ul on again")
    c:input(" u")
    local screen
    H.wait_for(function()
      screen = c:lua([[
        vim.cmd("redraw!")
        local out = {}
        for r = 1, vim.o.lines do
          local s = {}
          for col = 1, vim.o.columns do s[#s + 1] = vim.fn.screenstring(r, col) end
          out[#out + 1] = table.concat(s)
        end
        return table.concat(out, "\n")
      ]])
      return screen:find("Line Numbers: cycle mode", 1, true)
    end, 8000, "which-key popup: " .. tostring(screen))
    H.no_match(screen, "Relative Number", true)
    H.match(screen, "Disable Line Numbers", true)
    c:input("<Esc>")
  end)
end)

describe("persistence and configuration", function()
  it("a choice made at run time survives a restart, and reset returns to the configured mode", function()
    local c = start()
    c:file(50, 1)
    c:cmd("XynoLineNumbers hybrid")
    local data = vim.json.decode(table.concat(vim.fn.readfile(state_file), "\n"))
    H.eq({ mode = "hybrid", last = "hybrid" }, data)
    c:stop()
    local d = start({ keep_state = true })
    d:file(50, 1)
    H.eq("hybrid", d:lua("return require('config.line_numbers').mode()"))
    H.match(d:lua("return require('config.line_numbers').describe()"), "saved choice", true)
    d:cmd("XynoLineNumbers reset")
    H.eq("both", d:lua("return require('config.line_numbers').mode()"))
    H.eq(0, vim.fn.filereadable(state_file))
  end)

  it("'off' and the mode to come back to are saved too", function()
    local c = start()
    c:cmd("XynoLineNumbers relative")
    c:cmd("XynoLineNumbers off")
    c:stop()
    local d = start({ keep_state = true })
    H.eq("off", d:lua("return require('config.line_numbers').mode()"))
    d:cmd("XynoLineNumbers toggle")
    H.eq("relative", d:lua("return require('config.line_numbers').mode()"))
  end)

  it("vim.g.xynovim_line_numbers sets the mode; a saved choice wins; a broken state file is ignored", function()
    local cfg = { "let g:xynovim_line_numbers = 'relative'" }
    local c = start({ cmd = cfg })
    H.eq("relative", c:lua("return require('config.line_numbers').mode()"))
    c:cmd("XynoLineNumbers absolute")
    c:stop()
    local d = start({ cmd = cfg, keep_state = true })
    H.eq("absolute", d:lua("return require('config.line_numbers').mode()"))
    d:stop()
    vim.fn.writefile({ "{not json" }, state_file)
    local e = start({ cmd = cfg, keep_state = true })
    H.eq("relative", e:lua("return require('config.line_numbers').mode()"))
  end)

  it("bad values are reported and replaced by the defaults", function()
    local c = start({ cmd = { "let g:xynovim_line_numbers = { 'mode': 'diagonal', 'interval': 1, 'colour': 'red' }" } })
    H.eq("both", c:lua("return require('config.line_numbers').mode()"))
    H.eq(10, c:lua("return require('config.line_numbers').read_config().interval"))
    local msgs
    H.wait_for(function()
      msgs = c:lua("return vim.api.nvim_exec2('messages', { output = true }).output")
      local hist = c:lua([[
        return vim.tbl_map(function(n) return n.msg end, Snacks.notifier.get_history())
      ]])
      msgs = msgs .. table.concat(hist, "\n")
      return msgs:find("invalid mode", 1, true) and msgs:find("invalid colour", 1, true)
    end, 5000, "warnings: " .. tostring(msgs))
  end)
end)

-- ------------------------------------------------------------------ colours

describe("colours", function()
  local function ratio(a, b)
    return require("island").ratio(("#%06x"):format(a), ("#%06x"):format(b))
  end
  local function hl(name)
    return vim.api.nvim_get_hl(0, { name = name, link = false })
  end

  for _, variant in ipairs({
    { "island-dark", nil },
    { "island-light", nil },
    { "island-dark", "high" },
    { "island-light", "high" },
  }) do
    local scheme, contrast = variant[1], variant[2]
    it(("%s%s: current >= 4.5:1, others >= 3:1"):format(scheme, contrast and " high contrast" or ""), function()
      vim.g.xynovim_contrast = contrast
      vim.cmd.colorscheme(scheme)
      vim.wait(100)
      -- the editor background: transparency may have removed Normal's, the theme's own is the surface
      local bg = hl("Normal").bg or (scheme == "island-light" and 0xffffff or 0x1e1f22)
      local line = hl("CursorLine").bg
      local floor = contrast and 7 or 3
      local seen = {}
      for _, group in ipairs({ "XynoLineNrAbs", "XynoLineNrRel", "XynoLineNrAbove", "XynoLineNrBelow" }) do
        local r = ratio(hl(group).fg, bg)
        seen[#seen + 1] = ("%s %.2f"):format(group, r)
        H.ok(r >= floor, ("%s: %.2f:1"):format(group, r))
      end
      local cur = hl("XynoLineNrCurrent")
      local r_line, r_bg = ratio(cur.fg, line), ratio(cur.fg, bg)
      H.ok(r_line >= math.max(floor, 4.5), ("current on the caret row: %.2f:1"):format(r_line))
      H.ok(r_bg >= math.max(floor, 4.5), ("current on the background: %.2f:1"):format(r_bg))
      H.ok(cur.bold, "the current number is bold (not colour alone)")
      H.ok(cur.bg == nil, "no own background: the caret row and the stopped line show through")
      if contrast then
        H.ok(hl("XynoLineNrRel").bold, "high contrast: the two columns do not differ by colour alone")
      else
        H.ok(hl("XynoLineNrAbs").fg ~= hl("XynoLineNrRel").fg, "the two columns differ")
      end
      io.stdout:write(("   %s %s: %s, current %.2f\n"):format(scheme, contrast or "", table.concat(seen, ", "), r_line))
      vim.g.xynovim_contrast = nil
      vim.cmd.colorscheme("island-dark")
    end)
  end

  it("another colorscheme falls back to its own line number groups", function()
    vim.cmd.colorscheme("habamax")
    H.eq(hl("CursorLineNr"), hl("XynoLineNrCurrent"))
    H.eq(hl("LineNr"), hl("XynoLineNrAbs"))
    vim.cmd.colorscheme("island-dark")
  end)
end)

describe("checkhealth", function()
  it("reports the mode and that the statuscolumn is in place", function()
    vim.cmd("checkhealth xynovim")
    local buf = vim.api.nvim_get_current_buf()
    local text
    H.wait_for(function()
      text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
      return text:find("xynovim: line numbers", 1, true)
    end, 30000, ":checkhealth xynovim output")
    H.match(text, "mode: both", true)
    H.match(text, "statuscolumn wraps LazyVim's", true)
    vim.cmd("silent! close")
  end)
end)
