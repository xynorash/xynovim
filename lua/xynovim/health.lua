-- :checkhealth xynovim - external tools the Rust workflow in this config
-- relies on, and what each one is used for.
local M = {}

local function first_line(cmd)
  local ok, o = pcall(function()
    return vim.system(cmd, { text = true }):wait(5000) -- trust: read-only `--version` probes of tools, no workspace involved
  end)
  if not ok or o.code ~= 0 then
    return nil
  end
  return vim.split(o.stdout ~= "" and o.stdout or o.stderr, "\n")[1]:sub(1, 80)
end

--- Mason's bin dir first (installed by `ensure_installed`), then PATH.
local function find(bin, mason)
  if mason then
    for _, ext in ipairs(vim.fn.has("win32") == 1 and { "", ".cmd", ".exe" } or { "" }) do
      local p = vim.fs.joinpath(vim.fn.stdpath("data"), "mason", "bin", bin .. ext)
      if vim.fn.executable(p) == 1 then
        return p, "Mason"
      end
    end
  end
  local p = vim.fn.exepath(bin)
  if p ~= "" then
    return p, "PATH"
  end
end

-- { binary, purpose, check Mason too, version args, severity when missing }
local TOOLS = {
  -- what scripts/bootstrap.sh and lazy/Mason need to bring the config up
  { "git", "plugin manager (lazy.nvim clones and checks out the lockfile)", false, { "--version" }, "error" },
  { "curl", "Mason downloads, tree-sitter parsers", false, { "--version" }, "warn" },
  { "tar", "Mason and tree-sitter archives", false, { "--version" }, "warn" },
  { "unzip", "Mason package archives", false, { "-v" }, "warn" },
  { "gzip", "Mason unpacks .gz archives", false, { "--version" }, "warn" },
  { "gcc", "compiles tree-sitter parsers", false, { "--version" }, "warn" },
  {
    "tree-sitter",
    "CLI nvim-treesitter builds parsers with (Mason supplies it as tree-sitter-cli)",
    true,
    { "--version" },
    "warn",
  },
  { "node", "Mason's npm tools and yaml-language-server", false, { "--version" }, "warn" },
  { "cargo", "builds, clippy, tests (every Rust key)", false, { "--version" }, "error" },
  { "rust-analyzer", "language server (rustaceanvim)", false, { "--version" }, "error" },
  { "bacon-ls", "clippy diagnostics tier", true, { "--version" }, "error" },
  { "codelldb", "debugger (dap.core)", true, nil, "warn" },
  { "taplo", "Cargo.toml LSP/formatter (lang.toml)", true, { "--version" }, "warn" },
  { "wgsl-analyzer", "WGSL / Bevy shader LSP (plugins/domain.lua)", true, { "--version" }, "warn" },
  { "cargo-nextest", "test runner (neotest, :RustTargets, coverage)", false, { "--version" }, "warn" },
  { "cargo-deny", "supply-chain diagnostics (supply-chain.lua)", false, { "--version" }, "warn" },
  { "cargo-expand", "full macro expansion (cargo expand; <leader>rm covers the rest)", false, { "--version" }, "warn" },
  { "lazygit", "git UI (<leader>gg)", false, { "--version" }, "warn" },
  { "delta", "diff pager (git config)", false, { "--version" }, "warn" },
  { "mold", "fast linker (~/.cargo/config.toml)", false, { "--version" }, "warn" },
  { "clang", "linker driver for mold (~/.cargo/config.toml)", false, { "--version" }, "warn" },
  { "npm", "Mason installs markdownlint-cli2, markdown-toc, yaml-language-server", false, { "--version" }, "warn" },
  {
    "bwrap",
    "bubblewrap sandbox for the 99 agent (Linux only; without it 99 refuses to run unless vim.g.xynovim_99_allow_unsandboxed = true)",
    false,
    { "--version" },
    "warn",
  },
}

--- bacon-ls before 0.32.0 never answers `initialize` on Windows (lua/xynovim/mason_registry/bacon_ls.lua):
--- a Mason install made before that override keeps the hanging one until it is installed again.
function M.bacon_ls_hangs(version_line, windows)
  local v = windows and (version_line or ""):match("%d+%.%d+%.%d+")
  return v ~= nil and v ~= false and vim.version.lt(v, "0.32.0")
