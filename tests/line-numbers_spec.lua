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

-- Notification popups lie over the top rows of a window: where there is no clipboard tool (the CI runner)
-- xyno-clipboard says so in one. Run in the child right before cells of the screen are read.
local DISMISS_POPUPS = [[
  pcall(function() require("noice").cmd("dismiss") end)
  pcall(function() require("snacks").notifier.hide() end)
]]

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
  return self:lua([[
    local n, win = ...
    vim.wait(30)
    ]] .. DISMISS_POPUPS .. [[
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
  ]], n, win or 0)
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

--- gutter of the single-column modes: padded to the width of "both" (6 + 1 + 2 = 9), so switching modes does
--- not move the text; `width` = 6 in windows narrower than min_width, where "both" cannot show
local function one(n, sign, git, width)
  return (sign or "  ") .. padl(n, width or 9) .. " " .. (git or "  ")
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
      out[i] = one("", nil, nil, width)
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
        -- the two sign cells (not the number beside them): snacks refreshes its signs every 50 ms
        if vim.trim(vim.fn.strcharpart(g[i], 0, 2)) == "" then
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

  it("a mark on the stopped line keeps the DapStopped arrow beside it, and the numbers stay bright", function()
    local c = start()
    c:file(20, 1)
    local r = c:lua([[
      require("lazy").load({ plugins = { "nvim-dap" } })
      vim.api.nvim_buf_set_mark(0, "a", 7, 0, {})
      vim.fn.sign_place(0, "dap_pos", "DapStopped", vim.api.nvim_get_current_buf(), { lnum = 7, priority = 22 })
      vim.wait(200)
      vim.cmd("redraw!")
      local function eval(lnum)
        local e = vim.api.nvim_eval_statusline(vim.wo.statuscolumn, { winid = 0, use_statuscol_lnum = lnum, highlights = true })
        return { str = e.str, groups = vim.tbl_map(function(h) return h.group end, e.highlights) }
      end
      return { stopped = eval(7), plain = eval(8) }
    ]])
    local arrow = c:lua([[return vim.fn.strcharpart(vim.fn.sign_getdefined("DapStopped")[1].text, 0, 1)]])
    H.eq(arrow .. "a", vim.fn.strcharpart(r.stopped.str, 0, 2), "the arrow and the mark")
    H.has(r.stopped.groups, "XynoLineNrStopped")
    H.not_ok(vim.tbl_contains(r.stopped.groups, "XynoLineNrAbs"), "absolute number not dim")
    H.not_ok(vim.tbl_contains(r.stopped.groups, "XynoLineNrBelow"), "distance not dim")
    H.has(r.plain.groups, "XynoLineNrAbs")
    -- and the line loses the highlight when the debugger moves on
    local after = c:lua([[
      vim.fn.sign_unplace("dap_pos")
      vim.wait(100)
      vim.cmd("redraw!")
      local e = vim.api.nvim_eval_statusline(vim.wo.statuscolumn, { winid = 0, use_statuscol_lnum = 7, highlights = true })
      return vim.tbl_map(function(h) return h.group end, e.highlights)
    ]])
    H.not_ok(vim.tbl_contains(after, "XynoLineNrStopped"))
  end)

  it("a mark does not hide the breakpoint or a diagnostic on its line: both are drawn", function()
    local c = start()
    c:file(20, 1)
    c:lua([[
      require("lazy").load({ plugins = { "nvim-dap" } })
      vim.api.nvim_win_set_cursor(0, { 4, 0 })
      require("dap").toggle_breakpoint()
      vim.api.nvim_buf_set_mark(0, "b", 4, 0, {})
      local ns = vim.api.nvim_create_namespace("signs_spec")
      vim.diagnostic.set(ns, 0, { { lnum = 8, col = 0, message = "boom", severity = vim.diagnostic.severity.ERROR } })
      vim.api.nvim_buf_set_mark(0, "c", 9, 0, {})
      vim.api.nvim_buf_set_mark(0, "d", 12, 0, {})
      vim.api.nvim_win_set_cursor(0, { 1, 0 })
    ]])
    local dot = c:lua([[return vim.fn.strcharpart(vim.fn.sign_getdefined("DapBreakpoint")[1].text, 0, 1)]])
    local g
    H.wait_for(function()
      g = c:gutter(14)
      return g[4]:find("b", 1, true) and g[9]:find("c", 1, true) and g[12]:find("d", 1, true)
    end, 8000, "marks drawn")
    H.eq(dot .. "b", vim.fn.strcharpart(g[4], 0, 2), "breakpoint and mark")
    local err = c:lua(
      [[return vim.fn.strcharpart(
      vim.api.nvim_buf_get_extmarks(0, -1, { 8, 0 }, { 8, -1 }, { type = "sign", details = true })[1][4].sign_text, 0, 1)]]
    )
    H.eq(err .. "c", vim.fn.strcharpart(g[9], 0, 2), "diagnostic and mark")
    H.eq("d ", vim.fn.strcharpart(g[12], 0, 2), "a mark alone is as before")
    H.eq(both(9, 8):sub(3, -3), vim.fn.strcharpart(g[9], 2, 10), "the numbers did not move")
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

-- ------------------------------------------------------------------ diff windows

--- textoff, 'relativenumber' and gutter of every diff window of the tab, left to right
local DIFF_WINS = DISMISS_POPUPS
  .. [[
  vim.cmd("redraw!")
  local out = {}
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.wo[w].diff then
      local info = vim.fn.getwininfo(w)[1]
      local cells = {}
      for col = 0, info.textoff - 1 do
        cells[#cells + 1] = vim.fn.screenstring(info.winrow + (info.winbar or 0) + 1, info.wincol + col)
      end
      out[#out + 1] = {
        textoff = info.textoff,
        rnu = vim.wo[w].relativenumber,
        width = info.width,
        col = info.wincol,
        row2 = table.concat(cells),
        buftype = vim.bo[vim.api.nvim_win_get_buf(w)].buftype,
      }
    end
  end
  table.sort(out, function(a, b) return a.col < b.col end)
  return out
]]

local function git_file(lines)
  local dir = H.tmpdir()
  local text = {}
  for i = 1, lines do
    text[i] = "fn f" .. i .. "() {}"
  end
  vim.fn.writefile(text, dir .. "/s.conf")
  H.git(dir, "init", "-q")
  H.git(dir, "add", "s.conf")
  H.git(dir, "-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-qm", "i")
  text[30] = "fn changed() {}"
  vim.fn.writefile(text, dir .. "/s.conf")
  return dir .. "/s.conf"
end

local function diffthis(c)
  c:lua(
    [[
    vim.cmd.edit(...)
    require("lazy").load({ plugins = { "gitsigns.nvim" } })
    vim.wait(5000, function() return (vim.b.gitsigns_status_dict or {}).changed == 1 end, 20)
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    vim.cmd("Gitsigns diffthis HEAD")
  ]],
    git_file(40)
  )
  local wins
  local ok = vim.wait(8000, function()
    wins = c:lua(DIFF_WINS)
    return #wins == 2 and wins[1].textoff == wins[2].textoff and wins[1].rnu and wins[2].rnu
  end, 20)
  H.ok(ok, "both diff sides alike: " .. vim.inspect(wins))
  -- put the bound cursors of both sides on line 1
  c:input("Ggg")
  vim.wait(200)
  return c:lua(DIFF_WINS)
end

describe("diff windows: both sides in the same format", function()
  it("gitsigns diffthis: the revision buffer (buftype=nowrite) has the same numbers", function()
    local c = start({ cols = 180 })
    local wins = diffthis(c)
    H.eq("nowrite", wins[1].buftype)
    H.eq({ 14, 14 }, { wins[1].textoff, wins[2].textoff })
    -- screen row 2 of each side: diff mode folds the unchanged lines, so it is line 24, one fold below the cursor
    -- (the last two cells are the git sign, which only the working side has)
    H.eq(both(24, 1):sub(1, -3), vim.fn.strcharpart(wins[1].row2, 0, 12))
    H.eq(both(24, 1):sub(1, -3), vim.fn.strcharpart(wins[2].row2, 0, 12))
    c:cmd("XynoLineNumbers hybrid")
    local after = c:lua(DIFF_WINS)
    H.eq(after[1].textoff, after[2].textoff, "hybrid")
  end)

  it("a narrow pair (49 and 50 columns): both sides fall back together", function()
    local c = start({ cols = 100 })
    local wins
    c:lua([[vim.cmd.edit(...); vim.api.nvim_win_set_cursor(0, { 1, 0 })]], git_file(40))
    c:cmd("vertical diffsplit " .. git_file(40))
    H.wait_for(function()
      wins = c:lua(DIFF_WINS)
      return #wins == 2 and wins[1].textoff == wins[2].textoff
    end, 5000, "alike: " .. vim.inspect(wins))
    H.ok((wins[1].width < 50) ~= (wins[2].width < 50), "one side each side of min_width: " .. vim.inspect(wins))
    H.eq(wins[1].row2, wins[2].row2)
    -- diffoff: each window decides by its own width again
    c:cmd("diffoff!")
    H.wait_for(function()
      local t = c:lua([[
        vim.cmd("redraw!")
        return vim.tbl_map(function(w) return vim.fn.getwininfo(w)[1].textoff end, vim.api.nvim_tabpage_list_wins(0))
      ]])
      table.sort(t)
      return vim.deep_equal(t, { 11, 14 })
    end, 3000, "own widths after diffoff")
  end)

  it("hybrid in a diff: the sides switch together (focus inside the diff is not 'unfocused')", function()
    local c = start({ cols = 90 }) -- 'both' is hybrid in two 45-column windows
    c:lua([[vim.cmd.edit(...); vim.api.nvim_win_set_cursor(0, { 1, 0 })]], git_file(40))
    c:cmd("vertical diffsplit " .. git_file(40))
    local function sides(want, what)
      local wins
      local ok = vim.wait(5000, function()
        wins = c:lua(DIFF_WINS)
        return #wins == 2 and wins[1].rnu == want and wins[2].rnu == want
      end, 20)
      H.ok(ok, what .. ": " .. vim.inspect(wins))
    end
    sides(true, "both sides relative")
    c:cmd("wincmd w")
    sides(true, "the other side focused")
    c:input("i")
    c:wait_mode("i")
    sides(false, "insert mode: both absolute")
    c:input("<Esc>")
    c:wait_mode("n")
    sides(true, "and back")
    c:cmd("botright new") -- leave the diff
    sides(false, "focus outside the diff: both absolute")
    c:cmd("wincmd p")
    sides(true, "focus back")
    c:cmd("doautocmd FocusLost")
    sides(false, "terminal lost focus")
  end)

  it("'diffthis' and 'diffoff' on a scratch buffer (:DiffOrig) switch the numbers on and off", function()
    local c = start({ cols = 180 })
    c:file(50, 1)
    c:cmd("vertical new | setlocal buftype=nofile | call setline(1, ['fn f1() {}', 'x'])")
    H.wait_for(function()
      return c:rnu() == false
    end, 3000, "scratch without diff: left alone")
    c:cmd("diffthis")
    H.wait_for(function()
      return c:rnu()
    end, 3000, "numbers in diff mode")
    c:cmd("diffoff")
    H.wait_for(function()
      return c:rnu() == false
    end, 3000, "and gone after diffoff")
  end)

  it("a gitsigns revision buffer without diff mode (:Gitsigns show) is code too", function()
    local c = start()
    c:lua(
      [[
      vim.cmd.edit(...)
      require("lazy").load({ plugins = { "gitsigns.nvim" } })
      vim.wait(5000, function() return (vim.b.gitsigns_status_dict or {}).changed == 1 end, 20)
      vim.cmd("Gitsigns show HEAD:%") -- the file at HEAD (a plain 'show HEAD' is the commit, as in git show)
    ]],
      git_file(40)
    )
    H.wait_for(function()
      return c:lua("return vim.api.nvim_buf_get_name(0)"):find("^gitsigns://") and c:rnu()
    end, 8000, "revision buffer numbered")
    H.eq(14, c:textoff())
  end)
end)

-- ------------------------------------------------------------------ widths

describe("fixed column widths", function()
  it("9, 99, 999, 9999 and 100000 lines: the same text column in every mode", function()
    local c = start()
    local seen = {}
    for _, n in ipairs({ 9, 99, 999, 9999, 100000 }) do
      c:file(n, math.min(n, 5), "f" .. n .. ".conf")
      for _, mode in ipairs({ "both", "hybrid", "absolute", "interval", "relative", "off" }) do
        c:cmd("XynoLineNumbers " .. mode)
        H.eq(14, c:textoff(), n .. " lines, " .. mode)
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

  it("a tall window: a 9-line file and a long one have the same text column", function()
    local c = start({ lines = 130 })
    c:file(500, 1)
    local long = c:textoff()
    c:file(9, 1, "short.conf")
    H.eq(long, c:textoff())
  end)

  it("stable_width = false keeps each mode as narrow as it can be", function()
    local c = start({ cmd = { "let g:xynovim_line_numbers = { 'stable_width': v:false }" } })
    c:file(200, 6)
    H.eq(14, c:textoff())
    c:cmd("XynoLineNumbers hybrid")
    H.eq(11, c:textoff())
    c:cmd("XynoLineNumbers off")
    H.eq(6, c:textoff())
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
  it("9999 and 100000 lines in a narrow window: the same text column, in every mode", function()
    for _, cols in ipairs({ 60, 40 }) do
      local c = start({ cols = cols })
      local want = cols == 60 and 14 or 11
      for _, n in ipairs({ 9, 9999, 100000 }) do
        c:file(n, 5, "f" .. n .. ".conf")
        for _, mode in ipairs({ "both", "hybrid", "absolute", "off" }) do
          c:cmd("XynoLineNumbers " .. mode)
          H.eq(want, c:textoff(), ("%d columns, %d lines, %s"):format(cols, n, mode))
        end
      end
    end
  end)

  it("'both' shows hybrid below min_width and comes back", function()
    local c = start()
    c:file(200, 6)
    c:cmd("vsplit")
    H.wait_for(function()
      return vim.deep_equal(rows("hybrid", 8, 6, 6), c:gutter(8))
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
    H.eq(rows("both", 8, 6), c:gutter(8))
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
        H.eq(14, c:textoff())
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
    -- a header more than 99 lines above: the distance takes room from the absolute number's padding
    c:file(400, 250, "long.conf")
    local far =
      c:lua("return vim.api.nvim_eval_statusline(vim.wo.statuscolumn, { winid = 0, use_statuscol_lnum = 1 }).str")
    H.eq("      1 249   ", far)
    H.eq(vim.api.nvim_strwidth(both(1, 1)), vim.api.nvim_strwidth(far), "same width")
    -- no room left at all (six digits and three): a mark, not a blank
    c:file(100300, 100300, "huge.conf")
    local full =
      c:lua("return vim.api.nvim_eval_statusline(vim.wo.statuscolumn, { winid = 0, use_statuscol_lnum = 100000 }).str")
    H.eq(both(100000, "++"), full)
  end)

  it("a big file (snacks bigfile) has the same gutter as any other file, in every mode", function()
    local c = start()
    local lines = {}
    for i = 1, 30000 do
      lines[i] = "// " .. string.rep("x", 70) .. i
    end
    c:file(lines, 6, "big.rs")
    H.eq("bigfile", c:lua("return vim.bo.filetype"))
    local function check(mode, count)
      count = count or 12
      c:cmd("XynoLineNumbers " .. mode)
      c:lua("vim.fn.winrestview({ topline = 1, lnum = 6, col = 0 })")
      H.wait_for(function()
        return vim.deep_equal(rows(mode, count, 6), c:gutter(count))
      end, 3000, mode)
      H.eq(14, c:textoff(), mode)
    end
    for _, mode in ipairs({ "both", "hybrid", "relative", "absolute", "interval", "off", "both" }) do
      check(mode)
    end
    -- to a normal file and back: the text does not jump, and the window option comes back
    c:file(200, 6)
    H.eq(14, c:textoff())
    c:cmd("buffer big.rs")
    check("both")
    c:cmd("split")
    check("interval", 9) -- half the height
  end)

  it("'nonumber' set by hand stays", function()
    local c = start()
    c:file(200, 6)
    c:cmd("setlocal nonumber")
    c:cmd("doautocmd WinEnter")
    H.not_ok(c:rnu())
    -- (snacks caches its column, number included, for up to 50 ms)
    H.wait_for(function()
      return c:gutter(1)[1]:sub(1, 4) == "    "
    end, 3000, "no number drawn")
    H.eq(false, c:lua("return vim.wo.number"))
  end)
end)

-- ------------------------------------------------------------------ command, keys, persistence

describe("command and keys", function()
  it(":XynoLineNumbers completes, reports, cycles, toggles and rejects a wrong mode", function()
    local c = start()
    c:file(200, 6)
    H.eq(
      { "both", "hybrid", "relative", "absolute", "interval", "off", "cycle", "toggle", "wrapped", "status", "reset" },
      c:lua("return vim.fn.getcompletion('XynoLineNumbers ', 'cmdline')")
    )
    H.eq({ "relative", "reset" }, c:lua("return vim.fn.getcompletion('XynoLineNumbers re', 'cmdline')"))
    local text = c:lua("return require('config.line_numbers').describe()")
    H.match(text, "mode: both (from the config; configured: both)", true)
    H.match(text, "this window: shows both; column widths: number 6, relative 2", true)
    H.match(text, vim.fs.normalize(state_file), true) -- the report writes one spelling (Windows)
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
      require("lazy").load({ plugins = { "nvim-dap" } })
      local band = hl("DapStoppedLine").bg
      local stopped = ratio(hl("XynoLineNrStopped").fg, band)
      H.ok(stopped >= math.max(floor, 4.5), ("stopped line numbers on its band: %.2f:1"):format(stopped))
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

-- Relative distance in screen lines (`wrapped`, as Zed's wrapped relative numbers): every screen row of a
-- wrapped line has its own distance, and a counted j / k moves that many screen lines.
describe("wrapped screen lines as the relative distance", function()
  local long = string.rep("word ", 24) -- 120 cells: three rows beside a 14-cell gutter in 60 columns
  local lines = { "first", long, "third", "fourth", "fifth" }

  local function wrapped(cmd)
    local c = start({ cols = 60, cmd = { cmd or "lua vim.g.xynovim_line_numbers = { wrapped = true }" } })
    c:file(lines, 1)
    c:cmd("setlocal wrap")
    return c
  end

  local function cont(rel)
    return "  " .. string.rep(" ", 6) .. " " .. padl(rel, 2) .. "   "
  end

  local function wait_gutter(c, want)
    local got
    H.wait_for(function()
      got = c:gutter(#want)
      return vim.deep_equal(want, got)
    end, 4000)
    H.eq(want, got)
  end

  it("numbers every screen row from the cursor's, also while it moves inside a wrapped line", function()
    local c = wrapped()
    wait_gutter(c, { both(1, "▸"), both(2, 1), cont(2), cont(3), both(3, 4), both(4, 5) })
    c:input("gj") -- onto line 2
    wait_gutter(c, { both(1, 1), both(2, "▸"), cont(1), cont(2), both(3, 3) })
    c:input("gj") -- its second row: the line number of the cursor does not change
    wait_gutter(c, { both(1, 2), both(2, 1), cont("▸"), cont(1), both(3, 2) })
    c:input("gj")
    wait_gutter(c, { both(1, 3), both(2, 2), cont(1), cont("▸"), both(3, 1) })
    c:input("gk")
    wait_gutter(c, { both(1, 2), both(2, 1), cont("▸"), cont(1), both(3, 2) })
  end)

  it("a counted j / k moves that many screen lines; a virtual line is not one", function()
    local c = wrapped()
    c:lua([[
      vim.api.nvim_buf_set_extmark(0, vim.api.nvim_create_namespace("v"), 1, 0,
        { virt_lines = { { { "a virtual line" } } } })
    ]])
    wait_gutter(c, { both(1, "▸"), both(2, 1), cont(2), cont(3), string.rep(" ", 14), both(3, 4) })
    c:input("4j")
    H.wait_for(function()
      return c:lua("return vim.api.nvim_win_get_cursor(0)[1]") == 3
    end, 4000, "4j reaches the line numbered 4")
    c:input("2k")
    H.wait_for(function()
      return c:lua("return vim.api.nvim_win_get_cursor(0)[1]") == 2
    end, 4000, "2k goes back up into the wrapped line")
    H.eq(1, c:lua("return math.floor((vim.fn.virtcol('.') - 1) / (vim.api.nvim_win_get_width(0) - 14))"))
  end)

  it("off by default; :XynoLineNumbers wrapped switches it and gives j / k back", function()
    local c = wrapped("lua vim.g.xynovim_line_numbers = {}")
    local before = c:lua([[return { vim.fn.maparg("j", "n"), vim.fn.maparg("k", "x") }]])
    wait_gutter(c, { both(1, "▸"), both(2, 1), string.rep(" ", 14), string.rep(" ", 14), both(3, 2) })
    c:cmd("XynoLineNumbers wrapped")
    wait_gutter(c, { both(1, "▸"), both(2, 1), cont(2), cont(3), both(3, 4) })
    H.eq("gj", c:lua([[return vim.fn.maparg("j", "n")]]))
    c:cmd("XynoLineNumbers wrapped")
    wait_gutter(c, { both(1, "▸"), both(2, 1), string.rep(" ", 14), string.rep(" ", 14), both(3, 2) })
    H.eq(before, c:lua([[return { vim.fn.maparg("j", "n"), vim.fn.maparg("k", "x") }]]))
  end)

  it("is part of the saved choice, and counts screen lines in hybrid and relative too", function()
    local c = wrapped("lua vim.g.xynovim_line_numbers = {}")
    c:cmd("XynoLineNumbers wrapped")
    c:cmd("XynoLineNumbers hybrid")
    wait_gutter(c, { one(1), one(1), "  " .. padl(2, 9) .. "   ", "  " .. padl(3, 9) .. "   ", one(4) })
    c:stop()
    local d = start({ cols = 60, keep_state = true })
    d:file(lines, 1)
    d:cmd("setlocal wrap")
    wait_gutter(d, { one(1), one(1), "  " .. padl(2, 9) .. "   ", "  " .. padl(3, 9) .. "   ", one(4) })
  end)
end)

-- With 'relativenumber' every line is redrawn on j / k, and snacks' column cache (per line and relnum) missed for
-- each of them: lines with nothing of their own now share one column per redraw.
describe("redraw cost", function()
  it("a cursor move asks snacks for one plain column, not one per line; signs, marks and folds still show", function()
    local c = start()
    c:file(200, 100)
    c:gutter(20)
    local asked = c:lua([[
      vim.wait(100)
      local orig, n = LazyVim.statuscolumn, 0
      LazyVim.statuscolumn = function(...)
        n = n + 1
        return orig(...)
      end
      vim.cmd("normal! j")
      vim.cmd("redraw")
      LazyVim.statuscolumn = orig
      return { calls = n, lines = vim.api.nvim_win_get_height(0) }
    ]])
    H.ok(asked.lines > 15, "a window of " .. asked.lines .. " lines")
    H.ok(asked.calls >= 1 and asked.calls <= 3, ("asked %d times for %d lines"):format(asked.calls, asked.lines))
    -- what a line gets of its own after it was plain
    local top = c:lua("return vim.fn.line('w0')")
    c:lua(
      [[
      local top = ...
      local ns = vim.api.nvim_create_namespace("cost_spec")
      vim.api.nvim_buf_set_extmark(0, ns, top + 1, 0, { sign_text = "S", sign_hl_group = "DiagnosticSignError" })
      vim.api.nvim_buf_set_mark(0, "q", top + 3, 0, {})
      vim.wo.foldmethod = "manual"
      vim.cmd((top + 6) .. "," .. (top + 8) .. "fold")
      vim.cmd("normal! j")
    ]],
      top
    )
    H.wait_for(function()
      local g = c:gutter(8)
      local folded = vim.trim(vim.fn.strcharpart(g[7], vim.fn.strchars(g[7]) - 2, 2)) ~= ""
      return g[3]:match("^S ") and g[4]:match("^q ") and folded and g[2]:match("^  ")
    end, 4000, "sign, mark and fold on their lines: " .. vim.inspect(c:gutter(8)))
  end)

  it("a closed fold and a sign show in a window that does not have the focus", function()
    local c = start()
    c:file(200, 1)
    c:lua([[
      vim.cmd("vsplit")
      local other = vim.fn.win_getid(vim.fn.winnr("#"))
      vim.api.nvim_win_call(other, function()
        vim.wo.foldmethod = "manual"
        vim.cmd("5,8fold")
      end)
      local ns = vim.api.nvim_create_namespace("cost_spec2")
      vim.api.nvim_buf_set_extmark(0, ns, 2, 0, { sign_text = "S", sign_hl_group = "DiagnosticSignError" })
      _G.other = other
    ]])
    local other = c:lua("return _G.other")
    H.wait_for(function()
      local g = c:gutter(8, other)
      return g[3]:match("^S ")
        and vim.trim(vim.fn.strcharpart(g[5], vim.fn.strchars(g[5]) - 2, 2)) ~= ""
        and vim.trim(vim.fn.strcharpart(g[4], vim.fn.strchars(g[4]) - 2, 2)) == ""
    end, 4000, "the other window's sign and fold: " .. vim.inspect(c:gutter(8, other)))
  end)
end)
