-- The boxed outline around a highlighted bracket scope (lua/config/rainbow_scope.lua, `scope.box =
-- "outline"`). A terminal has no rectangle attribute, so the box is drawn on cell edges, and only where
-- nothing is in the way: no line is added, no column shifts, no character is covered.
--
--   top      an underline (the pair's colour as underline colour) on the screen row above the scope, between
--            the two side edges; an overline on the first row of the scope when there is no line above it
--            (top of the window, or virtual lines in between)
--   bottom   an underline on the last screen row of the scope
--   left     a thin bar at the right edge (▕) of the blank cell before the leftmost text: indentation, or the
--            last gutter cell for code in column 0
--   right    a thin bar at the left edge (▏) of the first cell after the longest row; left out when the code
--            reaches the window edge
--
-- Everything is computed from the screen as it is drawn (so tabs, wide characters, wraps, horizontal
-- scroll, inline hints, virtual text and virtual lines are accounted for), and a cell that holds anything is
-- left alone. Edges in the text area are ephemeral extmarks of one window; the cells extmarks can not reach
-- (the gutter, virtual lines, wrapped continuation rows) get a one column float, only over blank cells.
-- Redrawn after scrolls, resizes, edits and diagnostics.
local api = vim.api

local M = {}

local ns = api.nvim_create_namespace("xyno_rainbow_box")
M.ns = ns

local LEFT, RIGHT = "▕", "▏"

-- { win, buf, range = fn() -> orow, crow (0-based) or nil, color = "#rrggbb", rows = {[row0] = marks},
--   floats = { win ids }, drawn = { {kind, row, col} } }
local box

--- Define a group once (again after a colour scheme cleared it): redefining rebuilds the highlight table.
local function define(name, spec)
  if next(api.nvim_get_hl(0, { name = name })) == nil then
    pcall(api.nvim_set_hl, 0, name, spec)
  end
  return name
end

local function groups(color)
  local tail = color:gsub("#", "")
  local function g(prefix, spec)
    return define(prefix .. tail, spec)
  end
  return {
    under = g("XynoRainbowEdge", { underline = true, sp = color }),
    -- an overline takes the text colour; on blank cells give it the pair's
    over = g("XynoRainbowOver", { overline = true }),
    over_blank = g("XynoRainbowOverBlank", { overline = true, fg = color }),
    bar = g("XynoRainbowBar", { fg = color }),
  }
end

local function close_floats(state)
  for _, w in ipairs(state.floats or {}) do
    pcall(api.nvim_win_close, w, true)
  end
  state.floats = {}
end

local function cell(row, col)
  return vim.fn.screenstring(row, col)
end

local function blank(row, col)
  local c = cell(row, col)
  return c == " " or c == ""
end

--- The screen rectangles of the other floating windows (a scrollbar, notifications): what they hold is not
--- part of the code, so it does not move the box. Nothing is drawn over them either, they stay on top.
local function floats_on_screen()
  local out = {}
  for _, w in ipairs(api.nvim_tabpage_list_wins(0)) do
    if api.nvim_win_get_config(w).relative ~= "" then
      -- where it is drawn (a float at the edge is moved to fit), with a margin for a border
      local i = vim.fn.getwininfo(w)[1]
      out[#out + 1] = {
        top = i.winrow,
        bottom = i.winrow + i.height + 1,
        left = i.wincol,
        right = i.wincol + i.width + 1,
      }
    end
  end
  return out
end

local function covered(rects, row, col)
  for _, r in ipairs(rects) do
    if row >= r.top and row <= r.bottom and col >= r.left and col <= r.right then
      return true
    end
  end
  return false
end

local function background(row, col)
  local ok, info = pcall(api.nvim__inspect_cell, 1, row - 1, col - 1)
  local attrs = ok and info[2] or nil
  return attrs and (attrs.reverse and attrs.foreground or attrs.background) or nil
end

--- One column floats over `rows` (ascending screen rows) of screen column `col`, one per run of rows that
--- are consecutive and share their background.
local function float_bars(state, rows, col, glyph, color)
  local i = 1
  while i <= #rows do
    local bg = background(rows[i], col)
    local j = i
    while rows[j + 1] == rows[j] + 1 and background(rows[j + 1], col) == bg do
      j = j + 1
    end
    local n = j - i + 1
    local buf = api.nvim_create_buf(false, true)
    vim.bo[buf].bufhidden = "wipe"
    local lines = {}
    for k = 1, n do
      lines[k] = glyph
    end
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    local win = api.nvim_open_win(buf, false, {
      relative = "editor",
      row = rows[i] - 1,
      col = col - 1,
      width = 1,
      height = n,
      focusable = false,
      mouse = false,
      style = "minimal",
      border = "none",
      zindex = 10,
      noautocmd = true,
    })
    local name = define(
      ("XynoRainbowFloat%s_%s"):format(color:sub(2), bg and ("%06x"):format(bg) or "none"),
      { fg = color, bg = bg }
    )
    vim.wo[win].winhighlight = "Normal:" .. name .. ",NormalFloat:" .. name
    state.floats[#state.floats + 1] = win
    i = j + 1
  end
end

--- Screen rows of buffer line `lnum` (first and last, wraps included); nil when it is not on the screen.
local function text_rows(win, lnum, leftcol)
  local line = api.nvim_buf_get_lines(api.nvim_win_get_buf(win), lnum - 1, lnum, false)[1] or ""
  local from = leftcol > 0 and vim.fn.virtcol2col(win, lnum, leftcol + 1) or 1
  local first = vim.fn.screenpos(win, lnum, math.max(from, 1)).row
  local last = #line > 0 and vim.fn.screenpos(win, lnum, #line).row or 0
  if first == 0 then
    first = last
  end
  if first == 0 then
    return nil
  end
  return first, math.max(first, last), line
end

--- Byte column (0-based) of the first character of `line` drawn on screen row `srow` at or after screen
--- column `scol`; nil when no text is there.
local function byte_at(win, lnum, line, srow, scol)
  local byte = 0
  for _, ch in ipairs(vim.fn.split(line, "\\zs")) do
    local p = vim.fn.screenpos(win, lnum, byte + 1)
    if p.row == srow and p.endcol >= scol then
      return byte
    end
    if p.row > srow or byte > 4000 then
      return nil
    end
    byte = byte + #ch
  end
  return nil
end

--- The marks of a horizontal edge along screen row `srow` (a row of line `lnum`), screen columns a..b.
local function horizontal(win, geo, lnum, srow, a, b, text_hl, blank_hl, out)
  if b < a then
    return
  end
  local first, last, line = text_rows(win, lnum, geo.leftcol)
  if not first then
    return
  end
  local row0 = lnum - 1
  out[row0] = out[row0] or {}
  local from = byte_at(win, lnum, line, srow, a)
  local text_end = a - 1 -- last screen column of buffer text on this row
  if from then
    out[row0][#out[row0] + 1] = { col = from, opts = { end_col = #line, hl_group = text_hl, priority = geo.under } }
  end
  if #line > 0 then
    local p = vim.fn.screenpos(win, lnum, #line)
    if p.row == srow then
      text_end = p.endcol
    end
  end
  -- the rest of the edge runs over blank cells only; other virtual text there stays
  local start = math.max(a, text_end + 1)
  local col = start
  while col <= b and blank(srow, col) do
    col = col + 1
  end
  local n = col - start
  if n <= 0 then
    return
  end
  local opts = { virt_text = { { string.rep(" ", n), blank_hl } }, virt_text_pos = "overlay", hl_mode = "combine" }
  opts.priority = geo.under
  if srow == first then
    opts.virt_text_win_col = start - geo.c0
    out[row0][#out[row0] + 1] = { col = 0, opts = opts }
  elseif srow == last then
    -- a wrapped continuation row is only reachable from the end of the text
    opts.virt_text = { { string.rep(" ", start - text_end - 1), "" }, { string.rep(" ", n), blank_hl } }
    out[row0][#out[row0] + 1] = { col = #line, opts = opts }
  end
end

local function compute(state)
  local win, buf = state.win, state.buf
  local orow, crow = state.range()
  if not orow then
    return
  end
  local info = vim.fn.getwininfo(win)[1]
  local view = api.nvim_win_call(win, vim.fn.winsaveview)
  local geo = {
    c0 = info.wincol + info.textoff,
    c1 = info.wincol + info.width - 1,
    top = info.winrow + (info.winbar or 0),
    leftcol = view.leftcol or 0,
    under = state.priority,
  }
  geo.bottom = geo.top + info.height - 1
  local first_lnum = math.max(orow + 1, info.topline)
  local last_lnum = math.min(crow + 1, math.max(info.botline, info.topline))
  -- a last line that only partly fits is not in botline
  while last_lnum < crow + 1 and vim.fn.screenpos(win, last_lnum + 1, 1).row > 0 do
    last_lnum = last_lnum + 1
  end
  local rows, top_row, bottom_row = {}, nil, nil
  for lnum = first_lnum, last_lnum do
    local first, last = text_rows(win, lnum, geo.leftcol)
    if first then
      top_row = top_row or first
      bottom_row = last
      for r = first, math.min(last, geo.bottom) do
        rows[r] = { lnum = lnum, first = r == first }
      end
    end
  end
  if not top_row then
    return
  end
  bottom_row = math.min(bottom_row, geo.bottom)

  -- the left side follows the code itself (indent guides and other decoration sit in the indentation and
  -- are simply skipped cell by cell); the right side clears whatever is drawn, virtual text included
  local min_first, max_last
  for lnum = first_lnum, last_lnum do
    local line = api.nvim_buf_get_lines(buf, lnum - 1, lnum, false)[1] or ""
    local at = line:find("%S")
    if at then
      local p = vim.fn.screenpos(win, lnum, at)
      if p.col >= geo.c0 then
        min_first = math.min(min_first or p.col, p.col)
      elseif geo.leftcol > 0 then
        min_first = geo.c0 -- the code starts left of the window
      end
    end
  end
  local others = floats_on_screen()
  for r = top_row, bottom_row do
    if rows[r] then
      for c = geo.c1, geo.c0, -1 do
        if not blank(r, c) and not covered(others, r, c) then
          max_last = math.max(max_last or c, c)
          break
        end
      end
    end
  end
  if not min_first then
    return
  end
  -- the side columns; nil = no room for that side
  local left = min_first > geo.c0 and min_first - 1 or (info.textoff > 0 and geo.c0 - 1 or nil)
  local right = math.max(max_last + 1, min_first + 2)
  if right > geo.c1 then
    right = nil
  end
  local a = left and left + 1 or geo.c0
  local b = right and right - 1 or geo.c1
  local hl = state.groups

  local marks = {}
  -- top: under the row above when that row is a buffer line, else over the first row
  local starts_here = orow + 1 >= info.topline
  if starts_here then
    local above = first_lnum > 1 and first_lnum - 1 or nil
    local af, al
    if above and above >= info.topline then
      af, al = text_rows(win, above, geo.leftcol)
    end
    if af and al == top_row - 1 then
      horizontal(win, geo, above, al, a, b, hl.under, hl.under, marks)
      state.drawn.top = { row = al, style = "underline" }
    else
      horizontal(win, geo, first_lnum, top_row, a, b, hl.over, hl.over_blank, marks)
      state.drawn.top = { row = top_row, style = "overline" }
    end
  end
  if last_lnum == crow + 1 and rows[bottom_row] and rows[bottom_row].lnum == crow + 1 then
    local _, al = text_rows(win, crow + 1, geo.leftcol)
    if al == bottom_row then
      horizontal(win, geo, crow + 1, bottom_row, a, b, hl.under, hl.under, marks)
      state.drawn.bottom = { row = bottom_row, style = "underline" }
    end
  end

  -- sides: rows of the whole rectangle, virtual lines included
  local function side(col, glyph)
    local floats = {}
    for r = top_row, bottom_row do
      if col >= info.wincol and blank(r, col) then
        local at = rows[r]
        if at and at.first and col >= geo.c0 then
          local row0 = at.lnum - 1
          marks[row0] = marks[row0] or {}
          table.insert(marks[row0], {
            col = 0,
            opts = {
              virt_text = { { glyph, hl.bar } },
              virt_text_pos = "overlay",
              virt_text_win_col = col - geo.c0,
              hl_mode = "combine",
              priority = geo.under,
            },
          })
        else
          floats[#floats + 1] = r
        end
      end
    end
    float_bars(state, floats, col, glyph, state.color)
  end
  if left then
    side(left, LEFT)
    state.drawn.left = left
  end
  if right then
    side(right, RIGHT)
    state.drawn.right = right
  end
  state.drawn.top_row, state.drawn.bottom_row = top_row, bottom_row
  state.rows = marks
  state.buf = buf
end

--- Draw the window again, ephemeral marks included (no screen clear, so nothing flickers).
local function paint(win)
  pcall(api.nvim__redraw, { win = win, valid = false, flush = true })
end

--- Lay the box out again from the current screen.
function M.refresh()
  local state = box
  if not state or state.busy then
    return
  end
  if not api.nvim_win_is_valid(state.win) then
    return M.clear()
  end
  state.busy = true
  close_floats(state)
  state.rows, state.drawn = {}, {}
  if
    api.nvim_win_get_buf(state.win) == state.buf
    and api.nvim_win_get_tabpage(state.win) == api.nvim_get_current_tabpage()
  then
    paint(state.win) -- the screen without the box is what the layout is read from
    local ok, err = pcall(api.nvim_win_call, state.win, function()
      compute(state)
    end)
    if not ok then
      state.rows, state.error = {}, err
    end
  end
  paint(state.win)
  state.busy = false
end

local pending = false
local function later()
  if pending or not box then
    return
  end
  pending = true
  vim.schedule(function()
    pending = false
    M.refresh()
  end)
end

api.nvim_set_decoration_provider(ns, {
  on_win = function(_, win, buf)
    return box ~= nil and win == box.win and buf == box.buf
  end,
  on_line = function(_, win, buf, row)
    if not box or win ~= box.win or buf ~= box.buf then
      return
    end
    for _, m in ipairs(box.rows and box.rows[row] or {}) do
      local opts = vim.tbl_extend("force", m.opts, { ephemeral = true, strict = false })
      if opts.end_col then
        opts.end_row = row
      end
      pcall(api.nvim_buf_set_extmark, buf, ns, row, m.col, opts)
    end
  end,
})

function M.clear()
  if not box then
    return
  end
  local state = box
  box = nil
  close_floats(state)
  pcall(api.nvim_del_augroup_by_name, "xynovim_rainbow_box")
end

--- Draw the box of the scope in window `win`. `range()` returns its current first and last row (0-based).
function M.show(win, color, range, priority)
  M.clear()
  box = {
    win = win,
    buf = api.nvim_win_get_buf(win),
    color = color,
    groups = groups(color),
    range = range,
    priority = priority,
    floats = {},
    rows = {},
    drawn = {},
  }
  local group = api.nvim_create_augroup("xynovim_rainbow_box", { clear = true })
  api.nvim_create_autocmd({
    "WinScrolled",
    "WinResized",
    "VimResized",
    "TextChanged",
    "TextChangedI",
    "DiagnosticChanged",
    "BufWinEnter",
    "TabEnter",
  }, { group = group, callback = later })
  -- the floats carry the background of the cell under them, which the cursor line changes
  api.nvim_create_autocmd("CursorMoved", {
    group = group,
    callback = function()
      if box and #box.floats > 0 then
        later()
      end
    end,
  })
  -- the floats must never be what keeps the editor open, or survive their window
  api.nvim_create_autocmd({ "QuitPre", "TabLeave" }, {
    group = group,
    callback = function()
      if box then
        close_floats(box)
        later()
      end
    end,
  })
  M.refresh()
end

--- What is on the screen now (for the specs): nil, or { top, bottom, left, right, top_row, bottom_row }.
function M.drawn()
  return box and box.drawn, box and box.error
end

return M
