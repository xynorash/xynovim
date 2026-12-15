-- :XynoSettings, one screen for every user option of xynovim: current value, one line of help, change it in
-- place; the choice is kept across restarts (also on the dashboard and <leader>uo).
--
--   <CR> / <Space> / l  next value (numbers, strings and tables are typed in)
--   h / <BS>            previous value          d  back to the default (or your config's value)
--   j / k               next / previous option  q / <Esc>  close
--
-- Choices are stored in stdpath("state")/xynovim/settings.json and applied by config/options.lua before the
-- modules read their `vim.g.xynovim_*`; a saved choice wins over a value set earlier in your config until `d`
-- removes it. Line numbers keep their own store (config/line_numbers.lua), which this screen drives.
-- Every `vim.g.xynovim_*` that the config or the README names needs an entry here: tests/settings_spec.lua.
local M = {}

local api = vim.api

--- `vim.g.xynovim_<name>` flags the config sets for itself: not options.
M.INTERNAL = { "codelens_shimmed", "very_lazy_done" }

local function g(name)
  return vim.g["xynovim_" .. name]
end

local function set_g(name, value)
  vim.g["xynovim_" .. name] = value
end

local function ui()
  return require("config.ui")
end

local function reload_colorscheme()
  if vim.g.colors_name then
    pcall(vim.cmd.colorscheme, vim.g.colors_name)
  end
end

--- Run a command of the config silently (the screen shows the new value itself).
local function quietly(cmd)
  local notify = vim.notify
  vim.notify = function(msg, level, opts)
    if level and level >= vim.log.levels.WARN then
      return notify(msg, level, opts)
    end
  end
  local ok, err = pcall(vim.cmd, cmd)
  vim.notify = notify
  if not ok then
    notify("settings: " .. tostring(err), vim.log.levels.ERROR)
  end
end

--- Tell running rust-analyzers the hint kinds again, and switch the renderer of buffers that show hints.
local function apply_hints()
  ui().apply_hints()
end

local function apply_hint_style(style)
  local eol = require("config.eolhints")
  for _, b in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_is_loaded(b) and vim.bo[b].filetype == "rust" and ui().hints_enabled(b) then
      if style == "eol" then
        eol.enable(b)
      else
        eol.disable(b)
        vim.lsp.inlay_hint.enable(true, { bufnr = b })
      end
    end
  end
end

-- ------------------------------------------------------------------------------------------- entries

local function bool(o)
  o.kind, o.values = "bool", { true, false }
  return o
end

local function enum(o)
  o.kind = "enum"
  return o
end

--- A boolean that is on unless the variable is `false`.
local function on_unless_false(o)
  o.default = true
  o.read = function(v)
    return v ~= false
  end
  return bool(o)
end

--- A boolean that is off unless the variable is `true`.
local function off_unless_true(o)
  o.default = false
  o.read = function(v)
    return v == true
  end
  return bool(o)
end

local function choice(o)
  o.read = function(v)
    return vim.tbl_contains(o.values, v) and v or o.default
  end
  return enum(o)
end

local function number(o)
  o.kind = "number"
  o.read = function(v)
    return tonumber(v) or o.default
  end
  return o
end

local function hint_kind(key, label, help, default)
  return bool({
    id = "hints." .. key,
    var = "hints",
    key = key,
    label = label,
    help = help,
    default = default,
    read = function(v)
      if v == nil then
        return default
      end
      return v == true
    end,
    apply = apply_hints,
  })
end

local MB = 1024 * 1024

local SECTIONS = {
  {
    "Appearance",
    {
      {
        id = "theme",
        kind = "enum",
        values = { "island-dark", "island-light" },
        default = "island-dark",
        label = "Theme",
        help = "Island Dark, or its light variant (:colorscheme).",
        get = function()
          return vim.g.colors_name or "island-dark"
        end,
        apply = function(v)
          vim.cmd.colorscheme(v)
        end,
      },
      choice({
        id = "contrast",
        var = "contrast",
        values = { "normal", "high" },
        default = "normal",
        label = "Contrast",
        help = "high lifts muted text to 7:1 (:IslandContrast).",
        apply = reload_colorscheme,
      }),
      {
        id = "transparent",
        var = "transparent",
        kind = "bool",
        values = { true, false },
        -- the light variant has dark text on its own background: transparent only when asked for
        default = function()
          return vim.g.colors_name ~= "island-light"
        end,
        label = "Transparent background",
        help = "Let the terminal show through the editor (<leader>uO).",
        read = function(v)
          return v ~= false
        end,
        get = function()
          if vim.g.colors_name == "island-light" then
            return g("transparent") == true
          end
          return g("transparent") ~= false
        end,
        apply = reload_colorscheme,
      },
      off_unless_true({
        id = "colorblind",
        var = "colorblind",
        label = "Colour-blind diagnostics",
        help = "Okabe-Ito diagnostic colours (:ColorblindDiagnostics).",
        get = function()
          return require("config.ux").colorblind_enabled()
        end,
        apply = function(v)
          require("config.ux").colorblind(v)
        end,
      }),
      choice({
        id = "icons",
        var = "icons",
        values = { "auto", "nerd", "ascii" },
        default = "auto",
        label = "Icons",
        help = "ascii needs no Nerd Font (:XynoIcons).",
        env = "XYNOVIM_ICONS",
        apply = function(v)
          quietly("XynoIcons " .. v)
        end,
      }),
      off_unless_true({
        id = "winbar",
        var = "winbar",
        label = "Winbar breadcrumbs",
        help = "File and symbol path above each window (:XynoWinbar).",
        apply = function()
          require("config.ui_chrome").apply_winbar()
        end,
      }),
      {
        id = "rainbow",
        var = "rainbow",
        key = "enabled",
        kind = "bool",
        values = { true, false },
        default = true,
        label = "Rainbow brackets",
        help = "Colour brackets by depth; details in :XynoRainbow.",
        read = function(v)
          return v ~= false
        end,
        get = function()
          if g("rainbow") == false then
            return false
          end
          local r = package.loaded["config.rainbow"]
          if r and r._state.ready then
            return r.opts().enabled == true
          end
          local t = g("rainbow")
          return not (type(t) == "table" and t.enabled == false)
        end,
        apply = function(v)
          local r = require("config.rainbow")
          if r._state.ready then
            r.set("enabled", v)
          end
        end,
      },
      {
        id = "line_numbers",
        var = "line_numbers",
        kind = "enum",
        values = { "both", "hybrid", "relative", "absolute", "interval", "off" },
        default = "both",
        label = "Line numbers",
        help = "Gutter numbers in code windows (:XynoLineNumbers).",
        get = function()
          return require("config.line_numbers").mode()
        end,
        -- its own store, shared with :XynoLineNumbers and <leader>uL
        store = {
          saved = function()
            return require("config.line_numbers")._state.saved
          end,
          set = function(v)
            require("config.line_numbers").set(v)
          end,
          reset = function()
            require("config.line_numbers").reset()
          end,
        },
      },
      choice({
        id = "code_lens",
        var = "code_lens",
        values = { "gutter", "full", "off" },
        default = "gutter",
        label = "Run / debug lenses",
        help = "Gutter icons, full-line lenses too, or none (:XynoCodeLens).",
        apply = function(v)
          quietly("XynoCodeLens " .. v)
        end,
      }),
    },
  },
  {
    "Rust hints and diagnostics",
    {
      hint_kind("types", "Type hints", "Inlay hints for inferred types (:Hints types).", true),
      hint_kind("params", "Parameter hints", "Inlay hints naming call arguments (:Hints params).", true),
      hint_kind("lifetimes", "Lifetime hints", "Inlay hints for elided lifetimes (:Hints lifetimes).", false),
      choice({
        id = "hints_style",
        var = "hints_style",
        values = { "inline", "eol" },
        default = "inline",
        label = "Hint position",
        help = "eol draws hints at the line end, code never moves (:Hints eol).",
        apply = apply_hint_style,
      }),
      choice({
        id = "hints_params",
        var = "hints_params",
        values = { "smart", "all" },
        default = "smart",
        label = "Parameter hint filter",
        help = 'smart hides hints an argument already says (user.id, "name").',
        apply = apply_hints,
      }),
      choice({
        id = "diagnostics",
        var = "diagnostics",
        values = { "cursor", "all", "off" },
        default = "cursor",
        label = "Inline diagnostics",
        help = "Full text on the cursor line, everywhere, or none.",
        apply = function()
          vim.diagnostic.show()
        end,
      }),
      number({
        id = "clippy_debounce_ms",
        var = "clippy_debounce_ms",
        default = 500,
        min = 50,
        max = 60000,
        label = "Clippy delay (ms)",
        help = "Pause after the last edit before clippy runs.",
        restart = true,
      }),
    },
  },
  {
    "Editing",
    {
      {
        id = "autoformat",
        kind = "bool",
        values = { true, false },
        default = false,
        label = "Format on save",
        help = "LazyVim's format on save (<leader>uf).",
        get = function()
          return vim.g.autoformat == true
        end,
        apply = function(v)
          vim.g.autoformat = v
        end,
      },
      off_unless_true({
        id = "organize_on_save",
        var = "organize_on_save",
        label = "Organize imports on save",
        help = "Merge, sort and drop unused imports after :w in Rust files.",
      }),
      choice({
        id = "auto_import",
        var = "auto_import",
        values = { "ask", "single", "off" },
        default = "ask",
        label = "Auto-import",
        help = "When exactly one import fits: ask, apply it, or do nothing.",
      }),
      on_unless_false({
        id = "crate_check",
        var = "crate_check",
        label = "Unknown-crate hint",
        help = "Flag `use` of a crate that is not a dependency.",
        apply = function(v)
          vim.g.xyno_crate_check = v
        end,
      }),
      {
        id = "largefile",
        var = "largefile",
        kind = "bool",
        values = { true, false },
        default = true,
        label = "Large-file mode",
        help = "Shed costly features in huge files (:LargeFile).",
        read = function(v)
          return v ~= false
        end,
        -- "on" keeps the limits your config set
        write = function(v, configured)
          if v == false then
            return false
          end
          if type(configured) == "table" then
            return configured
          end
          return nil
        end,
      },
      number({
        id = "narrow_columns",
        var = "narrow_columns",
        default = 120,
        min = 0,
        max = 1000,
        label = "Narrow layout below",
        help = "Columns under which test and debug panels stack or float.",
      }),
      on_unless_false({
        id = "remote_clipboard_osc52",
        var = "remote_clipboard_osc52",
        label = "Remote clipboard",
        help = "Send yanks to your local terminal (OSC 52) over SSH and tmux.",
      }),
    },
  },
  {
    "Debugger",
    {
      choice({
        id = "dap_scopes",
        var = "dap_scopes",
        values = { "locals", "all" },
        default = "locals",
        label = "Variable scopes",
        help = "Show only locals, or every scope the adapter reports.",
      }),
      off_unless_true({
        id = "dap_full_types",
        var = "dap_full_types",
        label = "Full type names",
        help = "Keep alloc::vec::Vec<..> instead of Vec<..> in variables.",
      }),
    },
  },
  {
    "Safety and agent",
    {
      on_unless_false({
        id = "workspace_trust",
        var = "workspace_trust",
        label = "Workspace trust",
        help = "Run a project's code only after you trust it (:RustTrust).",
        danger = false,
        danger_text = "Every Rust project you open would run its build scripts and proc macros at once.",
        restart = true,
      }),
      on_unless_false({
        id = "99_sandbox",
        var = "99_sandbox",
        label = "Sandbox the AI agent",
        help = "Run the 99 agent inside bubblewrap (Linux).",
        danger = false,
        danger_text = "The agent would run with your full privileges.",
        write = function(v)
          if v == false then
            return false
          end
          return nil
        end,
      }),
      off_unless_true({
        id = "99_allow_unsandboxed",
        var = "99_allow_unsandboxed",
        label = "Agent without a sandbox",
        help = "Where no sandbox exists, run the agent anyway (warns).",
        danger = true,
        danger_text = "Where no sandbox exists the agent would run with your full privileges.",
      }),
      number({
        id = "99_checkpoint_timeout_ms",
        var = "99_checkpoint_timeout_ms",
        default = 120000,
        min = 1000,
        max = 3600000,
        label = "Agent snapshot timeout",
        help = "Milliseconds to wait for the pre-request history snapshot.",
      }),
      number({
        id = "trust_poll_ms",
        var = "trust_poll_ms",
        default = 1000,
        min = 100,
        max = 3600000,
        label = "Trust check (agent, ms)",
        help = "Pause between trust checks while an agent edits your tree.",
      }),
      on_unless_false({
        id = "claude_config",
        var = "claude_config",
        label = "Share claude config",
        help = "The sandboxed claude reads your settings, without secrets.",
        restart = true,
      }),
      {
        id = "session_agent",
        var = "session_agent",
        kind = "string",
        default = "claude",
        label = "Session agent",
        help = "The agent a new session runs (:AgentSessions).",
        read = function(v)
          return type(v) == "string" and v ~= "" and v or "claude"
        end,
        write = function(v)
          return v ~= "" and v or nil
        end,
      },
      {
        id = "agents",
        var = "agents",
        kind = "table",
        default = {},
        label = "Other agents",
        help = 'JSON: {"codex": {"cmd": ["codex"]}}.',
        read = function(v)
          return type(v) == "table" and v or {}
        end,
        write = function(v)
          return next(v) ~= nil and v or nil
        end,
      },
      {
        id = "session_worktrees",
        var = "session_worktrees",
        kind = "string",
        default = "",
        label = "Session worktrees",
        help = "Folder for worktree sessions (empty: in the data dir).",
        read = function(v)
          return type(v) == "string" and v or ""
        end,
        write = function(v)
          return v ~= "" and v or nil
        end,
      },
    },
  },
  {
    "History, projects and startup",
    {
      on_unless_false({
        id = "ts_defer",
        var = "ts_defer",
        label = "Start after first paint",
        help = "Highlighting and the file's plugins start after the first screen.",
        restart = true,
      }),
      on_unless_false({
        id = "ts_prewarm",
        var = "ts_prewarm",
        label = "Warm up Rust queries",
        help = "No file named: compile the Rust queries and load LSP while idle.",
        restart = true,
      }),
      number({
        id = "lochist_max_bytes",
        var = "lochist_max_bytes",
        default = 10 * MB,
        min = 0,
        label = "History: largest file",
        help = "Bytes; bigger files are not snapshotted (0 = no limit).",
      }),
      number({
        id = "lochist_max_total_bytes",
        var = "lochist_max_total_bytes",
        default = 200 * MB,
        min = 0,
        label = "History: snapshot budget",
        help = "Bytes per snapshot (0 = no limit).",
      }),
      {
        id = "projects_dir",
        var = "projects_dir",
        kind = "string",
        default = "",
        label = "New project folder",
        help = "Offered by the new-project prompts (empty: ~/projects or cwd).",
        read = function(v)
          return type(v) == "string" and v or ""
        end,
        write = function(v)
          return v ~= "" and v or nil
        end,
        restart = true,
      },
      {
        id = "egui_template",
        var = "egui_template",
        kind = "table",
        default = {},
        label = "egui template",
        help = 'JSON: {"repo": "owner/name", "ref": "...", "base_url": "..."}.',
        read = function(v)
          return type(v) == "table" and v or {}
        end,
        write = function(v)
          return next(v) ~= nil and v or nil
        end,
        restart = true,
      },
      off_unless_true({
        id = "egui_build_after_new",
        var = "egui_build_after_new",
        label = "Build new egui project",
        help = "Start cargo build right after :EguiNew.",
        restart = true,
      }),
      on_unless_false({
        id = "blink_download",
        var = "blink_download",
        label = "Fuzzy matcher download",
        help = "Fetch blink.cmp's native matcher (off: the Lua one).",
        restart = true,
      }),
    },
  },
}

local ENTRIES, BY_ID = {}, {}
for _, s in ipairs(SECTIONS) do
  for _, e in ipairs(s[2]) do
    e.section = s[1]
    ENTRIES[#ENTRIES + 1] = e
    BY_ID[e.id] = e
  end
end

function M.entries()
  return ENTRIES
end

function M.entry(id)
  return BY_ID[id]
end

-- ------------------------------------------------------------------------------------------- values

local configured = {} -- id -> the variable's value before a saved choice was applied
local captured = false
local changed = {} -- id -> true: changed here in this session
local warned = {}

local function warn(msg)
  if not warned[msg] then
    warned[msg] = true
    vim.schedule(function()
      vim.notify("settings: " .. msg, vim.log.levels.WARN)
    end)
  end
end

--- Whether `v` is a value `e` can hold.
local function valid(e, v)
  if e.kind == "bool" then
    return type(v) == "boolean"
  elseif e.kind == "enum" then
    return vim.tbl_contains(e.values, v)
  elseif e.kind == "number" then
    return type(v) == "number" and v == math.floor(v) and v >= (e.min or 0) and v <= (e.max or (2 ^ 53))
  elseif e.kind == "string" then
    return type(v) == "string"
  end
  return type(v) == "table"
end

function M.file()
  return vim.fs.joinpath(vim.fn.stdpath("state"), "xynovim", "settings.json")
end

--- The saved choices: id -> value. A broken file or value is reported and ignored.
function M.saved()
  local f = io.open(M.file(), "r")
  if not f then
    return {}
  end
  local text = f:read("*a")
  f:close()
  local ok, data = pcall(vim.json.decode, text)
  if not ok or type(data) ~= "table" then
    warn(M.file() .. " is not valid JSON: saved settings are ignored")
    return {}
  end
  local out = {}
  for id, v in pairs(data) do
    local e = BY_ID[id]
    if e and not e.store and valid(e, v) then
      out[id] = v
    elseif e then
      warn(("%s: ignored the saved value of %s"):format(M.file(), id))
    end
  end
  return out
end

--- Atomic: a crash while writing keeps the previous file.
local function write_saved(data)
  local path = M.file()
  local ok, err = pcall(function()
    vim.fn.mkdir(vim.fs.dirname(path), "p")
    local tmp = path .. ".tmp" .. vim.uv.os_getpid()
    local f = assert(io.open(tmp, "w"))
    f:write(next(data) and vim.json.encode(data) or "{}")
    assert(f:close())
    assert(vim.uv.fs_rename(tmp, path))
  end)
  if not ok then
    vim.notify("settings: cannot save " .. path .. ": " .. tostring(err), vim.log.levels.ERROR)
  end
  return ok
end

--- The variable's content: the whole variable, or one key of its table.
local function raw(e)
  local v = g(e.var)
  if e.key then
    if type(v) ~= "table" then
      return v -- `false` switches the whole feature off
    end
    return v[e.key]
  end
  return v
end

--- Put the UI value `value` (nil: what the config had) into the variable.
local function write_var(e, value)
  if not e.var or e.store then
    return
  end
  local before = configured[e.id]
  if e.key then
    local t = g(e.var)
    t = type(t) == "table" and vim.deepcopy(t) or {}
    if value == nil then
      t[e.key] = before
      if before == nil and next(t) == nil then
        set_g(e.var, nil)
        return
      end
    else
      t[e.key] = value
    end
    set_g(e.var, t)
    return
  end
  if value == nil then
    set_g(e.var, before)
  elseif e.write then
    set_g(e.var, e.write(value, before))
  else
    set_g(e.var, value)
  end
end

--- Called by config/options.lua: remember what the config set, then apply the saved choices.
function M.apply_saved()
  if not captured then
    captured = true
    for _, e in ipairs(ENTRIES) do
      if e.var and not e.store then
        local v = raw(e)
        configured[e.id] = type(v) == "table" and vim.deepcopy(v) or v
      elseif e.id == "autoformat" then
        configured[e.id] = vim.g.autoformat
      end
    end
  end
  local saved = M.saved()
  for id, v in pairs(saved) do
    local e = BY_ID[id]
    if id == "autoformat" then
      vim.g.autoformat = v
    elseif e.var then
      write_var(e, v)
      if id == "crate_check" then
        vim.g.xyno_crate_check = v
      end
    end
  end
end

--- The colorscheme to start with (plugins/island-theme.lua).
function M.theme()
  return M.saved().theme or "island-dark"
end

--- The effective value.
function M.get(id)
  local e = assert(BY_ID[id], "no such setting: " .. tostring(id))
  if e.get then
    return e.get()
  end
  return e.read(raw(e))
end

local function default_of(e)
  local d = e.default
  if type(d) == "function" then
    return d()
  end
  return d
end

--- Where the value comes from: "saved", "default", "config", "session" (a command changed it) or "env".
function M.source(id)
  local e = BY_ID[id]
  if e.env and (vim.env[e.env] or "") ~= "" then
    return "env"
  end
  local v = M.get(id)
  if e.store then
    if e.store.saved() then
      return "saved"
    end
    return v == default_of(e) and "default" or "config"
  end
  local saved = M.saved()[id]
  if saved ~= nil and vim.deep_equal(saved, v) then
    return "saved"
  end
  local before = configured[id]
  if before ~= nil and e.read and vim.deep_equal(e.read(before), v) then
    return "config"
  end
  if vim.deep_equal(v, default_of(e)) then
    return "default"
  end
  return "session"
end

--- Change, apply now and keep across restarts.
--- @return boolean ok
function M.set(id, value)
  local e = assert(BY_ID[id], "no such setting: " .. tostring(id))
  if not valid(e, value) then
    vim.notify(("settings: %s is not a value of %s"):format(vim.inspect(value), e.label), vim.log.levels.WARN)
    return false
  end
  if e.store then
    e.store.set(value)
    return true
  end
  local data = M.saved()
  data[id] = value
  if not write_saved(data) then
    return false
  end
  changed[id] = true
  write_var(e, value)
  if e.apply then
    local ok, err = pcall(e.apply, value)
    if not ok then
      vim.notify(("settings: applying %s failed: %s"):format(e.label, tostring(err)), vim.log.levels.ERROR)
    end
  end
  return true
end

--- Forget the saved choice: back to what your config says, else the default.
function M.reset(id)
  local e = assert(BY_ID[id], "no such setting: " .. tostring(id))
  if e.store then
    e.store.reset()
    return
  end
  local data = M.saved()
  data[id] = nil
  if not write_saved(data) then
    return
  end
  changed[id] = true
  write_var(e, nil)
  local v = default_of(e)
  if id == "autoformat" then
    v = configured[id] == true
  elseif configured[id] ~= nil and e.read then
    v = e.read(configured[id])
  end
  if e.apply then
    pcall(e.apply, v)
  end
end

--- The value after the current one (`dir` = -1: before it). Bool and enum entries only.
function M.next_value(id, dir)
  local e = BY_ID[id]
  local cur = M.get(id)
  local i = 0
  for k, v in ipairs(e.values) do
    if v == cur then
      i = k
    end
  end
  return e.values[(i - 1 + (dir or 1)) % #e.values + 1]
end

--- Whether a change made here only takes effect at the next start.
function M.needs_restart(id)
  return BY_ID[id].restart == true and changed[id] == true
end

-- ------------------------------------------------------------------------------------------- screen

local S = { buf = nil, win = nil, origin = nil, rows = {} }
local ns = api.nvim_create_namespace("xynovim_settings")

local function show(e, v)
  if e.kind == "bool" then
    return v and "on" or "off"
  elseif e.kind == "table" then
    return next(v) == nil and "(default)" or vim.json.encode(v)
  elseif e.kind == "string" then
    return v == "" and "(default)" or v
  end
  return tostring(v)
end

local function fit(s, width)
  if api.nvim_strwidth(s) <= width then
    return s .. string.rep(" ", width - api.nvim_strwidth(s))
  end
  return vim.fn.strcharpart(s, 0, width - 1) .. "…"
end

local LABEL_W, VALUE_W = 26, 16

--- The lines of the screen, their highlights and the row of each entry.
local function render()
  local lines, marks, rows = {}, {}, {}
  local section
  for _, e in ipairs(ENTRIES) do
    if e.section ~= section then
      section = e.section
      if #lines > 0 then
        lines[#lines + 1] = ""
      end
      lines[#lines + 1] = " " .. section
      marks[#marks + 1] = { #lines, 0, -1, "Title" }
    end
    local source = M.source(e.id)
    if M.needs_restart(e.id) then
      source = source .. ", restart to apply"
    end
    local label = "   " .. fit(e.label, LABEL_W)
    local value = fit(show(e, M.get(e.id)), VALUE_W)
    lines[#lines + 1] = label .. " " .. value .. " " .. source
    rows[#rows + 1] = { row = #lines, id = e.id }
    marks[#marks + 1] = { #lines, #label + 1, #label + 1 + #value, "Identifier" }
    marks[#marks + 1] = {
      #lines,
      #label + 2 + #value,
      -1,
      (source:find("saved", 1, true) or source:find("restart", 1, true)) and "DiagnosticInfo" or "Comment",
    }
    lines[#lines + 1] = "     " .. e.help
    marks[#marks + 1] = { #lines, 0, -1, "Comment" }
  end
  return lines, marks, rows
end

local function draw()
  if not (S.buf and api.nvim_buf_is_valid(S.buf)) then
    return
  end
  local lines, marks, rows
  -- values that depend on a window (line numbers) are those of the window the screen was opened from
  local function r()
    lines, marks, rows = render()
  end
  if S.origin and api.nvim_win_is_valid(S.origin) then
    api.nvim_win_call(S.origin, r)
  else
    r()
  end
  S.rows = rows
  vim.bo[S.buf].modifiable = true
  api.nvim_buf_set_lines(S.buf, 0, -1, false, lines)
  vim.bo[S.buf].modifiable = false
  api.nvim_buf_clear_namespace(S.buf, ns, 0, -1)
  for _, m in ipairs(marks) do
    api.nvim_buf_set_extmark(S.buf, ns, m[1] - 1, m[2], {
      end_row = m[1] - 1,
      end_col = m[3] == -1 and #lines[m[1]] or m[3],
      hl_group = m[4],
    })
  end
end

--- The entry of the cursor line (its value line or its help line).
local function current()
  if not (S.win and api.nvim_win_is_valid(S.win)) then
    return nil
  end
  local row = api.nvim_win_get_cursor(S.win)[1]
  local found, index
  for i, r in ipairs(S.rows) do
    if r.row <= row then
      found, index = r, i
    end
  end
  return found, index
end

local function goto_entry(i)
  local r = S.rows[(i - 1) % #S.rows + 1]
  api.nvim_win_set_cursor(S.win, { r.row, 3 })
  -- keep the section title and the help line in view
  api.nvim_win_call(S.win, function()
    local top, bottom = vim.fn.line("w0"), vim.fn.line("w$")
    if r.row + 1 > bottom then
      vim.cmd("normal! " .. (r.row + 1 - bottom) .. "\5")
    elseif r.row - 1 < top then
      vim.fn.winrestview({ topline = math.max(1, r.row - (r.row <= 2 and 2 or 1)) })
    end
  end)
end

local function step(d)
  local _, i = current()
  goto_entry((i or 1) + d)
end

local function in_origin(fn)
  if S.origin and api.nvim_win_is_valid(S.origin) then
    api.nvim_win_call(S.origin, fn)
  else
    fn()
  end
end

local function confirmed(e, value)
  if e.danger == nil or value ~= e.danger then
    return true
  end
  local answer =
    vim.fn.confirm(("%s: %s\n%s\nThis is remembered."):format(e.label, show(e, value), e.danger_text), "&Yes\n&No", 2)
  return answer == 1
end

local function apply_value(e, value)
  in_origin(function()
    M.set(e.id, value)
  end)
  draw()
end

local function parse_input(e, text)
  if e.kind == "number" then
    return tonumber(text)
  elseif e.kind == "table" then
    if vim.trim(text) == "" then
      return {}
    end
    local ok, v = pcall(vim.json.decode, text)
    return ok and v or text
  end
  return text
end

local function change(dir)
  local r = current()
  if not r then
    return
  end
  local e = BY_ID[r.id]
  if e.kind == "bool" or e.kind == "enum" then
    local value = M.next_value(e.id, dir)
    if confirmed(e, value) then
      apply_value(e, value)
    end
    return
  end
  local now = M.get(e.id)
  local default = e.kind == "table" and (next(now) and vim.json.encode(now) or "") or tostring(now)
  vim.ui.input({ prompt = e.label .. ": ", default = default }, function(text)
    if text == nil then
      return
    end
    apply_value(e, parse_input(e, text))
  end)
end

local function reset_current()
  local r = current()
  if r then
    in_origin(function()
      M.reset(r.id)
    end)
    draw()
  end
end

function M.close()
  if S.win and api.nvim_win_is_valid(S.win) then
    api.nvim_win_close(S.win, true)
  end
  S.win = nil
end

local function geometry()
  local width = math.max(20, math.min(88, vim.o.columns - 4))
  local height = math.max(3, math.min(#api.nvim_buf_get_lines(S.buf, 0, -1, false), vim.o.lines - 4))
  return {
    relative = "editor",
    width = width,
    height = height,
    row = math.max(0, math.floor((vim.o.lines - height - 2) / 2)),
    col = math.max(0, math.floor((vim.o.columns - width - 2) / 2)),
  }
end

function M.open()
  if S.win and api.nvim_win_is_valid(S.win) then
    api.nvim_set_current_win(S.win)
    return draw()
  end
  S.origin = api.nvim_get_current_win()
  S.buf = api.nvim_create_buf(false, true)
  vim.bo[S.buf].bufhidden = "wipe"
  vim.bo[S.buf].filetype = "xynosettings"
  draw()
  local width = geometry().width
  S.win = api.nvim_open_win(
    S.buf,
    true,
    vim.tbl_extend("force", geometry(), {
      style = "minimal",
      title = " xynovim settings ",
      title_pos = "center",
      footer = width >= 66 and " <CR> change · h previous · d default · q close "
        or " <CR> change · d default · q close ",
      footer_pos = "center",
      zindex = 50,
    })
  )
  vim.wo[S.win].cursorline = true
  vim.wo[S.win].wrap = false
  vim.wo[S.win].scrolloff = 1

  local function map(lhs, fn, desc)
    for _, key in ipairs(type(lhs) == "table" and lhs or { lhs }) do
      vim.keymap.set("n", key, fn, { buffer = S.buf, nowait = true, silent = true, desc = desc })
    end
  end
  map({ "<CR>", "<Space>", "l", "<Right>", "<Tab>", "<2-LeftMouse>" }, function()
    change(1)
  end, "Change the setting")
  map({ "h", "<Left>", "<BS>", "<S-Tab>" }, function()
    change(-1)
  end, "Previous value")
  map({ "d", "x" }, reset_current, "Back to the default")
  map({ "j", "<Down>" }, function()
    step(vim.v.count1)
  end, "Next setting")
  map({ "k", "<Up>" }, function()
    step(-vim.v.count1)
  end, "Previous setting")
  map("gg", function()
    goto_entry(1)
    api.nvim_win_call(S.win, function()
      vim.fn.winrestview({ topline = 1 })
    end)
  end, "First setting")
  map("G", function()
    goto_entry(#S.rows)
  end, "Last setting")
  map({ "q", "<Esc>" }, M.close, "Close")

  local group = api.nvim_create_augroup("xynovim_settings", { clear = true })
  api.nvim_create_autocmd("VimResized", {
    group = group,
    callback = function()
      if S.win and api.nvim_win_is_valid(S.win) then
        api.nvim_win_set_config(S.win, geometry())
      end
    end,
  })
  api.nvim_create_autocmd("WinLeave", {
    group = group,
    buffer = S.buf,
    callback = function()
      -- an input or confirm float of this screen may take the focus; anything else closes it
      vim.schedule(function()
        if S.win and api.nvim_win_is_valid(S.win) then
          local cur = api.nvim_get_current_win()
          if cur ~= S.win and api.nvim_win_get_config(cur).relative == "" then
            M.close()
          end
        end
      end)
    end,
  })
  goto_entry(1)
end

function M.setup()
  api.nvim_create_user_command("XynoSettings", M.open, { desc = "xynovim settings: every option, persisted" })
end

return M
