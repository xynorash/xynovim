-- A project that pins a toolchain without the rust-analyzer component: rustup's proxy exits with
-- "Unknown binary 'rust-analyzer'", the server was restarted three times and the only messages were "quit with
-- exit code 1, check the log". Ask the proxy before starting and name the command that installs it.
local M = {}

local told = {}

--- The toolchain named by rustup's complaint about the missing component, or nil.
function M.missing_in(stderr)
  return (stderr or ""):match("Unknown binary 'rust%-analyzer[^']*' in [%w ]*toolchain '([^']+)'")
    or (stderr or ""):match("'rust%-analyzer[^']*' is not installed for the [%w ]*toolchain '([^']+)'")
end

function M.message(toolchain, root)
  return ("This project uses the Rust toolchain %s, which has no rust-analyzer, so it is not started in %s.\n"):format(
    toolchain,
    root
  ) .. ("Install it with: rustup component add rust-analyzer --toolchain %s   (then :RustRestart)"):format(toolchain)
end

--- cb(toolchain|nil): only asked where something pins the toolchain (a rust-toolchain file or
--- RUSTUP_TOOLCHAIN); every other project starts without the extra process.
function M.check(root, cb)
  local pinned = root
    and (vim.env.RUSTUP_TOOLCHAIN or vim.fs.root(root, { "rust-toolchain.toml", "rust-toolchain" }) ~= nil)
  if not pinned or vim.fn.executable("rust-analyzer") ~= 1 then
    return cb(nil)
  end
  -- trust: read-only --version of rustup's proxy, runs nothing of the project
  vim.system({ "rust-analyzer", "--version" }, { cwd = root, text = true }, function(o)
    vim.schedule(function()
      cb(o.code ~= 0 and M.missing_in(o.stderr) or nil)
    end)
  end)
end

function M.install()
  local ok, cargo = pcall(require, "rustaceanvim.cargo")
  if not ok or cargo.xynovim_toolchain then
    return
  end
  cargo.xynovim_toolchain = true
  local orig = cargo.get_config_root_dir
  cargo.get_config_root_dir = function(client_config, file_name, callback)
    if not callback then
      return orig(client_config, file_name, callback)
    end
    return orig(client_config, file_name, function(root)
      vim.schedule(function()
        M.check(root, function(toolchain)
          if not toolchain then
            return callback(root)
          end
          if not told[root] then
            told[root] = true
            vim.notify(M.message(toolchain, root), vim.log.levels.ERROR, { title = "rust-analyzer" })
          end
        end)
      end)
    end)
  end
end

return M
