-- The narrow debugger layout's tabbed pane (config/narrow.lua): below 120 columns there is room for two
-- panes side by side, not five, and a stack column a fifth of the window wide broke frame names mid-word.
-- The variables get one pane; the stack, watches, breakpoints, console and REPL share the other, one tab at a
-- time, named in its winbar (clickable, <Tab> / <S-Tab>) with the number of watches and breakpoints and a
-- mark for console output not seen yet.
local M = {}

M.NAME = "xyno_panel"

local TABS = {
  { id = "stacks", label = "Stack", short = "Stack" },
  { id = "watches", label = "Watches", short = "Watch" },
  { id = "breakpoints", label = "Breakpoints", short = "Brk" },
  { id = "console", label = "Console", short = "Out" },
  { id = "repl", label = "REPL", short = "REPL" },
}
M.TABS = TABS

local current = "stacks"
local seen_lines = 0
local registered = false

function M.current()
  return current
end

local function element(id)
  return require("dapui").elements[id]
end

--- The buffer of the selected tab (dap-ui asks for it to fill the pane).
local function buffer()
  return element(current).buffer()
end

--- Register the pane as a dap-ui element (once; a later dapui.setup() keeps custom elements).
function M.register()
  if registered then
    return
  end
  registered = true
  require("dapui").register_element(M.NAME, {
    render = function() end,
    buffer = buffer,
    allow_without_session = true,
  })
end

