-- Line numbers: the position in the file AND the distance from the cursor, side by side, on every code line
-- (mode "both", the default), plus "hybrid", "relative", "absolute", "interval" and "off".
--
--   :XynoLineNumbers [both|hybrid|relative|absolute|interval|off|cycle|toggle|status|reset]
--   <leader>uL  cycle the modes          <leader>ul  line numbers off / back on
--
-- Only code/file windows are touched: a normal or acwrite buffer in a non-floating window, plus both sides of
-- a diff (the old side of ':Gitsigns diffthis' is a "nowrite" buffer) and gitsigns / fugitive / diffview
-- revision buffers. Neo-tree, terminals, the dashboard, pickers, test / debug panels, quickfix, help and
-- floats keep their gutter.
--
-- The gutter is still LazyVim's / snacks' statuscolumn (signs, breakpoints, git, coverage, folds and the fold
-- click): this module only replaces the number segment in its output, so wrapped and virtual lines keep
-- getting no number. Big files (snacks' bigfile empties 'statuscolumn') get it back, so their gutter is the
-- same as everywhere else.
--
-- The number column has a FIXED width: at least `min_digits` for the position, a width taken from the window
-- height for the distance, and every mode (also "off") is padded to it (`stable_width`). So the text does not
-- move while the cursor moves, when the mode changes, when the smart switching kicks in, or between files of
-- up to 999999 lines. Below `min_width` columns, where "both" cannot show, all modes use the narrower
-- single column. Diff windows are laid out by the narrowest of them, so both sides match.
--
-- Wrapped lines (`wrapped`, off by default; `:XynoLineNumbers wrapped` switches it): the relative distance counts
-- SCREEN lines instead of buffer lines, as Zed's wrapped relative numbers do. Every row of a wrapped line has its
-- distance from the cursor's row, and a counted j / k moves that many screen lines (they are mapped to gj / gk).
--
-- Smart switching (hybrid and relative): plain absolute numbers in insert mode and in unfocused windows,
-- relative again afterwards (the same idea as nvim-numbertoggle). Implemented by switching the window's
-- 'relativenumber', which also makes Neovim redraw the column when the cursor moves. The sides of a diff
-- switch together.
--
-- Config, set before startup (e.g. top of lua/config/options.lua); a string is just the mode:
--
--   vim.g.xynovim_line_numbers = {
--     mode = "both",          -- both | hybrid | relative | absolute | interval | off
--     smart_insert = true,    -- hybrid/relative: absolute while in insert mode
--     smart_unfocused = true, -- hybrid/relative: absolute in other windows and when the terminal loses focus
--     smart_cmdline = false,  -- hybrid/relative: absolute while a ":" command is typed (for :10,20d ranges)
--     interval = 10,          -- "interval": every n-th line, the current one and the last one
--     min_width = 50,         -- windows narrower than this show "hybrid" instead of "both" (0 = never)
--     min_digits = 6,         -- width of the number column (files with more lines get a wider one)
--     stable_width = true,    -- every mode as wide as "both"; false: each mode as narrow as it can be
--     wrapped = false,        -- the relative distance counts screen lines, not buffer lines
--     marker = nil,           -- what marks the current line in the relative column of "both" (default ▸, > in ascii mode)
--     exclude_filetypes = {}, -- more filetypes to leave alone
--   }
--
-- A choice made at run time (command or keys) is saved in stdpath("state")/xynovim/line_numbers.json and wins
-- over the configured mode until `:XynoLineNumbers reset`.
local api = vim.api

local M = {}

M.MODES = { "both", "hybrid", "relative", "absolute", "interval", "off" }
--- the order of `cycle` / <leader>uL ("off" is <leader>ul)
M.CYCLE = { "both", "hybrid", "relative", "absolute", "interval" }

--- what 'statuscolumn' is set to
M.STATUSCOLUMN = "%!v:lua.require'config.line_numbers'.statuscolumn()"

M.GROUPS = {
  XynoLineNrAbs = "LineNr", -- the absolute number (and every number of "absolute" / "interval")
  XynoLineNrRel = "LineNrAbove", -- relative distance
  XynoLineNrAbove = "XynoLineNrRel",
  XynoLineNrBelow = "XynoLineNrRel",
  XynoLineNrCurrent = "CursorLineNr", -- the cursor line
  XynoLineNrStopped = "XynoLineNrCurrent", -- the line the debugger stopped on (dim grey is unreadable on its band)
}

local DEFAULTS = {
  mode = "both",
  smart_insert = true,
  smart_unfocused = true,
  smart_cmdline = false,
  interval = 10,
  min_width = 50,
  min_digits = 6,
  stable_width = true,
  wrapped = false,
  marker = false,
  exclude_filetypes = {},
}

local function is_mode(m)
  return type(m) == "string" and vim.tbl_contains(M.MODES, m)
end

local function int(v, lo, hi)
  return type(v) == "number" and v == math.floor(v) and v >= lo and v <= hi
end

local CHECK = {
  mode = is_mode,
  smart_insert = function(v)
    return type(v) == "boolean"
  end,
  smart_unfocused = function(v)
    return type(v) == "boolean"
  end,
  smart_cmdline = function(v)
    return type(v) == "boolean"
  end,
  interval = function(v)
    return int(v, 2, 1000)
  end,
  min_width = function(v)
    return int(v, 0, 1000)
  end,
  min_digits = function(v)
    return int(v, 1, 12)
  end,
  stable_width = function(v)
    return type(v) == "boolean"
  end,
  wrapped = function(v)
    return type(v) == "boolean"
  end,
  marker = function(v)
    return type(v) == "string" and api.nvim_strwidth(v) == 1
  end,
  exclude_filetypes = function(v)
    return type(v) == "table"
  end,
}

local warned = {}

local function warn(msg)
  if warned[msg] then
    return
  end
  warned[msg] = true
  vim.schedule(function()
    vim.notify("line numbers: " .. msg, vim.log.levels.WARN)
  end)
end

--- The options of vim.g.xynovim_line_numbers over the defaults; bad values are reported and ignored.
---@return table
function M.read_config()
  local o = vim.deepcopy(DEFAULTS)
  local user = vim.g.xynovim_line_numbers
  if user == nil then
    return o
  end
  if type(user) == "string" then
    user = { mode = user }
  end
  if type(user) ~= "table" then
    warn("vim.g.xynovim_line_numbers must be a mode name or a table")
    return o
  end
  for k, v in pairs(user) do
    if CHECK[k] and CHECK[k](v) then
      o[k] = v
    else
      warn(("vim.g.xynovim_line_numbers: invalid %s = %s (ignored)"):format(tostring(k), vim.inspect(v)))
    end
  end
  return o
end

local cfg = DEFAULTS
local excluded = {}
local marker = "▸"
local state = { mode = "both", last = "both", saved = false, wrapped = false }
local focused = true
local typing_command = false
--- What is the same for every line of a window: asked once per redraw (`frame`, see the decoration provider
--- in `setup`), and afresh when the column is evaluated outside a redraw.
local frame
M._state = state

local function refresh_config()
  cfg = M.read_config()
  excluded = {}
  for _, ft in ipairs(cfg.exclude_filetypes) do
    excluded[ft] = true
  end
  if cfg.marker then
    marker = cfg.marker
  else
    local ui = package.loaded["config.ui"]
    local ok, ascii = pcall(function()
      return ui and ui.ascii_active()
    end)
    marker = (ok and ascii) and ">" or "▸"
  end
end

-- ------------------------------------------------------------------ persistence

function M.state_file()
  return vim.fs.joinpath(vim.fn.stdpath("state"), "xynovim", "line_numbers.json")
end

local function load_state()
  local f = io.open(M.state_file(), "r")
  if not f then
    return nil
  end
  local s = f:read("*a")
  f:close()
  local ok, data = pcall(vim.json.decode, s)
  if ok and type(data) == "table" and is_mode(data.mode) then
    return data
  end
  return nil
end

--- Atomic: a crash while writing leaves the previous choice.
local function save_state()
  local path = M.state_file()
  local ok, err = pcall(function()
    vim.fn.mkdir(vim.fs.dirname(path), "p")
    local tmp = path .. ".tmp" .. vim.uv.os_getpid()
    local f = assert(io.open(tmp, "w"))
    -- `wrapped` is saved once it was chosen at run time: until then the configuration decides
    f:write(vim.json.encode({ mode = state.mode, last = state.last, wrapped = state.wrapped_choice }))
    f:close()
    assert(vim.uv.fs_rename(tmp, path))
  end)
  state.saved = ok
  if not ok then
    warn("cannot save the choice in " .. path .. ": " .. tostring(err))
  end
end

local function init_state()
  refresh_config()
  local saved = load_state()
  state.saved = saved ~= nil
  state.mode = saved and saved.mode or cfg.mode
  state.wrapped_choice = nil
  if saved and type(saved.wrapped) == "boolean" then
    state.wrapped_choice = saved.wrapped
  end
  state.wrapped = state.wrapped_choice == nil and cfg.wrapped or state.wrapped_choice or false
  local last = saved and saved.last
  if not (is_mode(last) and last ~= "off") then
    last = state.mode ~= "off" and state.mode or (cfg.mode ~= "off" and cfg.mode or "both")
  end
  state.last = last
end

-- ------------------------------------------------------------------ windows

local function get(win, name)
  return api.nvim_get_option_value(name, { win = win, scope = "local" })
end

local function put(win, name, value)
  if get(win, name) ~= value then
    api.nvim_set_option_value(name, value, { win = win, scope = "local" })
  end
end

--- buffers that show a revision of a file (not plain "nowrite" buffers, which can be anything)
local REVISION = { "^gitsigns://", "^fugitive://", "^diffview://" }

local function is_revision(name)
  for _, pattern in ipairs(REVISION) do
    if name:find(pattern) then
      return true
    end
  end
  return false
end

--- "code" for a window this module manages, nil for everything else (special windows keep their look).
---@return "code"|nil
function M.kind(win)
  local buf = api.nvim_win_get_buf(win)
  local bt = vim.bo[buf].buftype
  if excluded[vim.bo[buf].filetype] or vim.fn.win_gettype(win) == "popup" then
    return nil
  end
  if bt == "" or bt == "acwrite" then
    return "code"
  end
  -- a diff shows code on both sides: gitsigns' old side is "nowrite", a :DiffOrig scratch buffer "nofile"
  if (bt == "nowrite" or bt == "nofile") and get(win, "diff") then
    return "code"
  end
  return bt == "nowrite" and is_revision(api.nvim_buf_get_name(buf)) and "code" or nil
end

--- What decides the layout of a window: its width and its buffer's line count. For a diff window the
--- narrowest and the longest of the tab's diff windows, so that both sides get the same gutter.
local function layout_of(win)
  local width = api.nvim_win_get_width(win)
  local lines = api.nvim_buf_line_count(api.nvim_win_get_buf(win))
  if get(win, "diff") then
    for _, other in ipairs(api.nvim_tabpage_list_wins(api.nvim_win_get_tabpage(win))) do
      if other ~= win and get(other, "diff") and vim.fn.win_gettype(other) ~= "popup" then
        width = math.min(width, api.nvim_win_get_width(other))
        lines = math.max(lines, api.nvim_buf_line_count(api.nvim_win_get_buf(other)))
      end
    end
  end
  return width, lines
end

local function too_narrow(width)
  return width < cfg.min_width
end

--- The mode as this window shows it before the smart switching: "both" in a narrow window is "hybrid".
function M.effective_mode(win)
  if state.mode == "both" and too_narrow((layout_of(win))) then
    return "hybrid"
  end
  return state.mode
end

local function inserting()
  return api.nvim_get_mode().mode:find("^[iR]") ~= nil
end

--- Should this code window have 'relativenumber'? `leaving` = it is about to lose the focus.
local function want_rnu(win, leaving)
  local mode = M.effective_mode(win)
  if mode == "off" or mode == "absolute" then
    return false
  end
  if mode == "hybrid" or mode == "relative" then
    -- the sides of a diff are read together: with the focus on one of them, the others count as focused
    local focus = api.nvim_get_current_win()
    local current
    if win == focus then
      current = not leaving
    else
      current = get(win, "diff") and get(focus, "diff")
    end
    if cfg.smart_unfocused and (not current or not focused) then
      return false
    end
    if current and ((cfg.smart_insert and inserting()) or (cfg.smart_cmdline and typing_command)) then
      return false
    end
  end
  return true
end

--- Set the window's options for the current mode.
function M.apply(win, leaving)
  if not api.nvim_win_is_valid(win) then
    return
  end
  if not M.kind(win) then
    -- a split from a code window inherits 'relativenumber': special windows keep their current look
    if get(win, "relativenumber") and not vim.go.relativenumber then
      put(win, "relativenumber", false)
    end
    return
  end
  -- snacks' bigfile empties 'statuscolumn' (the native column can show neither "both" nor "interval", and
  -- it is narrower): the column costs the same per screen line in a big file as in a small one
  if vim.bo[api.nvim_win_get_buf(win)].filetype == "bigfile" and get(win, "statuscolumn") == "" then
    put(win, "statuscolumn", M.STATUSCOLUMN)
  end
  -- 'number' is left to the user (:set nonumber hides the numbers in one window)
  put(win, "relativenumber", get(win, "number") and want_rnu(win, leaving) or false)
