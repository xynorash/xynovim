-- Startup deferral (lua/config/ts_defer.lua, lua/plugins/ts-defer.lua): in a terminal UI the work that
-- depends on the file named on the command line (lazy.nvim's BufReadPre / BufReadPost loads: lspconfig +
-- mason, gitsigns, treesitter; the treesitter highlighter; snacks indent guides) runs after UIEnter, so
-- the first paint does not wait for it. Nothing may be dropped: a moment later the editor is in the same
-- state as with vim.g.xynovim_ts_defer = false.
local H = require("xynotest.helpers")

local function read_json(path)
  local f = io.open(path, "r")
  if not f then
    return nil
  end
  local s = f:read("*a")
  f:close()
  local ok, t = pcall(vim.json.decode, s)
  return ok and t or nil
end

-- The probe runs in the child: a snapshot at UIEnter (before the deferred work: it is scheduled after
-- UIEnter autocmds) and one when the editor has settled.
local PROBE = [[
local out = vim.env.PROBE_OUT
vim.g.xynovim_ts_defer = vim.env.TS_DEFER ~= "0"
vim.g.xynovim_workspace_trust = false
vim.g.xynovim_ts_prewarm = vim.env.TS_PREWARM ~= "0"
local function snap()
  local b = vim.api.nvim_get_current_buf()
  local loaded = {}
  for _, p in pairs(require("lazy").plugins()) do
    if p._.loaded then loaded[p.name] = true end
  end
  local maps = 0
  for _, mode in ipairs({ "n", "i", "x" }) do
    maps = maps + #vim.api.nvim_buf_get_keymap(b, mode)
  end
  return {
    t = vim.uv.hrtime() / 1e6,
    name = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(b), ":t"),
    loaded = loaded,
    hl = vim.treesitter.highlighter.active[b] ~= nil,
    indent = (_G.Snacks and Snacks.indent and Snacks.indent.enabled) and true or false,
    indentexpr = vim.bo[b].indentexpr,
    foldmethod = vim.wo.foldmethod,
    maps = maps,
  }
end
local function query_ms()
  local t = vim.uv.hrtime()
  pcall(vim.treesitter.query.get, "rust", "highlights")
  return (vim.uv.hrtime() - t) / 1e6
end
local function write(name, t)
  local f = io.open(out .. "." .. name, "w")
  f:write(vim.json.encode(t))
  f:close()
end
vim.api.nvim_create_autocmd("UIEnter", { once = true, callback = function() write("uienter", snap()) end })
vim.defer_fn(function()
  local t = snap()
  t.query_ms = query_ms()
  t.lspconfig = t.loaded["nvim-lspconfig"] == true
  write("settled", t)
end, 4000)
]]

local function start(deferred, file, dir, prewarm)
  local probe = dir .. "/probe.lua"
  local f = assert(io.open(probe, "w"))
  f:write(PROBE)
  f:close()
  local tag = (deferred and "deferred" or "plain")
    .. (prewarm == false and "-nowarm" or "")
    .. (file == "" and "-nofile" or "")
  local out = dir .. "/out-" .. tag
  local cmd = ("env PROBE_OUT=%s TS_DEFER=%s TS_PREWARM=%s nvim --cmd 'luafile %s' %s"):format(
    out,
    deferred and "1" or "0",
    prewarm == false and "0" or "1",
    probe,
    file
  )
  local sess = tag
  local r = H.tmux({ "new-session", "-d", "-s", sess, "-x", "120", "-y", "30", "-c", dir, cmd }, "deferral")
  H.eq(0, r.code, r.stderr)
  H.wait_for(function()
    return read_json(out .. ".settled") ~= nil
  end, 60000, "the probe's settled snapshot")
  H.tmux({ "kill-session", "-t", sess }, "deferral")
  return read_json(out .. ".uienter"), read_json(out .. ".settled")
end

describe("startup deferral in a terminal UI", function()
  local early, late, plain_early, plain_late
  before_each(function()
    if early then
      return
    end
    H.need_tmux()
    local dir = H.tmpdir()
    local file = dir .. "/main.py"
    local f = assert(io.open(file, "w"))
    f:write("def f(a):\n    return a + 1\n\n\nprint(f(1))\n")
    f:close()
    early, late = start(true, file, dir)
    plain_early, plain_late = start(false, file, dir)
  end)

  it("opens the file, and nothing of the file's plugin set has loaded when the UI enters", function()
    H.eq("main.py", early.name)
    for _, name in ipairs({ "nvim-lspconfig", "mason.nvim", "gitsigns.nvim", "nvim-treesitter" }) do
      H.not_ok(early.loaded[name], name .. " loaded before UIEnter")
    end
    H.not_ok(early.hl, "the treesitter highlighter started before UIEnter")
    H.not_ok(early.indent, "snacks indent guides enabled before UIEnter")
  end)

  it("with the deferral off the same work is done before UIEnter (the guard measures what it claims)", function()
    H.ok(plain_early.loaded["nvim-lspconfig"], "lspconfig is loaded at UIEnter without the deferral")
    H.ok(plain_early.loaded["nvim-treesitter"])
  end)

  it("a moment later the editor is in the same state as without the deferral", function()
    H.ok(late.hl, "treesitter highlighting is on")
    H.ok(late.indent, "indent guides are on")
    H.eq(plain_late.hl, late.hl)
    H.eq(plain_late.indent, late.indent)
    H.eq(plain_late.indentexpr, late.indentexpr)
    H.eq(plain_late.foldmethod, late.foldmethod)
    H.eq(plain_late.maps, late.maps, "buffer-local mappings (LSP, gitsigns, ...)")
    local missing = {}
    for name in pairs(plain_late.loaded) do
      if not late.loaded[name] then
        missing[#missing + 1] = name
      end
    end
    table.sort(missing)
    H.eq({}, missing, "plugins loaded without the deferral but not with it")
  end)

  it("with no file named, the Rust queries and lspconfig are warmed in the idle time after startup", function()
    local dir = H.tmpdir()
    local _, warm = start(true, "", dir)
    local _, cold = start(true, "", dir, false)
    H.ok(warm.lspconfig, "lspconfig loaded in the background")
    H.ok(warm.query_ms < 8, ("rust highlights query took %.1f ms after the warm-up"):format(warm.query_ms))
    H.ok(
      cold.query_ms > 15,
      ("the control (warm-up off) took only %.1f ms: the guard measures nothing"):format(cold.query_ms)
    )
  end)
end)