--- The windows showing the pane.
function M.windows()
  local ok, windows = pcall(require, "dapui.windows")
  local out = {}
  for _, layout in ipairs(ok and windows.layouts or {}) do
    for win, get in pairs(layout.win_bufs) do
      if get == buffer and vim.api.nvim_win_is_valid(win) then
        out[#out + 1] = win
      end
    end
  end
  return out
end

local function console_lines()
  local ok, buf = pcall(function()
    return element("console").buffer()
  end)
  if not ok or not vim.api.nvim_buf_is_valid(buf) then
    return 0
  end
  -- a terminal buffer is as tall as its window: count the lines that have text
  local n = 0
  for _, l in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
    if l ~= "" then
      n = n + 1
    end
  end
  return n
end

local function count(id)
  if id == "watches" then
    local ok, list = pcall(function()
      return element("watches").get()
    end)
    return ok and #list or 0
  elseif id == "breakpoints" then
    local n = 0
    for _, list in pairs(require("dap.breakpoints").get()) do
      n = n + #list
    end
    return n
  end
  return 0
end

--- The tab names, as long as `width` columns allow.
function M.labels(width)
  local forms = {
    function(t, n)
      return " " .. t.label .. (n > 0 and (" " .. n) or "") .. " "
    end,
    function(t, n)
      return (t.id == "stacks" and " " or "") .. t.label .. (n > 0 and (" " .. n) or "") .. " "
    end,
    function(t, n)
      return " " .. t.short .. (n > 0 and (" " .. n) or "") .. " "
    end,
    function(t, n)
      return t.short .. (n > 0 and tostring(n) or "") .. " "
    end,
    function(t)
      return t.short:sub(1, 1) .. " "
    end,
  }
  local counts = {}
  for _, t in ipairs(TABS) do
    counts[t.id] = count(t.id)
  end
  local new_output = current ~= "console" and console_lines() > seen_lines
  for i, form in ipairs(forms) do
    local out, used = {}, 0
    for _, t in ipairs(TABS) do
      local text = form(t, counts[t.id])
      if t.id == "console" and new_output then
        text = text:gsub(" $", "") .. "• "
      end
      used = used + vim.api.nvim_strwidth(text)
      out[#out + 1] = { id = t.id, text = text }
    end
    if used <= width or i == #forms then
      return out
    end
  end
end

function M.winbar()
  local win = vim.g.statusline_winid or vim.api.nvim_get_current_win()
  local out = {}
  for i, l in ipairs(M.labels(vim.api.nvim_win_get_width(win))) do
    local group = l.id == current and "XynoDapTabActive" or "XynoDapTab"
    out[#out + 1] = ("%%%d@v:lua.XynoDapTabClick@%%#%s#%s%%*%%X"):format(i, group, (l.text:gsub("%%", "%%%%")))
  end
  return table.concat(out)
end

local BAR = "%!v:lua.require'config.dap_panel'.winbar()"

local function map_keys(buf)
  if vim.b[buf].xyno_panel_keys then
    return
  end
  vim.b[buf].xyno_panel_keys = true
  vim.keymap.set("n", "<Tab>", function()
    M.cycle(1)
  end, { buffer = buf, desc = "Next debugger tab" })
  vim.keymap.set("n", "<S-Tab>", function()
    M.cycle(-1)
  end, { buffer = buf, desc = "Previous debugger tab" })
end

--- Frame names and paths break between their parts, not inside a word, in every debugger window.
local function tidy(win)
  vim.wo[win][0].linebreak = true
  vim.wo[win][0].breakindent = true
end

--- Winbar, keys and wrapping for the pane (and wrapping for the other debugger windows), after dap-ui drew.
function M.attach()
  vim.api.nvim_set_hl(0, "XynoDapTab", { default = true, link = "WinBarNC" })
  vim.api.nvim_set_hl(0, "XynoDapTabActive", { default = true, link = "TabLineSel" })
  local ok, windows = pcall(require, "dapui.windows")
  for _, layout in ipairs(ok and windows.layouts or {}) do
    for win in pairs(layout.win_bufs) do
      if vim.api.nvim_win_is_valid(win) then
        tidy(win)
      end
    end
  end
  for _, win in ipairs(M.windows()) do
    vim.api.nvim_set_option_value("winbar", BAR, { win = win, scope = "local" })
    map_keys(vim.api.nvim_win_get_buf(win))
  end
  if current == "console" then
    seen_lines = console_lines()
  end
end

--- Show tab `id` in the pane.
function M.show(id)
  if current == "console" then
    seen_lines = console_lines()
  end
  current = id
  local buf = buffer()
  for _, win in ipairs(M.windows()) do
    vim.api.nvim_win_set_buf(win, buf)
    tidy(win)
  end
  M.attach()
  local e = element(id)
  if e and e.render then
    pcall(e.render)
  end
  vim.cmd("redrawstatus!")
end

function M.cycle(step)
  for i, t in ipairs(TABS) do
    if t.id == current then
      return M.show(TABS[(i - 1 + step) % #TABS + 1].id)
    end
  end
end

_G.XynoDapTabClick = function(index, _, button)
  local t = TABS[index]
  if t and (button == nil or button == "l") then
    require("config.dap_panel").show(t.id)
  end
end

local function show_output()
  if current == "stacks" and #M.windows() > 0 and console_lines() > 0 then
    M.show("console")
  end
  vim.cmd("redrawstatus!")
end

--- `fn` once the debuggee's terminal is done. Putting a terminal whose process has just exited into a window
--- takes Neovim down on Windows (see config/dap_values.lua, `settle_terminal`); after TermClose it is safe.
local function after_exit(term_buf, fn)
  if vim.fn.has("win32") ~= 1 or not term_buf or not vim.api.nvim_buf_is_valid(term_buf) then
    return vim.defer_fn(fn, 100)
  end
  if vim.b[term_buf].xyno_exited then
    return vim.schedule(fn)
  end
  vim.api.nvim_create_autocmd("TermClose", { buffer = term_buf, once = true, callback = vim.schedule_wrap(fn) })
end

--- A new session starts on the stack; one that ended shows what the program printed.
function M.listen()
  local dap = require("dap")
  local key = "xynovim_panel"
  dap.listeners.before.event_initialized[key] = function()
    seen_lines = 0
    current = "stacks"
    vim.schedule(function()
      if #M.windows() > 0 then
        M.show("stacks")
      end
    end)
  end
  vim.api.nvim_create_autocmd("TermClose", {
    group = vim.api.nvim_create_augroup("xynovim_dap_panel", { clear = true }),
    callback = function(ev)
      vim.b[ev.buf].xyno_exited = true
    end,
  })
  local function ended(session)
    after_exit(session and session.term_buf, show_output)
  end
  dap.listeners.after.event_terminated[key] = ended
  dap.listeners.after.event_exited[key] = ended
  dap.listeners.after.event_output[key] = function()
    vim.schedule(function()
      vim.cmd("redrawstatus!")
    end)
  end
end

return M
