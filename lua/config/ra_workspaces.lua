-- Which rust-analyzer a workspace goes to.
--
-- rustaceanvim adds a further workspace to the running rust-analyzer as a workspace folder. A server has ONE
-- set of settings, the ones of the workspace it was started for, so whatever `server.settings` answered for
-- the newcomer was thrown away: it got the first workspace's :RustContext features / target, and an
-- UNTRUSTED workspace opened next to a trusted one ran its build script and proc macros (restricted mode,
-- config/workspace_trust.lua, bypassed). The reverse too: the first workspace's analysis changed with
-- :RustContext on the second one.
--
-- So a server is shared only between workspaces whose settings are the same. Two places:
--   * starting: `expect(root, settings)` (the end of server.settings) narrows the clients rustaceanvim's
--     start loop may add `root` to;
--   * :RustContext on one workspace of a shared server (install() wraps rust_context.apply): that workspace
--     is taken off the server and gets one of its own; the others are not reloaded.
local M = {}

local NAME = "rust-analyzer"
-- vim.uri.* from 0.13, the vim.uri_* helpers before
local from_fname = vim.uri and vim.uri.from_fname or vim.uri_from_fname
local to_fname = vim.uri and vim.uri.to_fname or vim.uri_to_fname

--- The part of the settings that must be equal for two workspaces to share a server. Left out: what the
--- editor changes on every running server alike (:Hints, <leader>rT) and what rustaceanvim adds after
--- server.settings (the file watcher on macOS / Windows, lspmux).
local function signature(settings)
  local s = vim.deepcopy(settings and settings[NAME] or {})
  s.inlayHints, s.lspMux = nil, nil
  if s.references then
    s.references.excludeTests = nil
  end
  if s.files then
    s.files.watcher = nil
    if next(s.files) == nil then
      s.files = nil
    end
  end
  -- "not set" and the default say the same (rust_context.apply writes the defaults out)
  local cargo = s.cargo or {}
  cargo.allFeatures = cargo.allFeatures == true
  cargo.noDefaultFeatures = cargo.noDefaultFeatures == true
  if cargo.features and #cargo.features == 0 then
    cargo.features = nil
  end
  s.cargo = cargo
  return s
end

--- Every running client, also one that is still initializing (get_clients() hides those by default).
function M.clients()
  return vim.tbl_filter(function(c)
    return not c:is_stopped()
  end, vim.lsp.get_clients({ name = NAME, _uninitialized = true }))
end

local function has_folder(client, root)
  local uri = from_fname(root)
  for _, f in ipairs(client.workspace_folders or {}) do
    if f.uri == uri then
      return true
    end
  end
  return false
end

--- Of `candidates` (the clients rustaceanvim would add `root` to), the ones it may use. None at all when a
--- client already serves `root`: vim.lsp.start() then finds that one.
function M.joinable(candidates, root, settings)
  for _, c in ipairs(M.clients()) do
    if has_folder(c, root) then
      return {}
    end
  end
  local want = signature(settings)
  return vim.tbl_filter(function(c)
    return not c:is_stopped() and vim.deep_equal(signature(c.settings), want)
  end, candidates)
end

local pending -- { root, settings } of the start in progress

--- server.settings computed `settings` for `root`: rustaceanvim's start loop runs next, in the same tick.
function M.expect(root, settings)
  M.install()
  if not root then
    return
  end
  local p = { root = root, settings = settings }
  pending = p
  vim.schedule(function()
    if pending == p then
      pending = nil -- :RustLsp reloadSettings calls server.settings without starting anything
    end
  end)
end

local function rust_buffers()
  return vim.tbl_filter(function(b)
    return vim.api.nvim_buf_is_loaded(b) and vim.bo[b].filetype == "rust" and vim.bo[b].buftype == ""
  end, vim.api.nvim_list_bufs())
end

