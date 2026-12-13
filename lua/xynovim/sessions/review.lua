-- Reviewing a session's changes in diffview: the compared version on the left, the session's files on
-- the right (editable), accept / reject per hunk or per file with undo, and comments that are sent to
-- the agent as one message.
local git = require("xynovim.sessions.git")
local store = require("xynovim.sessions.store")
local changes = require("xynovim.sessions.changes")
local sessions = require("xynovim.sessions")

local M = {}

local ns = vim.api.nvim_create_namespace("xynovim_review_comments")
local current -- { view, id, mode, bufs = { buf -> true } }

local function notify(msg, level)
  sessions.notify(msg, level)
end

local function rec_of(state)
  return sessions.get(state.id)
end

local function text_lines(content)
  content = content:gsub("^\239\187\191", "")
  -- a file with CRLF endings is shown without the \r on the right side too ('fileformat' dos)
  local crlf = content:find("\r\n", 1, true) and not content:gsub("\r\n", ""):find("\n", 1, true)
  if crlf then
    content = content:gsub("\r\n", "\n")
  end
  local lines = vim.split(content, "\n", { plain = true })
  if lines[#lines] == "" then
    table.remove(lines)
  end
  return lines
end

local function left_lines(state, path)
  local rec = rec_of(state)
  if not rec then
    return {}
  end
  local s = git.tree_state(rec.dir, changes.left(rec, state.mode), path)
  return s and text_lines(s.content) or {}
end

local function file_data(files, selected)
  local out = {}
  for _, f in ipairs(files) do
    out[#out + 1] = {
      path = f.path,
      status = f.status,
      stats = not f.binary and { additions = f.add, deletions = f.del } or nil,
      selected = f.path == selected or nil,
    }
  end
  return out
end

-- ------------------------------------------------------------------ where the cursor is

local function entry_path(state)
  local view = state.view
  if view.panel:is_focused() then
    local item = view.panel:get_item_at_cursor()
    if item and type(item.collapsed) ~= "boolean" then
      return item.path
    end
    return nil
  end
  return view.cur_entry and view.cur_entry.path
end

--- "a" (the compared version) or "b" (the session's file) when the cursor is in a diff window.
local function side_of(state, buf)
  local layout = state.view.cur_layout
  if layout and layout.b and layout.b.file and layout.b.file.bufnr == buf then
    return "b"
  end
  if layout and layout.a and layout.a.file and layout.a.file.bufnr == buf then
    return "a"
  end
end

--- The diff-window lines the command is about (the cursor line, or the visual selection).
local function cursor_range(state)
  local side = side_of(state, vim.api.nvim_get_current_buf())
  if not side then
    return nil
  end
  local first, last = vim.fn.line("."), vim.fn.line(".")
  if vim.fn.mode():match("^[vV\22]") then
    first = vim.fn.line("v")
    vim.api.nvim_feedkeys(vim.keycode("<Esc>"), "nx", false)
    if first > last then
      first, last = last, first
    end
  end
  return { side = side, first = first, last = last }
end

-- ------------------------------------------------------------------ comments

local function comments_of(rec, path)
  return vim.tbl_filter(function(c)
    return c.path == path
  end, rec.comments)
end

local function decorate(state, buf)
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  local rec, path = rec_of(state), state.view.cur_entry and state.view.cur_entry.path
  local side = side_of(state, buf)
  if not (rec and path and side) then
    return
  end
  local count = vim.api.nvim_buf_line_count(buf)
  for _, c in ipairs(comments_of(rec, path)) do
    if c.side == side or (not c.side and side == "b") then
      local first = math.min(math.max(c.first or 1, 1), count)
      local last = math.min(math.max(c.last or first, first), count)
      for l = first, last do
        vim.api.nvim_buf_set_extmark(buf, ns, l - 1, 0, { sign_text = "▎", sign_hl_group = "DiagnosticSignInfo" })
      end
      local virt = {}
      for i, text in ipairs(vim.split(c.text, "\n")) do
        virt[#virt + 1] = { { (i == 1 and "  comment: " or "           ") .. text, "DiagnosticVirtualTextInfo" } }
      end
      vim.api.nvim_buf_set_extmark(buf, ns, last - 1, 0, { virt_lines = virt })
    end
  end
end

local function each_diff_buf(state, fn)
  local layout = state.view.cur_layout
  for _, side in ipairs({ "a", "b" }) do
    local file = layout and layout[side] and layout[side].file
    if file and file.bufnr and vim.api.nvim_buf_is_valid(file.bufnr) then
      fn(file.bufnr, side)
    end
  end
end

local function redecorate(state)
  each_diff_buf(state, function(buf)
    decorate(state, buf)
  end)
end

--- A small editor for a comment. <CR> in normal mode or <C-s> saves, q / <Esc> in normal mode cancels.
local function ask_text(title, cb)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].filetype = "markdown"
  local width = math.min(72, math.max(30, vim.o.columns - 8))
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "cursor",
    row = 1,
    col = 0,
    width = width,
    height = 4,
    style = "minimal",
    border = "rounded",
    title = " " .. title .. " ",
    footer = " <C-s> / <CR> save   q cancel ",
    footer_pos = "right",
  })
  vim.wo[win].wrap = true
  local done = false
  local function finish(save)
    if done then
      return
    end
    done = true
    local text = vim.trim(table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n"))
    vim.cmd.stopinsert()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
    cb(save and text ~= "" and text or nil)
  end
  vim.keymap.set({ "n", "i" }, "<C-s>", function()
    finish(true)
  end, { buffer = buf })
  vim.keymap.set("n", "<CR>", function()
    finish(true)
  end, { buffer = buf })
  for _, lhs in ipairs({ "q", "<Esc>" }) do
    vim.keymap.set("n", lhs, function()
      finish(false)
    end, { buffer = buf, nowait = true })
  end
  vim.api.nvim_create_autocmd("WinClosed", {
    pattern = tostring(win),
    once = true,
    callback = function()
      vim.schedule(function()
        finish(false)
      end)
    end,
  })
  vim.cmd.startinsert()
end

local function add_comment(rec, comment)
  rec.comments = rec.comments or {}
  comment.id = (rec.comment_seq or 0) + 1
  rec.comment_seq = comment.id
  rec.comments[#rec.comments + 1] = comment
  store.save(rec)
end

--- The message the comments become.
function M.format(comments)
  local out = { "Review comments on your changes. Please address each one:" }
  local list = vim.deepcopy(comments)
  table.sort(list, function(a, b)
    if a.path ~= b.path then
      return tostring(a.path) < tostring(b.path)
    end
    return (a.first or 0) < (b.first or 0)
  end)
  for i, c in ipairs(list) do
    local where = c.path
    if c.first then
      local span = c.first == c.last and ("line %d"):format(c.first) or ("lines %d-%d"):format(c.first, c.last)
      where = where .. (c.side == "a" and (", " .. span .. " of the version before your change") or (", " .. span))
    else
      where = where .. " (the whole file)"
    end
    out[#out + 1] = ""
    out[#out + 1] = ("%d. %s"):format(i, where)
    for _, q in ipairs(c.quote or {}) do
      out[#out + 1] = "   > " .. q
    end
    for _, t in ipairs(vim.split(c.text, "\n")) do
      out[#out + 1] = "   " .. t
    end
  end
  return table.concat(out, "\n")
end

local function quoted(buf, first, last)
  local lines = vim.api.nvim_buf_get_lines(buf, first - 1, last, false)
  if #lines > 8 then
    lines = vim.list_extend(vim.list_slice(lines, 1, 7), { "..." })
  end
  return lines
end

--- Send the pending comments of a session to its agent. cb(sent).
function M.send(rec, cb)
  local list = vim.deepcopy(rec.comments or {})
  if #list == 0 then
    notify("no comments to send (<localleader>c adds one)")
    return cb and cb(false)
  end
  sessions.send(rec, M.format(list), function(sent)
    if sent then
      local ids = {}
      for _, c in ipairs(list) do
        ids[c.id] = true
      end
      local r = sessions.get(rec.id)
      if r then
        r.comments = vim.tbl_filter(function(c)
          return not ids[c.id]
        end, r.comments)
        store.save(r)
      end
      notify(("sent %d comment%s to %s"):format(#list, #list == 1 and "" or "s", rec.name))
      if current then
        redecorate(current)
      end
    end
    return cb and cb(sent)
  end)
end

-- ------------------------------------------------------------------ refresh and actions

local keys_in_tab -- the review keys on the buffers of the view's windows (defined with the keys below)

--- Bring the windows and the file list up to date with the files and the baseline; `select`: the file
--- to show afterwards.
local function refresh(state, select)
  local view = state.view
  if view.closing:check() then
    return
  end
  local rec = rec_of(state)
  if not rec then
    return
  end
  for _, entry in ipairs(view.files.working) do
    local layout = entry.layout
    local a = layout and layout.a and layout.a.file
    if
      a
      and a.bufnr
      and vim.api.nvim_buf_is_valid(a.bufnr)
      and vim.api.nvim_buf_get_name(a.bufnr):match("^diffview://")
    then
      local lines = left_lines(state, entry.path)
      if not vim.deep_equal(lines, vim.api.nvim_buf_get_lines(a.bufnr, 0, -1, false)) then
        local ma, mo = vim.bo[a.bufnr].modifiable, vim.bo[a.bufnr].modified
        vim.bo[a.bufnr].modifiable = true
        vim.api.nvim_buf_set_lines(a.bufnr, 0, -1, false, lines)
        vim.bo[a.bufnr].modifiable, vim.bo[a.bufnr].modified = ma, mo
      end
    end
    local b = layout and layout.b and layout.b.file
    if b and b.bufnr and vim.api.nvim_buf_is_valid(b.bufnr) and vim.uv.fs_stat(rec.dir .. "/" .. entry.path) then
      pcall(vim.cmd, "silent! checktime " .. b.bufnr)
    end
  end
  view:update_files(vim.schedule_wrap(function()
    if view.closing:check() then
      return
    end
    if select and (not view.cur_entry or view.cur_entry.path ~= select or view.nulled) then
      view:set_file_by_path(select, false)
    end
    pcall(vim.cmd, "silent! diffupdate")
    redecorate(state)
    -- with nothing left to review the windows show diffview's empty buffer: undo must work there too
    keys_in_tab(state)
  end))
  local files = sessions.pending(rec, state.mode)
  if files and #files == 0 then
    notify(rec.name .. ": every change is reviewed (:DiffviewClose closes the view)")
  end
end

local function need_state()
  local ok, lib = pcall(require, "diffview.lib")
  if not current or not ok or lib.get_current_view() ~= current.view then
    notify("not in a session review view", vim.log.levels.WARN)
    return nil
  end
  return current
end

--- The lines of the diff as diffview shows them; `range` nil: the whole file.
local function act(state, what, path, range)
  local rec = rec_of(state)
  if not rec or not path then
    notify("no file under the cursor", vim.log.levels.WARN)
    return
  end
  local fn = what == "accept" and changes.accept or changes.reject
  local opts = { mode = state.mode, range = range }
  local ok, why, marked = fn(rec, path, opts)
  if not ok and why == "conflict" and marked then
    return vim.ui.select({ "Cancel", "Write conflict markers into " .. path }, {
      prompt = path .. ": you changed the same lines in your tree.",
    }, function(choice)
      if choice and choice ~= "Cancel" then
        local done, err = changes.accept(rec, path, vim.tbl_extend("force", opts, { markers = true }))
        if not done then
          notify(tostring(err), vim.log.levels.WARN)
        end
        refresh(state)
      end
    end)
  end
  if not ok then
    notify(tostring(why), vim.log.levels.WARN)
    return
  end
  refresh(state)
  return true
end

function M.accept_hunk()
  local s = need_state()
  if not s then
    return
  end
  local range = cursor_range(s)
  if not range then
    return notify("put the cursor on a change in the diff (A accepts the whole file)", vim.log.levels.WARN)
  end
  act(s, "accept", entry_path(s), range)
end

function M.reject_hunk()
  local s = need_state()
  if not s then
    return
  end
  local range = cursor_range(s)
  if not range then
    return notify("put the cursor on a change in the diff (X rejects the whole file)", vim.log.levels.WARN)
  end
  act(s, "reject", entry_path(s), range)
end

function M.accept_file()
  local s = need_state()
  if s then
    act(s, "accept", entry_path(s))
  end
end

function M.reject_file()
  local s = need_state()
  if s then
    act(s, "reject", entry_path(s))
  end
end

--- Accept (or reject) every pending file, undone as one. Returns how many, and why the others were not.
local function all(state, what)
  local rec = rec_of(state)
  local done, failed = M.apply_all(rec, state.mode, what)
  notify(("%d file%s %sed"):format(done, done == 1 and "" or "s", what))
  if #failed > 0 then
    notify(("not %sed: "):format(what) .. table.concat(failed, "; "), vim.log.levels.WARN)
  end
  refresh(state)
end

function M.accept_all()
  local s = need_state()
  if s then
    all(s, "accept")
  end
end

function M.reject_all()
  local s = need_state()
  if not s then
    return
  end
  local files = sessions.pending(rec_of(s), s.mode) or {}
  if #files == 0 then
    return notify("nothing to reject")
  end
  vim.ui.select({ "Cancel", "Reject all" }, {
    prompt = ("Reject the changes in all %d file%s?"):format(#files, #files == 1 and "" or "s"),
  }, function(choice)
    if choice == "Reject all" then
      all(s, "reject")
    end
  end)
end

--- Accept (what = "reject": reject) every pending file. Returns how many, and why the others were not.
function M.apply_all(rec, mode, what)
  local files, err = sessions.pending(rec, mode)
  if not files then
    return 0, { err }
  end
  local op = what == "reject" and changes.reject or changes.accept
  -- what goes away first: a file that became a directory (or the other way round) is in the way
  local goes = what == "reject" and "A" or "D"
  local ordered = vim.tbl_filter(function(f)
    return f.status == goes
  end, files)
  vim.list_extend(
    ordered,
    vim.tbl_filter(function(f)
      return f.status ~= goes
    end, files)
  )
  local done, failed = 0, {}
  changes.together(rec, function()
    for _, f in ipairs(ordered) do
      if f.gitlink then
        failed[#failed + 1] = f.path .. " is a submodule"
      else
        local ok, why = op(rec, f.path, { mode = mode })
        if ok then
          done = done + 1
        else
          failed[#failed + 1] = why == "conflict" and (f.path .. " conflicts with your own change") or tostring(why)
        end
      end
    end
  end)
  return done, failed
end

function M.undo()
  local s = need_state()
  if not s then
    return
  end
  local what, why, path = changes.undo(rec_of(s))
  if not what then
    return notify(why, vim.log.levels.WARN)
  end
  notify("undone: " .. what)
  if why then
    notify(why, vim.log.levels.WARN)
  end
  refresh(s, path)
end

function M.comment()
  local s = need_state()
  if not s then
    return
  end
  local path = entry_path(s)
  if not path then
    return notify("no file under the cursor", vim.log.levels.WARN)
  end
  local range = cursor_range(s)
  local buf = vim.api.nvim_get_current_buf()
  local comment = { path = path }
  if range then
    comment.side, comment.first, comment.last = range.side, range.first, range.last
    comment.quote = quoted(buf, range.first, range.last)
  end
  local where = range and (path .. ":" .. range.first) or path
  ask_text("Comment on " .. where, function(text)
    local rec = rec_of(s)
    if not text or not rec then
      return
    end
    comment.text = text
    add_comment(rec, comment)
    redecorate(s)
    notify(("%d comment%s pending (<localleader>s sends them)"):format(#rec.comments, #rec.comments == 1 and "" or "s"))
  end)
end

function M.delete_comment()
  local s = need_state()
  if not s then
    return
  end
  local rec, path = rec_of(s), entry_path(s)
  local range = cursor_range(s)
  if not (rec and path) then
    return
  end
  local n = #rec.comments
  rec.comments = vim.tbl_filter(function(c)
    if c.path ~= path then
      return true
    end
    if not range then
      return c.first ~= nil -- in the file list: the comments on the whole file
    end
    return not (c.side == range.side and c.first and c.first <= range.first and c.last >= range.first)
  end, rec.comments)
  if #rec.comments == n then
    return notify("no comment here", vim.log.levels.WARN)
  end
  store.save(rec)
  redecorate(s)
end

function M.send_comments()
  local s = need_state()
  if s then
    M.send(rec_of(s))
  end
end

function M.message()
  local s = need_state()
  if not s then
    return
  end
  local rec = rec_of(s)
  ask_text("Message to " .. rec.name, function(text)
    if text then
      sessions.send(rec_of(s), text)
    end
  end)
end

function M.terminal()
  local s = need_state()
  if s then
    vim.cmd("tabprevious")
    sessions.show(rec_of(s))
  end
end

local KEYS = {
  { { "n", "x" }, "<localleader>a", "accept_hunk", "Accept change" },
  { { "n", "x" }, "<localleader>x", "reject_hunk", "Reject change" },
  { "n", "<localleader>A", "accept_file", "Accept file" },
  { "n", "<localleader>X", "reject_file", "Reject file" },
  { "n", "<localleader>R", "reject_all", "Reject all files" },
  { "n", "<localleader>u", "undo", "Undo accept / reject" },
  { { "n", "x" }, "<localleader>c", "comment", "Comment for the agent" },
  { "n", "<localleader>d", "delete_comment", "Delete comment" },
  { "n", "<localleader>s", "send_comments", "Send comments to the agent" },
  { "n", "<localleader>m", "message", "Message the agent" },
  { "n", "<localleader>o", "terminal", "Open the agent's terminal" },
}

local PANEL_KEYS = {
  { "a", "accept_file", "Accept file" },
  { "x", "reject_file", "Reject file" },
  { "c", "comment", "Comment on the file" },
}

local function map(buf, modes, lhs, fn, desc)
  vim.keymap.set(modes, lhs, function()
    M[fn]()
  end, { buffer = buf, nowait = true, desc = "Review: " .. desc })
end

local function set_keys(state, buf)
  if state.bufs[buf] then
    return
  end
  state.bufs[buf] = true
  for _, k in ipairs(KEYS) do
    map(buf, k[1], k[2], k[3], k[4])
  end
end

function keys_in_tab(state)
  local view = state.view
  if view.closing:check() or not vim.api.nvim_tabpage_is_valid(view.tabpage) then
    return
  end
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(view.tabpage)) do
    local buf = vim.api.nvim_win_get_buf(win)
    if vim.api.nvim_win_get_config(win).relative == "" and buf ~= view.panel.bufid then
      set_keys(state, buf)
    end
  end
end

local function unset_keys(state)
  for buf in pairs(state.bufs) do
    if vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
      for _, k in ipairs(KEYS) do
        for _, mode in ipairs(type(k[1]) == "table" and k[1] or { k[1] }) do
          pcall(vim.keymap.del, mode, k[2], { buffer = buf })
        end
      end
    end
  end
  state.bufs = {}
end

function M.close()
  if current and not current.view.closing:check() then
    local view = current.view
    view:close()
    require("diffview.lib").dispose_view(view)
  end
  current = nil
end

--- Open the review of a session. mode "turn": only what changed since the agent's last turn started.
--- Returns the view, or nil.
function M.open(rec, mode)
  mode = mode == "turn" and "turn" or "all"
  local files, err = sessions.pending(rec, mode)
  if not files then
    notify(err, vim.log.levels.WARN)
    return nil
  end
  if #files == 0 then
    notify(rec.name .. ": no changes " .. (mode == "turn" and "in the last turn" or "to review"))
    return nil
  end
  require("diffview")
  local CDiffView = require("diffview.api.views.diff.diff_view").CDiffView
  local Rev = require("diffview.vcs.adapters.git.rev").GitRev
  local RevType = require("diffview.vcs.rev").RevType
  M.close()

  local state = { id = rec.id, mode = mode, bufs = {} }
  local view = CDiffView({
    git_root = rec.dir,
    left = Rev(RevType.COMMIT, changes.left(rec, mode)),
    right = Rev(RevType.LOCAL),
    files = { working = file_data(files, files[1].path) },
    update_files = function()
      local r = rec_of(state)
      local now = r and sessions.pending(r, state.mode) or {}
      return { working = file_data(now) }
    end,
    get_file_data = function(_, path, side)
      return side == "left" and left_lines(state, path) or {}
    end,
  })
  if not view or not view:is_valid() then
    notify("diffview could not open " .. rec.dir, vim.log.levels.ERROR)
    return nil
  end
  state.view = view

  -- diffview's own stage / restore keys would change the git index or check files out from HEAD (your
  -- own uncommitted work in an in-place session): here they accept and reject
  local own = {
    toggle_stage_entry = M.accept_file,
    stage_all = M.accept_all,
    unstage_all = M.undo,
    restore_entry = M.reject_file,
  }
  for name, fn in pairs(own) do
    view.emitter:clear(name)
    view.emitter:on(name, function()
      fn()
    end)
  end
  view.emitter:on("diff_buf_win_enter", function(_, buf)
    set_keys(state, buf)
    vim.schedule(function()
      if not view.closing:check() then
        redecorate(state)
      end
    end)
  end)
  local group = vim.api.nvim_create_augroup("xynovim_session_review_keys", { clear = true })
  vim.api.nvim_create_autocmd({ "BufWinEnter", "WinEnter" }, {
    group = group,
    callback = function()
      if vim.api.nvim_get_current_tabpage() == view.tabpage then
        vim.schedule(function()
          keys_in_tab(state)
        end)
      end
    end,
  })
  local close = view.close
  view.close = function(self, ...)
    pcall(vim.api.nvim_del_augroup_by_name, "xynovim_session_review_keys")
    unset_keys(state)
    if current == state then
      current = nil
    end
    return close(self, ...)
  end

  current = state
  require("diffview.lib").add_view(view)
  view:open()
  local panel = view.panel.bufid
  if panel and vim.api.nvim_buf_is_valid(panel) then
    for _, k in ipairs(KEYS) do
      if k[3] ~= "accept_hunk" and k[3] ~= "reject_hunk" then
        map(panel, "n", k[2], k[3], k[4])
      end
    end
    for _, k in ipairs(PANEL_KEYS) do
      map(panel, "n", k[1], k[2], k[3])
    end
  end
  if rec.worktree and package.loaded["xyno_history"] then
    -- your tree as it is before anything of this review is applied to it
    pcall(require("xyno_history").snapshot, { path = rec.root, force = true, label = "before applying agent changes" })
  end
  local lead = vim.g.maplocalleader or "\\"
  notify(
    ("reviewing %s%s: %sa / %sx accept / reject the change, %sA / %sX the file, %sc comment, %ss send, %su undo"):format(
      rec.name,
      mode == "turn" and " (last turn)" or "",
      lead,
      lead,
      lead,
      lead,
      lead,
      lead,
      lead
    )
  )
  return view
end

--- The review state (specs).
function M.current()
  return current
end

vim.api.nvim_create_autocmd("User", {
  group = vim.api.nvim_create_augroup("xynovim_session_review", { clear = true }),
  pattern = "XynovimSessionsChanged",
  callback = function()
    local state = current
    if not state or state.view.closing:check() then
      return
    end
    local rec = rec_of(state)
    local status = rec and sessions.status(rec)
    local stamp = rec and (status .. (rec.last_idle or "") .. (rec.turn or ""))
    if rec and stamp ~= state.stamp then
      state.stamp = stamp
      if status ~= "working" and status ~= "starting" then
        vim.schedule(function()
          if current == state and vim.api.nvim_tabpage_is_valid(state.view.tabpage) then
            refresh(state)
          end
        end)
      end
    end
  end,
})

return M
