-- Runs ONE spec file inside this nvim (the full config is loaded). Started by
-- scripts/test.sh as
--   nvim --headless -S tests/runner.lua      with XYNO_SPEC=<spec file>
-- Output: one line per test (ok / FAIL / SKIP) and a final
--   XYNO_RESULT passed=N failed=N skipped=N
-- line that scripts/test.sh parses. Exit code is 0 only without failures.
local spec = assert(vim.env.XYNO_SPEC, "XYNO_SPEC not set")
if vim.fn.has("win32") == 1 and (vim.env.HOME or "") == "" then
  vim.env.HOME = vim.uv.os_homedir() -- Windows has USERPROFILE; several specs read $HOME
end
local repo = vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, "S").source:sub(2)))
-- The xyno-rust.nvim pinned by lazy-lock.json predates xyno_rust.trust: config/workspace_trust.lua then uses
-- the vendored lua/xynovim/trust_fallback.lua, so the gate is on in both modes and the specs that are not
-- about it run like they do against the dev plugins. Only a gate with no store at all would need the switch off.
if not pcall(require, "xyno_rust.trust") and not pcall(require, "xynovim.trust_fallback") then
  vim.g.xynovim_workspace_trust = false
end
-- Specs never download blink.cmp's native library into the shared plugin directory (every spec instance is a
-- fresh Neovim that may exit mid-download and leave a `v0.0.0` marker): the Lua matcher is used unless the
-- library is already there. XYNO_TEST_BLINK_DOWNLOAD=1 lifts this.
if vim.g.xynovim_blink_download == nil and vim.env.XYNO_TEST_BLINK_DOWNLOAD ~= "1" then
  vim.g.xynovim_blink_download = false
end
-- "tests.*" would also match other plugins' lua/tests/ modules (lazy's loader
-- runs before package.path), so the helpers live under a private name.
for _, name in ipairs({ "helpers", "harness" }) do
  package.preload["xynotest." .. name] = function()
    return dofile(repo .. "/tests/" .. name .. ".lua")
  end
end

local function finish(n)
  if vim.env.XYNO_DIAG_DIR then -- temporary
    pcall(
      vim.uv.fs_copyfile,
      vim.lsp.log.get_filename(),
      vim.env.XYNO_DIAG_DIR .. "/" .. vim.fs.basename(spec) .. ".lsp.log"
    )
  end
  -- The result goes out first: a cleanup that hangs (a language server that does
  -- not die) must not turn a finished spec into a timeout; test.sh gives the
  -- process a grace period after the result line, then kills it.
  io.stdout:write(("XYNO_RESULT passed=%d failed=%d skipped=%d\n"):format(n.passed, n.failed, n.skipped))
  io.stdout:flush()
  local ok, helpers = pcall(function()
    return package.loaded["xynotest.helpers"]
  end)
  if ok and helpers then
    pcall(helpers.cleanup)
  end
  if vim.env.XYNO_COV_OUT and _G.__xyno_cov then
    pcall(_G.__xyno_cov.dump, vim.env.XYNO_COV_OUT)
  end
  if n.failed > 0 then
    vim.cmd("cquit 1")
  else
    vim.cmd("qa!")
  end
end

--- "linux", "macos" or "windows".
local function platform()
  return vim.fn.has("win32") == 1 and "windows" or vim.fn.has("mac") == 1 and "macos" or "linux"
end

--- A spec may declare where it can run in a header line (first 15 lines):
---   -- xyno-os: linux,macos (why it cannot run elsewhere)
--- On any other platform the whole file is skipped with that reason, printed as a SKIP line.
local function os_skip_reason()
  if vim.env.XYNO_DIAG_UNSKIP then -- temporary: see what still fails
    return
  end
  local n = 0
  for line in io.lines(spec) do
    n = n + 1
    local list, why = line:match("^%-%- xyno%-os: *([%a,]+) *(.*)$")
    if list then
      for os_name in list:gmatch("[^,]+") do
        if os_name == platform() then
          return nil
        end
      end
      why = why:gsub("^%((.*)%)$", "%1")
      return ("needs %s, this is %s%s"):format(list:gsub(",", " or "), platform(), why ~= "" and (": " .. why) or "")
    end
    if n >= 15 then
      break
    end
  end
end

local function main()
  if vim.env.XYNO_DIAG_DIR then -- temporary
    vim.lsp.log.set_level("debug")
    if vim.fs.basename(spec):find("dap-neotest", 1, true) or vim.fs.basename(spec):find("auto-save", 1, true) then
      local system, last = vim.system, vim.uv.now()
      local beat = assert(vim.uv.new_timer())
      beat:start(200, 200, function()
        local now = vim.uv.now()
        if now - last > 1500 then
          io.stdout:write(("DIAG main loop blocked %d ms\n"):format(now - last))
        end
        last = now
      end)
      vim.system = function(cmd, opts, cb)
        if not tostring(cmd[1]):find("cargo", 1, true) then
          return system(cmd, opts, cb)
        end
        local started = vim.uv.now()
        local what = table.concat(cmd, " "):sub(1, 160)
        io.stdout:write(("DIAG cargo start @%d %s\n"):format(started, what))
        local function done(o)
          io.stdout:write(
            ("DIAG cargo +%d ms code %s: %s %s\n"):format(
              vim.uv.now() - started,
              o.code,
              what,
              (o.stderr or ""):sub(-200)
            )
          )
          if cb then
            cb(o)
          end
        end
        return system(cmd, opts, cb and done or nil)
      end
    end
    if vim.fs.basename(spec):find("agent-99", 1, true) then
      local system, t0 = vim.system, vim.uv.now()
      vim.system = function(cmd, opts, cb)
        if not tostring(cmd[1]):find("git", 1, true) then
          return system(cmd, opts, cb)
        end
        local started = vim.uv.now()
        local what = table.concat(cmd, " "):sub(1, 160)
        local function done(o)
          io.stdout:write(
            ("DIAG git @%d +%d ms code %s: %s\n"):format(started - t0, vim.uv.now() - started, o.code, what)
          )
          if cb then
            cb(o)
          end
        end
        return system(cmd, opts, cb and done or nil)
      end
    end
  end
  local harness = require("xynotest.harness")
  harness.install()
  local why = os_skip_reason()
  if why then
    io.stdout:write(("SKIP %s (%s)\n"):format(vim.fs.basename(spec), why))
    return finish({ passed = 0, failed = 0, skipped = 1 })
  end
  -- A spec may bail out at load time with helpers.skip_file(reason).
  local ok, err = xpcall(dofile, debug.traceback, spec)
  if not ok then
    if harness.is_skip(err) then
      io.stdout:write(("SKIP %s (%s)\n"):format(vim.fs.basename(spec), err.reason))
      return finish({ passed = 0, failed = 0, skipped = 1 })
    end
    io.stdout:write("FAIL loading " .. spec .. "\n")
    for l in tostring(err):gmatch("[^\n]+") do
      io.stdout:write("       " .. l .. "\n")
    end
    return finish({ passed = 0, failed = 1, skipped = 0 })
  end
  finish(harness.run())
end

-- The config's own VimEnter work must be done before a test looks at it.
vim.api.nvim_create_autocmd("VimEnter", {
  once = true,
  callback = function()
    vim.schedule(function()
      local ok, e = xpcall(main, debug.traceback)
      if not ok then
        io.stdout:write("FAIL runner: " .. tostring(e) .. "\n")
        io.stdout:flush()
        vim.cmd("cquit 2")
      end
    end)
  end,
})
