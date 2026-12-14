-- The statusline never cuts the file name (lua/config/statusline_fit.lua). At the 93 columns a default Ghostty
-- window opens with, a cursor inside a nested symbol made the line too long, and Neovim cut it at lualine's `%<`,
-- which sits before the path: the file name was what disappeared. Now the breadcrumb gives way first (outer
-- symbols, then directories, then other items); the file name, the mode and the server state never do.
-- The real config in an embedded child; the row is read back from the screen grid. nvim-navic's symbol data is
-- stubbed (the names and their nesting are what matters, not the server).
local H = require("xynotest.helpers")

local children = {}

-- What the machine would add by itself (a failing server of the little crate, a missing clipboard tool) is
-- fixed here: `state` is the server state of the line, the clipboard says nothing.
local function start(cols, rel, chain, state)
  local dir = H.tmpdir()
  local path = dir .. "/" .. rel
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  vim.fn.writefile({ "[package]", 'name = "x"', 'version = "0.1.0"', 'edition = "2021"' }, dir .. "/Cargo.toml")
  vim.fn.writefile({ "-- a file" }, path)
  local chan = vim.fn.jobstart({ vim.v.progpath, "--embed", "--headless" }, { rpc = true, cwd = dir })
  H.ok(chan > 0, "child started")
  children[#children + 1] = chan
  local function lua(code, ...)
    return vim.rpcrequest(chan, "nvim_exec_lua", code, { ... })
  end
  lua(
    [[
    local cols, path, chain, state = ...
    vim.o.columns, vim.o.lines = cols, 24
    vim.wait(100)
    vim.api.nvim_exec_autocmds("User", { pattern = "VeryLazy", modeline = false })
    vim.wait(3000, function() return package.loaded["lualine"] ~= nil end, 20)
    require("xyno_rust.lsp_status").component = function() return state end
    require("xynovim.clip").status = function() return "", nil end
    require("lazy").load({ plugins = { "nvim-navic" } })
    local navic = require("nvim-navic")
    navic.is_available = function() return true end
    navic.get_data = function()
      local out = {}
      for i, name in ipairs(chain) do
        out[i] = { kind = 6, type = "Method", name = name, icon = "m ", scope = {} }
      end
      return out
    end
    vim.o.swapfile = false
    vim.cmd.edit(vim.fn.fnameescape(path))
    vim.wait(200)
  ]],
    cols,
    path,
    chain,
    state or ""
  )
  return lua
end

--- The statusline row of the screen.
local function row(lua)
  return lua([[
    pcall(function() require("noice").cmd("dismiss") end)
    pcall(function() require("snacks").notifier.hide() end)
    require("lualine").refresh({ force = true, place = { "statusline" }, scope = "window" })
    vim.cmd("redraw!")
    for r = vim.o.lines, 1, -1 do
      local s = {}
      for c = 1, vim.o.columns do
        s[#s + 1] = vim.fn.screenstring(r, c)
      end
      s = table.concat(s)
      if s:find("NORMAL", 1, true) or s:find("^ N ") then
        return s
      end
    end
    return ""
  ]])
end

local function wait_row(lua, pred, msg)
  local last
  local ok, err = pcall(H.wait_for, function()
    last = row(lua)
    return pred(last)
  end, 8000, msg)
  H.ok(ok, tostring(err) .. "\n the row was: [" .. tostring(last) .. "]")
  return last
end

local NAME = "connection_pool_manager.rs"
local REL = "crates/network_stack/src/transport/" .. NAME
local CHAIN = { "transport_layer", "impl ConnectionPool<Endpoint>", "acquire_or_reconnect_with_backoff", "attempt" }

describe("the statusline keeps the file name", function()
  after_each(function()
    for _, chan in ipairs(children) do
      pcall(vim.fn.jobstop, chan)
    end
    children = {}
  end)

  it("93 columns, four nested symbols: the whole file name and the innermost symbol, outer ones elided", function()
    local lua = start(93, REL, CHAIN)
    local s = wait_row(lua, function(s)
      return s:find(NAME, 1, true) ~= nil and s:find("attempt", 1, true) ~= nil
    end, "file name and innermost symbol")
    H.not_ok(s:find("transport_layer", 1, true), "outer symbols give way: " .. s)
    H.has(s, "…")
  end)

  it("60 and 50 columns: still the whole file name", function()
    for _, cols in ipairs({ 60, 50 }) do
      local lua = start(cols, REL, CHAIN)
      wait_row(lua, function(s)
        return s:find(NAME, 1, true) ~= nil
      end, "file name at " .. cols .. " columns")
    end
  end)

  it("a very long single symbol is shortened, not the file name", function()
    local long = "handle_incoming_connection_request_and_negotiate_protocol_version_then_dispatch"
    local lua = start(93, REL, { long })
    local s = wait_row(lua, function(s)
      return s:find(NAME, 1, true) ~= nil and s:find("handle_incoming", 1, true) ~= nil
    end, "file name and the start of the symbol")
    H.not_ok(s:find(long, 1, true), s)
    H.has(s, "…")
  end)

  it("a long server state stays whole beside the file name; the breadcrumb gives way", function()
    local state = "RA error | clippy failed"
    local lua = start(93, REL, CHAIN, state)
    wait_row(lua, function(s)
      return s:find(NAME, 1, true) ~= nil
        and s:find(state, 1, true) ~= nil
        and s:find("transport_layer", 1, true) == nil
    end, "the file name and the server state")
  end)

  it("a file name of 60 characters at 93 columns: whole, with everything optional gone before it", function()
    local name = "integration_of_the_connection_pool_with_the_retry_policy.rs"
    local lua = start(93, "crates/network_stack/src/transport/" .. name, CHAIN)
    wait_row(lua, function(s)
      return s:find(name, 1, true) ~= nil
    end, "the long file name")
  end)

  -- a component with a stray `%` ("Indexing 19%") is not valid statusline syntax and cannot be measured: the
  -- estimate must not take the highlight codes for text, which dropped everything from the line
  it("an unmeasurable piece does not make the line look longer than it is", function()
    local fit = require("config.statusline_fit")
    local hl = "%#StatusLine#%#StatusLineNC#%#Normal#%#Comment#%#String#%#Function#"
    local line = hl .. " abc %<" .. hl .. "%=" .. hl .. "Indexing 19% done "
    H.ok(fit.width(line) <= 24, "measured " .. fit.width(line))
    local builds = 0
    local out = fit.fit(function()
      builds = builds + 1
      return line
    end, 40)
    H.eq(1, builds, "it fits: nothing is left out")
    H.has(out, "Indexing")
  end)

  it("a wide window shows the whole breadcrumb and the directories", function()
    local lua = start(260, REL, CHAIN)
    local s = wait_row(lua, function(s)
      return s:find(NAME, 1, true) ~= nil and s:find("attempt", 1, true) ~= nil
    end, "everything")
    for _, part in ipairs(CHAIN) do
      H.has(s, part)
    end
    H.has(s, H.native("transport/")) -- with the separator of the platform
  end)
end)
