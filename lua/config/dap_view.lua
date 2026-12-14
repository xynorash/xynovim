-- What the memory and disassembly views share: a scratch buffer in its own window (beside the code, below it
-- when the window is narrow), refreshed while the program is stopped and saying so when the session ends.
local M = {}

function M.notify(msg, level)
  vim.notify(msg, level or vim.log.levels.INFO, { title = "debugger" })
end

--- The stopped session a view reads, or nil with the reason shown.
function M.session(capability, what)
  local ok, dap = pcall(require, "dap")
  local session = ok and dap.session()
  if not session then
    M.notify("no debug session (start one with F5)", vim.log.levels.WARN)
    return nil
  end
  if capability and not (session.capabilities or {})[capability] then
    M.notify("this debug adapter cannot " .. what, vim.log.levels.WARN)
    return nil
  end
  return session
end

---@class xyno.View
---@field buf integer?
---@field name string
---@field filetype string

--- The window showing the view, in this tab.
function M.win(view)
  if not (view.buf and vim.api.nvim_buf_is_valid(view.buf)) then
    return nil
  end
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_get_buf(w) == view.buf then
      return w
    end
  end
  return nil
end

function M.close(view)
  local w = M.win(view)
  if not w then
    return
  end
  if #vim.api.nvim_tabpage_list_wins(0) > 1 then
    vim.api.nvim_win_close(w, true)
  else
    vim.api.nvim_win_set_buf(w, vim.api.nvim_create_buf(true, false))
  end
end

--- In a narrow window a split under the debugger's panes left a line or two: the view is a float over the code
--- area instead, above the debugger's panes (they stay readable).
function M.float(view)
  local bottom = vim.o.lines - vim.o.cmdheight - 1
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    local ft = vim.bo[vim.api.nvim_win_get_buf(w)].filetype
    if (ft:find("^dapui_") or ft == "dap-repl") and vim.api.nvim_win_get_config(w).relative == "" then
      local row = vim.api.nvim_win_get_position(w)[1]
      if row > vim.o.lines / 3 then
        bottom = math.min(bottom, row - 1)
      end
    end
  end
  return vim.api.nvim_open_win(view.buf, true, {
    relative = "editor",
    row = 1,
    col = 0,
    width = vim.o.columns - 2,
    height = math.max(5, bottom - 3),
    border = "rounded",
    title = " " .. view.name:gsub("^xyno://", "") .. " (q: close) ",
    title_pos = "center",
    zindex = 40,
  })
end

--- Create the buffer once (`maps` = { lhs = { rhs, desc } }) and show it; returns buffer, window, created.
function M.open(view, maps, width)
  local created = false
  if not (view.buf and vim.api.nvim_buf_is_valid(view.buf)) then
    view.buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(view.buf, view.name)
    vim.bo[view.buf].bufhidden = "hide"
    vim.bo[view.buf].filetype = view.filetype
    vim.bo[view.buf].modifiable = false
    for lhs, map in pairs(maps) do
      vim.keymap.set("n", lhs, map[1], { buffer = view.buf, silent = true, nowait = true, desc = map[2] })
    end
    created = true
  end
  local win = M.win(view)
  if not win then
    if require("config.narrow").is_narrow() then
      win = M.float(view)
    else
      vim.cmd(("botright %dvsplit"):format(math.max(width or 70, math.floor(vim.o.columns * 0.4))))
      win = vim.api.nvim_get_current_win()
      vim.api.nvim_win_set_buf(win, view.buf)
    end
    local wo = vim.wo[win][0]
    wo.number, wo.relativenumber, wo.wrap, wo.spell, wo.list = false, false, false, false, false
    wo.signcolumn, wo.foldcolumn, wo.statuscolumn, wo.cursorline = "no", "0", "", true
  end
  vim.api.nvim_set_current_win(win)
  return view.buf, win, created
end

function M.paint(view, ns, lines, marks)
  if not (view.buf and vim.api.nvim_buf_is_valid(view.buf)) then
    return
  end
  vim.bo[view.buf].modifiable = true
  vim.api.nvim_buf_set_lines(view.buf, 0, -1, false, lines)
  vim.bo[view.buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(view.buf, ns, 0, -1)
  for _, m in ipairs(marks or {}) do
    pcall(vim.api.nvim_buf_set_extmark, view.buf, ns, m.line, m.col, {
      end_col = m.end_col,
      hl_group = m.group,
      line_hl_group = m.line_group,
      virt_text = m.virt and { { m.virt, m.virt_group or "Comment" } } or nil,
    })
  end
end

--- Call `refresh` after every stop and frame change while the view is shown; `over` when the session ends.
function M.follow(view, key, refresh, over)
  local dap = require("dap")
  local pending = false
  local function later()
    if pending then
      return
    end
    pending = true
    vim.defer_fn(function()
      pending = false
      local session = dap.session()
      if M.win(view) and session and session.stopped_thread_id and session.current_frame then
        refresh()
      end
    end, 30)
  end
  dap.listeners.after.scopes[key] = later
  local function ended()
    vim.schedule(function()
      if M.win(view) then
        over()
      end
    end)
  end
  dap.listeners.after.event_terminated[key] = ended
  dap.listeners.after.event_exited[key] = ended
  dap.listeners.after.disconnect[key] = ended
end

return M
