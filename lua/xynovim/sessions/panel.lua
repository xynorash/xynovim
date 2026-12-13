-- The sessions panel: every agent session of this project with its state and pending changes, live, and
-- the actions on the one under the cursor.
local sessions = require("xynovim.sessions")

local M = {}

local ns = vim.api.nvim_create_namespace("xynovim_sessions_panel")
local panel -- { buf, win, root, all, rows = { line -> id }, stats = { id -> text } }

local LABEL = {
  starting = { "◌ starting", "DiagnosticInfo" },
  working = { "● working", "DiagnosticOk" },
  waiting = { "◐ needs you", "DiagnosticWarn" },
  idle = { "○ idle", "DiagnosticInfo" },
  stopped = { "■ stopped", "Comment" },
  exited = { "✗ exited", "Comment" },
  elsewhere = { "● elsewhere", "Comment" },
}

local HELP = "n new  w new in worktree  <CR> open/resume  v review  t last turn  A accept all"
local HELP2 = "s stop  m message  c send comments  R rename  D delete  g all projects  q close"

local function age(created)
  local s = math.max(0, os.time() - created)
  if s < 90 then
    return s .. "s"
  elseif s < 5400 then
    return math.floor(s / 60) .. "m"
  elseif s < 129600 then
    return math.floor(s / 3600) .. "h"
  end
  return math.floor(s / 86400) .. "d"
end

