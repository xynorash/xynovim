-- xyno-timeout: 900
-- cargo-nextest through a REAL neotest run (rustaceanvim adapter with config/test_adapter.lua) on
-- tests/fixtures/nextest-ws: two crates with Err / abort / time-out / flaky / leaky / slow / ignored tests, a
-- module file with sibling test modules and doc-tests. Needs cargo-nextest; codelldb for the debug test.
-- One workspace and one language server for the whole file: the tests run in order.
local H = require("xynotest.helpers")
local T = require("config.test_ui")

local function need_nextest()
  H.need_rust()
  H.console_for_ptys()
  if vim.fn.executable("cargo-nextest") ~= 1 then
    return skip("cargo-nextest is not installed")
  end
end

local ws
--- The fixture workspace, opened once; returns its directory.
local function setup()
  if ws then
    return ws
  end
  local dir = vim.fs.joinpath(vim.uv.fs_realpath(H.tmpdir()), "ws")
  vim.fn.system({ "cp", "-r", H.fixtures .. "/nextest-ws", dir })
  vim.cmd.cd(vim.fn.fnameescape(dir))
  vim.cmd.edit(vim.fn.fnameescape(dir .. "/alpha/src/extra.rs"))
  H.very_lazy()
  H.wait_lsp("rust-analyzer", vim.api.nvim_get_current_buf(), 120000)
  local status = require("xyno_rust.lsp_status")
  H.wait_for(function()
    return status.component():match("^RA ready") ~= nil
  end, 120000, "rust-analyzer ready")
  ws = dir
  return dir
end

--- Run a position through neotest; a run started before the adapter discovered the positions finds no tests
--- (and says so with an empty result), so it is retried until tests come back.
local function run_position(id, done)
  local nio = require("nio")
  id = H.native(id)
  for _ = 1, 6 do
    T.state.run = nil
    nio.run(function()
      require("neotest").run.run(id)
    end)
    local ok = pcall(H.wait_for, function()
      return T.state.run and done(T.state.run.parsed)
    end, 60000, "the results to come back")
    if ok then
      return T.state.run
    end
  end
  error("neotest never ran " .. id .. ": " .. vim.inspect(T.state.run and T.state.run.parsed.summary))
end

local function panel_text()
  local w = T.state.win
  if not (w and vim.api.nvim_win_is_valid(w)) then
    return nil
  end
  return table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), 0, -1, false), "\n")
end

local function test_of(parsed, binary, name)
  for _, t in ipairs(parsed.tests) do
    if t.crate == binary and t.name == name then
      return t
    end
  end
end

