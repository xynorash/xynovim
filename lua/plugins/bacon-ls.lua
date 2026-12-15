-- bacon-ls 0.29+ has a native "cargo" backend that runs clippy itself and
-- pushes diagnostics - no bacon process or .bacon-locations export needed
-- (the older "bacon" backend would need the `bacon` binary and its own
-- prefs; it is not configured or used here).
--
-- updateOnInsert is the always-on part: bacon-ls mirrors the workspace
-- into a hardlinked shadow under target/bacon-ls-live/, writes dirty buffers
-- into it on every didChange, and runs clippy against the shadow - so
-- diagnostics update as you type, before any save. It MUST be set in
-- init_options (not settings): the server needs it at initialize-time to
-- advertise Full didChange sync - and it must stay ON: without it the server
-- advertises no static sync at all and Neovim ignores its late dynamic
-- registration, so saves/changes never reach it and diagnostics never
-- refresh (measured: marker diagnostic never arrived in 300s).
local bacon_ls_settings = {
  backend = "cargo",
  cargo = {
    command = "clippy",
    -- no --all-targets: it doubles every run's scope (bin + test targets);
    -- clippy-on-tests can run manually/CI instead. --no-deps: don't re-lint
    -- dependency crates after their recompilation. --keep-going: a crate that fails to
    -- build no longer hides the diagnostics of the independent ones.
    extraArgs = { "--workspace", "--all-features", "--no-deps", "--keep-going" },
    updateOnInsert = true,
    -- Measured (multi-crate ws, warm): edit-to-clippy-diagnostic is
    -- debounce + ~60ms, and any debounce >= the typing cadence coalesces a
    -- burst into exactly 1 cargo spawn (500 and 800 both spawned 1 for an
    -- 18-keystroke burst; 300 spawned 18). 500ms is the sweet spot: 0.56s
    -- median latency, no extra churn. The old 800ms was compensating for
    -- the abort bug fixed upstream in 0.31.0.
    -- Re-measured 2026-11 on the demo crate (scripts/bench --type-gaps, docs/bench/perf-2026-11.md):
    -- one edit -> diagnostic = debounce + 70 ms (cargo's 44 ms start-up is most of the run; no cargo
    -- flag, CARGO_INCREMENTAL or --frozen made a run faster). A burst of 40 keystrokes started 1 run
    -- at 500 ms for gaps of 80-300 ms, but 32 runs at 250 ms with 300 ms gaps and 40 at 150 ms.
    -- On a big workspace every extra run costs seconds of CPU, so 500 stays; to trade
    -- runs for latency set `vim.g.xynovim_clippy_debounce_ms` (e.g. 250: 320 ms latency) in options.
    -- With xyno-rust's live_check (see typing_only below) the same quiet period is kept on the editor's
    -- side and a save ends it: this value is then only the fallback of an older plugin checkout.
    updateOnInsertDebounceMillis = tonumber(vim.g.xynovim_clippy_debounce_ms) or 500,
    -- OFF deliberately: with ~1s auto-save, checkOnSave is a second run
    -- pipeline racing the updateOnInsert one - runs cancel each other and
    -- serialize on cargo's build-dir lock, stacking "checking (0%)" progress
    -- rows for ages. Single pipeline measured 0.8-0.9s edit-to-diagnostic
    -- vs 5.6s with both pipelines on.
    checkOnSave = false,
  },
}

local function quiet_ms()
  return tonumber(vim.g.xynovim_clippy_debounce_ms) or 500
end

--- xyno_rust.live_check: the quiet period while typing is kept in the editor, so that a save can end it
--- (bacon-ls has one debounce for everything, and its didSave does not end it: a lint of the saved text
--- came 564 ms after :w). nil with a plugin checkout that does not have it.
local function live_check()
  local ok, live = pcall(require, "xyno_rust.live_check")
  return ok and live or nil
end

--- The settings for a server whose changes live_check holds back: no debounce of its own, and each
--- lint's help as its own diagnostic (folded back into the lint by config/diag_dedup.lua). Without the
--- latter bacon-ls sends none of clippy's machine-applicable fixes to a client that understands
--- relatedInformation, as Neovim does: neither <leader>ca nor :RustFixAll had any. Both come with the
--- plugin version whose edit guard converts bacon-ls's character columns.
local function typing_only(cargo)
  if live_check() then
    cargo.updateOnInsertDebounceMillis = 0
    cargo.separateChildDiagnostics = true
  end
end

local no_cargo_told = false

--- Windows: Mason's bin/bacon-ls.cmd runs the server under cmd.exe, so the process Neovim knows is cmd.exe:
--- :RustRestart could not kill a hung bacon-ls and a killed client left the server behind. Mason's own
--- bacon-ls.exe is started instead. nil elsewhere (and before it is installed): lspconfig's `bacon-ls`.
local function windows_cmd()
  if vim.fn.has("win32") ~= 1 then
    return nil
  end
  local exe = vim.fs.joinpath(vim.fn.stdpath("data"), "mason", "packages", "bacon-ls", "bin", "bacon-ls.exe")
  return vim.uv.fs_stat(exe) and { exe } or nil
end