end

--- The current window, and the diff windows beside it (their smart switching follows the focus together).
local function apply_current()
  local current = api.nvim_get_current_win()
  M.apply(current)
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    if win ~= current and get(win, "diff") then
      M.apply(win)
    end
  end
end

--- 'statuscolumn' only shrinks when it is set again: do that after a change that can make it narrower.
local function reset_width(win)
  if api.nvim_win_is_valid(win) and get(win, "statuscolumn") == M.STATUSCOLUMN then
    api.nvim_set_option_value("statuscolumn", M.STATUSCOLUMN, { win = win, scope = "local" })
  end
end

function M.apply_all(resize)
  for _, win in ipairs(api.nvim_list_wins()) do
    M.apply(win)
    if resize then
      reset_width(win)
    end
  end
end

-- ------------------------------------------------------------------ rendering

local function pad(n, width)
  local s = tostring(n)
  return string.rep(" ", width - #s) .. s
end

--- the width of the position column and of the distance column of "both"
function M.widths(win)
  local _, lines = layout_of(win)
  local abs = math.max(cfg.min_digits, #tostring(lines))
  -- the largest distance the window can show (by its height alone: the file length must not move the text)
  local rel = math.max(2, #tostring(math.max(1, api.nvim_win_get_height(win) - 1)))
  return abs, rel
end

--- The cells the single-column modes (and "off") take: with `stable_width` as many as "both", where "both"
--- can show at all.
function M.column_width(win)
  local abs, rel = M.widths(win)
  if cfg.stable_width and not too_narrow((layout_of(win))) then
    return abs + 1 + rel
  end
  return abs
end

local function hl(group, text)
  return "%#" .. group .. "#" .. text
end

--- Is this the line the debugger stopped on? Asked of the signs of the line, not of the rendered column:
--- there a mark (or a sign of higher priority) may be drawn instead of nvim-dap's DapStopped.
local function stopped(buf, lnum)
  if not package.loaded["dap"] then
    return false
  end
  for _, sign in ipairs(vim.fn.sign_getplaced(buf, { group = "*", lnum = lnum })[1].signs) do
    if sign.name == "DapStopped" then
      return true
    end
  end
  return false
end

-- one column per redraw for the lines with nothing on them -------------------------------------
--
-- With 'relativenumber' a cursor move redraws the number of every line, and every line's 'relnum' is new: the
-- column snacks caches per (line, relnum) is rebuilt for each of them, only for its number to be replaced by ours.
-- A line with no sign, no mark and no closed fold has the same column as any other such line, so it is asked of
-- snacks once per redraw. Nothing is kept between redraws.

local function column_of(f)
  local lazyvim = _G.LazyVim
  return lazyvim and lazyvim.statuscolumn() or ""
end

--- The lines of `buf` with a letter mark (those snacks draws), as a set.
local function marked_lines(buf)
  local out = {}
  for _, list in ipairs({ vim.fn.getmarklist(buf), vim.fn.getmarklist() }) do
    for _, mark in ipairs(list) do
      if mark.pos[1] == buf and mark.mark:find("^'%a$") then
        out[mark.pos[2]] = true
      end
    end
  end
  return out
end

--- May the shortcut be used at all? Not when the column is configured to draw something on a plain line.
local function shareable()
  local ok, config = pcall(function()
    return Snacks.config.get("statuscolumn", {})
  end)
  return ok
    and type(config.left) ~= "function"
    and type(config.right) ~= "function"
    and not (config.folds and config.folds.open)
end

--- The lines from `from` to `to` that have a sign or are the line of a closed fold. The folds are asked of the
--- window being drawn: while its column is evaluated another window may be the current one.
local function busy_lines(f, from, to)
  local lines = {}
  for _, mark in ipairs(api.nvim_buf_get_extmarks(f.buf, -1, { from - 1, 0 }, { to - 1, -1 }, { type = "sign" })) do
    lines[mark[2] + 1] = true
  end
  api.nvim_win_call(f.win, function()
    local last = math.min(to, vim.fn.line("$"))
    local lnum = from
    while lnum <= last do
      local start = vim.fn.foldclosed(lnum)
      if start == -1 then
        lnum = lnum + 1
      else
        lines[start] = true
        lnum = vim.fn.foldclosedend(lnum) + 1
      end
    end
  end)
  return lines
end

--- Does line `lnum` of the window have nothing of its own in the column? Signs and folds are asked for a block of
--- lines at a time: a column is drawn top to bottom.
local function plain_line(f, lnum)
  f.marked = f.marked or marked_lines(f.buf)
  if f.marked[lnum] then
    return false
  end
  local block = f.block
  if not block or lnum < block.from or lnum > block.to then
    block = { from = lnum, to = lnum + 127 }
    block.lines = busy_lines(f, block.from, block.to)
    f.block = block
  end
  return not block.lines[lnum]
end

--- snacks' column for the screen row being drawn, shared between rows that have nothing of their own.
---@return string column, boolean plain  whether nothing of the line's own is in it
local function base_column(f, virtnum, lnum)
  -- only inside a redraw (the facts are dropped at its end), and only where our number replaces snacks'
  if not (frame and f.show) then
    return column_of(f), false
  end
  if f.share == nil then
    f.share = shareable()
  end
  if not f.share then
    return column_of(f), false
  end
  local key = virtnum == 0 and "blank" or "blank_wrapped"
  if virtnum == 0 and not plain_line(f, lnum) then
    return column_of(f), false
  end
  local blank = f[key]
  if not blank then
    blank = column_of(f)
    -- (an icon in it would be a stale one from snacks' own cache: not to be handed to other lines)
    if blank ~= "" and not blank:find("%#", 1, true) then
      f[key] = blank
    end
  end
  return blank, true
end

--- The number segment of one buffer line (no trailing space): statusline syntax.
---@param style string  "both"|"hybrid"|"relative"|"absolute"|"interval"
---@param relnum integer  distance from the cursor line, 0 on it
---@param above boolean  the line is above the cursor
---@param opts { last?: integer, stopped?: boolean }  the buffer's last line ("interval"); the debugger's line
function M.segment(style, lnum, relnum, above, abs_width, rel_width, opts)
  if relnum == 0 then
    if style == "both" then
      return hl("XynoLineNrCurrent", pad(lnum, abs_width) .. " " .. string.rep(" ", rel_width - 1) .. marker)
    end
    return hl("XynoLineNrCurrent", pad(style == "relative" and 0 or lnum, abs_width))
  end
  local abs = opts.stopped and "XynoLineNrStopped" or "XynoLineNrAbs"
  local side = opts.stopped and "XynoLineNrStopped" or above and "XynoLineNrAbove" or "XynoLineNrBelow"
  if style == "both" then
    -- a distance wider than its column only happens for treesitter-context's lines far above the window: it
    -- takes room from the padding of the position, so the width stays; "++" when there is none left
    local position, distance = abs_width, rel_width
    local need = #tostring(relnum)
    if need > rel_width then
      if #tostring(lnum) + need <= abs_width + rel_width then
        position, distance = abs_width + rel_width - need, need
      else
        relnum = "++"
      end
    end
    return hl(abs, pad(lnum, position)) .. " " .. hl(side, pad(relnum, distance))
  elseif style == "hybrid" or style == "relative" then
    return hl(side, pad(relnum, abs_width))
  elseif style == "interval" then
    -- every n-th line and the last one (as VS Code's "interval" does)
    local shown = lnum % cfg.interval == 0 or lnum == opts.last or opts.stopped
    return hl(abs, shown and pad(lnum, abs_width) or string.rep(" ", abs_width))
  end
  return hl(abs, pad(lnum, abs_width))
end

-- screen lines (`wrapped`) ---------------------------------------------------------------------

--- Screen rows of the text of line `lnum` (virtual lines are not counted: gj does not stop on them).
local function text_rows(win, lnum, end_vcol)
  local h = api.nvim_win_text_height(win, { start_row = lnum - 1, end_row = lnum - 1, end_vcol = end_vcol })
  return math.max(1, h.all - (h.fill or 0))
end

--- The first and last line of the closed fold at `lnum` (both `lnum` when there is none).
local function fold_of(win, lnum)
  -- (one table: nvim 0.12 passes only the first return value out of nvim_win_call)
  local range = api.nvim_win_call(win, function()
    local first = vim.fn.foldclosed(lnum)
    if first == -1 then
      return { lnum, lnum }
    end
    return { first, vim.fn.foldclosedend(lnum) }
  end)
  return range[1], range[2]
end

--- The cursor's line and the screen row of that line it is on (1 = the first).
local function cursor_row(win)
  local line = api.nvim_win_get_cursor(win)[1]
  local first = fold_of(win, line)
  if first ~= line or not get(win, "wrap") then
    return first, 1
  end
  local virtcol = api.nvim_win_call(win, function()
    return vim.fn.virtcol(".")
  end)
  return line, text_rows(win, line, virtcol)
end

--- Screen rows from the cursor's row to row `virtnum` of line `lnum`: negative above. `f` is the window's facts;
--- the first rows of the lines walked over are kept in it.
local function screen_distance(f, lnum, virtnum)
  local s = f.screen
  local offset = s.offset[lnum]
  if not offset then
    if lnum > s.line then
      local at, o = s.below, s.offset[s.below]
      while at < lnum do
        local first, last = fold_of(f.win, at)
        o = o + (first ~= last and 1 or text_rows(f.win, at))
        at = last + 1
        s.offset[at] = o
      end
      s.below = math.max(at, s.below)
    else
      local at, o = s.above, s.offset[s.above]
      while at > lnum do
        local first, last = fold_of(f.win, at - 1)
        o = o - (first ~= last and 1 or text_rows(f.win, first))
        at = first
        s.offset[at] = o
      end
      s.above = math.min(at, s.above)
    end
    offset = s.offset[lnum] or 0
  end
  return offset + virtnum - (s.row - 1)
end

--- The number segment of the second and later screen rows of a wrapped line: `distance` screen rows from the
--- cursor's (0 = the cursor is on this row).
function M.continuation(style, lnum, distance, above, abs_width, rel_width)
  if distance == 0 then
    if style == "both" then
      return hl("XynoLineNrCurrent", string.rep(" ", abs_width + rel_width) .. marker)
    end
    return hl("XynoLineNrCurrent", pad(style == "relative" and 0 or lnum, abs_width))
  end
  local side = above and "XynoLineNrAbove" or "XynoLineNrBelow"
  if style == "both" then
    return hl(side, string.rep(" ", abs_width + 1) .. pad(distance, rel_width))
  end
  return hl(side, pad(distance, abs_width))
end

local function facts(win)
  local f = frame and frame[win]
  if f then
    return f
  end
  f = { show = false, win = win }
  if M.kind(win) == "code" then
    -- run / debug icons (config/gutter_run.lua), whatever the number mode
    local gutter = package.loaded["config.gutter_run"]
    local buf = api.nvim_win_get_buf(win)
    if gutter and gutter.reserved(buf) then
      f.icons = gutter.rows(buf)
    end
    local number, rnu = get(win, "number"), get(win, "relativenumber")
    if number or rnu then
      f.show = true
      if state.mode == "off" or state.mode == "absolute" or state.mode == "interval" then
        f.style = state.mode
      elseif not rnu then
        f.style = "absolute" -- smart switching, or 'norelativenumber' set by hand
      else
        f.style = M.effective_mode(win)
      end
      f.buf = api.nvim_win_get_buf(win)
      f.abs, f.rel = M.widths(win)
      f.column = M.column_width(win)
      f.cursor = api.nvim_win_get_cursor(win)[1]
      local relative = f.style == "both" or f.style == "hybrid" or f.style == "relative"
      if state.wrapped and rnu and relative and get(win, "wrap") then
        local line, row = cursor_row(win)
        f.screen = { line = line, row = row, offset = { [line] = 0 }, above = line, below = line }
      end
      f.last = f.style == "interval" and api.nvim_buf_line_count(f.buf) or nil
    end
  end
  if frame then
    frame[win] = f
  end
  return f
end

--- Our number segment for buffer line `lnum`, in the form it takes in the column.
local function number_part(f, lnum, plain)
  local segment = ""
  if f.style == "off" then
    if cfg.stable_width then
      segment = "%=" .. hl("XynoLineNrAbs", string.rep(" ", f.column)) .. "%* "
    end
  else
    local relnum = vim.v.relnum
    local above = relnum ~= 0 and lnum < f.cursor
    if f.screen then
      local distance = screen_distance(f, lnum, 0)
      relnum, above = math.abs(distance), distance < 0
    end
    segment = M.segment(
      f.style,
      lnum,
      relnum,
      above,
      f.style == "both" and f.abs or f.column,
      f.rel,
      -- (a line without any sign cannot be the stopped one)
      { last = f.last, stopped = not plain and stopped(f.buf, lnum) }
    )
    segment = "%=" .. segment .. "%* "
  end
  return segment
end

--- What is before and after snacks' number ("%=<digits> ") in the column `base`.
local function around_number(base)
  local from, to = base:find("%%=%d+ ")
  if not from then
    return base, nil
  end
  return base:sub(1, from - 1), base:sub(to + 1)
end

--- The column `base` with our number segment in place of snacks'.
local function numbered(base, f, lnum, plain)
  if not f.show then
    return base
  end
  local head, tail
  if plain then
    -- one split (and one set of icon cells) for all the plain lines of a redraw
    local parts = f.parts
    if not parts or parts[1] ~= base then
      parts = { base, around_number(base) }
      f.parts = parts
    end
    head, tail = parts[2], parts[3]
  else
    head, tail = around_number(base)
  end
  if not tail then
    return base
  end
  return head .. number_part(f, lnum, plain) .. tail
end

--- The sign drawn beside a mark: the one of highest priority on the line that is not a git sign (those have
--- the right-hand cell) and whose glyph is one cell wide, so that both fit the two cells.
local function sign_beside_mark(buf, lnum)
  local best
  local marks = api.nvim_buf_get_extmarks(buf, -1, { lnum - 1, 0 }, { lnum - 1, -1 }, {
    type = "sign",
    details = true,
  })
  for _, mark in ipairs(marks) do
    local d = mark[4]
    local text = d.sign_text and vim.trim(d.sign_text) or ""
    local name = d.sign_hl_group or d.sign_name or ""
    if
      text ~= ""
      and api.nvim_strwidth(text) == 1
      and not name:find("GitSign")
      and not name:find("MiniDiffSign")
      and (not best or (d.priority or 0) > (best.priority or 0))
    then
      best = { text = text, hl = d.sign_hl_group, priority = d.priority }
    end
  end
  return best
end

--- snacks draws one thing in the two left cells, and a mark wins over a sign: it hid the breakpoint, the
--- DapStopped arrow and the diagnostic sign of a marked line. Where it drew a mark and the line has a sign,
--- both are drawn.
local function sign_and_mark(base, buf, lnum)
  local out = base:gsub("%%#SnacksStatusColumnMark#([^ %%]) %%%*", function(letter)
    local sign = sign_beside_mark(buf, lnum)
    if not sign then
      return nil
    end
    local glyph = sign.hl and ("%#" .. sign.hl .. "#" .. sign.text .. "%*") or sign.text
    return glyph .. "%#SnacksStatusColumnMark#" .. letter .. "%*"
  end, 1)
  return out
end

--- A wrapped row (not the first) with its distance. snacks leaves such a row empty: the two cells of its left
--- and right columns are filled in to keep the number where the other rows have it.
local function wrapped_row(base, f)
  local distance = screen_distance(f, vim.v.lnum, vim.v.virtnum)
  local width = f.style == "both" and f.abs or f.column
  local segment = M.continuation(f.style, vim.v.lnum, math.abs(distance), distance < 0, width, f.rel)
  local signs = get(f.win, "signcolumn") ~= "no"
  local left = signs and vim.b[f.buf].snacks_statuscolumn_left ~= false and "  " or ""
  local right = signs and vim.b[f.buf].snacks_statuscolumn_right ~= false and "  " or ""
  local out = base:gsub("%%T$", function()
    return left .. "%=" .. segment .. "%* " .. right .. "%T"
  end)
  return out
end

--- The 'statuscolumn' function: LazyVim's (snacks') column with our number segment in code windows, and the
--- run / debug icons in Rust ones.
function M.statuscolumn()
  local f = facts(vim.g.statusline_winid)
  local virtnum, lnum = vim.v.virtnum, vim.v.lnum
  local base, plain = base_column(f, virtnum, lnum)
  if base == "" then
    return base
  end
  local first = virtnum == 0
  local entry = f.icons and first and f.icons[lnum] or nil
  -- the empty icon cells of a plain line are the same on all of them: added once per redraw
  local decorated = false
  if f.icons and first and plain and not entry then
    if f.undecorated ~= base then
      f.undecorated, f.decorated = base, require("config.gutter_run").decorate(base, nil)
    end
    base, decorated = f.decorated, true
  end
  local out = base
  if first then
    out = numbered(base, f, lnum, plain)
  elseif f.screen and virtnum > 0 then
    out = wrapped_row(base, f)
  end
  if first and not plain and f.buf and base:find("SnacksStatusColumnMark#", 1, true) then
    out = sign_and_mark(out, f.buf, lnum)
  end
  if f.icons and not decorated then
    out = require("config.gutter_run").decorate(out, entry)
  end
  return out
end

local function redraw()
  pcall(vim.cmd, "redraw!")
end

-- ------------------------------------------------------------------ j / k with screen-line distances

local MOTIONS = { { "j", "gj" }, { "k", "gk" }, { "<Down>", "gj" }, { "<Up>", "gk" } }
local saved_maps

--- With the distance in screen lines a count must move screen lines too: j / k / <Down> / <Up> are gj / gk
--- while `wrapped` is on, and what they were before comes back when it goes off.
local function motions(on)
  if on == (saved_maps ~= nil) then
    return
  end
  if on then
    saved_maps = {}
    for _, mode in ipairs({ "n", "x" }) do
      for _, m in ipairs(MOTIONS) do
        saved_maps[#saved_maps + 1] = { mode = mode, lhs = m[1], map = vim.fn.maparg(m[1], mode, false, true) }
        vim.keymap.set(mode, m[1], m[2], { desc = "Move by screen lines", silent = true })
      end
    end
    return
  end
  for _, old in ipairs(saved_maps) do
    pcall(vim.keymap.del, old.mode, old.lhs)
    if next(old.map) then
      vim.fn.mapset(old.map)
    end
  end
  saved_maps = nil
end

--- (line, screen row) each window's column was last drawn for
local drawn_at = {}

--- Neovim redraws the column when the cursor changes lines, not when it moves between the rows of one.
local function follow_cursor()
  if not state.wrapped then
    return
  end
  local win = api.nvim_get_current_win()
  if not (get(win, "wrap") and get(win, "relativenumber") and M.kind(win)) then
    return
  end
  local line, row = cursor_row(win)
  local at = line .. ":" .. row
  if drawn_at[win] ~= at then
    drawn_at[win] = at
    api.nvim__redraw({ win = win, statuscolumn = true })
  end
end

--- Switch the screen-line distances on or off.
---@param on boolean
function M.set_wrapped(on)
  refresh_config()
  state.wrapped, state.wrapped_choice = on, on
  save_state()
  motions(on)
  drawn_at = {}
  redraw()
end

-- ------------------------------------------------------------------ changing the mode

---@param mode string
---@param opts? { persist?: boolean }
function M.set(mode, opts)
  if not is_mode(mode) then
    vim.notify("line numbers: unknown mode " .. tostring(mode), vim.log.levels.ERROR)
    return false
  end
  refresh_config()
  state.mode = mode
  if mode ~= "off" then
    state.last = mode
  end
  if not (opts and opts.persist == false) then
    save_state()
  end
  M.apply_all(true)
  redraw()
  return true
end

function M.mode()
  return state.mode
end

function M.cycle()
  local i = 0
  for k, m in ipairs(M.CYCLE) do
    if m == state.mode then
      i = k
    end
  end
  M.set(state.mode == "off" and state.last or M.CYCLE[i % #M.CYCLE + 1])
  return state.mode
end

function M.toggle()
  M.set(state.mode == "off" and state.last or "off")
  return state.mode
end

--- Forget the saved choice and go back to the configured mode.
function M.reset()
  os.remove(M.state_file())
  init_state()
  motions(state.wrapped)
  M.apply_all(true)
  redraw()
  return state.mode
end

function M.describe()
  local win = api.nvim_get_current_win()
  local lines = {
    ("mode: %s (%s; configured: %s)"):format(state.mode, state.saved and "saved choice" or "from the config", cfg.mode),
  }
  local kind = M.kind(win)
  if kind == "code" then
    local abs, rel = M.widths(win)
    local shown = state.mode
    if (shown == "both" or shown == "hybrid" or shown == "relative") and not get(win, "relativenumber") then
      shown = "absolute"
    elseif shown == "both" then
      shown = M.effective_mode(win)
    end
    if not get(win, "number") then
      shown = "off ('nonumber' set in this window)"
    end
    lines[#lines + 1] = ("this window: shows %s; column widths: number %d, relative %d"):format(shown, abs, rel)
  else
    lines[#lines + 1] = "this window: special window, left as it is"
  end
  local function onoff(v)
    return v and "on" or "off"
  end
  lines[#lines + 1] = "relative distance in screen lines (wrapped): " .. onoff(state.wrapped)
  lines[#lines + 1] = ("smart switching (hybrid/relative): insert %s, unfocused %s, command line %s"):format(
    onoff(cfg.smart_insert),
    onoff(cfg.smart_unfocused),
    onoff(cfg.smart_cmdline)
  )
  lines[#lines + 1] = ('interval: every %d lines; "both" shows "hybrid" below %d columns; stable width %s'):format(
    cfg.interval,
    cfg.min_width,
    onoff(cfg.stable_width)
  )
  lines[#lines + 1] = "state file: " .. M.state_file()
  return table.concat(lines, "\n")
end

local function command(c)
  local arg = c.fargs[1] or "status"
  if arg == "status" then
    vim.notify(M.describe())
    return
  end
  if arg == "wrapped" then
    M.set_wrapped(not state.wrapped)
    vim.notify("Line numbers: relative distance in " .. (state.wrapped and "screen" or "buffer") .. " lines")
    return
  elseif arg == "cycle" then
    M.cycle()
  elseif arg == "toggle" then
    M.toggle()
  elseif arg == "reset" then
    M.reset()
  elseif not M.set(arg) then
    return
  end
  vim.notify("Line numbers: " .. state.mode)
end

-- ------------------------------------------------------------------ setup

local function default_highlights()
  for group, link in pairs(M.GROUPS) do
    api.nvim_set_hl(0, group, { link = link, default = true })
  end
end

local function autocommands()
  local group = api.nvim_create_augroup("xynovim_line_numbers", { clear = true })
  local function au(events, opts)
    opts.group = group
    api.nvim_create_autocmd(events, opts)
  end
  local function apply_buf(buf)
    apply_current()
    for _, win in ipairs(vim.fn.win_findbuf(buf)) do
      M.apply(win)
    end
  end
  au({ "BufWinEnter", "BufEnter", "WinEnter", "TermOpen" }, {
    callback = function(ev)
      apply_buf(ev.buf)
    end,
  })
  au("WinLeave", {
    callback = function()
      M.apply(api.nvim_get_current_win(), true)
    end,
  })
  au("ModeChanged", {
    pattern = { "*:[iR]*", "[iR]*:*" },
    callback = function()
      apply_current()
    end,
  })
  au({ "CmdlineEnter", "CmdlineLeave" }, {
    pattern = ":",
    callback = function(ev)
      typing_command = ev.event == "CmdlineEnter"
      if cfg.smart_cmdline then
        apply_current()
        vim.cmd("redraw") -- nothing redraws the window while the command line is open
      end
    end,
  })
  au("FocusLost", {
    callback = function()
      focused = false
      M.apply_all()
    end,
  })
  au("FocusGained", {
    callback = function()
      focused = true
      M.apply_all()
    end,
  })
  -- a plugin sets 'filetype' / 'buftype' and its window options after the buffer is shown: look again
  au("FileType", {
    callback = function(ev)
      apply_buf(ev.buf)
      vim.schedule(M.apply_all)
    end,
  })
  au("OptionSet", {
    pattern = { "buftype", "diff" },
    callback = function()
      vim.schedule(function()
        M.apply_all(true) -- a diff window changes the layout of the other diff windows too
      end)
    end,
  })
  au("WinResized", {
    callback = function()
      local wins = vim.v.event.windows or {}
      for _, win in ipairs(wins) do
        if api.nvim_win_is_valid(win) and get(win, "diff") then
          return M.apply_all(true) -- the layout of a diff window depends on the others
        end
      end
      for _, win in ipairs(wins) do
        M.apply(win)
        reset_width(win)
      end
    end,
  })
  au("VimEnter", {
    callback = function()
      M.apply_all()
    end,
  })
  au("User", {
    pattern = "VeryLazy",
    callback = function()
      refresh_config() -- config.ui is up: the ascii marker
      M.apply_all()
    end,
  })
  au("ColorScheme", { callback = default_highlights })
  au({ "CursorMoved" }, { callback = follow_cursor })
  -- LazyVim maps j / k when it loads its keymaps (VeryLazy): ours go over them, so after
  au("User", {
    pattern = "VeryLazy",
    callback = function()
      vim.schedule(function()
        motions(state.wrapped)
      end)
    end,
  })
end

local setup_done = false

function M.setup()
  if setup_done then
    return
  end
  setup_done = true
  init_state()
  default_highlights()
  -- LazyVim's options set 'statuscolumn' just before: wrap it (our function calls LazyVim's)
  vim.o.statuscolumn = M.STATUSCOLUMN
  autocommands()
  api.nvim_set_decoration_provider(api.nvim_create_namespace("xynovim_line_numbers"), {
    on_start = function()
      frame = {}
    end,
    on_end = function()
      frame = nil
    end,
  })
  api.nvim_create_user_command("XynoLineNumbers", command, {
    nargs = "?",
    desc = "Line numbers: both|hybrid|relative|absolute|interval|off|cycle|toggle|wrapped|status|reset",
    complete = function(lead)
      local all = vim.list_extend(vim.list_slice(M.MODES), { "cycle", "toggle", "wrapped", "status", "reset" })
      return vim.tbl_filter(function(m)
        return vim.startswith(m, lead)
      end, all)
    end,
  })
end

--- Re-read vim.g.xynovim_line_numbers and apply (the configured mode only when nothing is saved).
function M.reload()
  init_state()
  motions(state.wrapped)
  M.apply_all(true)
  redraw()
end

return M
