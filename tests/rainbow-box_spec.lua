-- The boxed scope outline (lua/config/rainbow_box.lua) on the real screen grid. The rule every case checks
-- first: drawing the box never moves a line or a column and never replaces a character that was there.
local H = require("xynotest.helpers")

-- no language server: its progress and notification floats would sit on the cells being compared
vim.g.rustaceanvim = { server = { auto_attach = false } }

local R, S, B

local function write_file(name, text)
  local dir = vim.uv.fs_realpath(H.tmpdir())
  local path = dir .. "/" .. name
  vim.fn.writefile(vim.split(text, "\n", { plain = true }), path)
  return path
end

local function close_other_floats()
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    local ok, cfg = pcall(vim.api.nvim_win_get_config, w)
    if ok and cfg.relative ~= "" then
      pcall(vim.api.nvim_win_close, w, true)
    end
  end
  pcall(function()
    require("noice").cmd("dismiss")
  end)
end

local function settle()
  vim.wait(20)
  vim.api.nvim__redraw({ valid = false, flush = true })
  vim.cmd("redraw!")
end

local function open(text, opts)
  opts = opts or {}
  vim.o.columns = opts.cols or 100
  vim.o.lines = opts.rows or 30
  vim.o.cursorline = false
  local buf = H.open(write_file("box.rs", text))
  local wo = vim.wo[0][0] -- this buffer in this window only
  wo.wrap = opts.wrap or false
  if opts.gutter == false then
    wo.number, wo.relativenumber = false, false
    wo.signcolumn, wo.foldcolumn, wo.statuscolumn = "no", "0", ""
  end
  local ok, parser = pcall(vim.treesitter.get_parser, buf, "rust")
  H.ok(ok and parser, "the rust parser")
  parser:parse(true)
  -- the sticky context header is a float over the first rows: it shows up whenever it likes, and the box
  -- stays under it (that it covers nothing of another float is the point of its low zindex)
  pcall(function()
    require("treesitter-context").disable()
  end)
  close_other_floats()
  vim.cmd("redraw!")
  return buf
end

local function grid()
  local g = {}
  for r = 1, vim.o.lines do
    g[r] = {}
    for c = 1, vim.o.columns do
      g[r][c] = vim.fn.screenstring(r, c)
    end
  end
  return g
end

local function positions()
  local p = {}
  for l = vim.fn.line("w0"), vim.fn.line("w$") do
    local s = vim.fn.screenpos(0, l, 1)
    p[l] = s.row .. ":" .. s.col
  end
  return p
end

local function attrs(row, col)
  -- the base grid keeps attribute ids of an earlier highlight table until a line is drawn again
  vim.api.nvim__redraw({ valid = false, flush = true })
  local info = vim.api.nvim__inspect_cell(1, row - 1, col - 1)
  return info[2] or {}, info[1]
end

local function hex(n)
  return n and ("#%06x"):format(n) or nil
end

