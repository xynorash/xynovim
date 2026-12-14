-- Debug controls the way an IDE has them:
--   * the standard step keys (VS Code: F5 F9 F10 F11 Shift-F11 Shift-F5, F6 pause, Ctrl-Shift-F5 restart) and
--     JetBrains' F7 / F8 / Shift-F8, which nothing else maps. A terminal without the kitty keyboard protocol
--     names Shift-F<n> F<n+12>, so both spellings are mapped,
--   * a step bar in the winbar of the window the debugger shows, while a session is alive: what the program is
--     doing and every step control with its key, clickable; it shortens to fit a narrow window.
local M = {}

local function dap()
  return require("dap")
end

--- dap.pause() picks from session.threads: empty on a process that has not stopped yet ("No thread to stop", and
--- nothing happens), and a "Which thread?" question once it lists several. CodeLLDB stops the whole process
--- whichever thread is named, so ask it for the threads and name the first (the main one). On macOS it lists
--- none for a running program: then the lowest id of the last stop.
function M.pause(tries)
  local session = dap().session()
  if not session then
    return vim.notify("no debug session", vim.log.levels.WARN, { title = "dap" })
  end
  -- CodeLLDB loses a pause that arrives before a continue took effect (seen: `stopped` for thread 0, then
  -- `continued`, and the program runs on): let the continue land first
  tries = type(tries) == "number" and tries or 0
  if session.xyno_resuming and tries < 40 then
    return vim.defer_fn(function()
      M.pause(tries + 1)
    end, 25)
  end
  session:request("threads", nil, function(err, resp)
    local listed = not err and resp and resp.threads and resp.threads[1]
    local known = vim.tbl_keys(session.threads or {})
    table.sort(known)
    local id = listed and listed.id or known[1]
    if not id then
      return vim.notify("no thread to pause", vim.log.levels.WARN, { title = "dap" })
    end
    dap().pause(id)
  end)
end

M.actions = {
  continue = function()
    dap().continue()
  end,
  over = function()
    dap().step_over()
  end,
  into = function()
    dap().step_into()
  end,
  out = function()
    dap().step_out()
  end,
  pause = function()
    M.pause()
  end,
  restart = function()
    if dap().session() then
      dap().restart()
    else
      dap().run_last()
    end
  end,
  stop = function()
    dap().terminate()
  end,
  breakpoint = function()
    dap().toggle_breakpoint()
  end,
}

-- { key, other spelling of the same key in a terminal, action, description }
M.KEYS = {
  { "<F5>", nil, "continue", "Debug: start / continue" },
  { "<S-F5>", "<F17>", "stop", "Debug: stop" },
  { "<C-S-F5>", "<F41>", "restart", "Debug: restart" },
  { "<F6>", nil, "pause", "Debug: pause" },
  { "<F7>", nil, "into", "Debug: step into (JetBrains)" },
  { "<F8>", nil, "over", "Debug: step over (JetBrains)" },
  { "<S-F8>", "<F20>", "out", "Debug: step out (JetBrains)" },
  { "<F9>", nil, "breakpoint", "Debug: toggle breakpoint" },
  { "<F10>", nil, "over", "Debug: step over" },
  { "<F11>", nil, "into", "Debug: step into" },
  { "<S-F11>", "<F23>", "out", "Debug: step out" },
}

