-- xyno-timeout: 400
-- xyno_rust.rust_context (:RustContext, per-workspace cargo features/target) and
-- its two consumers, plugins/rustaceanvim.lua (server.settings) and
-- plugins/bacon-ls.lua (before_init). The pure part and the picker/command
-- part run without servers; the "live" part needs rust-analyzer + cargo
-- (bacon-ls assertions are made when Mason's bacon-ls attaches).
local H = require("xynotest.helpers")

local rc = require("xyno_rust.rust_context")
local state_file = vim.fn.stdpath("state") .. "/rust-context.json"

local function write_text(path, text)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local f = assert(io.open(path, "wb"))
  f:write(text)
  f:close()
end

local function read_text(path)
  local f = io.open(path)
  if not f then
    return nil
  end
  local t = f:read("*a")
  f:close()
  return t
end

local function state()
  local t = read_text(state_file)
  return t and vim.json.decode(t) or nil
end

--- Cleanups of stubs installed by a test, run (reverse order) by after_each.
local undo = {}
local function on_undo(fn)
  undo[#undo + 1] = fn
end

local function notes()
  H.settle_notify() -- see helpers.lua: a collector restored as "the original" loops LazyVim's replay
  local cap = H.capture_notify()
  on_undo(cap.restore)
  return cap
end

--- A crate directory with the given Cargo.toml text (+ an empty src/lib.rs).
local function crate(toml)
  local dir = H.tmpdir()
  write_text(dir .. "/Cargo.toml", toml)
  write_text(dir .. "/src/lib.rs", "")
  return dir
end

--- Replace Snacks.picker; returns a table whose .opts holds the options of the last call.
local function stub_picker()
  local cap = {}
  local orig = Snacks.picker
  -- a callable table: snacks reads fields (picker.config, ...) of the original
  Snacks.picker = setmetatable({}, {
    __call = function(_, opts)
      cap.opts = opts
    end,
    __index = orig,
  })
  on_undo(function()
    Snacks.picker = orig
  end)
  return cap
end

--- A picker object as confirm() receives it, "selecting" the items whose text is in `texts`.
local function fake_picker(cap, texts)
  local sel = {}
  for _, it in ipairs(cap.opts.items) do
    if vim.tbl_contains(texts, it.text) then
      sel[#sel + 1] = it
    end
  end
  local p = { closed = false }
  function p:selected()
    return sel
  end
  function p:close()
    self.closed = true
  end
  return p
end

--- Replace vim.ui.select; .call = { items, opts, cb } of the last call.
local function stub_select()
  local cap = {}
  local orig = vim.ui.select
  vim.ui.select = function(items, opts, cb)
    cap.call = { items = items, opts = opts, cb = cb }
  end
  on_undo(function()
    vim.ui.select = orig
  end)
  return cap
end

--- Replace vim.cmd by a recorder: calls are logged ("RustLsp reloadWorkspace"
--- for vim.cmd.RustLsp(...), the string for vim.cmd("...")) and passed on,
--- except RustLsp which is only logged.
local function record_cmd()
  local log = {}
  local orig = vim.cmd
  vim.cmd = setmetatable({
    RustLsp = function(...)
      log[#log + 1] = "RustLsp " .. table.concat({ ... }, " ")
    end,
  }, {
    __call = function(_, ...)
      local a = ...
      if type(a) == "string" then
        log[#log + 1] = a
      end
      return orig(...)
    end,
    __index = orig,
  })
  on_undo(function()
    vim.cmd = orig
  end)
  return log
end

--- Also the clients still initializing, which get_clients() hides by default: the second rust-analyzer of
--- the first live test was often not ready when that test ended (under 1 s on macOS), survived into the
--- next one, and its settings (no features at all) were what the next workspace was analysed with.
local function stop_all_clients()
  local function all()
    return vim.lsp.get_clients({ _uninitialized = true })
  end
  for _, c in ipairs(all()) do
    c:stop(true)
  end
  -- One that is stopping is nobody's: neither Neovim nor the config attaches anything to it. (On Windows such a
  -- client can stay listed for long: rustup's proxy is killed and the server behind it holds the pipes.)
  local function live()
    return vim.tbl_filter(function(c)
      return not c:is_stopped()
    end, all())
  end
  vim.wait(10000, function()
    return #all() == 0
  end, 20)
  assert(#live() == 0, "a language server of the previous test is still running: " .. vim
    .inspect(vim.tbl_map(function(c)
      return {
        id = c.id,
        name = c.name,
        root = c.root_dir,
        initialized = c.initialized,
        folders = vim.tbl_map(function(f)
          return f.name
        end, c.workspace_folders or {}),
        buffers = vim.tbl_map(function(b)
          return vim.api.nvim_buf_get_name(b)
        end, vim.tbl_keys(c.attached_buffers or {})),
      }
    end, live()))
    :gsub("%s+", " "))
end

local function reset_world()
  for i = #undo, 1, -1 do
    pcall(undo[i])
  end
  undo = {}
  -- the buffers first: a force-stopped server ends by a signal, and xyno-rust's crash restart brings it back
  -- 500 ms later for the buffers it had, while a slow runner is still waiting for the old one to go
  pcall(vim.cmd, "silent! %bwipeout!")
  stop_all_clients()
  vim.fn.delete(state_file)
end

describe("rust_context", function()
  before_each(function()
    vim.fn.delete(state_file)
  end)
  after_each(reset_world)

  -- ------------------------------------------------------------------ root

  -- ----------------------------------------------------------------- state

  -- ------------------------------------------------- pure flag/arg builders

  -- ------------------------------------------------------ apply, no servers

  -- ---------------------------------------------------------------- command

  -- ----------------------------------------------------------------- picker

  -- ----------------------------------------------- plugin glue (no servers)

  describe("plugin glue", function()
    local function plugin_opts(name)
      local plugin = require("lazy.core.config").plugins[name]
      return require("lazy.core.plugin").values(plugin, "opts", false)
    end

    it("rustaceanvim server.settings layers ra_cargo(ctx) over the default settings", function()
      local o = plugin_opts("rustaceanvim").server
      local root = crate('[workspace]\nmembers = ["m"]\n')
      notes()
      local base = o.settings(root, o.default_settings)
      H.eq(
        o.default_settings["rust-analyzer"].cargo,
        base["rust-analyzer"].cargo,
        "no stored context: defaults untouched"
      )
      H.eq(true, base["rust-analyzer"].cargo.targetDir)
      rc.apply(root, { all = false, no_default = false, features = { "csr" } })
      local s = o.settings(root, o.default_settings)
      H.eq(false, s["rust-analyzer"].cargo.allFeatures)
      H.eq({ "csr" }, s["rust-analyzer"].cargo.features)
      H.eq(false, s["rust-analyzer"].cargo.noDefaultFeatures)
      H.eq(true, s["rust-analyzer"].cargo.targetDir, "other cargo defaults kept")
      H.eq((require("config.ra_threads").for_cores()), s["rust-analyzer"].numThreads, "other defaults kept")
      -- the shared default table is not modified
      H.eq(base["rust-analyzer"].cargo, o.default_settings["rust-analyzer"].cargo)
      -- a member path of the workspace resolves to the same stored context
      write_text(root .. "/m/Cargo.toml", '[package]\nname = "m"\n')
      H.eq(false, o.settings(root .. "/m", o.default_settings)["rust-analyzer"].cargo.allFeatures)
    end)

    it("rustaceanvim server.settings tolerates a missing root", function()
      local o = plugin_opts("rustaceanvim").server
      local ok, s = pcall(o.settings, nil, o.default_settings)
      H.ok(ok, tostring(s))
      H.eq(o.default_settings["rust-analyzer"].cargo, s["rust-analyzer"].cargo)
    end)

    it("bacon_ls before_init rebuilds init options and settings from bacon_args(ctx)", function()
      local def = plugin_opts("nvim-lspconfig").servers.bacon_ls
      local root = crate('[package]\nname = "p"\n[features]\nssr = []\n') -- declares what is stored below
      notes()
      local default_args = { "--workspace", "--all-features", "--no-deps", "--keep-going" }
      H.eq(default_args, def.init_options.cargo.extraArgs, "precondition: defaults")

      rc.apply(root, { all = false, no_default = false, features = { "ssr" }, target = "t" })
      local params, config = {}, { root_dir = root, settings = { keep = 1 } }
      local settings_ref = config.settings
      def.before_init(params, config)
      local want = { "--workspace", "--features", "ssr", "--target", "t", "--no-deps", "--keep-going" }
      H.eq(want, params.initializationOptions.cargo.extraArgs)
      H.eq(want, config.settings.bacon_ls.cargo.extraArgs)
      H.ok(config.settings == settings_ref, "settings patched in place")
      H.eq(1, config.settings.keep)
      H.eq("clippy", params.initializationOptions.cargo.command, "other options kept")
      H.eq(true, params.initializationOptions.cargo.updateOnInsert)

      -- after a reset: rebuilt from the defaults, no stale --features
      rc.apply(root, nil)
      local params2, config2 = {}, { root_dir = root }
      def.before_init(params2, config2)
      H.eq(default_args, params2.initializationOptions.cargo.extraArgs)
      H.eq(default_args, config2.settings.bacon_ls.cargo.extraArgs)
      -- the shared defaults never got the context's args
      H.eq(default_args, def.init_options.cargo.extraArgs)
      H.eq(default_args, def.settings.bacon_ls.cargo.extraArgs)
    end)

    it("bacon_ls root_dir is the workspace root, from a member; no root for non-crates", function()
      local def = plugin_opts("nvim-lspconfig").servers.bacon_ls
      local ws = H.fixture("workspace")
      local b = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_buf_set_name(b, ws .. "/app/src/main.rs")
      vim.bo[b].buftype = "" -- a real file buffer (a scratch one gets no client)
      local got
      def.root_dir(b, function(r)
        got = r
      end)
      -- asynchronous (cargo locate-project off the main loop)
      vim.wait(10000, function()
        return got ~= nil
      end, 20)
      H.eq(ws, got)
      local b2 = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_buf_set_name(b2, H.tmpdir() .. "/solo.rs")
      vim.bo[b2].buftype = ""
      got = nil
      def.root_dir(b2, function(r)
        got = r
      end)
      vim.wait(300)
      H.is_nil(got)
    end)
  end)
end)

-- ---------------------------------------------------------------------------
-- Live: real rust-analyzer (+ bacon-ls when Mason's attaches). A fresh copy of
-- the workspace fixture and fresh clients per test (about 10 s each).

describe("rust_context with live servers", function()
  local session

  --- Open the workspace fixture's core crate (its lib.rs holds the
  --- compile_error!), wait for rust-analyzer, and for bacon_ls when installed.
  local function live(opts)
    H.need_rust()
    stop_all_clients() -- a client of a previous test still shutting down must not be picked up
    local ws = H.fixture("workspace")
    vim.cmd.cd(vim.fn.fnameescape(ws))
    local buf = H.open(ws .. "/core/src/lib.rs")
    local ra = H.wait_lsp("rust-analyzer", buf)
    local bacon
    if vim.fn.executable("bacon-ls") == 1 then
      bacon = H.wait_lsp("bacon_ls", buf)
    end
    session = { root = ws, buf = buf, ra = ra, bacon = bacon }
    return session
  end

  local function conflict(buf, source)
    for _, d in ipairs(vim.diagnostic.get(buf)) do
      if d.source == source and d.message:find("mutually exclusive", 1, true) then
        return true
      end
    end
    return false
  end

  local function bacon_args()
    local c = vim.lsp.get_clients({ name = "bacon_ls" })[1]
    return c and c.settings and c.settings.bacon_ls and c.settings.bacon_ls.cargo.extraArgs
  end

  local function ra_cargo()
    return session.ra.settings["rust-analyzer"].cargo
  end

  --- What the servers and the editor hold, for a wait that timed out (printed with the failure).
  local function server_state()
    local out = { "server state:" }
    local function add(label, v)
      out[#out + 1] = ("  %s: %s"):format(label, (vim.inspect(v, { newline = " ", indent = "" })))
    end
    add("root", session.root)
    add(
      "diagnostics",
      vim.tbl_map(function(d)
        return { d.source, d.message:sub(1, 80) }
      end, vim.diagnostic.get(session.buf))
    )
    for _, c in ipairs(vim.lsp.get_clients()) do
      add(
        "client " .. c.name .. " " .. c.id,
        { root = c.root_dir, folders = c.workspace_folders, attached = c.attached_buffers[session.buf] }
      )
    end
    local ra = session.ra
    if ra and not ra:is_stopped() then
      add("ra cargo settings", ra.settings["rust-analyzer"].cargo)
      local doc = { uri = vim.uri_from_bufnr(session.buf) }
      local status = ra:request_sync("rust-analyzer/analyzerStatus", { textDocument = doc }, 20000, session.buf)
      -- workspaces, crates and their enabled cfgs; the dump of the whole configuration that follows is left out
      out[#out + 1] = "  analyzerStatus:\n" .. tostring(status and status.result):gsub("Configuration:.*", "")
      add(
        "fresh textDocument/diagnostic",
        ra:request_sync(
          "textDocument/diagnostic",
          { textDocument = doc, identifier = "rust-analyzer" },
          20000,
          session.buf
        )
      )
    end
    return table.concat(out, "\n")
  end

  --- H.wait_for that fails with the server state: a diagnostic that never arrives says nothing by itself.
  local function await(pred, ms, msg)
    local ok, err = pcall(H.wait_for, pred, ms, msg)
    if not ok then
      local got, state_text = pcall(server_state)
      error(tostring(err) .. "\n" .. tostring(state_text) .. (got and "" or " (no server state)"), 0)
    end
    return err
  end

  before_each(function()
    vim.fn.delete(state_file)
  end)
  after_each(function()
    session = nil
    reset_world()
  end)

  it("apply updates the matching rust-analyzer clients, reloads, restarts bacon_ls and notifies", function()
    local s = live()
    -- a second rust-analyzer client rooted at another workspace must stay untouched
    -- (started by hand: rustaceanvim would attach the existing client to it instead)
    local basic = H.fixture("basic")
    local sbuf = vim.api.nvim_create_buf(false, true)
    local other_id = vim.lsp.start({
      name = "rust-analyzer",
      cmd = { "rust-analyzer" },
      root_dir = basic,
      settings = { ["rust-analyzer"] = { cargo = {} } },
    }, {
      bufnr = sbuf,
      reuse_client = function()
        return false
      end,
    })
    local other = H.ok(vim.lsp.get_client_by_id(other_id), "second rust-analyzer client")
    H.ok(other.id ~= s.ra.id)
    s.ra.settings["rust-analyzer"].cargo.target = "stale-target" -- must be cleared by a nil target

    local cap = notes()
    local log = record_cmd()
    local ctx = { all = false, no_default = true, features = { "csr" } }
    rc.apply(s.root, ctx)

    local cargo = s.ra.settings["rust-analyzer"].cargo
    H.eq(false, cargo.allFeatures)
    H.eq(true, cargo.noDefaultFeatures)
    H.eq({ "csr" }, cargo.features)
    H.is_nil(cargo.target, "nil target clears the previous one")
    H.eq(true, cargo.targetDir, "unrelated cargo settings survive")
    H.is_nil(other.settings["rust-analyzer"].cargo.allFeatures, "other workspace's client untouched")
    H.eq({ [rc.canon(s.root)] = ctx }, state()) -- (stored under one spelling per directory on Windows)
    H.eq("Rust context: " .. rc.describe(ctx), cap.list[#cap.list].msg)
    H.wait_for(function()
      return vim.tbl_contains(log, "RustLsp reloadWorkspace")
    end, 5000, "RustLsp reloadWorkspace")
    if s.bacon then
      H.wait_for(function()
        return vim.tbl_contains(log, "lsp restart bacon_ls")
      end, 5000, "lsp restart bacon_ls")
      local fresh = H.wait_for(function()
        local c = vim.lsp.get_clients({ name = "bacon_ls" })[1]
        return c and c.id ~= s.bacon.id and c
      end, 30000, "a new bacon_ls client")
      H.eq(rc.bacon_args(ctx), fresh.settings.bacon_ls.cargo.extraArgs)
    end
  end)

  it("default context reports compile_error! from rust-analyzer and bacon-ls", function()
    local s = live()
    await(function()
      return conflict(s.buf, "rust-analyzer")
    end, 150000, "rust-analyzer's compile_error diagnostic") -- the first load on a hosted macOS runner took over 60 s
    if s.bacon then
      await(function()
        return conflict(s.buf, "bacon-ls")
      end, 60000, "bacon-ls's compile_error diagnostic")
    end
  end)

  it("selecting only ssr removes the error in both tiers, reset brings it back", function()
    local s = live()
    await(function()
      return conflict(s.buf, "rust-analyzer") and (not s.bacon or conflict(s.buf, "bacon-ls"))
    end, 150000, "the compile_error in both tiers before the change") -- as long as the first live test: the first load on a hosted macOS runner is slow
    notes()

    rc.apply(s.root, { all = false, no_default = false, features = { "ssr" } })
    await(function()
      return not conflict(s.buf, "rust-analyzer")
    end, 60000, "rust-analyzer's error to disappear with only ssr")
    if s.bacon then
      await(function()
        return vim.deep_equal(bacon_args(), { "--workspace", "--features", "ssr", "--no-deps", "--keep-going" })
      end, 30000, "bacon_ls restarted with '--workspace --features ssr --no-deps'")
      await(function()
        return not conflict(s.buf, "bacon-ls")
      end, 60000, "bacon-ls's error to disappear with only ssr")
    end

    rc.apply(s.root, nil)
    await(function()
      return conflict(s.buf, "rust-analyzer")
    end, 60000, "rust-analyzer's error to come back after reset")
    if s.bacon then
      await(function()
        return vim.deep_equal(bacon_args(), { "--workspace", "--all-features", "--no-deps", "--keep-going" })
      end, 30000, "bacon_ls restarted without the stale --features args")
      await(function()
        return conflict(s.buf, "bacon-ls")
      end, 60000, "bacon-ls's error to come back after reset")
    end
  end)

  -- rustaceanvim attaches every further workspace's buffers to the ONE running
  -- rust-analyzer client (an added workspace folder) whose config.root_dir stays
  -- the first workspace's: apply(second_root, ctx) must still reach it.

  it("a stored csr choice is applied on a fresh server start", function()
    H.need_rust()
    local ws = H.fixture("workspace")
    notes()
    rc.apply(ws, { all = false, no_default = false, features = { "csr" } })
    vim.cmd.cd(vim.fn.fnameescape(ws))
    local buf = H.open(ws .. "/core/src/lib.rs")
    local ra = H.wait_lsp("rust-analyzer", buf)
    local cargo = ra.settings["rust-analyzer"].cargo
    H.eq(false, cargo.allFeatures)
    H.eq({ "csr" }, cargo.features)
    H.eq(false, cargo.noDefaultFeatures)
    if vim.fn.executable("bacon-ls") == 1 then
      local bacon = H.wait_lsp("bacon_ls", buf)
      H.eq({ "--workspace", "--features", "csr", "--no-deps", "--keep-going" }, bacon.settings.bacon_ls.cargo.extraArgs)
    end
  end)

  it("choosing wasm32-unknown-unknown sets cargo.target live and in the state file; reset clears both", function()
    local wasm = "wasm32-unknown-unknown"
    H.need_rust()
    if vim.fn.executable("rustup") ~= 1 then
      H.skip_file("rustup not found")
    end
    local out = vim.system({ "rustup", "target", "list", "--installed" }, { text = true }):wait(10000)
    if not (out.stdout or ""):find(wasm, 1, true) then
      H.skip_file(wasm .. " is not installed (rustup target add " .. wasm .. ")")
    end
    local s = live()
    notes()
    local picker = stub_picker()
    local select = stub_select()
    vim.api.nvim_set_current_buf(s.buf)
    rc.pick()
    picker.opts.confirm(fake_picker(picker, { "* all features" }))
    H.wait_for(function()
      return select.call
    end, 10000, "the target step")
    H.has(select.call.items, wasm)
    H.eq("(host default)", select.call.items[1])
    select.call.cb(wasm)
    H.eq(wasm, ra_cargo().target)
    H.eq(true, ra_cargo().allFeatures)
    H.eq(wasm, state()[s.root].target)
    if s.bacon then
      H.wait_for(function()
        return vim.deep_equal(
          bacon_args(),
          { "--workspace", "--all-features", "--target", wasm, "--no-deps", "--keep-going" }
        )
      end, 30000, "bacon_ls restarted with --target " .. wasm)
    end

    vim.api.nvim_set_current_buf(s.buf)
    vim.cmd("RustContext reset")
    H.is_nil(ra_cargo().target)
    H.is_nil(state()[s.root])
    if s.bacon then
      H.wait_for(function()
        return vim.deep_equal(bacon_args(), { "--workspace", "--all-features", "--no-deps", "--keep-going" })
      end, 30000, "bacon_ls restarted without --target")
    end
  end)
end)