end

-- Not needed (or not available) on Windows: Mason there unpacks with PowerShell / tar,
-- mold is a Linux linker, bubblewrap is Linux only (99 then refuses to run).
local WIN_SKIP = { unzip = true, gzip = true, mold = true, clang = true, bwrap = true }
-- A C compiler for tree-sitter parsers: gcc, or any of these on Windows.
local WIN_CC = { "cc", "clang", "cl", "zig" }

function M.check()
  vim.health.start("xynovim: external tools")
  local win = vim.fn.has("win32") == 1
  for _, t in ipairs(TOOLS) do
    local bin, purpose, mason, vargs, level = t[1], t[2], t[3], t[4], t[5]
    local path, where = find(bin, mason)
    if win and bin == "gcc" and not path then
      for _, cc in ipairs(WIN_CC) do
        if vim.fn.exepath(cc) ~= "" then
          bin, path, where = cc, vim.fn.exepath(cc), "PATH"
          vargs = nil
          break
        end
      end
    end
    if win and WIN_SKIP[bin] then
      goto continue
    end
    local v = path and vargs and first_line(vim.list_extend({ path }, vargs))
    if path and vargs and not v then
      -- e.g. rustup's rust-analyzer proxy when the component is not installed
      vim.health[level](
        ("%s found (%s: %s) but `%s` fails: %s"):format(bin, where, path, table.concat(vargs, " "), purpose),
        bin == "rust-analyzer" and "rustup component add rust-analyzer" or "reinstall it"
      )
    elseif bin == "bacon-ls" and M.bacon_ls_hangs(v, win) then
      vim.health.error(
        ("bacon-ls %s (%s) never starts on Windows: no clippy diagnostics"):format(v, where),
        "run :MasonInstall bacon-ls (this config's registry builds 0.32.0)"
      )
    elseif path then
      vim.health.ok(("%s (%s)%s: %s"):format(bin, where, v and (" " .. v) or "", purpose))
    else
      local command = require("xynovim.install_hints").command(bin)
      local hint = mason and "install it with :Mason or put it on PATH" or "install it and put it on PATH"
      if bin == "rust-analyzer" then
        hint = "rustup component add rust-analyzer (or put a rust-analyzer binary on PATH)"
      end
      -- the exact command to type, after the purpose
      local run = command and (" [install: " .. command .. "]") or ""
      vim.health[level](("%s not found: %s%s"):format(bin, purpose, run), hint)
    end
    ::continue::
  end

  -- the parts of the config that are plugins of their own (lua/plugins/xyno-*.lua), restored from the lockfile
  vim.health.start("xynovim: xyno plugins")
  local plugins = require("lazy.core.config").plugins
  for _, name in ipairs({
    "xyno-history.nvim",
    "xyno-sandbox.nvim",
    "xyno-clipboard.nvim",
    "xyno-guard.nvim",
    "xyno-rust.nvim",
    "xyno-new.nvim",
    "xyno-imports.nvim",
    "xyno-crates.nvim",
    "xyno-macros.nvim",
  }) do
    local plugin = plugins[name]
    if plugin and plugin._.installed then
      vim.health.ok(name .. " installed (" .. plugin[1] .. ")")
    else
      vim.health.error(name .. " is not installed", "run scripts/bootstrap.sh (or :Lazy restore)")
    end
  end

  vim.health.start("xynovim: line numbers")
  local ln = require("config.line_numbers")
  for _, line in ipairs(vim.split(ln.describe(), "\n")) do
    if not line:find("^this window") then
      vim.health.info(line)
    end
  end
  if vim.go.statuscolumn == ln.STATUSCOLUMN then
    vim.health.ok("statuscolumn wraps LazyVim's (signs, git, folds unchanged; number column replaced)")
  else
    vim.health.warn(
      ("statuscolumn is %q: the line number modes are not drawn"):format(vim.go.statuscolumn),
      "remove the other 'statuscolumn' setting"
    )
  end

  -- a yank that reaches no clipboard is silent, so say what is missing
  vim.health.start("xynovim: clipboard")
  local wayland, x11 = vim.env.WAYLAND_DISPLAY ~= nil, vim.env.DISPLAY ~= nil
  if wayland and vim.fn.executable("wl-copy") == 1 and vim.fn.executable("wl-paste") == 1 then
    vim.health.ok("wl-copy and wl-paste found")
  elseif x11 and (vim.fn.executable("xclip") == 1 or vim.fn.executable("xsel") == 1) then
    vim.health.ok("xclip/xsel found")
  elseif wayland or x11 then
    vim.health.warn(
      "no clipboard tool for this "
        .. (wayland and "Wayland" or "X11")
        .. " session: yanks only reach the terminal via OSC 52",
      "pacman -S wl-clipboard (Wayland) or xclip / xsel (X11)"
    )
  else
    vim.health.info("no graphical session: clipboard goes through OSC 52 / the terminal")
  end

  require("xynovim.term").report()

  vim.health.start("xynovim: workspace trust")
  local wt_ok, wt = pcall(require, "config.workspace_trust")
  if not wt_ok or not wt.enabled() then
    if vim.g.xynovim_workspace_trust ~= false then
      vim.health.error(
        "no workspace trust store loads (neither xyno_rust.trust nor lua/xynovim/trust_fallback.lua): Rust workspaces stay RESTRICTED and nothing can run their code",
        {
          "check the checkout: lua/xynovim/trust_fallback.lua must load (:lua require('xynovim.trust_fallback'))",
          "or switch the gate off: vim.g.xynovim_workspace_trust = false (rust-analyzer and clippy then run build scripts and proc macros)",
        }
      )
    else
      vim.health.warn(
        "restricted mode is switched off (vim.g.xynovim_workspace_trust = false)",
        "rust-analyzer, clippy, tests, coverage and debug builds always run build scripts and proc macros"
      )
    end
  else
    if wt.using_fallback() then
      vim.health.info(
        "the pinned xyno-rust.nvim has no trust module: the vendored lua/xynovim/trust_fallback.lua is the trust store (same file and API; the plugin's own wins once the pin has it)"
      )
    end
    local r = wt.report()
    if not r.workspace then
      vim.health.info("no Cargo workspace at the current directory")
    elseif r.trusted then
      vim.health.ok(
        ("%s is trusted (%s): rust-analyzer and clippy run with the full settings"):format(r.workspace, r.by or "?")
      )
    else
      vim.health.warn(
        ("%s is NOT trusted: restricted mode (rust-analyzer without build scripts, proc macros and cargo check; no clippy)"):format(
          r.workspace
        ),
        ":RustTrust add (or answer the prompt) trusts it and restarts the servers"
      )
    end
    for _, key in ipairs(r.restricted) do
      vim.health.info("restricted in this session: " .. key)
    end
  end

  -- what other plugins' checks report as missing: one place with the command to type
  local hints = require("xynovim.install_hints")
  vim.health.start("xynovim: optional tools of plugins")
  for _, t in ipairs(hints.OPTIONAL) do
    if vim.fn.executable(t[1]) ~= 1 then
      local command = hints.command(t[3])
      vim.health.info(("%s not installed (%s)%s"):format(t[1], t[2], command and (": " .. command) or ""))
    end
  end
  local orphans = hints.orphans()
  if #orphans > 0 then
    vim.health.info(
      ("%d plugin directories the config no longer uses (%s): run :Lazy clean"):format(
        #orphans,
        table.concat(orphans, ", ")
      )
    )
  end
  if vim.env.TMUX then
    vim.health.start("xynovim: tmux")
    local missing = hints.tmux_missing(function(option)
      local o = vim.system({ "tmux", "show-options", "-gqv", option }, { text = true }):wait(5000) -- trust: read-only asks the tmux server for an option
      if o.code ~= 0 or vim.trim(o.stdout) == "" then
        o = vim.system({ "tmux", "show-options", "-sqv", option }, { text = true }):wait(5000) -- trust: read-only asks the tmux server for an option
      end
      return o.code == 0 and o.stdout or nil
    end)
    for _, m in ipairs(missing) do
      vim.health.info(("add to tmux.conf (%s): %s"):format(m[2], m[1]))
    end
    if #missing == 0 then
      vim.health.ok("the tmux settings the terminal features need are on")
    end
  end

  vim.health.start("xynovim: blink.cmp binary")
  for _, l in ipairs(require("config.blink_binary").report()) do
    vim.health[l[1]](l[2])
  end

  vim.health.start("xynovim: rust toolchain")
  if vim.fn.executable("rustup") == 0 then
    vim.health.warn("rustup not found", "components cannot be checked; install rustup")
    return
  end
  local out = vim
    -- trust: read-only lists installed rustup components, runs no project code
    .system({ "rustup", "component", "list", "--toolchain", "stable", "--installed" }, { text = true })
    :wait(10000)
  if out.code ~= 0 then
    vim.health.warn("stable toolchain not installed", "rustup toolchain install stable")
    return
  end
  local comps = out.stdout
  for _, c in ipairs({
    { "clippy", "clippy", "clippy tier and rust-analyzer lints" },
    { "llvm%-tools", "llvm-tools", "cargo-llvm-cov coverage (<leader>tc)" },
    { "rust%-src", "rust-src", "rust-analyzer's standard library (std completion, go to definition, builtin macros)" },
  }) do
    if comps:find("\n" .. c[1]) or comps:find("^" .. c[1]) then
      vim.health.ok(("stable has %s: %s"):format(c[2], c[3]))
    else
      vim.health.warn(("stable lacks %s: %s"):format(c[2], c[3]), "rustup component add --toolchain stable " .. c[2])
    end
  end
  -- :RustContext's target step lists the installed targets: web/WASM crates need this one
  local targets = vim
    -- trust: read-only lists installed rustup targets, runs no project code
    .system({ "rustup", "target", "list", "--toolchain", "stable", "--installed" }, { text = true })
    :wait(10000)
  if targets.code == 0 then
    if (targets.stdout or ""):find("wasm32-unknown-unknown", 1, true) then
      vim.health.ok("stable has the wasm32-unknown-unknown target: web/WASM crates (:RustContext target)")
    else
      vim.health.warn(
        "stable lacks the wasm32-unknown-unknown target: web/WASM crates (:RustContext target)",
        "rustup target add --toolchain stable wasm32-unknown-unknown"
      )
    end
  end

  vim.health.start("xynovim: debugger value rendering")
  do
    local ok, o = pcall(function()
      return vim.system({ "rustc", "--print", "sysroot" }, { text = true }):wait(10000) -- trust: read-only prints the toolchain path, runs no project code
    end)
    local script = ok and o.code == 0 and vim.trim(o.stdout) .. "/lib/rustlib/etc/lldb_lookup.py"
    if script and vim.uv.fs_stat(script) then
      vim.health.ok("rust's lldb formatters: " .. script .. " (String, Vec, Option, enums)")
    else
      vim.health.warn(
        "lldb_lookup.py is not in the active toolchain: values show as raw fields in the debugger",
        "the script ships with rustc: check `rustc --print sysroot`/lib/rustlib/etc, or reinstall the toolchain"
      )
    end
    local preview = require("config.dap_values").preview_script()
    if preview then
      vim.health.ok("content previews (Vec [1, 2, 3], HashMap, Rc, RefCell): " .. preview)
    else
      vim.health.warn("scripts/lldb/xyno_rust_preview.py is missing: containers show only their size")
    end
    local async_view = require("config.dap_async").script()
    if async_view then
      vim.health.ok("async task view (:AsyncTasks, <leader>dT): " .. async_view)
    else
      vim.health.warn("scripts/lldb/xyno_async.py is missing: :AsyncTasks can not read the program's tasks")
    end
    local nextest = vim.fn.executable("cargo-nextest") == 1
    vim.health[nextest and "ok" or "info"](
      nextest and "cargo-nextest found: neotest runs nextest, profiles via <leader>tP"
        or "cargo-nextest not installed: neotest runs `cargo test` (the results panel parses both)"
    )
  end

  vim.health.start("xynovim: rainbow brackets")
  local ok_rb, rb_err = pcall(function()
    require("config.rainbow_cmd").health()
  end)
  if not ok_rb then
    vim.health.error("rainbow brackets health check failed: " .. tostring(rb_err))
  end
end

return M
