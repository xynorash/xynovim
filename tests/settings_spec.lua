-- :XynoSettings (lua/config/settings.lua): every user option is in the screen, a choice is applied at once and
-- is still there after a restart (a child nvim with the same state directory), `d` goes back.
local H = require("xynotest.helpers")

local settings = require("config.settings")
local file = settings.file()

local children = {}
local Child = {}
Child.__index = Child

--- A second nvim with this config and the same XDG_STATE_HOME: what a restart would show.
local function start()
  local chan = vim.fn.jobstart({ vim.v.progpath, "--embed", "--headless" }, { rpc = true, cwd = H.tmpdir() })
  H.ok(chan > 0, "child started")
  local c = setmetatable({ chan = chan }, Child)
  children[#children + 1] = c
  c:lua([[
    vim.o.columns, vim.o.lines = 120, 40
    vim.api.nvim_exec_autocmds("User", { pattern = "VeryLazy", modeline = false })
    vim.wait(2000, function() return package.loaded["which-key"] ~= nil end, 20)
    vim.wait(200)
    vim.o.swapfile = false
  ]])
  return c
end

function Child:lua(code, ...)
  return vim.rpcrequest(self.chan, "nvim_exec_lua", code, { ... })
end

function Child:stop()
  pcall(vim.fn.jobstop, self.chan)
end

local function read_file()
  local f = io.open(file, "r")
  if not f then
    return nil
  end
  local s = f:read("*a")
  f:close()
  return vim.json.decode(s)
end

local function forget()
  for _, e in ipairs(settings.entries()) do
    if e.id == "line_numbers" then
      settings.reset(e.id)
    elseif (read_file() or {})[e.id] ~= nil then
      settings.reset(e.id)
    end
  end
  os.remove(file)
end

--- Every `vim.g.xynovim_<name>` named in the config's code, the README and the user pages of docs/ (not the
--- comparison and assessment reports under it: they also propose options that do not exist).
local function documented()
  local files = { H.repo .. "/README.md", H.repo .. "/init.lua" }
  for _, dir in ipairs({ "lua", "plugin", "colors" }) do
    vim.list_extend(files, vim.fn.globpath(H.repo .. "/" .. dir, "**/*.lua", false, true))
  end
  vim.list_extend(files, vim.fn.glob(H.repo .. "/docs/*.md", false, true))
  local found = {}
  for _, path in ipairs(files) do
    local text = table.concat(vim.fn.readfile(path), "\n")
    for _, pattern in ipairs({ "vim%.g%.xynovim_([%w_]+)", "vim%.g%[[\"']xynovim_([%w_]+)[\"']%]" }) do
      for name in text:gmatch(pattern) do
        found[name] = found[name] or path:sub(#H.repo + 2)
      end
    end
  end
  return found
end

describe("settings: the list is complete", function()
  it("every vim.g.xynovim_* option of the code, the README and the docs is in the screen", function()
    local have = {}
    for _, e in ipairs(settings.entries()) do
      if e.var then
        have[e.var] = true
      end
    end
    local missing = {}
    local names = documented()
    H.ok(vim.tbl_count(names) >= 25, "the scan finds the options: " .. vim.tbl_count(names))
    for name, where in pairs(names) do
      -- "99_sandbox" and friends; a trailing underscore is a prose wildcard ("vim.g.xynovim_*")
      if not have[name] and not vim.tbl_contains(settings.INTERNAL, name) and not name:find("_$") then
        missing[#missing + 1] = name .. " (" .. where .. ")"
      end
    end
    table.sort(missing)
    H.eq({}, missing, "options without an entry in lua/config/settings.lua")
  end)

  it("no entry is for a variable nothing reads", function()
    local code = {}
    for _, dir in ipairs({ "lua", "plugin" }) do
      for _, path in ipairs(vim.fn.globpath(H.repo .. "/" .. dir, "**/*.lua", false, true)) do
        if not path:find("config[/\\]settings%.lua$") then
          code[#code + 1] = table.concat(vim.fn.readfile(path), "\n")
        end
      end
    end
    code = table.concat(code, "\n")
    local stale = {}
    for _, e in ipairs(settings.entries()) do
      if e.var and not code:find("xynovim_" .. e.var, 1, true) then
        stale[#stale + 1] = e.id
      end
    end
    H.eq({}, stale)
  end)

  it("every entry has a one-line help that fits 80 columns and shows a value it accepts", function()
    for _, e in ipairs(settings.entries()) do
      H.ok(type(e.help) == "string" and #e.help > 10, e.id .. " has no help")
      H.ok(vim.api.nvim_strwidth(e.help) <= 68, e.id .. ": help too long: " .. vim.api.nvim_strwidth(e.help))
      H.ok(vim.api.nvim_strwidth(e.label) <= 26, e.id .. ": label too long")
      local v = settings.get(e.id)
      if e.values then
        H.ok(vim.tbl_contains(e.values, v), e.id .. " = " .. vim.inspect(v) .. " is not one of its values")
      else
        H.ok(v ~= nil, e.id .. " has no value")
      end
    end
  end)
end)

describe("settings: applied now and after a restart", function()
  before_each(function()
    forget()
  end)
  after_each(function()
    for _, c in ipairs(children) do
      c:stop()
    end
    children = {}
    forget()
    H.cleanup()
  end)

  it("a choice applies at once, is written, and a new nvim starts with it", function()
    H.very_lazy()
    H.ok(settings.set("contrast", "high"))
    H.ok(settings.set("winbar", true))
    H.ok(settings.set("diagnostics", "all"))
    H.ok(settings.set("hints.lifetimes", true))
    H.ok(settings.set("clippy_debounce_ms", 250))
    H.ok(settings.set("autoformat", true))
    H.ok(settings.set("rainbow", false))
    H.ok(settings.set("colorblind", true))
    H.ok(settings.set("organize_on_save", true))
    H.ok(settings.set("line_numbers", "relative"))
    H.ok(settings.set("theme", "island-light"))
    -- now
    H.eq("high", vim.g.xynovim_contrast)
    H.match(vim.o.winbar, "winbar_text", true)
    H.eq("island-light", vim.g.colors_name)
    H.eq("relative", require("config.line_numbers").mode())
    H.eq(true, vim.g.autoformat)
    H.eq("all", require("config.ui").diag_mode())
    H.eq(true, require("config.ux").colorblind_enabled())
    H.eq("saved", settings.source("contrast"))
    H.eq("high", read_file().contrast)

    -- after a restart
    local c = start()
    local got = c:lua([[
      vim.wait(3000, function() return package.loaded["config.rainbow"] ~= nil end, 20)
      local s = require("config.settings")
      return {
        contrast = vim.g.xynovim_contrast, winbar = vim.o.winbar, diag = require("config.ui").diag_mode(),
        lifetimes = require("config.ui").hint_state().lifetimes, autoformat = vim.g.autoformat,
        debounce = require("lazy.core.plugin").values(require("lazy.core.config").plugins["nvim-lspconfig"], "opts", false)
          .servers.bacon_ls.init_options.cargo.updateOnInsertDebounceMillis,
        rainbow = require("config.rainbow").opts().enabled, colorblind = require("config.ux").colorblind_enabled(),
        organize = vim.g.xynovim_organize_on_save, lines = require("config.line_numbers").mode(),
        colors = vim.g.colors_name, source = s.source("winbar"),
      }
    ]])
    H.eq("high", got.contrast)
    H.match(got.winbar, "winbar_text", true)
    H.eq("all", got.diag)
    H.eq(true, got.lifetimes)
    H.eq(true, got.autoformat)
    H.eq(250, got.debounce, "read by the plugin spec, which lazy evaluates after config/options.lua")
    H.eq(false, got.rainbow)
    H.eq(true, got.colorblind)
    H.eq(true, got.organize)
    H.eq("relative", got.lines)
    H.eq("island-light", got.colors)
    H.eq("saved", got.source)
  end)

  it("reset goes back, now and after a restart", function()
    H.very_lazy()
    H.ok(settings.set("contrast", "high"))
    H.ok(settings.set("theme", "island-light"))
    H.ok(settings.set("hints.types", false))
    settings.reset("contrast")
    settings.reset("theme")
    settings.reset("hints.types")
    H.is_nil(vim.g.xynovim_contrast)
    H.eq("island-dark", vim.g.colors_name)
    H.eq(true, require("config.ui").hint_state().types)
    H.eq("default", settings.source("contrast"))
    H.eq({}, read_file())
    local c = start()
    H.eq(
      { "island-dark", "default", true },
      c:lua([[
        local s = require("config.settings")
        return { vim.g.colors_name, s.source("contrast"), require("config.ui").hint_state().types }
      ]])
    )
  end)

  it("a value your config set stays yours until the screen changes it, and reset returns to it", function()
    -- the child's "config": a --cmd runs before init.lua, like a line above apply_saved() in options.lua
    local function child()
      local chan = vim.fn.jobstart(
        { vim.v.progpath, "--embed", "--headless", "--cmd", "let g:xynovim_diagnostics = 'off'" },
        { rpc = true, cwd = H.tmpdir() }
      )
      local c = setmetatable({ chan = chan }, Child)
      children[#children + 1] = c
      return c
    end
    local c = child()
    H.eq(
      { "off", "config" },
      c:lua([[
        local s = require("config.settings")
        return { s.get("diagnostics"), s.source("diagnostics") }
      ]])
    )
    c:lua([[require("config.settings").set("diagnostics", "all")]])
    local d = child()
    H.eq(
      { "all", "saved", "off", "config" },
      d:lua([[
        local s = require("config.settings")
        local out = { s.get("diagnostics"), s.source("diagnostics") }
        s.reset("diagnostics")
        vim.list_extend(out, { s.get("diagnostics"), s.source("diagnostics") })
        return out
      ]])
    )
  end)

  it("the light theme is opaque by default: that is not a change of yours", function()
    H.ok(settings.set("theme", "island-light"))
    H.eq(false, settings.get("transparent"))
    H.eq("default", settings.source("transparent"))
    settings.reset("theme")
    H.eq(true, settings.get("transparent"))
    H.eq("default", settings.source("transparent"))
  end)

  it("a command changes the value for the session and the screen says so", function()
    vim.cmd("DiagnosticsView off")
    H.eq("off", settings.get("diagnostics"))
    H.eq("session", settings.source("diagnostics"))
    vim.cmd("DiagnosticsView cursor")
  end)

  it("a broken file or value is reported and ignored", function()
    vim.fn.mkdir(vim.fs.dirname(file), "p")
    vim.fn.writefile({ '{"contrast": "loud", "winbar": true, "nope": 1}' }, file)
    H.eq({ winbar = true }, settings.saved())
    vim.fn.writefile({ "{not json" }, file)
    H.eq({}, settings.saved())
    local c = start()
    H.eq("island-dark", c:lua("return vim.g.colors_name"))
    os.remove(file)
  end)

  it("rejects a value the option cannot hold", function()
    local cap = H.capture_notify()
    H.not_ok(settings.set("contrast", "loud"))
    H.not_ok(settings.set("clippy_debounce_ms", 1))
    H.not_ok(settings.set("egui_template", "not a table"))
    H.eq(3, #cap.list)
    cap.restore()
    H.is_nil(read_file())
  end)
end)

describe("settings: the screen", function()
  local function buf_lines()
    return vim.api.nvim_buf_get_lines(0, 0, -1, false)
  end
  local function line_of(label)
    for i, l in ipairs(buf_lines()) do
      if l:find("^   " .. vim.pesc(label) .. " ") then
        return i, l
      end
    end
    error("no line for " .. label)
  end
  local function on(label)
    vim.api.nvim_win_set_cursor(0, { line_of(label), 3 })
  end

  before_each(function()
    forget()
    vim.o.columns, vim.o.lines = 80, 24
    H.very_lazy()
    vim.cmd("XynoSettings")
    H.eq("xynosettings", vim.bo.filetype)
  end)
  after_each(function()
    settings.close()
    forget()
  end)

  it("lists every option with its value and help, in a float that fits 80x24", function()
    local text = table.concat(buf_lines(), "\n")
    for _, e in ipairs(settings.entries()) do
      H.match(text, e.label, true)
      H.match(text, e.help, true)
    end
    local cfg = vim.api.nvim_win_get_config(0)
    H.ok(cfg.width + 2 <= 80, "width " .. cfg.width)
    H.ok(cfg.height + 2 <= 24, "height " .. cfg.height)
    for _, l in ipairs(buf_lines()) do
      H.ok(vim.api.nvim_strwidth(l) <= cfg.width, "line cut off: " .. l)
    end
    H.match(select(2, line_of("Contrast")), "normal +default")
  end)

  it("<CR> changes the value under the cursor, the help line counts as its entry, d resets", function()
    on("Contrast")
    H.feed("<CR>")
    H.eq("high", vim.g.xynovim_contrast)
    H.match(select(2, line_of("Contrast")), "high +saved")
    local row = line_of("Contrast")
    vim.api.nvim_win_set_cursor(0, { row + 1, 0 })
    H.feed("h")
    H.eq("normal", settings.get("contrast"))
    H.feed("d")
    H.eq({}, read_file())
    H.match(select(2, line_of("Contrast")), "normal +default")
  end)

  it("j and k move from option to option", function()
    local first = vim.api.nvim_win_get_cursor(0)[1]
    H.feed("j")
    H.eq(first + 2, vim.api.nvim_win_get_cursor(0)[1])
    H.feed("k")
    H.eq(first, vim.api.nvim_win_get_cursor(0)[1])
    H.feed("G")
    H.match(vim.api.nvim_get_current_line(), "Fuzzy matcher download", true)
  end)

  it("numbers are typed in, and a restart option says it needs one", function()
    on("Clippy delay (ms)")
    local input = vim.ui.input
    vim.ui.input = function(o, cb)
      H.eq("500", o.default)
      cb("250")
    end
    H.feed("<CR>")
    vim.ui.input = input
    H.eq(250, vim.g.xynovim_clippy_debounce_ms)
    H.match(select(2, line_of("Clippy delay (ms)")), "250 +saved, restart to apply")
  end)

  it("turning a safety setting off asks first", function()
    on("Workspace trust")
    local confirm = vim.fn.confirm
    local asked = 0
    vim.fn.confirm = function()
      asked = asked + 1
      return 2
    end
    H.feed("<CR>")
    H.eq(1, asked)
    H.eq(true, settings.get("workspace_trust"))
    H.is_nil(read_file())
    vim.fn.confirm = function()
      return 1
    end
    H.feed("<CR>")
    H.eq(false, settings.get("workspace_trust"))
    H.feed("<CR>")
    H.eq(true, settings.get("workspace_trust"), "turning it on again asks nothing")
    vim.fn.confirm = confirm
  end)

  it("q closes it", function()
    local win = vim.api.nvim_get_current_win()
    H.feed("q")
    H.not_ok(vim.api.nvim_win_is_valid(win))
  end)

  it("is reachable from which-key and the dashboard", function()
    settings.close()
    local map = vim.fn.maparg("<leader>uo", "n", false, true)
    H.eq("xynovim Settings", map.desc)
    local found
    for _, k in ipairs(Snacks.config.dashboard.preset.keys) do
      if k.action == ":XynoSettings" then
        found = k
      end
    end
    H.ok(found, "no dashboard entry")
    H.eq("o", found.key)
    for _, k in ipairs(Snacks.config.dashboard.preset.keys) do
      H.ok(k == found or k.key ~= found.key, "the dashboard key " .. found.key .. " is taken by " .. tostring(k.desc))
    end
    -- the icon switch evaluates the dashboard options again: still one entry, now with a plain icon
    local function entries()
      return vim.tbl_filter(function(k)
        return k.action == ":XynoSettings"
      end, Snacks.config.dashboard.preset.keys)
    end
    vim.cmd("XynoIcons ascii")
    vim.cmd("XynoIcons nerd")
    vim.cmd("XynoIcons ascii")
    H.eq(1, #entries())
    H.eq("> ", entries()[1].icon)
    vim.cmd("XynoIcons nerd")
    H.eq(1, #entries())
    vim.cmd("XynoIcons auto")
  end)
end)
