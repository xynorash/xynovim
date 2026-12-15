-- A .rs file outside any Cargo project, opened while rust-analyzer already runs for a crate, got no
-- diagnostics: rustaceanvim adds the file's directory to the running client as a workspace folder, and a folder
-- without a manifest is not a project rust-analyzer loads. Such files get a standalone server.
--
-- ONE standalone server for all of them: rust-analyzer takes a list in `detachedFiles`, but only when it
-- starts. A file the running standalone server does not know starts a new one with every open standalone file,
-- which takes over the buffers of the old one, and the old one is stopped. (A server per file grew without
-- bound: dozens of rust-analyzer processes from opening files one after another.)
local M = {}

--- client ids of standalone servers that were replaced: their exit is not a crash
M.retired = {}

--- Is `path` outside every Cargo / rust-project.json project?
function M.detached(path)
  return path ~= "" and vim.fs.root(path, { "Cargo.toml", "rust-project.json" }) == nil
end

--- Every loaded Rust file buffer that belongs to no project.
function M.files()
  local out = {}
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    local name = vim.api.nvim_buf_get_name(b)
    if
      vim.api.nvim_buf_is_loaded(b)
      and vim.bo[b].buftype == ""
      and vim.bo[b].filetype == "rust"
      and vim.uv.fs_stat(name)
      and M.detached(name)
    then
      out[#out + 1] = name
    end
  end
  return out
end

local function detached_files(config)
  return vim.tbl_get(config, "init_options", "detachedFiles")
end

--- vim.lsp's client reuse, but a standalone server only serves the files it was started with.
function M.reuse_client(client, config)
  if client.name ~= config.name or M.retired[client.id] then
    return false
  end
  local a, b = detached_files(client.config), detached_files(config)
  if a or b then
    if not (a and b) then
      return false
    end
    return vim.iter(b):all(function(f)
      return vim.tbl_contains(a, f)
    end)
  end
  if client.root_dir == config.root_dir then
    return true
  end
  for _, f in ipairs(client.workspace_folders or {}) do
    if f.name == config.root_dir then
      return true
    end
  end
  return false
end

--- server.before_init: a standalone server is started with every open standalone file.
function M.before_init(params, config)
  local own = detached_files(config)
  if not own then
    return
  end
  local all = vim.deepcopy(own)
  for _, f in ipairs(M.files()) do
    if not vim.tbl_contains(all, f) then
      all[#all + 1] = f
    end
  end
  config.init_options.detachedFiles = all
  if params.initializationOptions then
    params.initializationOptions.detachedFiles = all
  end
end

--- The standalone server `id` replaces every older one.
function M.retire_older(id)
  local new = id and vim.lsp.get_client_by_id(id)
  if not (new and detached_files(new.config)) then
    return
  end
  for _, old in ipairs(vim.lsp.get_clients({ name = new.name })) do
    if old.id < id and detached_files(old.config) and not M.retired[old.id] then
      M.retired[old.id] = true
      for buf in pairs(vim.deepcopy(old.attached_buffers or {})) do
        if vim.api.nvim_buf_is_loaded(buf) then
          vim.lsp.buf_detach_client(buf, old.id)
          vim.lsp.buf_attach_client(buf, id)
        end
      end
      old:stop()
    end
  end
end

--- The newest live standalone server, or nil.
function M.current()
  local best
  for _, c in ipairs(vim.lsp.get_clients({ name = "rust-analyzer" })) do
    if detached_files(c.config) and not M.retired[c.id] and not c:is_stopped() and (not best or c.id > best.id) then
      best = c
    end
  end
  return best
end

--- How long no further standalone file must arrive before the server is replaced by one that knows them all.
M.settle_ms = 1000

local timer, forcing

--- Replace the standalone server when open standalone files are missing from it.
function M.refresh()
  local current = M.current()
  local known = current and detached_files(current.config) or {}
  for _, f in ipairs(M.files()) do
    if not vim.tbl_contains(known, f) then
      forcing = true
      local ok, err = pcall(require("rustaceanvim.lsp").start, vim.fn.bufnr(f))
      forcing = false
      if not ok then
        vim.notify("rust-analyzer for the standalone files: " .. tostring(err), vim.log.levels.WARN)
      end
      return
    end
  end
end

--- Several files opened one after another restart the server once, not once each.
local function schedule_refresh()
  if timer and not timer:is_closing() then
    timer:stop()
  else
    timer = assert(vim.uv.new_timer())
  end
  timer:start(M.settle_ms, 0, vim.schedule_wrap(M.refresh))
end

--- Wrap rustaceanvim's root lookup: a detached file never joins a project's server. The first one starts the
--- standalone server; a later one is attached to it at once and the server is replaced when things settle.
function M.install()
  local ok, cargo = pcall(require, "rustaceanvim.cargo")
  if not ok or cargo.xynovim_standalone then
    return
  end
  cargo.xynovim_standalone = true
  local orig = cargo.get_config_root_dir
  local keep -- the filter of the root callback that is running, if one is
  local wrapped = false
  --- Run `callback(root)` with rustaceanvim seeing only the running servers `filter` accepts.
  local function offering(filter, callback, root)
    if not wrapped then
      -- Wrapped once and for good, not swapped around the callback: config/ra_workspaces wraps the same
      -- function from inside it (server.settings), and putting the old one back dropped that wrapper.
      wrapped = true
      local ra = require("rustaceanvim.rust_analyzer")
      local running = ra.get_active_rustaceanvim_clients
      ra.get_active_rustaceanvim_clients = function(...)
        local list = running(...)
        return keep and vim.tbl_filter(keep, list) or list
      end
    end
    local outer = keep
    keep = filter
    local done, id = pcall(callback, root)
    keep = outer
    if not done then
      error(id, 0)
    end
    return id
  end
  --- a project's file: never added to a standalone server, nor to one that is being replaced
  local function of_a_project(client)
    return not (detached_files(client.config) or M.retired[client.id] or client:is_stopped())
  end
  cargo.get_config_root_dir = function(client_config, file_name, callback)
    if not callback then
      return orig(client_config, file_name, callback)
    end
    if not M.detached(file_name) then
      return orig(client_config, file_name, function(root)
        return offering(of_a_project, callback, root)
      end)
    end
    local force = forcing
    return orig(client_config, file_name, function()
      local current = M.current()
      if current and not force then
        local buf = vim.fn.bufnr(file_name)
        if buf > 0 and vim.api.nvim_buf_is_loaded(buf) then
          vim.lsp.buf_attach_client(buf, current.id)
          if not vim.tbl_contains(detached_files(current.config), file_name) then
            schedule_refresh()
          end
        end
        return current.id
      end
      local id = offering(function()
        return false
      end, callback, nil)
      M.retire_older(id)
      return id
    end)
  end
end

return M
