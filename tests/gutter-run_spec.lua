-- xyno-timeout: 400
-- Clickable run / test / debug icons in the gutter (lua/config/gutter_run.lua), from rust-analyzer's own
-- runnable lenses. The full-line "Run | Debug" lenses become optional (vim.g.xynovim_code_lens = "full");
-- other lenses (implementations) stay lines. The real config and a real rust-analyzer in an embedded child:
-- the icons are read from the screen grid and clicked with the mouse.
local H = require("xynotest.helpers")

local children = {}

local SOURCE = {
  "pub trait Area {",
  "    fn area(&self) -> u32;",
  "}",
  "struct Unit;",
  "impl Area for Unit {",
  "    fn area(&self) -> u32 {",
  "        1",
  "    }",
  "}",
  "fn main() {",
  '    println!("{}", Unit.area());',
  "}",
  "#[cfg(test)]",
  "mod tests {",
  "    #[test]",
  "    fn one() {}",
  "}",
}

local function start(pre)
  local dir = H.tmpdir()
  vim.fn.mkdir(dir .. "/src", "p")
  vim.fn.writefile(
    { "[package]", 'name = "gutter"', 'version = "0.1.0"', 'edition = "2021"', "[workspace]" },
    dir .. "/Cargo.toml"
  )
  vim.fn.writefile(SOURCE, dir .. "/src/main.rs")
  local chan = vim.fn.jobstart({ vim.v.progpath, "--embed", "--headless" }, { rpc = true, cwd = dir })
  H.ok(chan > 0, "child started")
  children[#children + 1] = chan
  local function lua(code, ...)
    return vim.rpcrequest(chan, "nvim_exec_lua", code, { ... })
  end
  lua(pre or "")
  lua([[
    vim.o.columns, vim.o.lines = 100, 40
    vim.o.swapfile = false
    require("xyno_rust.trust").require = function(_, _, cb) cb(true) end
    pcall(function() require("xynovim.trust_fallback").require = function(_, _, cb) cb(true) end end)
    vim.g.xynovim_workspace_trust = false
    vim.api.nvim_exec_autocmds("User", { pattern = "VeryLazy", modeline = false })
    vim.wait(2000, function() return package.loaded["which-key"] ~= nil end, 20)
    pcall(vim.cmd, "SatelliteDisable")
    vim.cmd.edit("src/main.rs")
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    -- what would run instead of cargo
    _G.ran = {}
    for _, name in ipairs({ "rust-analyzer.runSingle", "rust-analyzer.debugSingle" }) do
      vim.lsp.commands[name] = function(command)
        table.insert(_G.ran, { name = command.command, label = command.arguments[1].label })
      end
    end
  ]])
  return lua, chan
end

--- The screen rows of the buffer's lines: { gutter, text }, keyed by the line's content.
local function screen(lua)
  return lua([[
    pcall(function() require("noice").cmd("dismiss") end)
    pcall(function() require("snacks").notifier.hide() end)
    vim.cmd("redraw!")
    local info = vim.fn.getwininfo(vim.api.nvim_get_current_win())[1]
    local out = {}
    for r = info.winrow, info.winrow + info.height - 1 do
      local g, t = {}, {}
      for c = info.wincol, info.wincol + info.textoff - 1 do
        g[#g + 1] = vim.fn.screenstring(r, c)
      end
      for c = info.wincol + info.textoff, info.wincol + info.width - 1 do
        t[#t + 1] = vim.fn.screenstring(r, c)
      end
      out[#out + 1] = { gutter = table.concat(g), text = (table.concat(t):gsub("%s+$", "")), row = r }
    end
    return { rows = out, wincol = info.wincol, textoff = info.textoff }
  ]])
end

local function row_of(s, pat)
  for _, r in ipairs(s.rows) do
    if r.text:find(pat, 1, true) then
      return r
    end
  end
end

local RUN, DEBUG = "▶", "\239\134\136"

local function wait_icons(lua)
  local s
  H.wait_for(function()
    s = screen(lua)
    local main = row_of(s, "fn main")
    return main and main.gutter:find(RUN, 1, true) ~= nil
  end, 120000, "the run icon beside fn main")
  return s
end

--- Click the cell of `icon` on the line that shows `pat`.
local function click(lua, chan, pat, icon, button)
  local s = screen(lua)
  local r = H.ok(row_of(s, pat), pat)
  local col
  for i = 0, vim.fn.strchars(r.gutter) - 1 do
    if vim.fn.strcharpart(r.gutter, i, 1) == icon then
      col = s.wincol - 1 + i
    end
  end
  H.ok(col, "no " .. icon .. " on: " .. r.gutter .. r.text)
  lua("_G.ran = {}")
  vim.rpcrequest(chan, "nvim_input_mouse", button or "left", "press", "", 0, r.row - 1, col)
  vim.rpcrequest(chan, "nvim_input_mouse", button or "left", "release", "", 0, r.row - 1, col)
end

local function ran(lua)
  return H.wait_for(function()
    local r = lua("return _G.ran")
    return #r > 0 and r
  end, 5000, "a runnable")
end

describe("run / test / debug icons in the gutter", function()
  after_each(function()
    for _, chan in ipairs(children) do
      pcall(vim.fn.jobstop, chan)
    end
    children = {}
  end)

  it("icons beside fn main and the tests; a click runs, the second icon debugs", function()
    H.need_rust()
    local lua, chan = start()
    local s = wait_icons(lua)
    for _, pat in ipairs({ "fn main", "mod tests", "fn one" }) do
      local r = H.ok(row_of(s, pat), pat)
      H.has(r.gutter, RUN, pat)
      H.has(r.gutter, DEBUG, pat)
    end
    H.not_ok(row_of(s, "println").gutter:find(RUN, 1, true), "no icon on a plain line")
    -- the full-line "Run | Debug" lenses are off, the other lenses stay lines
    H.wait_for(function()
      return row_of(screen(lua), "implementation") ~= nil
    end, 60000, "the implementations lens line")
    s = screen(lua)
    for _, r in ipairs(s.rows) do
      H.not_ok(r.text:find("Debug", 1, true), "a run lens line: " .. r.text)
    end
    click(lua, chan, "fn main", RUN)
    H.eq("rust-analyzer.runSingle", ran(lua)[1].name)
    H.match(ran(lua)[1].label, "gutter", true)
    click(lua, chan, "fn one", RUN)
    H.match(ran(lua)[1].label, "one", true)
    click(lua, chan, "fn one", DEBUG)
    H.eq("rust-analyzer.debugSingle", ran(lua)[1].name)
    -- a right click offers both
    lua([[_G.offered = nil; vim.ui.select = function(items, opts, cb)
      _G.offered = vim.tbl_map(opts.format_item, items); cb(items[#items]) end]])
    click(lua, chan, "fn main", RUN, "right")
    H.eq("rust-analyzer.debugSingle", ran(lua)[1].name)
    H.eq(2, #lua("return _G.offered"))
  end)

  it("a click on a blank icon cell still does what the column does: it toggles a fold", function()
    H.need_rust()
    local lua, chan = start()
    wait_icons(lua)
    lua([[vim.wo.foldmethod = "manual"
      vim.cmd("6,8fold")]])
    local s = screen(lua)
    local r = H.ok(row_of(s, "fn area(&self) -> u32 {") or row_of(s, "fn area"), "the folded line")
    local col = s.wincol - 1 + s.textoff - 2 -- the run icon's cell: blank on this line
    vim.rpcrequest(chan, "nvim_input_mouse", "left", "press", "", 0, r.row - 1, col)
    vim.rpcrequest(chan, "nvim_input_mouse", "left", "release", "", 0, r.row - 1, col)
    H.wait_for(function()
      return lua("return vim.fn.foldclosed(6)") == -1
    end, 4000, "the fold opened")
  end)

  it("ascii mode draws plain-text icons", function()
    H.need_rust()
    local lua = start([[vim.g.xynovim_icons = "ascii"]])
    H.wait_for(function()
      local main = row_of(screen(lua), "fn main")
      return main and main.gutter:find(">d", 1, true) ~= nil
    end, 120000, "> and d beside fn main")
    H.not_ok(row_of(screen(lua), "fn main").gutter:find(RUN, 1, true))
  end)

  it("the icons follow edits above them", function()
    H.need_rust()
    local lua = start()
    wait_icons(lua)
    lua([[vim.api.nvim_buf_set_lines(0, 0, 0, false, { "// one", "// two" })]])
    H.wait_for(function()
      local s = screen(lua)
      local main = row_of(s, "fn main")
      return main and main.gutter:find(RUN, 1, true) and not row_of(s, "// two").gutter:find(RUN, 1, true)
    end, 30000, "the icon moved with fn main")
  end)

  it('vim.g.xynovim_code_lens = "full" shows the full lines too; "off" neither icon', function()
    H.need_rust()
    local lua = start([[vim.g.xynovim_code_lens = "full"]])
    wait_icons(lua)
    H.wait_for(function()
      for _, r in ipairs(screen(lua).rows) do
        if r.text:find("Run", 1, true) and r.text:find("Debug", 1, true) then
          return true
        end
      end
    end, 60000, "the Run | Debug line")
    lua([[vim.cmd("XynoCodeLens off")]])
    H.wait_for(function()
      local main = row_of(screen(lua), "fn main")
      return main and not main.gutter:find(RUN, 1, true)
    end, 30000, "icons off")
    lua([[vim.cmd("XynoCodeLens gutter")]])
    wait_icons(lua)
  end)
end)