return {
  "neovim/nvim-lspconfig",
  opts = {
    servers = {
      bacon_ls = {
        -- Uses Mason's bacon-ls (>= 0.31.0; on Windows 0.32.0, lua/plugins/mason-pin.lua). The run-abort / stale-diagnostics
        -- fixes we needed were merged upstream as crisidev/bacon-ls#139 and
        -- shipped in 0.31.0, so the old local patched-build `cmd` override
        -- (~/.cargo/bin/bacon-ls) is gone.
        init_options = bacon_ls_settings,
        cmd = windows_cmd(),
        -- One client per Cargo WORKSPACE, rooted at the outermost manifest
        -- with a [workspace] table (xyno_rust.rust_context.root), not at the
        -- nearest Cargo.toml: bacon-ls mirrors its root into a shadow, so a
        -- member-rooted shadow lacks the workspace manifest and the sibling
        -- path dependencies and cargo fails ("believes it's in a workspace
        -- when it's not"). Paths under the cargo registry/git checkouts and
        -- rustup (what `gd` into a dependency or std opens) get no client at
        -- all: each ships its own Cargo.toml and would be a root of its own,
        -- compiled by clippy with target/ written into ~/.cargo. With no
        -- root found the client is not started, so a standalone solo.rs
        -- without a crate no longer attaches and spams cargo errors;
        -- rust-analyzer's detached-file mode is a separate client and is
        -- unaffected.
        root_dir = function(bufnr, on_dir)
          local name = vim.api.nvim_buf_get_name(bufnr)
          -- no client for virtual buffers (diffview://, fugitive://, 99-prompt ...): the root of
          -- diffview:// came out as "." and started a second client that outlived Diffview
          if name == "" or name:match("^%w[%w+.-]*://") or vim.bo[bufnr].buftype ~= "" then
            return
          end
          -- bacon-ls shells out to cargo: without it the client died with a
          -- bare "No such file or directory (os error 2)"
          if vim.fn.executable("cargo") ~= 1 then
            if not no_cargo_told then
              no_cargo_told = true
              vim.notify("bacon-ls: cargo is not on PATH, the clippy tier is off", vim.log.levels.WARN)
            end
            return
          end
          name = vim.fs.normalize(name)
          for _, skip in ipairs({ "/.cargo/registry/", "/.cargo/git/", "/.rustup/" }) do
            if name:find(skip, 1, true) then
              return
            end
          end
          -- Asynchronous where the plugin has it (xyno-rust.nvim with the async cargo layer): the
          -- synchronous root() waits for `cargo locate-project` (up to 2 s) when its answer is not
          -- cached yet, and this runs on the main loop while the file opens. The client starts a
          -- loop iteration later; the answer is cached by then in the usual case (the plugin
          -- warms it on BufEnter). An older plugin checkout falls back to the synchronous call.
          local rc = require("xyno_rust.rust_context")
          local function start(root)
            if root and (root:sub(1, 1) == "/" or root:match("^%a:[/\\]")) then
              -- clippy compiles build.rs and proc macros: not in a workspace nobody trusted (restricted
              -- mode, config/workspace_trust.lua). Trusting it re-runs this function for the buffers.
              if require("config.workspace_trust").allow_bacon(root) then
                on_dir(root)
              end
            end
          end
          if rc.root_async then
            rc.root_async(name, start)
          else
            start(rc.root(name))
          end
        end,
        -- bacon-ls publishes one identical diagnostic per span of a lint (an `unused imports` warning three
        -- times): drop exact duplicates before they reach vim.diagnostic, and put the helps back into
        -- their lints (config/diag_dedup.lua)
        handlers = {
          ["textDocument/publishDiagnostics"] = function(...)
            return require("config.diag_dedup").publish_handler(...)
          end,
        },
        -- A crashed server is restarted (xyno_rust.rust_restart).
        on_exit = function(...)
          return require("xyno_rust.rust_restart").on_exit("bacon_ls")(...)
        end,
        -- Match the per-project Cargo context (:RustContext) so both
        -- diagnostic tiers see the same features/target. Settings reach the
        -- server in two ways, init_options (initialize) and the
        -- workspace/configuration pull, so patch both. Always rebuilt from
        -- the defaults (also with no stored context): after
        -- `:RustContext reset` the restarted client must not keep the
        -- previous context's args.
        before_init = function(params, config)
          local rc = require("xyno_rust.rust_context")
          -- config.root_dir is the workspace root that root_dir above resolved (through cargo): it is
          -- the key itself, asking cargo for it again would only block the main loop
          local key = config.root_dir and rc.canon(config.root_dir) or rc.root((vim.uv.cwd() or ".") .. "/x")
          local ctx = require("config.rust_context_guard").get(key)
          local s = vim.deepcopy(bacon_ls_settings)
          s.cargo.extraArgs = rc.bacon_args(ctx)
          typing_only(s.cargo)
          params.initializationOptions = s
          -- in place: the client already holds a reference to this table
          config.settings = config.settings or {}
          config.settings.bacon_ls = s
        end,
        on_init = function(client)
          local live = live_check()
          if live then
            live.protect(client, quiet_ms())
          end
        end,
        -- Also answered to the server's workspace/configuration pull.
        settings = { bacon_ls = bacon_ls_settings },
      },
    },
  },
}
