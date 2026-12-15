-- Scope highlighting of the rainbow brackets (lua/config/rainbow.lua), after the JetBrains plugin:
--   Ctrl+right-click  "Highlight Current Scope": the innermost bracket pair around the click, its text range
--                     tinted with the pair's own rainbow colour mixed 0.2 into the editor background
--                     (the plugin: alpha 0.2), the two brackets marked as a box.
--   Alt+right-click   "Restrain Scope Highlighting": everything outside the pair is dimmed.
-- ESC (or any key, `scope.any_key`) clears it. Both are one-shot: nothing follows the cursor.
--
-- The plugin draws a BOXED effect (a rectangle outline) around the range. `scope.box = "outline"` (default)
-- draws it on the cell edges (lua/config/rainbow_box.lua: underline / overline above and below, thin bars at
-- the sides in blank cells only), without adding a line, shifting a column or covering a character, and draws
-- the two brackets inverted (rainbow colour as background). "inverse" draws only the two brackets inverted,
-- "underline" underlines them, "none" neither.
--
-- Debugger: the plugin's rule "respect the Execution Point colour" is kept: the tint is not painted on a line
-- that carries nvim-dap's stopped-line sign (`DapStoppedLine`), so the current line of a stopped session keeps
-- its own colour.
local api = vim.api

local M = {}

local sns = api.nvim_create_namespace("xyno_rainbow_scope")
M.ns = sns

local active -- { buf, mode, pair, key_id }
local key_ns = api.nvim_create_namespace("xyno_rainbow_scope_keys")

local function R()
  return require("config.rainbow")
end

function M.active()
  return active and { buf = active.buf, mode = active.mode, pair = active.pair } or nil
end

function M.clear()
  if not active then
    return false
  end
  require("config.rainbow_box").clear()
  if api.nvim_buf_is_valid(active.buf) then
    api.nvim_buf_clear_namespace(active.buf, sns, 0, -1)
  end
  vim.on_key(nil, key_ns)
  active = nil
  pcall(vim.cmd, "redraw")
  return true
end

local function is_mouse_key(key)
  local k = vim.fn.keytrans(key)
  return k:find("Mouse", 1, true) or k:find("Release", 1, true) or k:find("Drag", 1, true) or k:find("Scroll", 1, true)
end

local function arm_clear()
  local any = R().opts().scope.any_key
  vim.on_key(function(key)
    if not active then
      return
    end
    if is_mouse_key(key) then
      return
    end
    if any or key == "\27" then
      vim.schedule(M.clear)
    end
  end, key_ns)
end

--- true plus nothing, or false plus the reason, when the options say the highlight must not show now
local function suppressed()
  local o = R().opts().scope
  if o.suppress_diff and vim.wo.diff then
    return "suppressed in diff windows (scope.suppress_diff)"
  end
  if o.suppress_debug then
    local dap = package.loaded["dap"]
    if dap and dap.session and dap.session() then
      return "suppressed while debugging (scope.suppress_debug)"
    end
  end
  return nil
end

local function underline_group(base, idx)
  local name = "XynoRainbowBoxU" .. idx
  local hl = api.nvim_get_hl(0, { name = base, link = false })
  api.nvim_set_hl(0, name, { fg = hl.fg, sp = hl.fg, underline = true, bold = true })
  return name
end

