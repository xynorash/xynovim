-- Commands and keys of the agent sessions (lua/xynovim/sessions). Nothing of them is loaded before one
-- of these is used.
--   :AgentSessions            the panel (<leader>aS)
--   :AgentNew[!] [task]       a new session (<leader>an); ! : in its own git worktree (<leader>aw)
--   :AgentReview[!]           review a session's changes in diffview (<leader>av); ! : the last turn only
--   :[range]AgentSend [text]  send a message, with the selected lines, to a session (<leader>am)
--   :AgentStop                stop a running session
local M = {}

local function sessions()
  return require("xynovim.sessions")
end

--- One session of this project that `filter` takes: asked for only when there are several.
local function pick(prompt, filter, cb)
  local s = sessions()
  local root = s.here()
  local list = vim.tbl_filter(filter or function()
    return true
  end, s.list(root))
  if #list == 0 then
    return s.notify("no session here to " .. prompt .. " (:AgentSessions)", vim.log.levels.WARN)
  end
  if #list == 1 then
    return cb(list[1])
  end
  vim.ui.select(list, {
    prompt = "Session to " .. prompt,
    format_item = function(rec)
      return ("%s  [%s%s]"):format(rec.name, s.status(rec), rec.worktree and ", worktree" or "")
    end,
  }, function(rec)
    if rec then
      cb(s.get(rec.id))
    end
  end)
end

local function new(worktree, task)
  if task and task ~= "" then
    return sessions().new({ worktree = worktree, prompt = task })
  end
  require("xynovim.sessions.panel").new_session(worktree)
end

local function send(range, text)
  local path, first, last, quote
  if range then
    first, last = range[1], range[2]
    local buf = vim.api.nvim_get_current_buf()
    quote = vim.api.nvim_buf_get_lines(buf, first - 1, last, false)
    path = vim.api.nvim_buf_get_name(buf)
  end
  pick("send to", nil, function(rec)
    local function go(message)
      if not message or vim.trim(message) == "" then
        return
      end
      if quote then
        local shown = path ~= "" and vim.fs.relpath(rec.dir, path) or nil
        shown = shown or (path ~= "" and vim.fs.relpath(rec.root, path)) or vim.fn.fnamemodify(path, ":~")
        local head = first == last and ("%s, line %d:"):format(shown, first)
          or ("%s, lines %d-%d:"):format(shown, first, last)
        message = head .. "\n> " .. table.concat(quote, "\n> ") .. "\n\n" .. message
      end
      sessions().send(rec, message)
    end
    if text and text ~= "" then
      return go(text)
    end
    vim.ui.input({ prompt = "Message to " .. rec.name .. ": " }, go)
  end)
end

function M.review(last_turn)
  pick("review", function(rec)
    return rec.base ~= nil
  end, function(rec)
    require("xynovim.sessions.review").open(rec, last_turn and "turn" or nil)
  end)
end

--- Tell the sessions about a write of yours (xynovim/sessions: it is not the agent's change). Nothing is
--- loaded as long as there never was a session.
local function wrote(path, when)
  if path == "" or not vim.uv.fs_stat(vim.fn.stdpath("state") .. "/xynovim-sessions") then
    return
  end
  sessions()[when](vim.fn.fnamemodify(path, ":p"))
end

local function watch_writes()
  local group = vim.api.nvim_create_augroup("xynovim_agent_writes", { clear = true })
  for event, when in pairs({ BufWritePre = "before_write", BufWritePost = "after_write" }) do
    vim.api.nvim_create_autocmd(event, {
      group = group,
      callback = function(ev)
        if vim.bo[ev.buf].buftype == "" then
          wrote(ev.match, when)
        end
      end,
    })
  end
  -- auto-save writes with noautocmd and says so itself
  for event, when in pairs({ AutoSaveWritePre = "before_write", AutoSaveWritePost = "after_write" }) do
    vim.api.nvim_create_autocmd("User", {
      group = group,
      pattern = event,
      callback = function(ev)
        local buf = ev.data and ev.data.saved_buffer
        if buf and vim.api.nvim_buf_is_valid(buf) then
          wrote(vim.api.nvim_buf_get_name(buf), when)
        end
      end,
    })
  end
end

function M.setup()
  watch_writes()
  local command = vim.api.nvim_create_user_command
  command("AgentSessions", function()
    require("xynovim.sessions.panel").open()
  end, { desc = "Agent sessions panel" })
  command("AgentNew", function(o)
    new(o.bang, o.args)
  end, { nargs = "*", bang = true, desc = "New agent session (!: in its own worktree)" })
  command("AgentReview", function(o)
    M.review(o.bang)
  end, { bang = true, desc = "Review an agent session's changes (!: the last turn)" })
  command("AgentSend", function(o)
    send(o.range > 0 and { o.line1, o.line2 } or nil, o.args)
  end, { nargs = "*", range = true, desc = "Send a message (and the lines) to an agent session" })
  command("AgentStop", function()
    pick("stop", function(rec)
      return sessions().running(rec.id) ~= nil
    end, function(rec)
      sessions().stop(rec)
    end)
  end, { desc = "Stop a running agent session" })

  local map = vim.keymap.set
  map("n", "<leader>aS", "<cmd>AgentSessions<cr>", { desc = "Agent sessions" })
  map("n", "<leader>an", "<cmd>AgentNew<cr>", { desc = "New agent session" })
  map("n", "<leader>aw", "<cmd>AgentNew!<cr>", { desc = "New agent session (own worktree)" })
  map("n", "<leader>av", "<cmd>AgentReview<cr>", { desc = "Review agent changes" })
  map("n", "<leader>am", "<cmd>AgentSend<cr>", { desc = "Message an agent session" })
  map("x", "<leader>am", ":AgentSend<cr>", { desc = "Send lines to an agent session" })
end

return M