--- lazy.nvim key specs (nvim-dap loads on the first press).
function M.lazy_keys()
  local out = {}
  for _, k in ipairs(M.KEYS) do
    local action = M.actions[k[3]]
    for _, lhs in ipairs({ k[1], k[2] }) do
      out[#out + 1] = { lhs, action, mode = { "n", "i" }, desc = k[4] }
    end
  end
  return out
end

-- ------------------------------------------------------------------ the step bar

local ICONS = {
  nerd = {
    continue = "▶",
    over = "↷",
    into = "↓",
    out = "↑",
    pause = "⏸",
    restart = "⟳",
    stop = "■",
    stopped = "⏸",
    running = "▶",
  },
  ascii = {
    continue = ">",
    over = "->",
    into = "v",
    out = "^",
    pause = "||",
    restart = "@",
    stop = "x",
    stopped = "||",
    running = ">",
  },
}

local BUTTONS = {
  stopped = {
    { "continue", "F5", "Continue" },
    { "over", "F10", "Over" },
    { "into", "F11", "Into" },
    { "out", "S-F11", "Out" },
    { "restart", "C-S-F5", "Restart" },
    { "stop", "S-F5", "Stop" },
  },
  running = {
    { "pause", "F6", "Pause" },
    { "restart", "C-S-F5", "Restart" },
    { "stop", "S-F5", "Stop" },
  },
}

local HL = { continue = "XynoDapGo", pause = "XynoDapState", stop = "XynoDapStop", restart = "XynoDapGo" }

local ORDER = { "continue", "over", "into", "out", "pause", "restart", "stop" }
local INDEX = {}
for i, a in ipairs(ORDER) do
  INDEX[a] = i
end

local function icons()
  local ok, ui = pcall(require, "config.ui")
  return ICONS[(ok and ui.ascii_active()) and "ascii" or "nerd"]
end

--- The bar for `state` ("stopped" or "running") as { text, action?, group? } parts, the longest form that
--- fits `width` columns: full labels, then keys and icons, then icons only.
function M.parts(state, reason, width)
  local ic = icons()
  local label = state == "stopped" and ("Stopped" .. (reason and (": " .. reason) or "")) or "Running"
  local forms = {
    { head = " " .. ic[state] .. " " .. label .. "  ", button = "%s %s %s", gap = "  " },
    -- a Ghostty-default 93 columns: the reason without "Stopped", the names kept, restart without its chord
    { head = " " .. ic[state] .. " " .. (state == "stopped" and reason or label) .. " ", button = "named", gap = " " },
    { head = " " .. ic[state] .. " " .. label .. " ", button = "%s %s", gap = " " },
    { head = " " .. ic[state] .. " ", button = "%s %s", gap = " " },
    { head = " ", button = "%s", gap = " " },
  }
  for n, form in ipairs(forms) do
    local parts = { { form.head, nil, "XynoDapState" } }
    local used = vim.api.nvim_strwidth(form.head)
    for _, b in ipairs(BUTTONS[state]) do
      local action, key, name = b[1], b[2], b[3]
      local text
      if n == 1 then
        text = form.button:format(ic[action], key, name)
      elseif form.button == "named" then
        text = action == "restart" and (ic[action] .. " " .. name) or ("%s %s %s"):format(ic[action], key, name)
      elseif form.button == "%s" then
        text = form.button:format(ic[action])
      else
        text = form.button:format(ic[action], key)
      end
      parts[#parts + 1] = { text, action, HL[action] or "XynoDapStep" }
      parts[#parts + 1] = { form.gap }
      used = used + vim.api.nvim_strwidth(text) + #form.gap
    end
    if used <= width or n == #forms then
      return parts
    end
  end
end

--- `%!` of the winbar.
function M.winbar()
  local session = dap().session()
  if not session then
    return ""
  end
  local state = session.stopped_thread_id and "stopped" or "running"
  local win = vim.g.statusline_winid or vim.api.nvim_get_current_win()
  local out = {}
  for _, p in ipairs(M.parts(state, session.xyno_stop_reason, vim.api.nvim_win_get_width(win))) do
    local text = p[1]:gsub("%%", "%%%%")
    if p[3] then
      text = "%#" .. p[3] .. "#" .. text .. "%*"
    end
    if p[2] then
      text = ("%%%d@v:lua.XynoDapClick@%s%%X"):format(INDEX[p[2]], text)
    end
    out[#out + 1] = text
  end
  return table.concat(out)
end

function M.click(index, _, button)
  local action = ORDER[index]
  if action and (button == nil or button == "l") then
    M.actions[action]()
  end
end

_G.XynoDapClick = function(...)
  require("config.dap_controls").click(...)
end

local BAR = "%!v:lua.require'config.dap_controls'.winbar()"

local function code_window(win)
  if not vim.api.nvim_win_is_valid(win) or vim.api.nvim_win_get_config(win).relative ~= "" then
    return false
  end
  local buf = vim.api.nvim_win_get_buf(win)
  return vim.bo[buf].buftype == ""
end

--- The window the bar belongs to: the one showing the current frame, else the one that has it, else the first
--- code window.
local function target(session, has)
  local frame = session.current_frame
  local path = frame and frame.source and frame.source.path
  local wins = vim.api.nvim_tabpage_list_wins(0)
  table.insert(wins, 1, vim.api.nvim_get_current_win())
  if path then
    local real = vim.uv.fs_realpath(path) or path
    for _, w in ipairs(wins) do
      if code_window(w) then
        local name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(w))
        if name == path or (vim.uv.fs_realpath(name) or name) == real then
          return w
        end
      end
    end
  end
  if has and code_window(has) then
    return has
  end
  for _, w in ipairs(wins) do
    if code_window(w) then
      return w
    end
  end
  return nil
end

local function local_winbar(win)
  return vim.api.nvim_get_option_value("winbar", { win = win, scope = "local" })
end

local function set_winbar(win, value)
  pcall(vim.api.nvim_set_option_value, "winbar", value, { win = win, scope = "local" })
end

--- Take the bar off every window that has it, but `keep`, and give those their own winbar back.
local function clear(keep)
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    if w ~= keep and local_winbar(w) == BAR then
      set_winbar(w, vim.w[w].xyno_dap_winbar or "")
      vim.w[w].xyno_dap_winbar = nil
    end
  end
end

function M.has_bar(win)
  return vim.api.nvim_win_is_valid(win) and local_winbar(win) == BAR
end

function M.refresh()
  local ok, d = pcall(require, "dap")
  local session = ok and d.session()
  if not session or not session.initialized then
    return clear()
  end
  local has
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if M.has_bar(w) then
      has = w
      break
    end
  end
  local win = target(session, has)
  clear(win)
  if win and not M.has_bar(win) then
    vim.w[win].xyno_dap_winbar = local_winbar(win)
    set_winbar(win, BAR)
  end
  vim.cmd("redrawstatus!")
end

local pending
local function later()
  if not pending then
    pending = true
    vim.schedule(function()
      pending = false
      M.refresh()
    end)
  end
end

local function highlights()
  for name, link in pairs({
    XynoDapState = "DiagnosticWarn",
    XynoDapGo = "DiagnosticOk",
    XynoDapStep = "DiagnosticInfo",
    XynoDapStop = "DiagnosticError",
  }) do
    vim.api.nvim_set_hl(0, name, { default = true, link = link })
  end
end

-- ------------------------------------------------------------------ line steps on an MSVC build

-- With PDB debug information lldb ends a "step over" at the next entry of the line table, and one Rust line
-- often has several (a loop body, an overflow check): F10 stopped on the line it started on, up to three times
-- in a row. DWARF builds step over the whole line; this does the same where it does not happen by itself.
local MAX_REPEATS = 100

--- Remember where a "step over" starts. `windows` (default: whether this is one) gates it: elsewhere lldb
--- steps whole lines.
function M.note_step(session, arguments, windows)
  if windows == nil then
    windows = vim.fn.has("win32") == 1
  end
  local repeats = session.xyno_step_repeats or 0
  session.xyno_step_repeats, session.xyno_step_from = nil, nil
  local f = session.current_frame
  if windows and f and (arguments or {}).granularity ~= "instruction" then
    session.xyno_step_from =
      { frame = f, name = f.name, line = f.line, path = (f.source or {}).path, repeats = repeats }
  end
end

--- After a stop: step again when the "step over" ended on the line it started on, in the same function.
function M.finish_line_step(session)
  local from, f = session.xyno_step_from, session.current_frame
  if from and f == from.frame then
    return -- still the frame the step left: an answer about the stop before it
  end
  session.xyno_step_from = nil
  if not (from and f and session.xyno_stop_reason == "step") or from.repeats >= MAX_REPEATS then
    return
  end
  if f.name == from.name and f.line == from.line and (f.source or {}).path == from.path then
    vim.schedule(function()
      if session.stopped_thread_id then
        session.xyno_step_repeats = from.repeats + 1
        session:_step("next")
      end
    end)
  end
end

--- Note a continue from the moment it is sent until the adapter reports the program running again (M.pause).
local function track_resume()
  local Session = require("dap.session")
  if Session.xyno_resume_tracked then
    return
  end
  Session.xyno_resume_tracked = true
  local request = Session.request
  Session.request = function(self, command, arguments, on_result)
    if command == "continue" then
      self.xyno_resuming = true
    elseif command == "next" then
      M.note_step(self, arguments)
    end
    return request(self, command, arguments, on_result)
  end
end

--- Idempotent: the listeners are keyed, the autocmds in their own group.
function M.setup()
  highlights()
  local d = dap()
  local key = "xynovim_controls"
  track_resume()
  local function resumed(session)
    session.xyno_resuming = nil
  end
  d.listeners.after.event_continued[key .. "_resumed"] = resumed
  d.listeners.after.event_stopped[key .. "_resumed"] = resumed
  -- not every continue is followed by a `continued` event: by then the response has long arrived
  d.listeners.after.continue[key .. "_resumed"] = function(session)
    vim.defer_fn(function()
      resumed(session)
    end, 300)
  end
  d.listeners.after.scopes[key .. "_line_step"] = M.finish_line_step -- the new frame is selected by then
  for _, ev in ipairs({ "event_initialized", "event_continued", "event_terminated", "event_exited" }) do
    d.listeners.after[ev][key] = later
  end
  d.listeners.after.event_stopped[key] = function(session, body)
    session.xyno_stop_reason = body and body.reason
    later()
  end
  -- the frame changes (dap.up / down, a click in the stack): its scopes are asked for
  for _, command in ipairs({ "scopes", "continue", "next", "stepIn", "stepOut", "disconnect", "terminate" }) do
    d.listeners.after[command][key] = later
  end
  d.listeners.on_session[key] = later
  local group = vim.api.nvim_create_augroup("xynovim_dap_controls", { clear = true })
  vim.api.nvim_create_autocmd({ "BufWinEnter", "WinClosed" }, { group = group, callback = later })
  vim.api.nvim_create_autocmd("ColorScheme", { group = group, callback = highlights })
end

return M
