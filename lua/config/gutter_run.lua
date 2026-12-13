-- Run / test / debug icons in the gutter, clickable, from rust-analyzer's runnable code lenses.
--
--   ▶  run the binary, the test or the test module of the line       (left click)
--     debug it                                                     (left click)
--   right click on either: every lens of the line in a menu
--
-- The full-line "▶︎ Run | ⚙︎ Debug" lenses become optional: vim.g.xynovim_code_lens, or :XynoCodeLens
--   "gutter" (default)  icons; the other lenses (implementations, references) stay lines
--   "full"              icons, and the Run / Debug lines too
--   "off"               no icons, the lines as rust-analyzer sends them
--
-- The runnables are taken from the textDocument/codeLens answers Neovim's codelens feature asks for, so nothing
-- is requested twice; they are kept as extmarks, so they move with edits. `<leader>cc` (run the lens at the
-- cursor) asks the server itself and works in every mode. A click runs the same client command the lens line
-- does (rust-analyzer.runSingle / debugSingle: rustaceanvim, with this config's trust gate and nextest).
local api = vim.api

local M = {}

local ns = api.nvim_create_namespace("xynovim_gutter_run")

local RUNNABLE = { ["rust-analyzer.runSingle"] = "run", ["rust-analyzer.debugSingle"] = "debug" }

--- [buf][extmark id] = { client_id, lenses, kinds = { run = lens, debug = lens } }
local marks = {}

function M.mode()
  local v = vim.g.xynovim_code_lens
  return (v == "full" or v == "off") and v or "gutter"
end

local function redraw(buf)
  vim.schedule(function()
    if api.nvim_buf_is_valid(buf) then
      pcall(api.nvim__redraw, { buf = buf, statuscolumn = true })
    end
  end)
end

--- One codeLens answer of `client_id` for `buf`: keep its runnables, and return the lenses that are still to be
--- drawn as lines (all of them in "full" and "off" mode).
---@param result lsp.CodeLens[]
function M.capture(buf, client_id, result)
  if not api.nvim_buf_is_valid(buf) then
    return result
  end
  local mine = marks[buf] or {}
  marks[buf] = mine
  for id, m in pairs(mine) do
    if m.client_id == client_id then
      api.nvim_buf_del_extmark(buf, ns, id)
      mine[id] = nil
    end
  end
  local by_row, others = {}, {}
  local count = api.nvim_buf_line_count(buf)
  for _, lens in ipairs(result) do
    local kind = lens.command and RUNNABLE[lens.command.command]
    local row = lens.range.start.line
    if kind and row < count then
      local m = by_row[row] or { client_id = client_id, lenses = {}, kinds = {} }
      by_row[row] = m
      m.lenses[#m.lenses + 1] = lens
      m.kinds[kind] = m.kinds[kind] or lens
    else
      others[#others + 1] = lens
    end
  end
  for row, m in pairs(by_row) do
    local line = api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or ""
    local id = api.nvim_buf_set_extmark(buf, ns, row, #(line:match("^%s*") or ""), {
      end_row = row,
      end_col = #line,
      right_gravity = false,
      invalidate = true, -- the line was deleted: no icon until the server says where it went
    })
    mine[id] = m
  end
  redraw(buf)
  return M.mode() == "gutter" and others or result
end

--- The runnables of `buf` by line number (1-based).
function M.rows(buf)
  local mine = marks[buf]
  local out = {}
  if not mine or M.mode() == "off" then
    return out
  end
  for _, mark in ipairs(api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
    local m = mine[mark[1]]
    if m and not mark[4].invalid then
      out[mark[2] + 1] = m
    end
  end
  return out
end

--- Does the gutter of `buf` keep a cell for the icons? A Rust source file of a cargo package: known when the
--- file is opened, so the text does not move when the server answers.
function M.reserved(buf)
  if M.mode() == "off" or vim.bo[buf].filetype ~= "rust" or vim.bo[buf].buftype ~= "" then
    return false
  end
  local known = vim.b[buf].xynovim_cargo_file
  if known == nil then
    known = vim.fs.root(buf, "Cargo.toml") ~= nil
    vim.b[buf].xynovim_cargo_file = known
  end
  return known
end

local function icons()
  local ascii = require("config.ui").ascii_active()
  return ascii and ">" or "▶", ascii and "d" or "\239\134\136" -- U+F188, a bug
end

local function button(group, fn, glyph)
  return ("%%#%s#%%@v:lua.require'config.gutter_run'.%s@%s%%X%%*"):format(group, fn, glyph)
end

--- The snacks column `base` with the icons of the line: the run icon in the blank cell behind the git sign, the
--- debug icon after it. `entry` is the line's runnables (nil: two blank cells).
--- The two click regions are on every row, blank ones too: Neovim 0.12 keeps one set of click regions for the
--- whole column (that of the row drawn last), so a region only on the rows with an icon did not answer there.
---@param base string statusline syntax ending in "%T"
function M.decorate(base, entry)
  local r, d = icons()
  local run = button("XynoRunIcon", "run", entry and entry.kinds.run and r or " ")
  local debug = button("XynoDebugIcon", "debug", entry and entry.kinds.debug and d or " ")
  local out, n = base:gsub(" %%%*%%T$", function()
    return "%*" .. run .. debug .. "%T"
  end)
  if n == 0 then
    out, n = base:gsub("  %%T$", function()
      return " " .. run .. debug .. "%T"
    end)
  end
  if n == 0 then
    out = base:gsub("%%T$", " %%T") -- a two-cell sign there: no room, keep the width
  end
  return out
end

-- ------------------------------------------------------------------ clicks

local function exec(buf, client_id, lens)
  local client = vim.lsp.get_client_by_id(client_id)
  if not client then
    return vim.notify("the language server of this icon has stopped", vim.log.levels.WARN)
  end
  client:exec_cmd(lens.command, { bufnr = buf })
end

local function menu(buf, entry)
  vim.ui.select(entry.lenses, {
    prompt = "Run",
    kind = "codelens",
    format_item = function(lens)
      local args = lens.command.arguments
      local label = args and args[1] and args[1].label
      return require("config.ui_chrome").ascii_title(lens.command.title) .. (label and ("  " .. label) or "")
    end,
  }, function(lens)
    if lens then
      exec(buf, entry.client_id, lens)
    end
  end)
end

local function click(kind, mouse_button)
  local pos = vim.fn.getmousepos()
  if pos.winid == 0 or not api.nvim_win_is_valid(pos.winid) then
    return
  end
  local buf = api.nvim_win_get_buf(pos.winid)
  local entry = M.rows(buf)[pos.line]
  if not entry then
    -- a blank cell: what a click anywhere else in the column does
    local ok, column = pcall(require, "snacks.statuscolumn")
    if ok then
      column.click_fold()
    end
    return
  end
  api.nvim_set_current_win(pos.winid)
  api.nvim_win_set_cursor(pos.winid, { pos.line, 0 })
  -- not inside the click handler: a picker or a terminal opened there would not take the focus
  vim.schedule(function()
    if mouse_button == "r" or not entry.kinds[kind] then
      menu(buf, entry)
    else
      exec(buf, entry.client_id, entry.kinds[kind])
    end
  end)
end

function M.run(_, _, mouse_button)
  click("run", mouse_button)
end

function M.debug(_, _, mouse_button)
  click("debug", mouse_button)
end

-- ------------------------------------------------------------------ setup

local function highlights()
  api.nvim_set_hl(0, "XynoRunIcon", { link = "DiagnosticOk", default = true })
  api.nvim_set_hl(0, "XynoDebugIcon", { link = "DiagnosticWarn", default = true })
end

--- Ask the servers for the lenses again (after a mode change).
local function refresh()
  if not (vim.lsp.codelens and vim.lsp.codelens.enable) then
    return
  end
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_is_loaded(buf) and #vim.lsp.get_clients({ bufnr = buf, name = "rust-analyzer" }) > 0 then
      vim.lsp.codelens.enable(false, { bufnr = buf })
      vim.lsp.codelens.enable(true, { bufnr = buf })
    end
  end
  vim.cmd("redraw!")
end

local installed = false

--- Hook into Neovim's codelens answers (lua/plugins/codelens.lua, before a server attaches).
function M.install()
  if installed or not (vim.lsp.codelens and vim.lsp.codelens.enable) then
    return
  end
  local provider = require("vim.lsp._capability").all.codelens
  if not (provider and type(provider.handler) == "function") then
    return
  end
  installed = true
  local handler = provider.handler
  provider.handler = function(self, err, result, ctx)
    local client = ctx and vim.lsp.get_client_by_id(ctx.client_id)
    -- (only an answer for the text as it is now: the built-in handler drops the others too)
    if
      not err
      and result
      and client
      and client.name == "rust-analyzer"
      and vim.lsp.util.buf_versions[self.bufnr] == ctx.version
    then
      result = M.capture(self.bufnr, ctx.client_id, result)
    end
    return handler(self, err, result, ctx)
  end

  highlights()
  local group = api.nvim_create_augroup("xynovim_gutter_run", { clear = true })
  api.nvim_create_autocmd("ColorScheme", { group = group, callback = highlights })
  api.nvim_create_autocmd("LspDetach", {
    group = group,
    callback = function(ev)
      for id, m in pairs(marks[ev.buf] or {}) do
        if m.client_id == ev.data.client_id then
          pcall(api.nvim_buf_del_extmark, ev.buf, ns, id)
          marks[ev.buf][id] = nil
        end
      end
      redraw(ev.buf)
    end,
  })
  api.nvim_create_autocmd("BufWipeout", {
    group = group,
    callback = function(ev)
      marks[ev.buf] = nil
    end,
  })
  api.nvim_create_user_command("XynoCodeLens", function(c)
    local arg = vim.trim(c.args)
    if arg == "gutter" or arg == "full" or arg == "off" then
      vim.g.xynovim_code_lens = arg
      refresh()
    elseif arg ~= "" then
      return vim.notify("XynoCodeLens: gutter, full or off", vim.log.levels.WARN)
    end
    vim.notify("run / debug code lenses: " .. M.mode())
  end, {
    nargs = "?",
    desc = "Run / debug: gutter icons, full-line lenses too (full), or no icons (off)",
    complete = function()
      return { "gutter", "full", "off" }
    end,
  })
end

return M