local function stats(rec)
  local files = sessions.pending(rec)
  if not files then
    return rec.base and "" or "no git"
  end
  if #files == 0 then
    return "no changes"
  end
  local add, del = 0, 0
  for _, f in ipairs(files) do
    add, del = add + f.add, del + f.del
  end
  return ("%d file%s +%d -%d"):format(#files, #files == 1 and "" or "s", add, del)
end

local function pad(s, n)
  local w = vim.fn.strdisplaywidth(s)
  if w > n then
    s = vim.fn.strcharpart(s, 0, n - 1) .. "…"
    w = vim.fn.strdisplaywidth(s)
  end
  return s .. string.rep(" ", n - w)
end

local function render()
  if not panel or not vim.api.nvim_buf_is_valid(panel.buf) then
    return
  end
  local list = sessions.list(not panel.all and panel.root or nil)
  local lines, marks, rows = { HELP, HELP2, "" }, {}, {}
  for _, rec in ipairs(list) do
    local status = sessions.status(rec)
    local label = LABEL[status] or { status, "Comment" }
    local text = label[1]
    if status == "exited" and rec.exit_code and rec.exit_code ~= 0 then
      text = text .. " " .. rec.exit_code
    end
    local line = ("  %s %s %s %s %s"):format(
      pad(text, 13),
      pad(rec.name, 30),
      pad(rec.worktree and "worktree" or "this tree", 9),
      pad(panel.stats[rec.id] or "", 22),
      age(rec.created)
    )
    if #(rec.comments or {}) > 0 then
      line = line .. ("  %d comment%s"):format(#rec.comments, #rec.comments == 1 and "" or "s")
    end
    if panel.all then
      line = line .. "  " .. vim.fn.fnamemodify(rec.root, ":~")
    end
    lines[#lines + 1] = line
    rows[#lines] = rec.id
    marks[#marks + 1] = { #lines - 1, 2, 2 + #text, label[2] }
  end
  if #list == 0 then
    lines[#lines + 1] = "  no sessions yet: n starts one here, w one in its own git worktree"
  end
  local cursor = vim.api.nvim_win_is_valid(panel.win) and vim.api.nvim_win_get_cursor(panel.win)
  local at = cursor and panel.rows[cursor[1]]
  vim.bo[panel.buf].modifiable = true
  vim.api.nvim_buf_set_lines(panel.buf, 0, -1, false, lines)
  vim.bo[panel.buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(panel.buf, ns, 0, -1)
  for i = 0, 1 do
    vim.api.nvim_buf_set_extmark(panel.buf, ns, i, 0, { end_col = #lines[i + 1], hl_group = "Comment" })
  end
  for _, m in ipairs(marks) do
    vim.api.nvim_buf_set_extmark(panel.buf, ns, m[1], m[2], { end_col = m[3], hl_group = m[4] })
  end
  panel.rows = rows
  if cursor then
    -- the cursor stays on its session when the list changes
    local row = math.min(cursor[1], #lines)
    for line, id in pairs(rows) do
      if id == at then
        row = line
      end
    end
    vim.api.nvim_win_set_cursor(panel.win, { math.max(row, math.min(4, #lines)), 0 })
  end
end

local function restat(only)
  if not panel then
    return
  end
  for _, rec in ipairs(sessions.list(not panel.all and panel.root or nil)) do
    if not only or only == rec.id or panel.stats[rec.id] == nil then
      panel.stats[rec.id] = stats(rec)
    end
  end
end

function M.close()
  if panel then
    local p = panel
    panel = nil
    if p.timer then
      p.timer:stop()
      p.timer:close()
    end
    if vim.api.nvim_win_is_valid(p.win) then
      vim.api.nvim_win_close(p.win, true)
    end
  end
end

local function under_cursor()
  local id = panel and panel.rows[vim.api.nvim_win_get_cursor(panel.win)[1]]
  local rec = id and sessions.get(id)
  if not rec then
    sessions.notify("no session under the cursor", vim.log.levels.WARN)
  end
  return rec
end

--- Ask for the task, then start a new session (the panel closes).
function M.new_session(worktree, root)
  vim.ui.input(
    { prompt = worktree and "Task for the agent (own worktree): " or "Task for the agent: " },
    function(prompt)
      if prompt == nil then
        return
      end
      sessions.new({ worktree = worktree, prompt = vim.trim(prompt), root = root })
    end
  )
end

local function open(rec)
  M.close()
  if sessions.running(rec.id) then
    return sessions.show(rec)
  end
  sessions.launch(rec, { resume = true })
end

local ACTIONS = {
  n = function()
    local root = panel.root
    M.close()
    M.new_session(false, root)
  end,
  w = function()
    local root = panel.root
    M.close()
    M.new_session(true, root)
  end,
  ["<CR>"] = function()
    local rec = under_cursor()
    if rec then
      open(rec)
    end
  end,
  v = function()
    local rec = under_cursor()
    if rec then
      M.close()
      require("xynovim.sessions.review").open(rec)
    end
  end,
  t = function()
    local rec = under_cursor()
    if rec then
      M.close()
      require("xynovim.sessions.review").open(rec, "turn")
    end
  end,
  A = function()
    local rec = under_cursor()
    if not rec then
      return
    end
    local done, failed = require("xynovim.sessions.review").apply_all(rec)
    sessions.notify(("%s: %d file%s accepted"):format(rec.name, done, done == 1 and "" or "s"))
    if #failed > 0 then
      sessions.notify("not accepted: " .. table.concat(failed, "; "), vim.log.levels.WARN)
    end
    restat(rec.id)
    render()
  end,
  s = function()
    local rec = under_cursor()
    if rec and not sessions.stop(rec) then
      sessions.notify(rec.name .. " is not running here")
    end
  end,
  m = function()
    local rec = under_cursor()
    if not rec then
      return
    end
    vim.ui.input({ prompt = "Message to " .. rec.name .. ": " }, function(text)
      if text then
        sessions.send(sessions.get(rec.id), text)
      end
    end)
  end,
  c = function()
    local rec = under_cursor()
    if rec then
      require("xynovim.sessions.review").send(rec, function()
        render()
      end)
    end
  end,
  R = function()
    local rec = under_cursor()
    if not rec then
      return
    end
    vim.ui.input({ prompt = "Session name: ", default = rec.name }, function(name)
      if name then
        sessions.rename(sessions.get(rec.id), name)
      end
    end)
  end,
  D = function()
    local rec = under_cursor()
    if not rec then
      return
    end
    local files = sessions.pending(rec) or {}
    local what = "Delete " .. rec.name
    if rec.worktree then
      what = what .. " and its worktree"
      if #files > 0 then
        what = what .. (" (%d file%s not accepted would be lost)"):format(#files, #files == 1 and "" or "s")
      end
    else
      what = what .. " (the files stay as they are)"
    end
    vim.ui.select({ "Cancel", "Delete" }, { prompt = what .. "?" }, function(choice)
      if choice == "Delete" then
        sessions.delete(sessions.get(rec.id))
      end
    end)
  end,
  g = function()
    panel.all = not panel.all
    restat()
    render()
  end,
  q = M.close,
  ["<Esc>"] = M.close,
}

function M.open()
  local root = sessions.here()
  if panel and vim.api.nvim_win_is_valid(panel.win) then
    vim.api.nvim_set_current_win(panel.win)
    return
  end
  M.close()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].filetype = "xynovim-sessions"
  local width = math.min(108, vim.o.columns - 4)
  local count = #sessions.list(root)
  local height = math.max(8, math.min(count + 6, vim.o.lines - 6))
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    width = width,
    height = height,
    row = math.floor((vim.o.lines - height) / 2) - 1,
    col = math.floor((vim.o.columns - width) / 2),
    style = "minimal",
    border = "rounded",
    title = " Agent sessions: " .. vim.fs.basename(root) .. " ",
    title_pos = "center",
  })
  vim.wo[win].cursorline = true
  vim.wo[win].wrap = false
  panel = { buf = buf, win = win, root = root, all = false, rows = {}, stats = {} }
  for lhs, fn in pairs(ACTIONS) do
    vim.keymap.set("n", lhs, fn, { buffer = buf, nowait = true, silent = true })
  end
  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = buf,
    once = true,
    callback = function()
      vim.schedule(function()
        if panel and panel.buf == buf then
          M.close()
        end
      end)
    end,
  })
  restat()
  render()
  vim.api.nvim_win_set_cursor(win, { math.min(4, vim.api.nvim_buf_line_count(buf)), 0 })
  panel.timer = assert(vim.uv.new_timer())
  panel.timer:start(5000, 5000, vim.schedule_wrap(render)) -- the ages
end

--- The panel window and buffer (specs).
function M.state()
  return panel
end

vim.api.nvim_create_autocmd("User", {
  group = vim.api.nvim_create_augroup("xynovim_sessions_panel", { clear = true }),
  pattern = "XynovimSessionsChanged",
  callback = function()
    if panel then
      vim.schedule(function()
        if not panel then
          return
        end
        -- the state comes at once; the numbers only when a turn ended (git reads the tree)
        for _, rec in ipairs(sessions.list(not panel.all and panel.root or nil)) do
          if sessions.status(rec) ~= "working" then
            local stamp = sessions.status(rec) .. (rec.last_idle or "")
            panel.stamps = panel.stamps or {}
            if panel.stamps[rec.id] ~= stamp then
              panel.stamps[rec.id] = stamp
              panel.stats[rec.id] = stats(rec)
            end
          end
        end
        render()
      end)
    end
  end,
})

return M