--- "Keep original colours": the text outside the scope keeps the hue of its tree-sitter highlight, each colour
--- mixed towards the background like the plain restrain colour. Only the rows around the visible ones are
--- processed (300 each way). Colours of LSP semantic tokens are not read (they are painted over by the dim).
local function keep_colors(buf, pair, o, mark)
  local P = require("config.rainbow_palette")
  local hl = vim.treesitter.highlighter.active[buf]
  if not hl then
    return
  end
  local light = P.variant() == "light"
  local surfaces = P.surfaces()
  local cache = {}
  local function dim_group(fg)
    local g = cache[fg]
    if not g then
      local hexfg = string.format("#%06x", fg)
      local c = P.dim(hexfg, o, surfaces, light)
      g = "XynoRainbowDim" .. c:sub(2)
      api.nvim_set_hl(0, g, { fg = tonumber(c:sub(2), 16) })
      cache[fg] = g
    end
    return g
  end
  local function fg_of(name, lang)
    local parts = vim.split(name, ".", { plain = true })
    for i = #parts, 1, -1 do
      local base = "@" .. table.concat(parts, ".", 1, i)
      for _, g in ipairs({ base .. "." .. lang, base }) do
        local h = api.nvim_get_hl(0, { name = g, link = false })
        if h.fg then
          return h.fg
        end
      end
    end
  end
  local top = math.max(vim.fn.line("w0") - 1 - 300, 0)
  local bot = math.min(vim.fn.line("w$") + 300, api.nvim_buf_line_count(buf))
  local function inside(r, c, er, ec)
    -- overlaps the scope (brackets included)?
    local o_r, o_c, c_r, c_c = pair.o[1], pair.o[2], pair.c[3], pair.c[4]
    local starts_after = r > c_r or (r == c_r and c >= c_c)
    local ends_before = er < o_r or (er == o_r and ec <= o_c)
    return not (starts_after or ends_before)
  end
  hl.tree:for_each_tree(function(tree, ltree)
    local lang = ltree:lang()
    local q = vim.treesitter.query.get(lang, "highlights")
    if not q then
      return
    end
    for id, node in q:iter_captures(tree:root(), buf, top, bot) do
      local name = q.captures[id]
      if name:sub(1, 1) ~= "_" then
        local fg = fg_of(name, lang)
        local r, c, er, ec = node:range()
        if fg and not inside(r, c, er, ec) then
          mark(r, c, { end_row = er, end_col = ec, hl_group = dim_group(fg), priority = 252 })
        end
      end
    end
  end)
end

--- 0-based rows of `buf` that carry nvim-dap's "stopped here" sign (the Execution Point), as a set.
local function stopped_rows(buf)
  local rows = {}
  buf = buf == 0 and api.nvim_get_current_buf() or buf
  local ok, placed = pcall(vim.fn.sign_getplaced, buf, { group = "dap_pos" })
  if ok and placed and placed[1] then
    for _, sign in ipairs(placed[1].signs or {}) do
      rows[sign.lnum - 1] = true
    end
  end
  return rows
end
M._stopped_rows = stopped_rows

--- The window that gets the box: the current one when it shows `buf`, else the first that does.
local function box_window(buf)
  local cur = api.nvim_get_current_win()
  if api.nvim_win_get_buf(cur) == buf then
    return cur
  end
  local w = vim.fn.bufwinid(buf)
  return w ~= -1 and w or nil
end

--- Draw the box of `pair` (lua/config/rainbow_box.lua), following the brackets through edits.
local function outline(buf, pair, open_mark, close_mark, prio)
  local win = box_window(buf)
  local hl = api.nvim_get_hl(0, { name = pair.group, link = false })
  if not win or not hl.fg then
    return
  end
  local function range()
    local o = api.nvim_buf_get_extmark_by_id(buf, sns, open_mark, {})
    local c = api.nvim_buf_get_extmark_by_id(buf, sns, close_mark, {})
    if o[1] and c[1] and c[1] >= o[1] then
      return o[1], c[1]
    end
  end
  require("config.rainbow_box").show(win, ("#%06x"):format(hl.fg), range, prio)
end

