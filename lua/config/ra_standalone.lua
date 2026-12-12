-- A .rs file outside any Cargo project, opened while rust-analyzer already runs for a crate, got no
-- diagnostics: rustaceanvim adds the file's directory to the running client as a workspace folder, and a folder
-- without a manifest is not a project rust-analyzer loads. Such a file gets its own standalone server, the one
-- it would get if it were opened first.
local M = {}

--- Is `path` outside every Cargo / rust-project.json project?
function M.detached(path)
  return path ~= "" and vim.fs.root(path, { "Cargo.toml", "rust-project.json" }) == nil
end

--- vim.lsp's client reuse, but a standalone server only serves the files it was started for.
function M.reuse_client(client, config)
  if client.name ~= config.name then
    return false
  end
  local a = vim.tbl_get(client.config, "init_options", "detachedFiles")
  local b = vim.tbl_get(config, "init_options", "detachedFiles")
  if a or b then
    return vim.deep_equal(a, b)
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

--- Wrap rustaceanvim's root lookup: while it starts a detached file, the running clients are not offered to it.
function M.install()
  local ok, cargo = pcall(require, "rustaceanvim.cargo")
  if not ok or cargo.xynovim_standalone then
    return
  end
  cargo.xynovim_standalone = true
  local orig = cargo.get_config_root_dir
  cargo.get_config_root_dir = function(client_config, file_name, callback)
    if not callback or not M.detached(file_name) then
      return orig(client_config, file_name, callback)
    end
    return orig(client_config, file_name, function()
      local ra = require("rustaceanvim.rust_analyzer")
      local running = ra.get_active_rustaceanvim_clients
      ra.get_active_rustaceanvim_clients = function()
        return {}
      end
      local done, err = pcall(callback, nil)
      ra.get_active_rustaceanvim_clients = running
      if not done then
        error(err, 0)
      end
    end)
  end
end

return M