--- Start rust-analyzer for those of `buffers` that have none.
local function start(buffers)
  local ok, lsp = pcall(require, "rustaceanvim.lsp")
  if not ok then
    return
  end
  for _, b in ipairs(buffers) do
    if vim.api.nvim_buf_is_valid(b) and #vim.lsp.get_clients({ bufnr = b, name = NAME }) == 0 then
      lsp.start(b)
    end
  end
end

--- Stop `list` and start rust-analyzer again for every Rust buffer left without one (also what a change of
--- workspace trust needs).
function M.restart(list)
  local ids = {}
  for _, c in ipairs(list) do
    ids[#ids + 1] = c.id
    -- graceful (shutdown + exit, code 0): a forced stop ends the process by SIGTERM and rust_restart's
    -- on_exit then reported "rust-analyzer exited (code 0, signal 15); restarting" as a WARN for what
    -- is a deliberate restart. A server that is still there after 2 s is forced below.
    c:stop()
  end
  if #ids == 0 then
    return
  end
  local tries = 0
  local timer = assert(vim.uv.new_timer())
  timer:start(
    100,
    100,
    vim.schedule_wrap(function()
      if timer:is_closing() then
        return
      end
      tries = tries + 1
      local alive = false
      for _, id in ipairs(ids) do
        local c = vim.lsp.get_client_by_id(id)
        if c then
          alive = true
          if tries == 20 then
            c:stop(true)
          end
        end
      end
      if alive and tries < 50 then
        return
      end
      timer:stop()
      timer:close()
      start(rust_buffers())
    end)
  )
end

--- :RustContext is about to change the settings of `root`: a server that also serves another workspace must
--- not change. Workspaces it holds without an open buffer are dropped from it. If another one is open, `root`
--- is taken off the server instead; returns the buffers that then need a server.
function M.separate(root)
  local rc = require("xyno_rust.rust_context")
  local function workspace(path)
    return rc.root(path, { nowait = true })
  end
  root = rc.canon(root)
  local moved = {}
  for _, c in ipairs(M.clients()) do
    local mine, others = {}, {}
    for _, f in ipairs(c.workspace_folders or {}) do
      table.insert(workspace(to_fname(f.uri) .. "/x") == root and mine or others, f)
    end
    if #mine == 0 or #others == 0 then
      goto continue
    end
    local own, foreign = {}, false
    for b in pairs(c.attached_buffers) do
      local ws = vim.api.nvim_buf_is_valid(b) and workspace(vim.api.nvim_buf_get_name(b))
      if ws == root then
        own[#own + 1] = b
      elseif ws then
        foreign = true
      end
    end
    local gone = foreign and mine or others
    c:notify("workspace/didChangeWorkspaceFolders", { event = { added = {}, removed = gone } })
    c.workspace_folders = foreign and others or mine
    -- config.root_dir is what rust_context.apply also looks at: it must name a folder the server still has
    c.config.root_dir = to_fname(c.workspace_folders[1].uri)
    c.root_dir = c.config.root_dir
    if foreign then
      for _, b in ipairs(own) do
        vim.lsp.buf_detach_client(b, c.id)
        moved[#moved + 1] = b
      end
    end
    ::continue::
  end
  return moved
end

local installed = false

function M.install()
  if installed then
    return
  end
  installed = true

  local ok, ra = pcall(require, "rustaceanvim.rust_analyzer")
  if ok then
    local get = ra.get_active_rustaceanvim_clients
    ra.get_active_rustaceanvim_clients = function(bufnr, filter)
      local list = get(bufnr, filter)
      local p = pending
      -- the start loop is the caller that asks for all of them, right after server.settings
      if p and bufnr == nil and filter == nil then
        pending = nil
        return M.joinable(list, p.root, p.settings)
      end
      return list
    end
  end

  local rc = require("xyno_rust.rust_context")
  local apply = rc.apply
  rc.apply = function(root, ctx)
    -- first: apply() must not change a server that also serves another workspace
    local moved = M.separate(root)
    local result = apply(root, ctx) -- stores the choice the new server is started with
    if #moved > 0 then
      vim.schedule(function()
        start(moved)
      end)
    end
    return result
  end
end

return M
