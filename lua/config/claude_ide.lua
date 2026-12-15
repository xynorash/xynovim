-- What claudecode.nvim's IDE server answers to a SANDBOXED claude. The server runs in this Neovim,
-- outside the sandbox: its tools open, read and save files with your privileges, and it pushes the
-- text you select. Unchecked, one openFile of ~/.ssh/id_rsa with a startText would hand the sandboxed
-- agent the key, and one saveDocument could write outside the project. So, for connections that
-- come through the sandbox's bridge, the server only shows what the sandbox may read itself and only
-- saves what it may write itself (xyno_sandbox.sees / read_visible / write_visible, computed from the
-- mounts of the very command that runs):
--   * paths are resolved and checked before the tool runs, buffer text is compared with the file as
--     the sandbox would read it (a link swapped in between changes nothing),
--   * results and notifications about other files are dropped,
--   * a tool that is not on the list below is refused.
-- Other connections (a claude you started yourself outside and attached with /ide) are not limited.
local M = {}

local views = {} -- { bridge = the forwarder or nil (open network), plan, live }
local tainted = {} -- buffer -> true: what it read was not what the sandbox reads there

local function sandbox()
  return require("xyno_sandbox")
end

--- A sandbox with the IDE bridge started. Returns the function that ends its registration.
function M.register(handle)
  local view = { bridge = handle.bridge, plan = handle.plan, live = true }
  views[#views + 1] = view
  return function()
    view.live = false
  end
end

--- The plan that limits this client, or nil for one that did not come from a sandbox.
function M.view(client)
  if #views == 0 then
    return nil
  end
  local ok, peer = pcall(function()
    return client.tcp_handle:getpeername()
  end)
  local newest
  for i = #views, 1, -1 do
    local v = views[i]
    if v.bridge then
      -- a connection through a forwarder stays limited after its sandbox ended (buffered messages)
      if not ok or not peer then
        return v.plan -- cannot tell: limit it
      elseif v.bridge.owns(peer.port) then
        return v.plan
      end
    elseif v.live then
      newest = newest or v.plan -- open network: the sandbox connects directly, like anyone
    end
  end
  return newest
end

local function absolute(path)
  if type(path) ~= "string" or path == "" or path:find("%z") then
    return nil
  end
  local p = require("claudecode.utils").expand_tilde(path)
  if p:sub(1, 1) ~= "/" then
    p = vim.fn.getcwd() .. "/" .. p
  end
  return p
end

local function sees(plan, path)
  local p = absolute(path)
  if not p then
    return nil
  end
  return sandbox().sees(plan, p)
end

--- The loaded buffer of the file `real` (never a name pattern).
local function buffer_of(real)
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    local name = vim.api.nvim_buf_is_loaded(b) and vim.api.nvim_buf_get_name(b) or ""
    if name ~= "" and (name == real or vim.uv.fs_realpath(name) == real) then
      return b
    end
  end
end

local function unix(text)
  return (text:gsub("\r\n", "\n"))
end

--- The text of `real` as the sandbox reads it, in the buffer's encoding.
local function disk_text(plan, real, buf)
  local data = sandbox().read_visible(plan, real)
  if not data then
    return nil
  end
  local enc = buf and vim.bo[buf].fileencoding or ""
  if enc ~= "" and enc ~= "utf-8" then
    data = vim.iconv(data, enc, "utf-8") or data
  end
  return unix((data:gsub("^\239\187\191", "")))
end

local function buffer_text(buf)
  return unix(table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n"))
end

--- Does this buffer hold what the sandbox reads at its path? A modified buffer holds your own edits
--- on top of what it loaded, which the autocommand below checked.
local function clean(plan, buf, real)
  if tainted[buf] then
    return false
  end
  if vim.bo[buf].modified then
    return true
  end
  local disk = disk_text(plan, real, buf)
  if not disk then
    return vim.uv.fs_stat(real) == nil
  end
  return buffer_text(buf):gsub("\n$", "") == disk:gsub("\n$", "")
end

--- May this selection ({ filePath, text }) be told to the sandbox?
local function shareable(plan, sel)
  local real = sel and sees(plan, sel.filePath)
  if not real then
    return false
  end
  local st = vim.uv.fs_stat(real)
  if st and st.type ~= "file" then
    return false
  end
  local buf = buffer_of(real)
  if buf and tainted[buf] then
    return false
  end
  if (sel.text or "") == "" or (buf and vim.bo[buf].modified) then
    return true
  end
  local disk = disk_text(plan, real, buf)
  return disk ~= nil and disk:find(unix(sel.text), 1, true) ~= nil
end

local function reply(value)
  return { result = { content = { { type = "text", text = vim.json.encode(value) } } } }
end

local function uri_path(uri)
  return (vim.uri and vim.uri.to_fname or vim.uri_to_fname)(uri)
end

local function deny(why)
  return { error = { code = -32000, message = "Not available to a sandboxed agent", data = why } }
end

--- The JSON of a tool's result, or nil.
local function payload(res)
  local c = res and res.result and res.result.content
  local ok, data = pcall(vim.json.decode, c and c[1] and c[1].text or "")
  return ok and type(data) == "table" and data or nil
end

local function not_open(path)
  return reply({ success = false, message = "Document not open: " .. tostring(path) })
end

local TOOLS = {}

function TOOLS.openFile(plan, args, run)
  local real = sees(plan, args.filePath)
  if not real then
    return deny("the sandbox cannot read " .. tostring(args.filePath))
  end
  args.filePath = real
  local named = {} -- buffer -> its name before the call
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    named[b] = vim.api.nvim_buf_get_name(b)
  end
  local res = run()
  local buf = buffer_of(real)
  -- No buffer for the path that was checked means the open went somewhere else (a directory swapped for a
  -- link between the check and the open: the buffer is named by what it resolved to): that is not an answer.
  if not buf or not clean(plan, buf, real) then
    -- what was opened is not what is there for the sandbox: nothing about it goes back, and nothing it
    -- opened stays (a new buffer, or the empty one that took the name)
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
      if (b == buf or named[b] ~= vim.api.nvim_buf_get_name(b)) and not vim.bo[b].modified then
        pcall(vim.api.nvim_buf_delete, b, { force = true })
      end
    end
    return deny("the file changed while it was opened")
  end
  return res
end

function TOOLS.openDiff(plan, args, run)
  local old, new = sees(plan, args.old_file_path), sees(plan, args.new_file_path)
  if not old or not new then
    return deny("the sandbox cannot read " .. tostring((not old and args.old_file_path) or args.new_file_path))
  end
  args.old_file_path, args.new_file_path = old, new
  return run()
end

--- Your unsaved changes are written where the sandbox could write them itself, and nothing runs for
--- it: no format-on-save (formatters of the project are the project's own programs), no hooks.
function TOOLS.saveDocument(plan, args)
  local real, mode = sees(plan, args.filePath)
  if not real or mode ~= "rw" then
    return deny("the sandbox cannot write " .. tostring(args.filePath))
  end
  local buf = buffer_of(real)
  if not buf then
    return not_open(args.filePath)
  end
  if vim.bo[buf].modified then
    if tainted[buf] then
      return deny("this buffer was not loaded from the file the sandbox sees")
    end
    local tmp = vim.fn.tempname()
    local ok, err = pcall(vim.api.nvim_buf_call, buf, function()
      vim.cmd("noautocmd keepalt silent write! " .. vim.fn.fnameescape(tmp))
    end)
    local f = ok and io.open(tmp, "rb")
    local data = f and f:read("*a")
    if f then
      f:close()
    end
    vim.uv.fs_unlink(tmp)
    if data then
      ok, err = sandbox().write_visible(plan, real, data)
    end
    if not data or not ok then
      return reply({ success = false, message = "Failed to save file: " .. tostring(err), filePath = args.filePath })
    end
    vim.bo[buf].modified = false
    vim.api.nvim_buf_call(buf, function()
      vim.cmd("silent! noautocmd edit!") -- take the file's new time, keep the same text
      vim.cmd("silent! filetype detect")
    end)
  end
  return reply({ success = true, filePath = args.filePath, saved = true, message = "Document saved successfully" })
end

function TOOLS.checkDocumentDirty(plan, args)
  local real = sees(plan, args.filePath)
  local buf = real and buffer_of(real)
  if not buf then
    return not_open(args.filePath)
  end
  return reply({ success = true, filePath = args.filePath, isDirty = vim.bo[buf].modified, isUntitled = false })
end

function TOOLS.getOpenEditors(plan, _, run)
  local res = run()
  local data = payload(res)
  if not data then
    return res.error and res or reply({ tabs = {} })
  end
  local tabs = {}
  for _, tab in ipairs(data.tabs or {}) do
    local real = sees(plan, tab.fileName)
    if real and (vim.uv.fs_stat(real) or {}).type == "file" then
      tabs[#tabs + 1] = tab
    end
  end
  return reply({ tabs = #tabs > 0 and tabs or vim.empty_dict() })
end

function TOOLS.getWorkspaceFolders(plan, _, run)
  local res = run()
  local data = payload(res)
  if not data then
    return res
  end
  data.folders = vim.tbl_filter(function(f)
    return sees(plan, f.path) ~= nil
  end, data.folders or {})
  if data.rootPath and not sees(plan, data.rootPath) then
    data.rootPath = nil
  end
  return reply(data)
end

function TOOLS.getDiagnostics(plan, args, run)
  if args.uri then
    local path = args.uri:match("^file://") and uri_path(args.uri) or args.uri
    local real = sees(plan, path)
    if not real or not buffer_of(real) then
      return deny("the sandbox cannot read " .. tostring(path))
    end
  end
  local res = run()
  local data = payload(res)
  if not data then
    return res
  end
  local out = {}
  for _, file in ipairs(data) do
    if sees(plan, uri_path(file.uri)) then
      out[#out + 1] = file
    end
  end
  return reply(out)
end

local function selection(plan, _, run)
  local res = run()
  local data = payload(res)
  if data and data.filePath and not shareable(plan, data) then
    return reply({ success = false, message = "No active editor found" })
  end
  return res
end
TOOLS.getCurrentSelection = selection
TOOLS.getLatestSelection = selection

function TOOLS.close_tab(plan, args, run)
  local name = tostring(args.tab_name or "")
  if name:find("✻", 1, true) and name:find("⧉", 1, true) then
    return run() -- a diff tab of claude's own
  end
  local real = sees(plan, name)
  local buf = real and buffer_of(real)
  if buf then
    pcall(vim.api.nvim_buf_delete, buf, { force = false })
  end
  return { result = { content = { { type = "text", text = "TAB_CLOSED" } } } }
end

function TOOLS.closeAllDiffTabs(_, _, run)
  return run()
end

--- Told instead of a selection in a file the agent cannot read: nothing is selected. Saying nothing
--- would leave the last shared selection standing, to go along with the next prompt.
local function no_selection()
  local zero = { line = 0, character = 0 }
  return { text = "", filePath = "", fileUrl = "", selection = { start = zero, ["end"] = zero, isEmpty = true } }
end

--- What of a notification may go to a client limited by `plan` (nil: nothing).
local function notification(plan, method, params)
  if method == "selection_changed" then
    return shareable(plan, params) and params or no_selection()
  end
  if method == "at_mentioned" then
    if sees(plan, params and params.filePath) then
      return params
    end
    vim.schedule(function()
      vim.notify(
        "Claude: not sent, the sandboxed agent cannot read " .. tostring(params and params.filePath),
        vim.log.levels.WARN
      )
    end)
    return nil
  end
  return nil
end

local installed = false

function M.install()
  if installed then
    return
  end
  installed = true
  local tools = require("claudecode.tools.init")
  local server = require("claudecode.server.init")

  local invoke = tools.handle_invoke
  tools.handle_invoke = function(client, params)
    local plan = M.view(client)
    if not plan then
      return invoke(client, params)
    end
    local tool = TOOLS[params and params.name]
    if not tool then
      return deny("tool " .. tostring(params and params.name))
    end
    local args = type(params.arguments) == "table" and params.arguments or {}
    local ok, res = pcall(tool, plan, args, function()
      return invoke(client, { name = params.name, arguments = args })
    end)
    if not ok then
      return deny("the check of " .. params.name .. " failed: " .. tostring(res))
    end
    return res
  end

  local broadcast = server.broadcast
  server.broadcast = function(method, params)
    if #views == 0 or not server.state.server then
      return broadcast(method, params)
    end
    for _, client in pairs(server.state.server.clients) do
      local plan = M.view(client)
      local out = params
      if plan then
        local ok, res = pcall(notification, plan, method, params)
        out = ok and res or nil
      end
      if out then
        server.send(client, method, out)
      end
    end
    return true
  end

  -- a buffer that loads while a sandbox is registered is compared with what the sandbox reads there
  vim.api.nvim_create_autocmd({ "BufReadPost", "FileChangedShellPost", "BufWipeout" }, {
    group = vim.api.nvim_create_augroup("xynovim_claude_ide", { clear = true }),
    callback = function(ev)
      tainted[ev.buf] = nil
      local v = views[#views]
      if ev.event == "BufWipeout" or not v or not v.live then
        return
      end
      local name = vim.api.nvim_buf_get_name(ev.buf)
      local real = name ~= "" and vim.bo[ev.buf].buftype == "" and sees(v.plan, name)
      if real and vim.uv.fs_stat(real) then
        local disk = disk_text(v.plan, real, ev.buf)
        if disk and buffer_text(ev.buf):gsub("\n$", "") ~= disk:gsub("\n$", "") then
          tainted[ev.buf] = true
        end
      end
    end,
  })
end

return M
