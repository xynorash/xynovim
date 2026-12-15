-- Startup, options, lazy.nvim setup, lockfile, extras and the small plugin
-- spec files (news, scrolling, telescope, ghost text, gitsigns, codelens,
-- harpoon, navigation) plus the clipboard glue (plugins/xyno-clipboard.lua).
--
-- Facts about a FRESH startup (what is loaded, which messages appeared) come
-- from child nvim processes (`child()`), because the runner's own editor is
-- changed by the earlier tests. Everything else runs in the runner's nvim.
local H = require("xynotest.helpers")

local repo = H.repo
local Config = require("lazy.core.config")

-- ------------------------------------------------------------------ helpers

local function read(path)
  local f = assert(io.open(path, "r"))
  local s = f:read("*a")
  f:close()
  return s
end

local function write(path, s)
  local f = assert(io.open(path, "wb"))
  f:write(s)
  f:close()
end

local function json(path)
  return vim.json.decode(read(path))
end

--- Set of the keys of a list.
local function set(list)
  local s = {}
  for _, v in ipairs(list) do
    s[v] = true
  end
  return s
end

--- Run a headless child nvim with the full config. `body` is Lua run after
--- VimEnter (+ a short wait for the config's own scheduled work); it returns a
--- table that is printed as JSON between markers. opts: env, clear_env, args,
--- cmd (executable), timeout (ms). Returns decoded result, raw vim.system result, wall ms.
local function child(body, opts)
  opts = opts or {}
  local dir = H.tmpdir()
  local script = dir .. "/child.lua"
  write(
    script,
    ([[
vim.api.nvim_create_autocmd("VimEnter", { once = true, callback = function()
  vim.defer_fn(function()
    local ok, res = xpcall(function() %s end, debug.traceback)
    io.stdout:write("\nXYNO_JSON " .. vim.json.encode({ ok = ok, res = res }) .. "\n")
    vim.cmd("qa!")
  end, 300)
end })
]]):format(body)
  )
  local cmd = { opts.cmd or vim.fn.exepath("nvim"), "--headless" }
  vim.list_extend(cmd, opts.args or {})
  vim.list_extend(cmd, { "-S", script })
  local t0 = vim.uv.hrtime()
  local r =
    vim.system(cmd, { text = true, env = opts.env, clear_env = opts.clear_env, cwd = dir }):wait(opts.timeout or 60000)
  local ms = (vim.uv.hrtime() - t0) / 1e6
  local line = ((r.stdout or "") .. (r.stderr or "")):match("XYNO_JSON (%b{})")
  if not line then
    error(("child nvim printed no result (exit %s)\nstdout: %s\nstderr: %s"):format(r.code, r.stdout, r.stderr), 2)
  end
  local out = vim.json.decode(line)
  if not out.ok then
    error("child script failed: " .. tostring(out.res), 2)
  end
  return out.res, r, ms
end

local MESSAGES = [[
  return {
    messages = vim.api.nvim_exec2("messages", { output = true }).output,
    errmsg = vim.v.errmsg,
  }
]]

local function xdg_env()
  local env = {}
  for _, k in ipairs({ "HOME", "XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_STATE_HOME", "XDG_CACHE_HOME", "TMPDIR" }) do
    env[k] = vim.env[k]
  end
  env.XDG_DATA_HOME = env.XDG_DATA_HOME or vim.fs.dirname(vim.fn.stdpath("data"))
  if H.is_win then -- a child with a cleared environment cannot start a program without these
    for _, k in ipairs({ "SystemRoot", "PATHEXT", "COMSPEC", "USERPROFILE", "LOCALAPPDATA", "APPDATA", "TEMP", "TMP" }) do
      env[k] = vim.env[k]
    end
  end
  return env
end

--- What the child's vim.g.clipboard must be in a tmux session: xyno-clipboard installs its provider on every
--- platform there (the session may be watched from another machine; on macOS and Windows a local session keeps
--- Neovim's own pbcopy / win32yank, the plugin's remote_spec). Needs the lock at that plugin version.
local function tmux_provider()
  return "XynoClipboard"
end

-- Facts of one fresh startup, computed once.
local probe_cache
local function probe()
  if not probe_cache then
    probe_cache = child([[
      local function map(lhs)
        local m = vim.fn.maparg(lhs, "n", false, true)
        if vim.tbl_isempty(m) then return vim.NIL end
        return { desc = m.desc, rhs = m.rhs, buffer = m.buffer }
      end
      local s = require("lazy").stats()
      return {
        messages = vim.api.nvim_exec2("messages", { output = true }).output,
        errmsg = vim.v.errmsg,
        notifs = #require("lazy.core.config").spec.notifs,
        count = s.count, loaded = s.loaded,
        leader = vim.g.mapleader,
        manage = package.loaded["lazy.manage"] ~= nil,
        checker = package.loaded["lazy.manage.checker"] ~= nil,
        telescope = package.loaded["telescope"] ~= nil,
        harpoon = package.loaded["harpoon"] ~= nil,
        harpoon_plugin_loaded = require("lazy.core.config").plugins.harpoon._.loaded ~= nil,
        telescope_plugin_loaded = require("lazy.core.config").plugins["telescope.nvim"]._.loaded ~= nil,
        maps = {
          H = map("<Space>H"), ce = map("<C-e>"), m1 = map("<M-1>"), m2 = map("<M-2>"),
          m3 = map("<M-3>"), m4 = map("<M-4>"), a = map("<Space>a"),
          cI = map("<Space>cI"), cO = map("<Space>cO"), cj = map("<Space>cj"),
        },
        loaded_vars = {
          gzip = vim.g.loaded_gzip, tarPlugin = vim.g.loaded_tarPlugin, tohtml = vim.g.loaded_2html_plugin,
          tutor = vim.g.loaded_tutor_mode_plugin, zipPlugin = vim.g.loaded_zipPlugin,
          matchparen = vim.g.loaded_matchparen, netrwPlugin = vim.g.loaded_netrwPlugin,
        },
        groups = (function()
          local g = {}
          for _, n in ipairs({ "gzip", "tar", "zip", "matchparen" }) do
            g[n] = pcall(vim.api.nvim_get_autocmds, { group = n })
          end
          return g
        end)(),
        cmds = {
          DoMatchParen = vim.fn.exists(":DoMatchParen") == 2,
          Explore = vim.fn.exists(":Explore") == 2,
          Tutor = vim.fn.exists(":Tutor") == 2,
          TOhtml = vim.fn.exists(":TOhtml") == 2,
        },
      }
    ]])
  end
  return probe_cache
end

-- ------------------------------------------------------------ 1 - 4 startup

describe("init.lua", function()
  it("only requires config.lazy", function()
    local code = {}
    for line in read(repo .. "/init.lua"):gmatch("[^\n]+") do
      if not line:match("^%s*%-%-") and line:match("%S") then
        code[#code + 1] = vim.trim(line)
      end
    end
    H.eq({ 'require("config.lazy")' }, code)
  end)
end)

describe("fresh headless startup", function()
  it("prints no messages, leaves v:errmsg empty and has no lazy spec notifications", function()
    local p = probe()
    H.eq("", vim.trim(p.messages))
    H.eq("", p.errmsg)
    H.eq(0, p.notifs)
    -- the runner's own editor agrees
    H.eq({}, Config.spec.notifs)
  end)

  it("is well under 3000 ms (--startuptime and wall clock)", function()
    local log = H.tmpdir() .. "/startup.log"
    local _, _, ms = child("return {}", { args = { "--startuptime", log } })
    local last = vim.trim(read(log)):match("([^\n]+)$")
    local stamp = tonumber(last:match("^%s*(%d+%.%d+)"))
    H.ok(stamp, "no timestamp in the last startuptime line: " .. last)
    H.match(last, "NVIM STARTED", true)
    -- the child also waits 300 ms in its script before quitting
    H.ok(stamp < 3000, ("--startuptime reports %.1f ms"):format(stamp))
    H.ok(ms < 6000, ("child wall clock %.0f ms (includes 300 ms wait and nvim exit)"):format(ms))
  end)

  it("loads only a handful of plugins at startup", function()
    local p = probe()
    -- README: "~5 of 80 plugins loaded". DISCREPANCY recorded: lazy.stats().count is
    -- the number of plugins in the spec (61 on this machine, equal to the
    -- lockfile), not 80 as the README says.
    H.ok(p.loaded >= 1 and p.loaded <= 20, "loaded " .. p.loaded)
    H.ok(p.loaded < p.count / 2, ("loaded %d of %d"):format(p.loaded, p.count))
  end)

  it("has more than 50 plugins and <Space> as the leader", function()
    local p = probe()
    H.ok(p.count > 50, "count " .. p.count)
    H.eq(" ", p.leader)
    H.eq(" ", vim.g.mapleader)
  end)
end)

describe("headless messages and noice", function()
  -- Without a UI, one message that reaches the end of the screen line sets Neovim's hit-return flag and nothing
  -- clears it; once noice turns ext_messages on, the next message waits for a key that nobody can press. It hung
  -- theme-island_spec on the Linux runner when the xyno-clipboard "no clipboard tool" notice (one long line) came
  -- before noice had loaded.
  it("a long message printed before noice loads does not block the next message", function()
    local res = child(
      [[
      local function long() vim.api.nvim_echo({ { string.rep("x", 200) } }, true, {}) end
      long()
      -- noice attaches in a callback it schedules from setup(): this one is queued first and runs in between
      vim.schedule(long)
      require("lazy").load({ plugins = { "noice.nvim" } })
      vim.wait(500)
      print("the message after noice")
      return { noice = package.loaded["noice.ui"] ~= nil, mode = vim.api.nvim_get_mode().mode }
    ]],
      { timeout = 20000 }
    )
    H.eq(true, res.noice, "noice is loaded, so ext_messages is on")
    H.eq("n", res.mode)
  end)
end)

-- ------------------------------------------------------------- 5 - 9 lazy.lua

describe("PATH", function()
  -- Hermetic: the cargo bin directory is made in a temp dir (as $CARGO_HOME, and as ~/.cargo under a fake $HOME), so
  -- the spec runs on a machine without ~/.cargo/bin as well and never looks at the real one.
  local function path_of(env)
    return child("return { path = vim.env.PATH }", { env = env }).path
  end
  local sep = H.is_win and ";" or ":"
  --- `got` is `before` with `added` behind it. On Windows Neovim itself puts its own directory in between.
  local function appended(before, added, got)
    got = got:gsub("\\", "/")
    before, added = before:gsub("\\", "/"), added:gsub("\\", "/")
    if not H.is_win then
      H.eq(before .. sep .. added, got)
      return
    end
    local parts = vim.split(got, sep, { plain = true })
    H.eq(before, got:sub(1, #before))
    H.eq(added:lower(), parts[#parts]:lower())
  end

  it("$CARGO_HOME/bin is appended when a non-login start lacks it, and not added twice", function()
    local cargo_bin = vim.fs.normalize(vim.uv.fs_realpath(H.tmpdir())) .. "/cargo-home/bin"
    vim.fn.mkdir(cargo_bin, "p")
    local env = xdg_env()
    env.CARGO_HOME = vim.fs.dirname(cargo_bin)
    local start = H.is_win and vim.env.SystemRoot .. "\\System32" .. sep .. vim.env.SystemRoot or "/usr/bin:/bin"
    env.PATH = start
    appended(start, cargo_bin, path_of(env))
    local rest = H.is_win and vim.env.SystemRoot or "/usr/bin"
    env.PATH = cargo_bin .. sep .. rest
    local n = 0
    for _, d in ipairs(vim.split(path_of(env):gsub("\\", "/"), sep, { plain = true })) do
      n = n + (d == cargo_bin and 1 or 0)
    end
    H.eq(1, n, "not added twice")
  end)

  it("~/.cargo/bin is appended when $CARGO_HOME is unset", function()
    local home = vim.fs.normalize(vim.uv.fs_realpath(H.tmpdir()))
    vim.fn.mkdir(home .. "/.cargo/bin", "p")
    local env = xdg_env()
    env.HOME = home
    env.USERPROFILE = H.is_win and home or nil -- where Windows looks for "~"
    env.CARGO_HOME = "" -- empty counts as unset (lua/config/options.lua)
    local start = H.is_win and vim.env.SystemRoot .. "\\System32" .. sep .. vim.env.SystemRoot or "/usr/bin:/bin"
    env.PATH = start
    appended(start, home .. "/.cargo/bin", path_of(env))
  end)
end)

describe("config/lazy.lua", function()
  it(
    "clones lazy.nvim with --filter=blob:none --branch=stable when missing; a failing clone prints the reason and exits 1",
    function()
      -- Hermetic: an empty data dir in a temp dir and a stub `git` first on PATH that records its arguments and fails,
      -- so nothing is cloned and the shared data dir is not touched.
      local dir = vim.uv.fs_realpath(H.tmpdir())
      vim.fn.mkdir(dir .. "/bin", "p")
      vim.fn.mkdir(dir .. "/data", "p")
      local rec = dir .. "/git-args"
      H.fake_program(
        dir .. "/bin",
        "git",
        'printf "%s\\n" "$@" > "' .. rec .. "\"\necho 'fatal: stub git refuses'\nexit 128",
        ([[
let args: Vec<String> = std::env::args().skip(1).collect();
std::fs::write(%q, args.join("\n") + "\n").unwrap();
println!("fatal: stub git refuses");
std::process::exit(128);]]):format(rec)
      )
      local env = xdg_env()
      env.XDG_DATA_HOME = dir .. "/data"
      env.PATH = dir .. "/bin" .. (H.is_win and ";" or ":") .. vim.env.PATH
      local r = vim
        .system({ vim.fn.exepath("nvim"), "--headless", "+qa" }, { text = true, env = env, cwd = dir })
        :wait(60000)
      H.eq(1, r.code, "exit status of a failed bootstrap: " .. (r.stderr or ""))
      local out = (r.stdout or "") .. (r.stderr or "")
      H.match(out, "Failed to clone lazy.nvim", true)
      H.match(out, "fatal: stub git refuses", true)
      -- (stdpath("data") ends in nvim-data on Windows, and the path may come with either slash)
      local got = vim.fn.readfile(rec)
      got[#got] = vim.fs.normalize(got[#got])
      H.eq({
        "clone",
        "--filter=blob:none",
        "--branch=stable",
        "https://github.com/folke/lazy.nvim.git",
        vim.fs.normalize(dir .. (H.is_win and "/data/nvim-data/lazy/lazy.nvim" or "/data/nvim/lazy/lazy.nvim")),
      }, got)
    end
  )

  it("bootstrap code targets stdpath('data')/lazy/lazy.nvim with a blobless stable clone", function()
    -- static check of the part that cannot run here
    local src = read(repo .. "/lua/config/lazy.lua")
    H.match(src, 'vim.fn.stdpath("data") .. "/lazy/lazy.nvim"', true)
    H.match(src, '"clone", "--filter=blob:none", "--branch=stable"', true)
    H.match(src, "Failed to clone lazy.nvim", true)
    H.match(src, "os.exit(1)", true)
    -- and the running instance really has lazy.nvim there on the rtp
    H.has(
      vim.tbl_map(vim.fs.normalize, vim.opt.rtp:get()),
      vim.fs.normalize(vim.fn.stdpath("data") .. "/lazy/lazy.nvim")
    )
  end)

  it("uses LazyVim + import lazyvim.plugins and import plugins as the spec", function()
    H.eq({
      { "LazyVim/LazyVim", import = "lazyvim.plugins" },
      { import = "plugins" },
    }, Config.options.spec)
  end)

  it("defaults: lazy = false, version = false", function()
    H.eq(false, Config.options.defaults.lazy)
    H.eq(false, Config.options.defaults.version)
  end)

  it("install.colorscheme = island-dark, tokyonight, habamax", function()
    -- lazy.nvim itself appends "habamax" to the configured list
    local cs = Config.options.install.colorscheme
    H.eq({ "island-dark", "tokyonight", "habamax" }, { cs[1], cs[2], cs[3] })
  end)

  it("rocks are disabled and :checkhealth lazy has no luarocks error", function()
    H.eq(false, Config.options.rocks.enabled)
    local r = child([[
      vim.cmd("checkhealth lazy")
      -- Neovim 0.13 fills the report asynchronously: wait for the finished buffer
      local done = vim.wait(30000, function() return vim.bo.filetype == "checkhealth" end, 50)
      return { done = done, lines = vim.api.nvim_buf_get_lines(0, 0, -1, false) }
    ]])
    H.ok(r.done, "the :checkhealth lazy report finished")
    local text = table.concat(r.lines, "\n")
    H.match(text, "lazy", true)
    for _, l in ipairs(r.lines) do
      if l:find("ERROR", 1, true) then
        H.no_match(l:lower(), "luarocks", true, "luarocks reported as an error")
        H.no_match(l:lower(), "hererocks", true, "hererocks reported as an error")
      end
    end
  end)

  it("the update checker is off and never started at startup", function()
    H.eq(false, Config.options.checker.enabled)
    H.eq(false, Config.options.checker.notify)
    H.eq(false, probe().checker, "lazy.manage.checker is loaded")
  end)

  -- The brief (and the README) say package.loaded["lazy.manage"] is nil at
  -- startup. It is not: lazy.view.commands (required unconditionally by
  -- lazy.core.config.setup) indexes a lazy_require proxy of lazy.manage, so
  -- lazy.nvim itself loads it whatever `checker` says. Not a config bug; the
  -- observable effect of checker.enabled=false is that lazy.manage.checker
  -- stays unloaded (test above).
  it("lazy.manage is loaded by lazy.nvim's own command setup, not by the checker", function()
    H.eq(true, probe().manage)
  end)

  it("an unwritable XDG_CACHE_HOME turns lazy's module cache off instead of aborting init.lua (E739)", function()
    local env = xdg_env()
    -- a directory below a plain file cannot be made on any platform (/proc exists on Linux only)
    local blocker = H.tmpdir() .. "/file"
    write(blocker, "")
    env.XDG_CACHE_HOME = blocker .. "/cache"
    local r = child(
      [[
      return {
        cache = require("lazy.core.config").options.performance.cache.enabled,
        lazyvim = package.loaded["lazyvim.config"] ~= nil,
        messages = vim.api.nvim_exec2("messages", { output = true }).output,
      }
    ]],
      { env = env }
    )
    H.eq(false, r.cache)
    H.eq(true, r.lazyvim, "LazyVim was set up")
    H.no_match(r.messages, "E739", true)
  end)

  it("with a writable cache dir the module cache stays on", function()
    H.eq(true, Config.options.performance.cache.enabled)
  end)

  it("disables exactly gzip, tarPlugin, tohtml, tutor, zipPlugin of the rtp plugins", function()
    local disabled = Config.options.performance.rtp.disabled_plugins
    table.sort(disabled)
    H.eq({ "gzip", "tarPlugin", "tohtml", "tutor", "zipPlugin" }, disabled)
    local s = set(disabled)
    for _, keep in ipairs({ "matchit", "matchparen", "netrwPlugin" }) do
      H.not_ok(s[keep], keep .. " must stay enabled")
    end
  end)

  it("the disabled runtime plugins did not run; matchparen and netrw did", function()
    local p = probe()
    -- (the brief expected g:loaded_gzip etc. to be SET; it is the other way
    -- round: lazy removes the plugin from the runtime path, so its script never
    -- runs and never sets its own g:loaded_ guard)
    H.is_nil(p.loaded_vars.gzip)
    H.is_nil(p.loaded_vars.tarPlugin)
    H.is_nil(p.loaded_vars.zipPlugin)
    for _, g in ipairs({ "gzip", "tar", "zip" }) do
      H.not_ok(p.groups[g], "augroup " .. g .. " exists: the plugin ran")
    end
    H.not_ok(p.cmds.TOhtml, ":TOhtml must not exist")
    H.not_ok(p.cmds.Tutor, ":Tutor must not exist")
    -- the not-disabled plugins were sourced (they define their own commands);
    -- note matchparen.vim itself sets g:loaded_matchparen = 1, so "unset" is
    -- not what an enabled matchparen looks like
    H.ok(p.cmds.DoMatchParen, ":DoMatchParen missing: matchparen was disabled")
    H.eq(1, p.loaded_vars.matchparen)
    H.ok(p.groups.matchparen, "matchparen augroup missing")
    H.ok(p.cmds.Explore, ":Explore missing: netrw was disabled")
    H.ok(p.loaded_vars.netrwPlugin, "g:loaded_netrwPlugin unset: netrw did not run")
  end)
end)

-- ------------------------------------------------------------ 10 - 13 options

describe("Neovim 0.13 deprecations", function()
  it("lua/ and plugin/ call no vim.uri_* helper directly (renamed to vim.uri.* in 0.13)", function()
    local bad = {}
    for _, dir in ipairs({ "lua", "plugin" }) do
      for _, f in ipairs((vim.fn.globpath(H.repo .. "/" .. dir, "**/*.lua", false, true))) do
        local n = 0
        for _, l in ipairs(vim.fn.readfile(f)) do
          n = n + 1
          if l:find("vim%.uri_[a-z_]+%(") then
            bad[#bad + 1] = ("%s:%d %s"):format(f:sub(#H.repo + 2), n, vim.trim(l))
          end
        end
      end
    end
    H.eq({}, bad)
  end)
end)

describe("config/options.lua (field-test fixes)", function()
  it("hides nextest's progress bar (neotest's pty output) and keeps the navic breadcrumb", function()
    H.eq("1", vim.env.NEXTEST_HIDE_PROGRESS_BAR)
    H.eq(false, vim.g.trouble_lualine)
  end)

  it("the lualine config has navic's breadcrumb and no Trouble symbols component", function()
    H.very_lazy()
    local c = require("lualine").get_config().sections.lualine_c
    local has_navic, has_trouble = false, false
    for _, item in ipairs(c) do
      if type(item) == "table" and item[1] == "navic" then
        has_navic = true
      end
      if type(item) == "table" and type(item[1]) == "function" then
        has_trouble = has_trouble or (item.cond ~= nil and tostring(item.cond):find("trouble", 1, true) ~= nil)
      end
    end
    H.ok(has_navic, "navic component in lualine_c: " .. vim.inspect(c))
    H.not_ok(has_trouble)
  end)

  it("diagnostics update while typing (update_in_insert)", function()
    H.very_lazy()
    require("lazy").load({ plugins = { "nvim-lspconfig" } })
    H.eq(true, vim.diagnostic.config().update_in_insert)
  end)
end)

describe("config/options.lua", function()
  it("global relativenumber off, line numbers module wired, autoformat off, rounded borders, pumblend 0", function()
    -- relative numbers are set per code window by config/line_numbers.lua (tests/line-numbers_spec.lua)
    H.eq(false, vim.go.relativenumber)
    H.eq(require("config.line_numbers").STATUSCOLUMN, vim.go.statuscolumn)
    H.eq(2, vim.fn.exists(":XynoLineNumbers"))
    H.eq(false, vim.g.autoformat)
    H.eq("rounded", vim.o.winborder)
    H.eq(0, vim.o.pumblend)
  end)

  it("skips the python3, ruby, perl and node providers", function()
    for _, p in ipairs({ "python3", "ruby", "perl", "node" }) do
      H.eq(0, vim.g["loaded_" .. p .. "_provider"], p)
    end
  end)

  it("selects bacon-ls for Rust diagnostics, and the rust extra turns rust-analyzer's checkOnSave off", function()
    H.eq("bacon-ls", vim.g.lazyvim_rust_diagnostics)
    -- observable effect: the lang.rust extra reads the variable
    local src = read(Config.plugins.LazyVim.dir .. "/lua/lazyvim/plugins/extras/lang/rust.lua")
    H.match(src, "lazyvim_rust_diagnostics", true)
    local plugin = Config.plugins.rustaceanvim
    H.ok(plugin, "rustaceanvim is not in the spec")
    local opts = require("lazy.core.plugin").values(plugin, "opts", false)
    local ra = vim.tbl_get(opts, "server", "default_settings", "rust-analyzer") or {}
    -- rustaceanvim.lua sets its own server settings through opts; the extra
    -- computes checkOnSave when bacon-ls is selected
    local cfg = vim.g.rustaceanvim
    if type(cfg) == "function" then
      cfg = cfg()
    end
    local settings = vim.tbl_get(cfg or {}, "server", "default_settings", "rust-analyzer") or ra
    H.ok(settings and next(settings), "no rust-analyzer default_settings visible")
    H.eq(false, settings.checkOnSave)
  end)

  it("sets up every config module: augroups and user commands exist", function()
    for _, g in ipairs({
      "xyno_history",
      "xyno_guard",
      "xyno_rust_lsp_status",
      "xyno_rust_restart",
      "xynovim_ux",
    }) do
      local ok, acs = pcall(vim.api.nvim_get_autocmds, { group = g })
      H.ok(ok and #acs > 0, "augroup " .. g .. " missing or empty")
    end
    local cmds = vim.api.nvim_get_commands({})
    for _, c in ipairs({
      "RustContext",
      "RustTargets",
      "RustTools",
      "ActJob",
      "RustNew",
      "RustRoutes",
      "RustRestart",
      "LocalHistory",
      "LocalHistoryPrune",
      "LocalHistoryRestore",
      "ColorblindDiagnostics",
    }) do
      H.ok(cmds[c], "user command :" .. c .. " missing")
    end
  end)

  it(
    "xyno-rust.nvim is installed and loaded at startup, its keys stay in keymaps.lua, no local copy is left",
    function()
      local plugin = require("lazy.core.config").plugins["xyno-rust.nvim"]
      H.ok(plugin and plugin._.installed, "xyno-rust.nvim is not installed")
      H.eq("xynorash/xyno-rust.nvim", plugin[1])
      H.ok(plugin._.loaded, "xyno-rust.nvim is lazy: the supervision autocmds must exist from startup")
      -- setup() ran with keymaps = false: its own FileType keymap group does not exist
      H.ok(#vim.api.nvim_get_autocmds({ group = "xyno_rust_restart" }) > 0, "setup() did not run")
      local ok = pcall(vim.api.nvim_get_autocmds, { group = "xyno_rust_keymaps" })
      H.not_ok(ok, "keymaps = false, so xyno_rust_keymaps must not exist")
      for _, m in ipairs({
        "fsutil",
        "rust_context",
        "code_actions",
        "crate_meta",
        "lsp_status",
        "rust_restart",
        "rust_tasks",
        "rust_routes",
        "rust_nav",
      }) do
        H.eq(0, vim.fn.filereadable(H.repo .. "/lua/config/" .. m .. ".lua"), "lua/config/" .. m .. ".lua is back")
        H.ok(pcall(require, "xyno_rust." .. m), "xyno_rust." .. m .. " does not load")
      end
    end
  )
end)

describe("after/ftplugin/http.lua", function()
  it("conceallevel is 0 in an http buffer (JSON quotes stay visible), LazyVim's 2 elsewhere", function()
    local other = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_set_current_buf(other)
    vim.bo[other].filetype = "lua"
    H.eq(2, vim.wo.conceallevel)
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_set_current_buf(buf)
    vim.bo[buf].filetype = "http"
    H.eq(0, vim.wo.conceallevel)
  end)
end)

describe("config/autocmds.lua", function()
  it("is comments only and defines no autocmds", function()
    local path = repo .. "/lua/config/autocmds.lua"
    for l in read(path):gmatch("[^\n]+") do
      H.ok(not l:match("%S") or l:match("^%s*%-%-"), "non-comment line: " .. l)
    end
    local before = #vim.api.nvim_get_autocmds({})
    local groups_before = vim.api.nvim_exec2("augroup", { output = true }).output
    dofile(path)
    H.eq(before, #vim.api.nvim_get_autocmds({}))
    H.eq(groups_before, vim.api.nvim_exec2("augroup", { output = true }).output)
  end)
end)

-- ------------------------------------------------------- 15 - 18 json files

describe("lazyvim.json", function()
  local expected = {
    "ai.claudecode",
    "coding.mini-surround",
    "coding.neogen",
    "dap.core",
    "editor.inc-rename",
    "editor.navic",
    "editor.neo-tree",
    "editor.overseer",
    "lang.git",
    "lang.json",
    "lang.markdown",
    "lang.rust",
    "lang.toml",
    "lang.yaml",
    "test.core",
    "ui.treesitter-context",
    "util.rest",
  }
  local prefix = "lazyvim.plugins.extras."

  local function extras()
    local ok, data = pcall(json, repo .. "/lazyvim.json")
    H.ok(ok, "lazyvim.json is not valid JSON: " .. tostring(data))
    return data
  end

  it("lists exactly the 17 extras, version 8, install_version 8", function()
    local d = extras()
    H.eq(8, d.version)
    H.eq(8, d.install_version)
    local names = {}
    for _, e in ipairs(d.extras) do
      H.eq(prefix, e:sub(1, #prefix), e)
      names[#names + 1] = e:sub(#prefix + 1)
    end
    table.sort(names)
    H.eq(17, #names)
    H.eq(expected, names)
  end)

  it("matches the README 'LazyVim extras enabled' list", function()
    local line = H.docs_text():match("LazyVim extras enabled[^\n]*")
    H.ok(line, "README line not found")
    local readme = {}
    for name in line:gmatch("`([%w%.%-]+)`") do
      if name ~= "lazyvim.json" then
        readme[#readme + 1] = name
      end
    end
    table.sort(readme)
    H.eq(expected, readme)
  end)

  it("every extra module exists in the installed LazyVim and is requirable", function()
    for _, e in ipairs(extras().extras) do
      local ok, mod = pcall(require, e)
      H.ok(ok, e .. ": " .. tostring(mod))
      H.eq("table", type(mod), e)
    end
  end)
end)

describe("lazy-lock.json", function()
  local lock = json(repo .. "/lazy-lock.json")
  local names = vim.tbl_keys(lock)
  table.sort(names)

  it("is valid JSON and every entry has a branch and a 40-hex commit", function()
    -- the task brief said 63 entries; the file has 61 (= lazy.stats().count)
    H.ok(#names >= 55, "entries: " .. #names)
    for _, n in ipairs(names) do
      H.eq("string", type(lock[n].branch), n .. " branch")
      H.match(tostring(lock[n].commit), "^%x+$", false, n .. " commit")
      H.eq(40, #lock[n].commit, n .. " commit length")
    end
  end)

  it("pins kulala.nvim at v5.3.4 and keeps tokyonight and catppuccin", function()
    H.eq("6656c9d332735ca6a27725e0fb45a1715c4372d9", lock["kulala.nvim"].commit)
    H.ok(lock["tokyonight.nvim"], "tokyonight.nvim")
    H.ok(lock["catppuccin"], "catppuccin")
  end)

  it("has no Omarchy-only theme plugins", function()
    for _, n in ipairs(names) do
      local l = n:lower()
      for _, bad in ipairs({
        "monokai",
        "omarchy",
        "gruvbox",
        "rose-pine",
        "kanagawa",
        "everforest",
        "nord",
        "flexoki",
        "osaka",
        "ristretto",
        "hackerman",
        "matte",
        "ethereal",
        "vantablack",
        "white",
        "miasma",
      }) do
        H.no_match(l, bad, true, "theme plugin in lockfile: " .. n)
      end
    end
  end)

  it("has no entry that is absent from the plugin spec, and covers the whole spec", function()
    for _, n in ipairs(names) do
      H.ok(Config.plugins[n], "lockfile entry not in the spec: " .. n)
    end
    local spec = 0
    for _, p in pairs(Config.plugins) do
      if not p._.is_local and not p.dev then
        spec = spec + 1
      end
    end
    -- with XYNOVIM_DEV_PLUGINS the xyno-* plugins are local clones: still locked, not counted above
    for _, n in ipairs(names) do
      if Config.plugins[n]._.is_local then
        spec = spec + 1
      end
    end
    H.eq(spec, #names, "spec plugins vs lockfile entries")
  end)

  it("every locked plugin is installed with its git HEAD at the pinned commit", function()
    local dir = vim.fn.stdpath("data") .. "/lazy"
    local bad = {}
    for _, n in ipairs(names) do
      local plugin_dir = (Config.plugins[n] and Config.plugins[n].dir) or (dir .. "/" .. n)
      if Config.plugins[n] and Config.plugins[n]._.is_local then
        -- run with XYNOVIM_DEV_PLUGINS (docs/DEV-PLUGINS.md): a local clone is not the pinned commit by design
        plugin_dir = nil
      end
      if not plugin_dir then
        -- nothing to compare
      elseif vim.fn.isdirectory(plugin_dir) ~= 1 then
        bad[#bad + 1] = n .. ": not installed"
      else
        local r = vim.system({ "git", "-C", plugin_dir, "rev-parse", "HEAD" }, { text = true }):wait(10000)
        if vim.trim(r.stdout or "") ~= lock[n].commit then
          bad[#bad + 1] = ("%s: HEAD %s, pinned %s"):format(n, vim.trim(r.stdout or "?"), lock[n].commit)
        end
      end
    end
    -- A mismatch is drift of the local install, not of the repo: the install was made (or
    -- updated) without scripts/bootstrap.sh, e.g. a one-step `Lazy install` that leaves the
    -- plugins discovered in a later round on their newest commit, or a `:Lazy update` that
    -- was not committed. Put the plugins back on the lockfile with
    --   nvim --headless '+Lazy! restore' +qa     (offline when the commits are already fetched)
    H.eq(
      {},
      bad,
      'installed plugins are off lazy-lock.json (local drift, not a code failure; expected on an install older than the lock, e.g. before the lock moved to the merged plugin commits); put them back with: nvim --headless "+Lazy! restore" +qa'
    )
    -- kulala sits exactly on its tag
    local r = vim
      .system({ "git", "-C", dir .. "/kulala.nvim", "describe", "--tags", "--exact-match" }, { text = true })
      :wait(10000)
    H.eq("v5.3.4", vim.trim(r.stdout or ""))
  end)
end)

-- --------------------------------------------------------- 19 - 29 plugin files

local function opts_of(name)
  local plugin = H.ok(Config.plugins[name], name .. " not in the spec")
  return require("lazy.core.plugin").values(plugin, "opts", false), plugin
end

describe("plugins/disable-news-alert.lua", function()
  it("turns both LazyVim news checks off", function()
    local o = opts_of("LazyVim")
    H.eq(false, o.news.lazyvim)
    H.eq(false, o.news.neovim)
    -- the merged options LazyVim.config was set up with
    H.eq(false, require("lazyvim.config").news.lazyvim)
    H.eq(false, require("lazyvim.config").news.neovim)
  end)
end)

describe("plugins/snacks-animated-scrolling-off.lua", function()
  it("disables snacks scrolling and keeps the <leader>uS toggle", function()
    H.eq(false, opts_of("snacks.nvim").scroll.enabled)
    H.eq(false, Snacks.config.scroll.enabled)
    H.open(H.fixture("standalone.rs"))
    local m = vim.fn.maparg(" uS", "n", false, true)
    H.ok(not vim.tbl_isempty(m), "<leader>uS is not mapped")
    H.match(m.desc or "", "croll")
  end)
end)

describe("plugins/telescope.lua", function()
  it("is lazy and not loaded at startup", function()
    local _, plugin = opts_of("telescope.nvim")
    H.eq(true, plugin.lazy)
    local p = probe()
    H.eq(false, p.telescope, "package.loaded.telescope")
    H.eq(false, p.telescope_plugin_loaded, "lazy marks it loaded")
  end)
end)

describe("plugins/no-ghost-text.lua", function()
  it("sets ghost_text off for the completion menu and the cmdline in the opts", function()
    local o = opts_of("blink.cmp")
    H.eq(false, o.completion.ghost_text.enabled)
    H.eq(false, o.cmdline.completion.ghost_text.enabled)
  end)

  it("the loaded blink.cmp config has ghost text off", function()
    require("lazy").load({ plugins = { "blink.cmp" } })
    local c = require("blink.cmp.config")
    -- blink turns settings that also exist under `cmdline` into per-mode
    -- functions, so call it (we are in normal mode)
    local function val(e)
      if type(e) == "function" then
        return e()
      end
      return e
    end
    H.eq(false, val(c.completion.ghost_text.enabled))
    H.eq(false, val(c.cmdline.completion.ghost_text.enabled))
  end)
end)

describe("plugins/gitsigns.lua", function()
  it("attach_to_untracked is on, and an untracked file in a repo without commits gets signs", function()
    H.eq(true, opts_of("gitsigns.nvim").attach_to_untracked)
    local dir = H.tmpdir()
    H.git(dir, "init", "-q", "-b", "main")
    write(dir .. "/new.txt", "one\ntwo\nthree\n")
    vim.cmd.cd(vim.fn.fnameescape(dir))
    local buf = H.open(dir .. "/new.txt")
    local st = H.wait_for(function()
      local s = vim.b[buf].gitsigns_status_dict
      return s and s.head and s or nil
    end, 15000, "gitsigns to attach to the untracked file")
    H.ok(st, "no status dict")
    H.wait_for(function()
      local hunks = require("gitsigns").get_hunks(buf)
      return hunks and #hunks > 0
    end, 10000, "gitsigns hunks for the untracked file")
    local hunks = require("gitsigns").get_hunks(buf)
    H.eq("add", hunks[1].type)
    H.eq(3, hunks[1].added.count)
  end)
end)

describe("plugins/codelens.lua", function()
  it("enables LazyVim's codelens option", function()
    H.eq(true, opts_of("nvim-lspconfig").codelens.enabled)
  end)

  it("maps <leader>cc and <leader>cC buffer-locally in a buffer with a codelens-capable LSP client", function()
    local dir = H.tmpdir()
    write(dir .. "/a.txt", "hello\n")
    vim.cmd.cd(vim.fn.fnameescape(dir))
    local buf = H.open(dir .. "/a.txt")
    for _, lhs in ipairs({ " cc", " cC" }) do
      H.eq(0, vim.fn.maparg(lhs, "n", false, true).buffer or 0, lhs .. " is mapped before an LSP attaches")
    end
    -- an in-process fake server that only advertises codeLens
    local function fake(dispatchers)
      local closed = false
      return {
        request = function(method, _, callback)
          if method == "initialize" then
            callback(nil, { capabilities = { codeLensProvider = { resolveProvider = false } } })
          elseif method == "textDocument/codeLens" then
            callback(nil, {})
          else
            callback(nil, vim.NIL)
          end
          return true, 1
        end,
        notify = function()
          return true
        end,
        is_closing = function()
          return closed
        end,
        terminate = function()
          closed = true
        end,
      }
    end
    local id = vim.lsp.start({ name = "xyno-fake-codelens", cmd = fake, root_dir = dir }, { bufnr = buf })
    H.ok(id, "fake LSP client did not start")
    H.wait_for(function()
      return #H.clients(buf, "xyno-fake-codelens") > 0
    end, 10000, "fake client attach")
    local cc = H.wait_for(function()
      local m = vim.fn.maparg(" cc", "n", false, true)
      return m.buffer == 1 and m or nil
    end, 5000, "<leader>cc buffer-local mapping")
    local cC = vim.fn.maparg(" cC", "n", false, true)
    H.eq(1, cC.buffer, "<leader>cC buffer-local")
    H.match(cc.desc, "Run Codelens", true)
    H.match(cC.desc, "Refresh & Display Codelens", true)
    -- the deprecation shim (LazyVim still calls vim.lsp.codelens.refresh): neither the key nor a direct call
    -- reaches vim.deprecate
    local deprecated = {}
    local orig = vim.deprecate
    vim.deprecate = function(...)
      deprecated[#deprecated + 1] = { ... }
    end
    local ok, err = pcall(function()
      vim.lsp.codelens.refresh({ bufnr = buf })
      if cC.callback then
        cC.callback()
      end
    end)
    vim.deprecate = orig
    H.ok(ok, tostring(err))
    H.eq({}, deprecated, "vim.deprecate calls from codelens.refresh")
    for _, c in ipairs(H.clients(buf, "xyno-fake-codelens")) do
      c:stop(true)
    end
  end)

  it("vim.lsp.codelens is not loaded before the first file (the shim lives in nvim-lspconfig's opts)", function()
    -- a start-up cost of 2 to 3 ms when lazy.lua touched it (docs/bench/final-2026-11d.md)
    local res =
      child([[ return { loaded = package.loaded["vim.lsp.codelens"] ~= nil } ]], { env = xdg_env(), clear_env = true })
    H.eq(false, res.loaded, "vim.lsp.codelens loaded at start")
  end)
end)

describe("plugins/harpoon.lua", function()
  it("uses branch harpoon2", function()
    H.eq("harpoon2", Config.plugins.harpoon.branch)
  end)

  it("registers its lazy keys globally while harpoon is not loaded at startup", function()
    local p = probe()
    H.eq(false, p.harpoon, "package.loaded.harpoon")
    H.eq(false, p.harpoon_plugin_loaded, "harpoon plugin marked loaded")
    local want = {
      H = "Harpoon: Add file",
      ce = "Harpoon: Quick menu",
      m1 = "Harpoon: Jump to file 1",
      m2 = "Harpoon: Jump to file 2",
      m3 = "Harpoon: Jump to file 3",
      m4 = "Harpoon: Jump to file 4",
    }
    for k, desc in pairs(want) do
      local m = p.maps[k]
      H.ok(m ~= vim.NIL and m, "no global mapping for " .. k)
      H.eq(desc, m.desc, k)
      H.not_ok(m.buffer and m.buffer ~= 0, k .. " must be global")
    end
  end)

  it("<C-e> opens the quick menu with a rounded border (harpoon hardcodes 'single')", function()
    require("lazy").load({ plugins = { "harpoon" } })
    local harpoon = require("harpoon")
    local seen
    local orig = harpoon.ui.toggle_quick_menu
    harpoon.ui.toggle_quick_menu = function(_, _, o)
      seen = o
    end
    local def
    for _, k in ipairs(Config.plugins.harpoon.keys or {}) do
      if k[1] == "<C-e>" then
        def = k
      end
    end
    H.ok(def, "<C-e> not in harpoon's keys")
    local ok, err = pcall(def[2])
    harpoon.ui.toggle_quick_menu = orig
    H.ok(ok, err)
    H.eq({ border = "rounded" }, seen)
  end)

  it("does not claim <leader>a, which is the claudecode +ai group", function()
    for _, k in ipairs(Config.plugins.harpoon.keys or {}) do
      H.not_ok(k[1] == "<leader>a", "harpoon key on <leader>a")
    end
    local p = probe()
    if p.maps.a ~= vim.NIL then
      H.no_match(p.maps.a.desc or "", "arpoon")
    end
    -- the extra's empty "+ai" key stub is switched off (it shadowed which-key's trigger): the
    -- spec entry is the `false` one
    local found
    for _, k in ipairs(Config.plugins["claudecode.nvim"].keys or {}) do
      if k[1] == "<leader>a" then
        found = k
      end
    end
    H.ok(found, "claudecode has no <leader>a entry")
    H.eq(false, found[2], "disabled")
  end)
end)

describe("plugins/navigation.lua", function()
  it("satellite.nvim: VeryLazy, current_only off, winblend 60 and the excluded filetypes", function()
    local o, plugin = opts_of("satellite.nvim")
    H.eq({ "VeryLazy" }, type(plugin.event) == "table" and plugin.event or { plugin.event })
    H.eq(false, o.current_only)
    H.eq(60, o.winblend)
    H.eq({ "neo-tree", "snacks_dashboard", "snacks_picker_list", "help", "lazy", "mason" }, o.excluded_filetypes)
  end)

  it("trouble: <leader>cI and <leader>cO toggle the call hierarchy trees", function()
    local p = probe()
    local want = {
      cI = { "<leader>cI", "Incoming calls (tree)", "Trouble lsp_incoming_calls toggle focus=true" },
      cO = { "<leader>cO", "Outgoing calls (tree)", "Trouble lsp_outgoing_calls toggle focus=true" },
    }
    local keys = Config.plugins["trouble.nvim"].keys
    for k, w in pairs(want) do
      -- the lazy key is mapped globally (trouble stays unloaded until used) ...
      local m = p.maps[k]
      H.ok(m ~= vim.NIL and m, "no global mapping for " .. k)
      H.eq(w[2], m.desc, k)
      -- ... and its definition runs the Trouble command
      local def
      for _, key in ipairs(keys) do
        if key[1] == w[1] then
          def = key
        end
      end
      H.ok(def, w[1] .. " not in trouble's keys")
      H.match(def[2], w[3], true, k)
    end
  end)

  local custom = {
    S = { { "Some%b()", "^Some%(().*()%)$" }, "Some(", ")" },
    O = { { "Ok%b()", "^Ok%(().*()%)$" }, "Ok(", ")" },
    N = { { "Box::new%b()", "^Box::new%(().*()%)$" }, "Box::new(", ")" },
    D = { { "dbg!%b()", "^dbg!%(().*()%)$" }, "dbg!(", ")" },
    U = { { "unsafe%s*%b{}", "^unsafe%s*{ ?().-() ?}$" }, "unsafe { ", " }" },
  }

  it("mini.surround: custom surroundings S, O, N, D, U with the documented patterns", function()
    local o = opts_of("mini.surround")
    local keys = vim.tbl_keys(o.custom_surroundings)
    table.sort(keys)
    H.eq({ "D", "N", "O", "S", "U" }, keys)
    require("lazy").load({ plugins = { "mini.surround" } })
    local cs = MiniSurround.config.custom_surroundings
    for k, want in pairs(custom) do
      H.eq(want[1], cs[k].input, k .. " input")
      H.eq({ left = want[2], right = want[3] }, cs[k].output, k .. " output")
    end
  end)

  it("mini.surround: gsa, gsr and gsd work with the Rust surroundings", function()
    local buf = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_set_current_buf(buf)
    local function line()
      return vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1]
    end
    local function reset(text)
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, { text })
      vim.api.nvim_win_set_cursor(0, { 1, 1 })
    end
    reset("word")
    H.feed("gsaiwS")
    H.eq("Some(word)", line())
    vim.api.nvim_win_set_cursor(0, { 1, 6 })
    H.feed("gsrSO")
    H.eq("Ok(word)", line())
    vim.api.nvim_win_set_cursor(0, { 1, 4 })
    H.feed("gsdO")
    H.eq("word", line())
    for key, want in pairs({ N = "Box::new(word)", D = "dbg!(word)", U = "unsafe { word }" }) do
      reset("word")
      H.feed("gsaiw" .. key)
      H.eq(want, line(), "gsaiw" .. key)
    end
    vim.cmd("silent! bwipeout! " .. buf)
  end)

  it("mini.surround: S, O, N, D, U delete the RIGHT wrapper when the content has its own brackets", function()
    require("lazy").load({ plugins = { "mini.surround" } })
    local buf = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_set_current_buf(buf)
    local function try(text, col, keys)
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, { text })
      vim.api.nvim_win_set_cursor(0, { 1, col })
      H.feed(keys)
      return vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1]
    end
    H.eq("x = vec![f(1), g(2)]", try("x = Ok(vec![f(1), g(2)])", 8, "gsdO"))
    H.eq("x = f(a(1), b)", try("x = Some(f(a(1), b))", 12, "gsdS"))
    H.eq("x = f(a(1), b)", try("x = Box::new(f(a(1), b))", 16, "gsdN"))
    H.eq("x = f(g(1))", try("x = dbg!(f(g(1)))", 12, "gsdD"))
    H.eq("let y = if a { 1 } else { 2 };", try("let y = unsafe { if a { 1 } else { 2 } };", 20, "gsdU"))
    -- replace and the simple case still work
    H.eq("x = Some(f(a(1), b))", try("x = Ok(f(a(1), b))", 8, "gsrOS"))
    vim.cmd("silent! bwipeout! " .. buf)
  end)

  it("treesj: default keymaps off, max_join_length 160, <leader>cj runs TSJToggle", function()
    local o = opts_of("treesj")
    H.eq(false, o.use_default_keymaps)
    H.eq(160, o.max_join_length)
    local m = probe().maps.cj
    H.ok(m ~= vim.NIL and m, "no global mapping for <leader>cj")
    H.eq("Split/join (treesitter)", m.desc)
    local def
    for _, key in ipairs(Config.plugins.treesj.keys) do
      if key[1] == "<leader>cj" then
        def = key
      end
    end
    H.ok(def, "<leader>cj not in treesj's keys")
    H.match(def[2], "TSJToggle", true)
  end)
end)

-- --------------------------------------------------------- clipboard (xyno-clipboard.nvim)

-- The provider logic is specified in the plugin repository (11 specs there, which include the 8
-- cases of the old config/remote_clipboard.lua describe); here: what xynovim promises on top.
describe("clipboard through xyno-clipboard.nvim (plugins/xyno-clipboard.lua)", function()
  it("is a non-lazy plugin of the config, with no :XynoClipboardStatus (xynovim never had it)", function()
    local plugin = Config.plugins["xyno-clipboard.nvim"]
    H.ok(plugin, "plugin spec xyno-clipboard.nvim")
    H.eq("xynorash/xyno-clipboard.nvim", plugin[1])
    H.ok(plugin._.loaded, "loaded at startup")
    H.is_nil(vim.api.nvim_get_commands({}).XynoClipboardStatus)
  end)

  it("installs the provider at startup in a tmux session", function()
    local env = xdg_env()
    env.PATH = vim.env.PATH
    env.TMUX = "/tmp/fake-tmux,1,0"
    local res = child([[ return { clip = vim.g.clipboard and vim.g.clipboard.name } ]], { env = env, clear_env = true })
    H.eq(tmux_provider(), res.clip)
  end)

  it("vim.g.xynovim_remote_clipboard_osc52 = false still suppresses the OSC52 emit at run time", function()
    -- on every platform: macOS and Windows install the provider too in a remote session (the plugin's
    -- remote_spec), so the switch has an emit to suppress there as well
    local saved = {
      g = vim.g.clipboard,
      flag = vim.g.xynovim_remote_clipboard_osc52,
      new = vim.g.xyno_clipboard_osc52,
      TMUX = vim.env.TMUX,
      WAYLAND_DISPLAY = vim.env.WAYLAND_DISPLAY,
      osc52 = package.loaded["vim.ui.clipboard.osc52"],
    }
    local emitted = 0
    package.loaded["vim.ui.clipboard.osc52"] = {
      copy = function()
        return function()
          emitted = emitted + 1
        end
      end,
      paste = function() end,
    }
    vim.env.TMUX = "/tmp/fake-tmux,1,0"
    vim.env.WAYLAND_DISPLAY = nil
    vim.g.xynovim_remote_clipboard_osc52 = nil
    vim.g.xyno_clipboard_osc52 = nil
    local plugin = Config.plugins["xyno-clipboard.nvim"]
    local ok, err = pcall(function()
      plugin.config(plugin, {})
      H.eq("XynoClipboard", vim.g.clipboard.name)
      vim.g.clipboard.copy["+"]({ "a" })
      H.eq(1, emitted, "emitted by default")
      vim.g.xynovim_remote_clipboard_osc52 = false
      vim.g.clipboard.copy["+"]({ "b" })
      vim.g.clipboard.copy["*"]({ "c" })
      H.eq(1, emitted, "the old switch suppresses it for + and *")
      H.is_nil(vim.g.xyno_clipboard_osc52, "the plugin's own switch is left as it was")
      vim.g.xynovim_remote_clipboard_osc52 = nil
      vim.g.clipboard.copy["+"]({ "d" })
      H.eq(2, emitted, "emitting again once the switch is gone")
    end)
    vim.g.clipboard, vim.g.xynovim_remote_clipboard_osc52, vim.g.xyno_clipboard_osc52 = saved.g, saved.flag, saved.new
    vim.env.TMUX, vim.env.WAYLAND_DISPLAY = saved.TMUX, saved.WAYLAND_DISPLAY
    package.loaded["vim.ui.clipboard.osc52"] = saved.osc52
    assert(ok, err)
  end)
end)

-- ------------------------------------------------- 34 clean starts, odd envs

describe("clean startup in unusual environments", function()
  local function check(res)
    H.eq("", vim.trim(res.messages))
    H.eq("", res.errmsg)
  end

  it("with TMUX set", function()
    local env = xdg_env()
    env.PATH = vim.env.PATH
    env.TMUX = "/tmp/fake-tmux,1,0"
    local res = child(
      [[ return { messages = vim.api.nvim_exec2("messages", { output = true }).output, errmsg = vim.v.errmsg,
        clip = vim.g.clipboard and vim.g.clipboard.name } ]],
      { env = env, clear_env = true }
    )
    check(res)
    H.eq(tmux_provider(), res.clip)
  end)

  it("with an empty environment (only HOME and the XDG dirs)", function()
    local res = child(MESSAGES, { env = xdg_env(), clear_env = true })
    check(res)
  end)

  it("with a PATH holding only nvim, git and timeout, and no WAYLAND_DISPLAY", function()
    local bin = H.tmpdir()
    local env = xdg_env()
    local nvim
    if H.is_win then
      -- no symlinks without privileges, and the DLLs sit next to the programs: their own directories
      env.PATH = vim.fs.dirname(vim.fn.exepath("nvim")) .. ";" .. vim.fs.dirname(vim.fn.exepath("git"))
      nvim = vim.fn.exepath("nvim")
    else
      -- (a stock macOS has no `timeout`; nothing here needs it)
      for _, tool in ipairs(H.os == "linux" and { "nvim", "git", "timeout" } or { "nvim", "git" }) do
        local exe = vim.fn.exepath(tool)
        H.ok(exe ~= "", tool .. " not on PATH")
        vim.uv.fs_symlink(exe, bin .. "/" .. tool)
      end
      env.PATH = bin
      nvim = bin .. "/nvim"
    end
    env.TMUX = "/tmp/fake-tmux,1,0"
    local res = child(
      [[ return { messages = vim.api.nvim_exec2("messages", { output = true }).output, errmsg = vim.v.errmsg,
        clip = vim.g.clipboard and vim.g.clipboard.name } ]],
      { env = env, clear_env = true, cmd = nvim }
    )
    check(res)
    H.eq(tmux_provider(), res.clip)
  end)
end)