--- Highlight (mode "scope") or restrain ("restrain") the pair around (row, col) of `buf`.
---@return boolean ok, string? message
function M.show(mode, buf, row, col)
  local rb = R()
  local why = suppressed()
  if why then
    return false, why
  end
  local pair = rb.pair_at(buf, row, col)
  if not pair then
    return false, "no bracket scope here"
  end
  M.clear()
  local o = rb.opts()
  local prio = o.priority
  local active_box
  local function mark(r, c, opts)
    opts.strict = false
    local ok, id = pcall(api.nvim_buf_set_extmark, buf, sns, r, c, opts)
    return ok and id or nil
  end
  if mode == "scope" then
    -- the tint, split around rows that carry the debugger's Execution Point
    local tint = "XynoRainbowScope" .. pair.index
    local stopped = stopped_rows(buf)
    local seg_start = pair.o[1]
    -- inside a box the tint starts where the code does: the indentation left of the box stays untouched
    local indent
    if o.scope.box == "outline" then
      for _, line in ipairs(api.nvim_buf_get_lines(buf, pair.o[1], pair.c[3] + 1, false)) do
        local ws = line:match("^(%s*)%S")
        if ws then
          indent = math.min(indent or #ws, #ws)
        end
      end
    end
    local function flush(a, b) -- rows a..b (inclusive) of the range
      if a > b then
        return
      end
      if indent and indent > 0 then
        for row = a, b do
          local text = api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or ""
          local sc = row == pair.o[1] and pair.o[2] or math.min(indent, #text)
          local er, ec = row, #text
          if row == pair.c[3] then
            er, ec = pair.c[3], pair.c[4]
          end
          mark(row, sc, { end_row = er, end_col = ec, hl_group = tint, priority = prio + 5 })
        end
        return
      end
      local sr, sc = a, (a == pair.o[1]) and pair.o[2] or 0
      local er, ec
      if b == pair.c[3] then
        er, ec = pair.c[3], pair.c[4]
      else
        er, ec = b + 1, 0
      end
      mark(sr, sc, { end_row = er, end_col = ec, hl_group = tint, priority = prio + 5 })
    end
    if next(stopped) == nil then
      flush(pair.o[1], pair.c[3])
    else
      for row = pair.o[1], pair.c[3] do
        if stopped[row] then
          flush(seg_start, row - 1)
          seg_start = row + 1
        end
      end
      flush(seg_start, pair.c[3])
    end
    if o.scope.box ~= "none" then
      local g = (o.scope.box == "inverse" or o.scope.box == "outline") and ("XynoRainbowBox" .. pair.index)
        or underline_group(pair.group, pair.index)
      local ob = pair.o
      local cb = pair.c
      local open_mark = mark(ob[1], ob[2], { end_row = ob[1], end_col = ob[2] + 1, hl_group = g, priority = prio + 10 })
      local close_mark = mark(cb[1], cb[2], { end_row = cb[3], end_col = cb[4], hl_group = g, priority = prio + 10 })
      if o.scope.box == "outline" and open_mark and close_mark then
        -- below diagnostics: where both want the underline of a cell, the diagnostic's stays
        active_box = function()
          outline(buf, pair, open_mark, close_mark, math.min(prio + 10, vim.hl.priorities.diagnostics - 1))
        end
      end
    end
  else
    local g = "XynoRainbowRestrain"
    local last = api.nvim_buf_line_count(buf) - 1
    local last_col = #(api.nvim_buf_get_lines(buf, last, last + 1, false)[1] or "")
    mark(0, 0, { end_row = pair.o[1], end_col = pair.o[2], hl_group = g, priority = 250 })
    mark(pair.c[3], pair.c[4], { end_row = last, end_col = last_col, hl_group = g, priority = 250 })
    if o.scope.restrain_keep_colors then
      keep_colors(buf, pair, o, mark)
    end
  end
  active = { buf = buf, mode = mode, pair = pair }
  arm_clear()
  if active_box then
    active_box()
  end
  pcall(vim.cmd, "redraw")
  return true
end

--- At the cursor of the current window.
function M.at_cursor(mode)
  local pos = api.nvim_win_get_cursor(0)
  return M.show(mode, api.nvim_get_current_buf(), pos[1] - 1, pos[2])
end

local function at_mouse(mode)
  if not R().opts().scope.mouse then
    return
  end
  local m = vim.fn.getmousepos()
  if m.winid == 0 or m.line == 0 then
    return
  end
  local buf = api.nvim_win_get_buf(m.winid)
  local ok, msg = M.show(mode, buf, m.line - 1, math.max(m.column - 1, 0))
  if not ok and msg then
    vim.notify("rainbow brackets: " .. msg, vim.log.levels.INFO)
  end
end

local mapped = false

function M.setup()
  local want = R().opts().scope.mouse
  if want and not mapped then
    vim.keymap.set("n", "<C-RightMouse>", function()
      at_mouse("scope")
    end, { desc = "Rainbow brackets: highlight current scope" })
    vim.keymap.set("n", "<A-RightMouse>", function()
      at_mouse("restrain")
    end, { desc = "Rainbow brackets: restrain scope highlighting" })
    mapped = true
  elseif not want and mapped then
    pcall(vim.keymap.del, "n", "<C-RightMouse>")
    pcall(vim.keymap.del, "n", "<A-RightMouse>")
    mapped = false
  end
end

return M