--- The one column floats of the box.
local function bar_floats()
  local out = {}
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    local cfg = vim.api.nvim_win_get_config(w)
    local first = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), 0, 1, false)[1]
    if cfg.relative ~= "" and (first == "▕" or first == "▏") then
      out[#out + 1] = cfg
    end
  end
  return out
end

--- Put the cursor at the first `needle` of line `lnum`, highlight its scope, and check the invariant.
local function show(lnum, needle)
  local line = vim.api.nvim_buf_get_lines(0, lnum - 1, lnum, false)[1]
  vim.api.nvim_win_set_cursor(0, { lnum, (assert(line:find(needle, 1, true))) - 1 })
  settle()
  local before, at = grid(), positions()
  H.eq(true, (S.at_cursor("scope")))
  -- new highlight groups rebuild the attribute table: draw every line again before reading cells
  settle()
  local drawn, err = B.drawn()
  H.is_nil(err, "layout error")
  H.ok(drawn, "a box")
  local after = grid()
  -- the window's own rows: the status line and the message area below it change on their own
  local info = vim.fn.getwininfo(vim.api.nvim_get_current_win())[1]
  for r = info.winrow, info.winrow + info.height - 1 do
    for c = 1, vim.o.columns do
      local was = before[r][c]
      if was ~= " " and was ~= "" then
        H.eq(was, after[r][c], ("cell %d,%d was covered"):format(r, c))
      end
    end
  end
  H.eq(at, positions(), "no line and no column moved")
  return drawn, before, after
end

local function color()
  local p = S.active().pair
  return hex(vim.api.nvim_get_hl(0, { name = p.group, link = false }).fg)
end

--- Screen column of the first cell of the text area.
local function c0()
  local i = vim.fn.getwininfo(vim.api.nvim_get_current_win())[1]
  return i.wincol + i.textoff
end

local function row_of(lnum)
  return vim.fn.screenpos(0, lnum, 1).row
end

--- Every cell of columns a..b of `row` carries the edge attribute in the pair's colour.
local function edge(row, a, b, attr, want)
  for c = a, b do
    local at = attrs(row, c)
    H.ok(at[attr], ("%s at row %d col %d: %s"):format(attr, row, c, vim.inspect(at)))
    if attr == "underline" then
      H.eq(want, hex(at.special), ("underline colour at %d,%d"):format(row, c))
    end
  end
end

--- The colour a bar cell is drawn with: from the float holding it, else from the grid itself
--- (`nvim__inspect_cell` reads the base grid only, floats are composed on top of it).
local function bar_colour(row, col)
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    local cfg = vim.api.nvim_win_get_config(w)
    if cfg.relative == "editor" and cfg.col == col - 1 and row - 1 >= cfg.row and row - 1 < cfg.row + cfg.height then
      local group = vim.wo[w].winhighlight:match("Normal:([%w_]+)")
      return hex(vim.api.nvim_get_hl(0, { name = group, link = false }).fg)
    end
  end
  return hex((attrs(row, col)).foreground)
end

local function bars(from, to, col, glyph, want)
  for r = from, to do
    H.eq(glyph, vim.fn.screenstring(r, col), ("bar at row %d col %d"):format(r, col))
    H.eq(want, bar_colour(r, col), ("bar colour at %d,%d"):format(r, col))
  end
end

local BOXED = "struct X;\nfn f() {\n    let a = foo(\n        1,\n        2,\n    );\n}\n"

describe("scope box", function()
  before_each(function()
    H.very_lazy()
    vim.g.xynovim_rainbow = nil
    R = require("config.rainbow")
    if not R._state.ready then
      R.setup()
    end
    R.setup()
    vim.cmd("colorscheme island-dark")
    S = require("config.rainbow_scope")
    B = require("config.rainbow_box")
  end)
  after_each(function()
    S.clear()
    pcall(vim.cmd, "silent! only")
    pcall(vim.cmd, "silent! %bwipeout!")
  end)

  it("an indented scope: underlines above and below, bars in blank cells, nothing moves", function()
    open(BOXED)
    local drawn = show(4, "1")
    local want = color()
    -- the call's parentheses: lines 3..6, text from column 4, the longest line `    let a = foo(` is 16 wide
    local left, right = c0() + 3, c0() + 16
    H.eq(left, drawn.left)
    H.eq(right, drawn.right)
    H.eq("underline", drawn.top.style)
    H.eq(row_of(2), drawn.top.row, "the top edge is under the line above")
    edge(row_of(2), left + 1, right - 1, "underline", want)
    H.eq("underline", drawn.bottom.style)
    edge(row_of(6), left + 1, right - 1, "underline", want)
    bars(row_of(3), row_of(6), left, "▕", want)
    bars(row_of(3), row_of(6), right, "▏", want)
    H.not_ok(attrs(row_of(2), right + 1).underline, "the edge stops at the box")
    H.not_ok(attrs(row_of(1), left + 1).underline)
  end)

  it("the tint stays inside the box: the indentation left of it keeps the editor background", function()
    open(BOXED)
    local drawn = show(4, "1")
    local function bg(row, col)
      return hex((attrs(row, col)).background)
    end
    local plain = bg(row_of(1), c0() + 20)
    for l = 4, 6 do
      H.eq(plain, bg(row_of(l), c0()), "left of the box on line " .. l)
      H.eq(plain, bg(row_of(l), drawn.left - 1), "left of the box on line " .. l)
    end
    H.ok(bg(row_of(4), drawn.left + 1) ~= plain, "inside the box is tinted")
  end)

  it("clearing gives back the exact screen: no mark, no float", function()
    open(BOXED)
    vim.api.nvim_win_set_cursor(0, { 4, 8 })
    vim.cmd("redraw!")
    local before, wins = grid(), #vim.api.nvim_list_wins()
    H.eq(true, (S.at_cursor("scope")))
    H.eq(true, S.clear())
    vim.cmd("redraw!")
    local after = grid()
    for r = 1, 28 do
      H.eq(before[r], after[r], "row " .. r)
    end
    H.eq(wins, #vim.api.nvim_list_wins())
    H.eq(0, #vim.api.nvim_buf_get_extmarks(0, S.ns, 0, -1, {}))
    H.is_nil(B.drawn())
    local left = c0() + 3
    H.not_ok(attrs(row_of(2), left + 2).underline)
  end)

  it("code in column 0: the left bar goes into the blank gutter cell next to the text", function()
    open(BOXED)
    local drawn = show(2, "{")
    local want = color()
    H.eq(c0() - 1, drawn.left, "the last gutter cell")
    bars(row_of(2), row_of(7), c0() - 1, "▕", want)
    H.eq("underline", drawn.top.style)
    edge(row_of(1), c0(), drawn.right - 1, "underline", want)
    edge(row_of(7), c0(), drawn.right - 1, "underline", want)
    local floats = bar_floats()
    for _, cfg in ipairs(floats) do
      H.eq(false, cfg.focusable)
      H.eq(1, cfg.width)
    end
    H.ok(#floats >= 1 and #floats <= 3, "one bar float per background run of the six rows, got " .. #floats)
    S.clear()
    H.eq(0, #bar_floats(), "cleared")
  end)

  it("without a gutter a column-0 scope has no left side rather than covering the code", function()
    open(BOXED, { gutter = false })
    local drawn = show(2, "{")
    H.is_nil(drawn.left)
    H.ok(drawn.right)
    edge(row_of(7), 1, drawn.right - 1, "underline", color())
  end)

  it("at the top of the window the top edge is an overline on the first row", function()
    open("fn f() {\n    one();\n}\n")
    local drawn = show(1, "{")
    H.eq("overline", drawn.top.style)
    H.eq(row_of(1), drawn.top.row)
    edge(row_of(1), c0(), drawn.right - 1, "overline")
    edge(row_of(3), c0(), drawn.right - 1, "underline", color())
  end)

  it("code reaching the window edge leaves the right side open", function()
    local long = '    let s = "' .. string.rep("x", 90) .. '";'
    open("struct X;\nfn f() {\n" .. long .. "\n}\n", { cols = 60 })
    local drawn = show(2, "{")
    H.is_nil(drawn.right)
    edge(row_of(4), c0(), vim.o.columns, "underline", color())
  end)

  it("wrapped lines: the box follows the screen rows and covers nothing", function()
    local long = "    let s = [" .. string.rep("1,", 90) .. "];"
    open("struct X;\nfn f() {\n    g(\n" .. long .. "\n    );\n}\n", { cols = 60, wrap = true })
    local drawn = show(3, "(")
    local want = color()
    H.ok(drawn.left, "indentation gives a left side")
    H.is_nil(drawn.right, "wrapped text fills the width")
    local first, last = row_of(3), row_of(5)
    H.ok(row_of(5) - row_of(4) > 1, "line 4 wraps")
    -- every blank cell of the left column carries the bar, continuation rows of a wrapped line included
    local n = 0
    for r = first, last do
      local ch = vim.fn.screenstring(r, drawn.left)
      if ch == "▕" then
        n = n + 1
      else
        H.ok(ch ~= " ", "a blank cell without the bar at row " .. r)
      end
    end
    H.ok(n >= 3)
    edge(last, drawn.left + 1, drawn.left + 3, "underline", want)
  end)

  it("tabs and wide characters are measured as drawn", function()
    open('struct X;\nfn f() {\n\tif a {\n\t\tb("漢字漢字漢字");\n\t}\n}\n')
    vim.bo.tabstop = 4
    vim.cmd("redraw!")
    local drawn = show(3, "{")
    H.eq(c0() + 3, drawn.left)
    local p = vim.fn.screenpos(0, 4, #vim.fn.getline(4))
    H.eq(p.endcol + 1, drawn.right, "right after the widest row")
  end)

  it("virtual text and virtual lines are not covered, and the sides run past virtual lines", function()
    local buf = open(BOXED)
    local ns = vim.api.nvim_create_namespace("box_spec")
    -- an inlay-hint-like inline text, an end-of-line diagnostic and a lens line above line 4
    vim.api.nvim_buf_set_extmark(buf, ns, 2, 9, { virt_text = { { ": i32", "Comment" } }, virt_text_pos = "inline" })
    vim.api.nvim_buf_set_extmark(buf, ns, 4, 0, { virt_text = { { "● unused value", "Comment" } } })
    vim.api.nvim_buf_set_extmark(
      buf,
      ns,
      3,
      0,
      { virt_lines = { { { "        ▶ Run", "Comment" } } }, virt_lines_above = true }
    )
    vim.cmd("redraw!")
    local drawn = show(3, "(")
    local want = color()
    bars(row_of(3), row_of(6), drawn.left, "▕", want)
    local lens = row_of(4) - 1
    bars(lens, lens, drawn.left, "▕", want)
    local text = {}
    for c = 1, vim.o.columns do
      text[#text + 1] = vim.fn.screenstring(row_of(5), c)
    end
    H.has(table.concat(text), "● unused value")
    vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  end)

  it("follows a scroll, a horizontal scroll and an edit", function()
    local body = {}
    for i = 1, 40 do
      body[i] = "        let value" .. i .. " = " .. i .. ";"
    end
    local text = "struct X;\nfn f() {\n    if a {\n" .. table.concat(body, "\n") .. "\n    }\n}\n"
    open(text, { rows = 20 })
    local drawn = show(3, "{")
    H.eq("underline", drawn.top.style)
    H.is_nil(drawn.bottom, "the scope goes on below the window: no bottom edge")
    local function wait(pred, msg)
      H.wait_for(function()
        vim.cmd("redraw")
        local d = B.drawn()
        return d and pred(d)
      end, 4000, msg)
      return B.drawn()
    end
    -- scrolled down: the scope starts above the window, so there is no top edge
    vim.fn.winrestview({ topline = 30, lnum = 31, col = 8 })
    vim.api.nvim_exec_autocmds("WinScrolled", {})
    local d = wait(function(x)
      return x.top == nil and x.bottom ~= nil
    end, "the box after scrolling down")
    bars(row_of(vim.fn.line("w0")), d.bottom.row, d.left, "▕", color())
    -- sideways
    vim.fn.winrestview({ topline = 30, lnum = 31, col = 20, leftcol = 6 })
    vim.api.nvim_exec_autocmds("WinScrolled", {})
    d = wait(function(x)
      return x.left and x.left < c0()
    end, "the left side moves into the gutter once the indentation is scrolled away")
    H.eq(c0() - 1, d.left)
    -- an edit that makes a longer line moves the right side
    vim.fn.winrestview({ topline = 1, lnum = 5, col = 0, leftcol = 0 })
    vim.api.nvim_exec_autocmds("WinScrolled", {})
    d = wait(function(x)
      return x.top ~= nil and x.left and x.left >= c0()
    end, "back at the top")
    local right = d.right
    vim.api.nvim_buf_set_lines(0, 4, 5, false, { "        let a_much_longer_name_than_before = 1;" })
    vim.api.nvim_exec_autocmds("TextChanged", {})
    d = wait(function(x)
      return x.right and x.right > right
    end, "the right side after an edit")
    H.eq(c0() + #"        let a_much_longer_name_than_before = 1;", d.right)
  end)

  it("a scrollbar or a notification over the window does not take the right side away", function()
    open(BOXED)
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "|", "|", "|", "|", "|", "|", "|", "|" })
    local bar = vim.api.nvim_open_win(buf, false, {
      relative = "editor",
      row = 0,
      col = vim.o.columns - 1,
      width = 1,
      height = 8,
      style = "minimal",
      focusable = false,
    })
    vim.cmd("redraw!")
    local drawn = show(4, "1")
    H.eq(c0() + 16, drawn.right)
    vim.api.nvim_win_close(bar, true)
  end)

  it("stays under the sticky context header and other floats, covering neither", function()
    open(BOXED)
    show(4, "1")
    for _, cfg in ipairs(bar_floats()) do
      H.ok(cfg.zindex < 20, "below nvim-treesitter-context (zindex 20) and every popup")
    end
  end)

  it("in a second window on the same buffer only the invoked window has the box", function()
    open(BOXED, { cols = 120 })
    vim.cmd("vsplit")
    vim.cmd("redraw!")
    show(4, "1")
    local want = color()
    local other = vim.fn.getwininfo(vim.fn.win_getid(vim.fn.winnr("#") == 0 and 2 or vim.fn.winnr("#")))[1]
    local mine = vim.fn.getwininfo(vim.api.nvim_get_current_win())[1]
    H.ok(other.wincol ~= mine.wincol, "two windows side by side")
    for r = 1, vim.o.lines - 2 do
      for c = other.wincol, other.wincol + other.width - 1 do
        local a = attrs(r, c)
        local ch = vim.fn.screenstring(r, c)
        H.not_ok(
          (ch == "▕" or ch == "▏") and hex(a.foreground) == want,
          ("a bar in the other window %d,%d"):format(r, c)
        )
        H.not_ok(a.underline and hex(a.special) == want, ("an edge in the other window %d,%d"):format(r, c))
      end
    end
  end)
end)