describe("nextest through neotest (tests/fixtures/nextest-ws)", function()
  local dir
  before_each(need_nextest)

  it("run file: every test of a module file runs, not only one of its modules", function()
    dir = setup()
    local run = run_position(dir .. "/alpha/src/extra.rs", function(p)
      return #p.tests > 0
    end)
    for _, name in ipairs({ "extra::top_level", "extra::one::works", "extra::two::works" }) do
      H.eq("passed", (test_of(run.parsed, "alpha", name) or {}).status, name)
    end
    H.eq(3, run.parsed.summary.passed)
  end)

  it("run all: one run of the workspace and its doc-tests; Err and abort fail, ignored is skipped", function()
    dir = setup()
    T.close()
    local run = run_position(dir, function(p)
      return p.summary.failed >= 11
    end)
    local p = run.parsed
    H.eq({ 11, 18, 2 }, { p.summary.failed, p.summary.passed, p.summary.ignored })
    H.eq("failed", test_of(p, "alpha", "tests::returns_err").status)
    H.eq("failed", test_of(p, "beta", "tests::aborts").status)
    H.eq("ignored", test_of(p, "alpha", "tests::ignored_one").status)
    H.eq("passed", test_of(p, "beta::bin/beta", "tests::bin_test").status)
    H.eq(11, #T.state.failed_ids)
    for _, suffix in ipairs({ "::tests::returns_err", "::tests::aborts", "::double" }) do
      H.ok(
        vim.iter(T.state.failed_ids):any(function(id)
          return vim.endswith(id, suffix)
        end),
        "neotest has a failed position " .. suffix
      )
    end
    local text = H.wait_for(panel_text, 30000, "the panel")
    H.match(text, "nextest profile default", true)
  end)

  it("the picked profile runs, with the project's retries and time limits", function()
    T.close()
    vim.env.NEXTEST_PROFILE = "ci"
    local run = run_position(dir .. "/beta/src/lib.rs", function(p)
      return p.profile == "ci"
    end)
    vim.env.NEXTEST_PROFILE = nil
    H.eq({ "passed", true }, {
      test_of(run.parsed, "beta", "tests::flaky").status,
      test_of(run.parsed, "beta", "tests::flaky").flaky,
    })
    H.eq({ "failed", true }, {
      test_of(run.parsed, "beta", "tests::hangs").status,
      test_of(run.parsed, "beta", "tests::hangs").timed_out,
    })
    H.match(H.wait_for(panel_text, 30000, "the panel"), "nextest profile ci", true)
  end)

  it("tests are marked while the run is still going", function()
    T.close()
    local nio = require("nio")
    local live = {}
    local results_of = require("config.test_adapter").live_results
    require("config.test_adapter").live_results = function(lines, ids)
      local found = results_of(lines, ids)
      for id, r in pairs(found) do
        live[#live + 1] = { id = id, status = r.status, done = T.state.run ~= nil }
      end
      return found
    end
    T.state.run = nil
    nio.run(function()
      require("neotest").run.run(H.native(dir .. "/beta/src/lib.rs"))
    end)
    H.wait_for(function()
      return T.state.run ~= nil
    end, 60000, "the run to finish")
    require("config.test_adapter").live_results = results_of
    H.ok(#live >= 5, "marks arrived: " .. #live)
    for _, m in ipairs(live) do
      H.eq(false, m.done, "before the run ended: " .. m.id)
    end
  end)

  it("one test runs alone, also when it is ignored", function()
    T.close()
    local run = run_position(dir .. "/alpha/src/lib.rs::tests::ignored_one", function(p)
      return #p.tests > 0
    end)
    H.eq(1, #run.parsed.tests)
    H.eq({ "tests::ignored_one", "passed" }, { run.parsed.tests[1].name, run.parsed.tests[1].status })
  end)

  it("debug a test: the breakpoint is hit and the failure comes back with its output", function()
    if vim.fn.executable(vim.fn.stdpath("data") .. "/mason/bin/codelldb") ~= 1 then
      return skip("codelldb is not installed")
    end
    T.close()
    vim.cmd.only()
    vim.cmd.edit(vim.fn.fnameescape(dir .. "/alpha/src/lib.rs"))
    require("lazy").load({ plugins = { "nvim-dap" } })
    local dap = require("dap")
    local line
    for i, l in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
      if l:find("probing before the check", 1, true) then
        line = i
      end
    end
    vim.api.nvim_win_set_cursor(0, { line, 0 })
    dap.set_breakpoint()
    local stops, frame_line = 0, nil
    dap.listeners.after.event_stopped.xynotest = function(session)
      stops = stops + 1
      vim.defer_fn(function()
        if stops == 1 and session.current_frame then
          frame_line = session.current_frame.line
        end
        dap.continue()
      end, 1000)
    end
    local function step(x)
      local f = io.open(os.getenv("XYNO_STEPS") or "steps.log", "a")
      f:write(os.date("%H:%M:%S ") .. x .. "\n")
      f:close()
    end
    dap.set_log_level("TRACE")
    local last, dumps = vim.uv.hrtime(), 0
    local tick = vim.uv.new_timer()
    tick:start(500, 1000, function()
      last = vim.uv.hrtime()
    end)
    if os.getenv("XYNO_HOOK") then
      jit.off()
      jit.flush()
      debug.sethook(function()
        if dumps < 12 and vim.uv.hrtime() - last > 20e9 then
          dumps = dumps + 1
          last = vim.uv.hrtime() - 19e9 -- again in a second
          step("HOOK " .. debug.traceback())
          local i = debug.getinfo(2, "nSl")
          step("HOOKFN " .. vim.inspect(i and { i.name, i.short_src, i.currentline }))
        end
      end, "", 100000)
    end
    for _, ev in ipairs({ "event_initialized", "event_output", "event_stopped", "event_continued", "event_exited", "event_terminated", "launch", "disconnect" }) do
      dap.listeners.after[ev].xynoprobe = function(_, a, b)
        step(ev .. " " .. vim.inspect(a, { newline = " ", indent = "" }):sub(1, 300) .. " " .. vim.inspect(b, { newline = " ", indent = "" }):sub(1, 300))
      end
    end
    dap.listeners.on_config.xynoprobe = function(c)
      step("config " .. vim.inspect(c, { newline = " ", indent = "" }):sub(1, 1500))
      return c
    end
    for _, n in ipairs({ "inputlist", "input", "confirm" }) do
      local real = vim.fn[n]
      vim.fn[n] = function(...)
        step("PROMPT " .. n .. " " .. vim.inspect({ ... }):sub(1, 800) .. debug.traceback())
        return real(...)
      end
    end
    local real_select = vim.ui.select
    vim.ui.select = function(items, o, cb)
      step("SELECT " .. vim.inspect(o):sub(1, 400) .. debug.traceback())
      return real_select(items, o, cb)
    end
    local real_continue = dap.continue
    dap.continue = function(...)
      local s = dap.session()
      step("continue: session=" .. tostring(s ~= nil) .. " stopped_thread=" .. tostring(s and s.stopped_thread_id))
      return real_continue(...)
    end
    step("run")
    T.state.run = nil
    require("nio").run(function()
      require("neotest").run.run({ H.native(dir .. "/alpha/src/lib.rs") .. "::tests::vec_mismatch", strategy = "dap" })
    end)
    H.wait_for(function()
      return T.state.run ~= nil
    end, 180000, "the debugged test to finish")
    step("results in")
    tick:stop()
    dap.listeners.after.event_stopped.xynotest = nil
    dap.clear_breakpoints()
    H.eq(line, frame_line, "stopped at the breakpoint")
    local t = T.state.run.parsed.tests[1]
    H.eq({ "tests::vec_mismatch", "failed" }, { t.name, t.status })
    H.match(table.concat(t.output, "\n"), "probing before the check", true)
    H.ok(T.assert_diff(t.output), "the assert diff")
  end)
end)
