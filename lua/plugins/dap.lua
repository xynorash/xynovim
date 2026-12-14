-- Debugging on top of LazyVim's dap.core + lang.rust extras.
--   * Rust launch configs that default to the package binary under
--     <target dir>/debug/ instead of the project root,
--   * a wider dap-ui sidebar (long Rust type names) with wrapping on,
--   * F5 / F9 / F10 / F11 / Shift-F11 / Shift-F5 and a clickable step bar (config/dap_controls.lua),
--   * <leader>dR: debuggables for the WHOLE workspace (binaries, examples and
--     the current file's rust-analyzer runnables) - <leader>dr only offers
--     what rust-analyzer returns for the current file (lib.rs: just tests).
-- Locals need full debuginfo: see profile.dev in ~/.cargo/config.toml.
local function notify(msg, level)
  vim.notify(msg, level or vim.log.levels.INFO, { title = "dap" })
end

--- `cargo metadata --no-deps` for the workspace holding `path`, or nil.
local function metadata(path)
  local root = require("xyno_rust.rust_context").root(path)
  if not root then
    return nil
  end
  local o = vim
    .system({ "cargo", "metadata", "--format-version", "1", "--no-deps" }, { cwd = root, text = true }) -- trust: read-only no-deps metadata reads manifests (checked in xyno-rust's trust spec)
    :wait(30000)
  if o.code ~= 0 then
    return nil
  end
  local ok, meta = pcall(vim.json.decode, o.stdout)
  return ok and meta or nil, root
end

local function bins_of(pkg, kind)
  local r = {}
  for _, t in ipairs(pkg.targets) do
    if vim.tbl_contains(t.kind, kind) then
      r[#r + 1] = t
    end
  end
  return r
end

--- The package/binary the current buffer belongs to: the package containing
--- the file (else the workspace root package, else the first one) and its bin
--- named like the package (else its first bin). Returns { pkg, bin, dir, path }.
--- Windows spells a drive "C:" or "c:" depending on who reports the path
--- (cargo metadata, the buffer name, rust_context's canonical root): compare
--- with the drive letter folded.
local function drive_fold(p)
  if vim.fn.has("win32") == 1 then
    return (p:gsub("^%a:", string.lower))
  end
  return p
end

local function current_binary()
  local file = drive_fold(vim.fs.normalize(vim.api.nvim_buf_get_name(0)))
  local meta, root = metadata(file ~= "" and file or (vim.uv.cwd() .. "/x"))
  if not meta then
    return nil
  end
  local best, best_len, rootpkg, firstbin
  for _, pkg in ipairs(meta.packages) do
    local dir = drive_fold(vim.fs.normalize(vim.fs.dirname(pkg.manifest_path)))
    if #bins_of(pkg, "bin") > 0 then
      firstbin = firstbin or pkg
      if dir == drive_fold(vim.fs.normalize(root)) then
        rootpkg = pkg
      end
      if file:sub(1, #dir + 1) == dir .. "/" and #dir > (best_len or 0) then
        best, best_len = pkg, #dir
      end
    end
  end
  local pkg = best or rootpkg or firstbin
  if not pkg then
    return nil
  end
  local bins = bins_of(pkg, "bin")
  local bin = bins[1]
  for _, b in ipairs(bins) do
    if b.name == pkg.name then
      bin = b
    end
  end
  return {
    pkg = pkg.name,
    bin = bin.name,
    dir = vim.fs.dirname(pkg.manifest_path),
    path = meta.target_directory .. "/debug/" .. bin.name .. (vim.fn.has("win32") == 1 and ".exe" or ""),
  }
end

local function default_program()
  local b = current_binary()
  return b and b.path or vim.fn.getcwd() .. "/"
end

local function prompt_program()
  return vim.fn.input("Path to executable: ", default_program(), "file")
end

local function prompt_args()
  return vim.split(vim.fn.input("Args: "), " +", { trimempty = true })
end

--- Build the current package's binary (yielding when run inside nvim-dap's
--- coroutine so the UI stays responsive) and return its path.
local function build_current_binary()
  local b = current_binary()
  if not b then
    notify("no Cargo package with a binary found for this buffer", vim.log.levels.ERROR)
    return require("dap").ABORT
  end
  local wt = require("config.workspace_trust")
  local cmd = { "cargo", "build", "--package", b.pkg, "--bin", b.bin }
  -- the build runs build.rs and proc macros of the workspace: workspace trust first. nvim-dap calls this in
  -- a coroutine (the prompt can be answered while the UI stays alive); outside one nothing can wait for an
  -- answer, so an untrusted workspace aborts with the command to trust it.
  local co = coroutine.running()
  if not wt.allowed(b.dir) then
    if not co then
      notify("not built: " .. b.dir .. " is not a trusted workspace (:RustTrust add)", vim.log.levels.WARN)
      return require("dap").ABORT
    end
    local asked
    wt.require(b.dir, table.concat(cmd, " "), function(ok)
      asked = { ok = ok }
      if co and coroutine.status(co) == "suspended" then
        coroutine.resume(co)
      end
    end)
    if not asked then
      coroutine.yield()
    end
    if not (asked and asked.ok) then
      return require("dap").ABORT
    end
  end
  notify("cargo build --package " .. b.pkg .. " --bin " .. b.bin)
  local res
  if co then
    vim.system(cmd, { cwd = b.dir, text = true }, function(o) -- trust: checked above (wt.allowed / wt.require)
      vim.schedule(function()
        coroutine.resume(co, o)
      end)
    end)
    res = coroutine.yield()
  else
    res = vim.system(cmd, { cwd = b.dir, text = true }):wait() -- trust: checked above (wt.allowed)
  end
  if res.code ~= 0 then
    notify("cargo build failed:\n" .. (res.stderr or ""), vim.log.levels.ERROR)
    return require("dap").ABORT
  end
  return b.path
end

local function package_dir()
  local b = current_binary()
  return b and b.dir or vim.fn.getcwd()
end

local sysroot_script

--- `<rustc sysroot>/lib/rustlib/etc/lldb_lookup.py` (rust's lldb formatters:
--- String, Vec, Option, enums...) or nil when the toolchain does not ship it.
--- Resolved once, on the first launch (not at startup).
local function lldb_lookup_script()
  if sysroot_script == nil then
    local o = vim.system({ "rustc", "--print", "sysroot" }, { text = true }):wait(10000) -- trust: read-only prints the toolchain path, runs no project code
    local script = o.code == 0 and vim.trim(o.stdout) .. "/lib/rustlib/etc/lldb_lookup.py"
    sysroot_script = script and vim.uv.fs_stat(script) and script or false
  end
  return sysroot_script or nil
end

--- With the MSVC debug information of Windows the usual "after the prologue" address of `rust_panic` lies in
--- its abort path (the inlined abort_internal), which a panic never runs: the program ended with exit 101 and
--- no stop. The breakpoint goes on the function's first instruction there.
local panic_breakpoint = vim.fn.has("win32") == 1 and "breakpoint set --skip-prologue false -n rust_panic"
  or "breakpoint set -n rust_panic"

--- Every codelldb launch of Rust code (configs 1-3 below, <leader>dr via
--- rustaceanvim, <leader>dR, launch.json: all carry sourceLanguages = rust)
--- gets rust's lldb formatters and a breakpoint on `rust_panic`, so a panic
--- stops at the panicking frame instead of the session ending with exit 101.
--- Done here, not in the configs, because rustaceanvim overwrites initCommands
--- on its own launches. A `#[should_panic]` test stops there too. Only the
--- lldb_lookup.py import is added, never `command source .../lldb_commands`
--- (that file does not exist on current toolchains).
local function rust_lldb_init(config)
  if config.type ~= "codelldb" or not vim.tbl_contains(config.sourceLanguages or {}, "rust") then
    return config
  end
  -- codelldb's REPL (the dap-ui console below the variables) starts in "commands" mode, where `sum + 100` is an
  -- unknown lldb command and only `?expr` evaluates. In "evaluate" mode plain input is an expression and a
  -- leading backtick runs an lldb command.
  -- the setting travels as `_adapterSettings` in the launch request (what codelldb's own editor extension
  -- sends; a top-level `consoleMode` is ignored: checked against codelldb 1.12.3).
  config._adapterSettings = vim.tbl_extend("keep", config._adapterSettings or {}, { consoleMode = "evaluate" })
  local cmds = vim.deepcopy(type(config.initCommands) == "table" and config.initCommands or {})
  local script = lldb_lookup_script()
  if script and not vim.iter(cmds):any(function(c)
    return c:find("lldb_lookup.py", 1, true)
  end) then
    table.insert(cmds, 1, 'command script import "' .. script .. '"')
  end
  -- content previews (Vec [1, 2, 3], HashMap {"a": 1}, Rc/RefCell value) on top of rust's summaries
  local preview = require("config.dap_values").preview_script()
  if
    script
    and preview
    and not vim.iter(cmds):any(function(c)
      return c:find("xyno_rust_preview.py", 1, true)
    end)
  then
    local at = 1
    for i, c in ipairs(cmds) do
      if c:find("lldb_lookup.py", 1, true) then
        at = i + 1
      end
    end
    table.insert(cmds, at, 'command script import "' .. preview .. '"')
    -- codelldb loads rust's formatters itself after initCommands and enables their category again,
    -- which puts it in front of ours; enabling ours once the process exists moves it back to the front.
    local post = vim.deepcopy(type(config.postRunCommands) == "table" and config.postRunCommands or {})
    if not vim.tbl_contains(post, "type category enable XynoRust") then
      post[#post + 1] = "type category enable XynoRust"
    end
    config.postRunCommands = post
  end
  if not vim.tbl_contains(cmds, panic_breakpoint) then
    cmds[#cmds + 1] = panic_breakpoint
  end
  config.initCommands = cmds
  -- MSVC builds: a watch or hover on a name that is not there hung the adapter for good (scripts/lldb/xyno_windows.py)
  local guard = vim.fn.has("win32") == 1 and require("config.dap_values").script("xyno_windows.py")
  if guard then
    local pre = vim.deepcopy(type(config.preRunCommands) == "table" and config.preRunCommands or {})
    local line = 'command script import "' .. guard .. '"'
    if not vim.tbl_contains(pre, line) then
      pre[#pre + 1] = line
    end
    config.preRunCommands = pre
  end
  return config
end

--- Replace mason-nvim-dap's generic codelldb configs for Rust.
local function rust_configurations()
  return {
    {
      name = "LLDB: Launch",
      type = "codelldb",
      request = "launch",
      sourceLanguages = { "rust" },
      program = prompt_program,
      cwd = "${workspaceFolder}",
      stopOnEntry = false,
      args = {},
      console = "integratedTerminal",
    },
    {
      name = "LLDB: Launch (args)",
      type = "codelldb",
      request = "launch",
      sourceLanguages = { "rust" },
      program = prompt_program,
      cwd = "${workspaceFolder}",
      stopOnEntry = false,
      args = prompt_args,
      console = "integratedTerminal",
    },
    {
      name = "Rust: run current package binary (args prompt)",
      type = "codelldb",
      request = "launch",
      sourceLanguages = { "rust" },
      program = build_current_binary,
      cwd = package_dir,
      stopOnEntry = false,
      args = prompt_args,
      console = "integratedTerminal",
    },
  }
end

--- All debuggable cargo runnables of the workspace: bins/examples from cargo
--- metadata plus rust-analyzer's runnables for the current file, as
--- rustaceanvim runnables ({ label, args = { cargoArgs, workspaceRoot, ... } }).
local function workspace_debuggables(ra_result)
  local ra_runnables = require("rustaceanvim.runnables")
  local items, seen = {}, {}
  local function add(label, args)
    -- per-test entries differ only in executableArgs (the test name)
    local key = table.concat(args.cargoArgs, " ") .. " -- " .. table.concat(args.executableArgs or {}, " ")
    if not seen[key] then
      seen[key] = true
      items[#items + 1] = { label = label, args = args }
    end
  end
  local meta, root = metadata(vim.api.nvim_buf_get_name(0))
  for _, pkg in ipairs(meta and meta.packages or {}) do
    for _, kind in ipairs({ "bin", "example" }) do
      for _, t in ipairs(bins_of(pkg, kind)) do
        add(("%s %s (%s)"):format(kind, t.name, pkg.name), {
          cargoArgs = { "build", "--package", pkg.name, "--" .. kind, t.name },
          cargoExtraArgs = {},
          executableArgs = {},
          workspaceRoot = root,
          cwd = vim.fs.dirname(pkg.manifest_path),
        })
      end
    end
  end
  local overrides = require("rustaceanvim.overrides")
  for _, r in ipairs(ra_result or {}) do
    local c = ra_runnables.as_cargo_runnable(r)
    if c and c.args.cargoArgs[1] ~= "check" then
      overrides.sanitize_command_for_debugging(c.args.cargoArgs)
      add(
        "test/run: " .. table.concat(c.args.cargoArgs, " ") .. " -- " .. table.concat(c.args.executableArgs or {}, " "),
        c.args
      )
    end
  end
  return items
end

local function pick_workspace_debuggable()
  if vim.bo.filetype ~= "rust" then
    return notify("<leader>dR works from a Rust buffer", vim.log.levels.WARN)
  end
  local function choose(items)
    if #items == 0 then
      return notify("no debuggable targets found", vim.log.levels.WARN)
    end
    vim.ui.select(items, {
      prompt = "Debuggables (workspace)",
      kind = "rust-tools/debuggables",
      format_item = function(i)
        return i.label
      end,
    }, function(choice)
      if not choice then
        return
      end
      require("rustaceanvim.dap").start(choice.args, true, require("dap").run)
      require("rustaceanvim.cached_commands").set_last_debuggable(choice.args)
    end)
  end
  -- current file's rust-analyzer runnables (tests...), merged with the bins
  local params = { textDocument = vim.lsp.util.make_text_document_params(), position = nil }
  require("rustaceanvim.rust_analyzer").buf_request(0, "experimental/runnables", params, function(_, result)
    choose(workspace_debuggables(result))
  end)
end

return {
  {
    "mfussenegger/nvim-dap",
    keys = vim.list_extend({
      { "<leader>dR", pick_workspace_debuggable, desc = "Rust Debuggables (whole workspace)" },
      {
        "<leader>dP",
        function()
          require("config.dap_controls").pause()
        end,
        desc = "Pause",
      },
      {
        "<leader>dv",
        function()
          require("config.dap_values").show_value()
        end,
        mode = { "n", "x" },
        desc = "Value under cursor (full, with children)",
      },
      {
        "<leader>dL",
        function()
          require("config.dap_values").logpoint()
        end,
        desc = "Logpoint",
      },
      {
        "<leader>dH",
        function()
          require("config.dap_values").hit_count()
        end,
        desc = "Breakpoint with hit count",
      },
      {
        "<leader>dX",
        function()
          require("config.dap_values").exception_breakpoints()
        end,
        desc = "Exception breakpoints (panic, throw, catch)",
      },
      {
        "<leader>dT",
        function()
          require("config.dap_async").open()
        end,
        desc = "Async tasks (tokio): await chains",
      },
      {
        "<leader>dm",
        function()
          require("config.dap_memory").open_at_cursor()
        end,
        mode = { "n", "x" },
        desc = "Memory of the value under cursor",
      },
      {
        "<leader>dA",
        function()
          require("config.dap_disasm").open()
        end,
        desc = "Disassembly of the current frame",
      },
      {
        "<leader>dQ",
        function()
          require("dap").list_breakpoints()
          vim.cmd("copen")
        end,
        desc = "Breakpoints to quickfix",
      },
      -- F5 F9 F10 F11 Shift-F11 Shift-F5 (and F6 F7 F8), see config/dap_controls.lua
    }, require("config.dap_controls").lazy_keys()),
  },
  {
    "jay-babu/mason-nvim-dap.nvim",
    opts = {
      handlers = {
        codelldb = function(config)
          require("mason-nvim-dap").default_setup(config)
          -- default_setup extends c/cpp/rust with the same shared tables;
          -- give Rust its own list.
          require("dap").configurations.rust = rust_configurations()
          -- nvim-dap's answer to a missing adapter binary is "Executable `...` not found, fix the adapter
          -- definition" and then "Couldn't connect to 127.0.0.1:${port}": a message for the author of the
          -- config, and a second one with an unexpanded placeholder. One message with the way out instead.
          local adapter = require("dap").adapters.codelldb
          -- Windows: the adapter itself, not Mason's .cmd wrapper (config/codelldb.lua)
          local exe = require("config.codelldb").windows()
          if exe and type(adapter) == "table" and adapter.executable then
            adapter = vim.tbl_deep_extend("force", adapter, { executable = { command = exe } })
            require("dap").adapters.codelldb = adapter
          end
          if type(adapter) == "table" and adapter.executable and adapter.executable.command then
            require("dap").adapters.codelldb = function(on_adapter)
              local cmd = adapter.executable.command
              if vim.fn.executable(cmd) ~= 1 then
                vim.notify(
                  "The debugger (codelldb) is not installed: "
                    .. cmd
                    .. " does not exist.\n"
                    .. "Install it with :MasonInstall codelldb, then start the session again.",
                  vim.log.levels.ERROR,
                  { title = "debugger" }
                )
                return
              end
              on_adapter(adapter)
            end
          end
          require("dap").listeners.on_config["xynovim_rust_lldb"] = rust_lldb_init
          require("config.dap_panic").setup()
          require("config.dap_values").setup()
          require("config.dap_async").setup()
          require("config.dap_controls").setup()
          -- once per project: stack frames are threads; the tasks are in the async view (config/dap_async.lua)
          require("dap").listeners.after.event_initialized["xynovim_tokio_hint"] = function()
            require("config.dap_async").hint()
          end
        end,
      },
    },
  },
  {
    "rcarriga/nvim-dap-ui",
    -- LazyVim's dap.core closes the UI on terminated/exited: the program's
    -- output then lived only in the hidden [dap-terminal] buffer. Keep it open
    -- (close with <leader>du) once the session is over.
    init = function()
      vim.api.nvim_create_autocmd("User", {
        pattern = "LazyLoad",
        callback = function(ev)
          if ev.data == "nvim-dap-ui" then
            vim.schedule(function()
              require("config.narrow").follow_dapui()
              local l = require("dap").listeners.before
              l.event_terminated["dapui_config"] = nil
              l.event_exited["dapui_config"] = nil
              -- the Console (a terminal window) kept a stale topline after the layout resized:
              -- the output was in the buffer, the window showed blank lines
              local la = require("dap").listeners.after
              local function rescroll()
                vim.defer_fn(function()
                  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
                    local b = vim.api.nvim_win_get_buf(w)
                    if
                      vim.bo[b].filetype == "dapui_console"
                      and vim.fn.getwininfo(w)[1].topline >= vim.api.nvim_buf_line_count(b)
                    then
                      vim.api.nvim_win_call(w, function()
                        vim.cmd("normal! gg")
                      end)
                    end
                  end
                end, 50)
              end
              for _, ev in ipairs({ "event_stopped", "event_terminated", "event_exited" }) do
                la[ev]["xynovim_console"] = rescroll
              end
              -- LazyVim gives the breakpoint signs DiagnosticInfo (blue) unless the icon carries a group;
              -- the theme's red / yellow / grey groups exist
              for name, hl in pairs({
                DapBreakpoint = "DapBreakpoint",
                DapBreakpointCondition = "DapBreakpointCondition",
                DapBreakpointRejected = "DapBreakpointRejected",
              }) do
                local def = vim.fn.sign_getdefined(name)[1]
                if def then
                  vim.fn.sign_define(name, { text = def.text, texthl = hl, linehl = def.linehl, numhl = def.numhl })
                end
              end
            end)
          end
        end,
      })
    end,
    opts = function(_, opts)
      -- the sidebar is wide enough for `alloc::vec::Vec<alloc::string::String, alloc::alloc::Global>`
      -- on a normal terminal, but never more than a third of it.
      -- a side bar plus a bottom strip on a wide window, one bottom strip with a tabbed pane below 120 columns
      -- (config/narrow.lua; the layouts are read again before the UI opens when the width class changed)
      return vim.tbl_deep_extend("force", opts or {}, require("config.narrow").dapui_opts())
    end,
  },
  {
    -- inline values: the previews of xyno_rust_preview.py, one line each (a 600-character String filled the
    -- line); the whole value is one <leader>dv away
    "theHamsta/nvim-dap-virtual-text",
    -- a top-level spec is eager unless it says otherwise: without this nvim-dap, mason-nvim-dap and mason
    -- were loaded at every start (+25 ms, measured); LazyVim loads it as a dependency of nvim-dap
    lazy = true,
    opts = {
      display_callback = function(variable, _, _, _, options)
        return require("config.dap_values").inline_text(variable, options)
      end,
    },
  },
}
