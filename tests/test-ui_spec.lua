-- lua/config/test_ui.lua: the test results panel (parse, assert diff, render, folds, nextest profiles,
-- lcov total). Every input is REAL output: cargo-test.txt from a copy of demo/netwatch with three failing
-- tests and a failing doc-test; nextest*.txt and cargo-test-ws.txt from tests/fixtures/nextest-ws (two
-- crates, failing / panicking / aborting / slow / leaky / flaky / hanging tests and doc-tests), written by
-- tests/fixtures/test-output/capture.sh with cargo-nextest 0.9.152.
local H = require("xynotest.helpers")
local T = require("config.test_ui")

local function read(name)
  return table.concat(vim.fn.readfile(H.fixtures .. "/test-output/" .. name), "\n")
end

local function by_name(p, name)
  for _, t in ipairs(p.tests) do
    if t.name == name then
      return t
    end
  end
end

describe("parse: cargo test", function()
  local p = T.parse(read("cargo-test.txt"))

  it("reads every test with its status, across the lib, integration and doc-test binaries", function()
    H.eq("libtest", p.format)
    H.eq("passed", by_name(p, "tests::parses_lists_and_ranges").status)
    H.eq("failed", by_name(p, "more::vec_mismatch").status)
    H.eq("failed", by_name(p, "src/lib.rs - double (line 140)").status)
    H.eq("passed", by_name(p, "src/lib.rs - double (line 136)").status)
    H.eq("passed", by_name(p, "reports_each_port").status)
  end)

  it("sums the `test result:` lines of all binaries", function()
    -- lib 3 passed / 3 failed, cli 2 passed, doc-tests 1 passed / 1 failed
    H.eq(6, p.summary.passed)
    H.eq(4, p.summary.failed)
    H.eq(10, p.summary.total)
  end)

  it("attaches each failed test's own output (stdout before the panic included)", function()
    local t = by_name(p, "more::vec_mismatch")
    H.eq("probing before the check", t.output[1])
    local pn = T.panic_of(t.output)
    H.eq("src/lib.rs", pn.file)
    H.eq(154, pn.line)
    H.match(pn.message, "left == right", true)
  end)
end)

local function of(p, binary, name)
  for _, t in ipairs(p.tests) do
    if t.crate == binary and t.name == name then
      return t
    end
  end
end

local function text_of(t)
  return table.concat(t.output, "\n")
end

local function counts(p)
  local c = T.count(p.tests)
  return { failed = c.failed, passed = c.passed, ignored = c.ignored }
end

--- The duration on a status line of the captured file itself (a new capture has other numbers).
local function captured_time(file, line_pattern)
  return tonumber((read(file):match("%[%s*([%d.]+)s%][^\n]*" .. line_pattern)))
end

describe("parse: nextest", function()
  local p = T.parse(read("nextest.txt"))

  it("status lines carry the time, the binary and the result of every test; counts match the Summary", function()
    H.eq("nextest", p.format)
    H.eq("default", p.profile)
    H.eq(true, p.complete)
    H.eq({ failed = 10, passed = 14, ignored = 1 }, counts(p))
    H.eq(10, p.summary.failed)
    H.eq(14, p.summary.passed)
    H.eq(captured_time("nextest.txt", "beta tests::slow_one"), of(p, "beta", "tests::slow_one").time)
    H.eq(tonumber(read("nextest.txt"):match("Summary %[%s*([%d.]+)s%]")), p.summary.time)
  end)

  it("two crates' tests of one name are two tests", function()
    H.eq("passed", of(p, "alpha", "tests::passes").status)
    H.eq("passed", of(p, "beta", "tests::passes").status)
    H.ok(of(p, "alpha::api", "adds_through_api") and of(p, "beta::api", "adds_through_api"))
    H.ok(of(p, "beta::bin/beta", "tests::bin_test"))
  end)

  it("a test's output is what it printed, without the harness report around it", function()
    local f = of(p, "alpha", "tests::vec_mismatch")
    H.eq("failed", f.status)
    H.eq("[stdout]", f.output[1])
    H.eq("probing before the check", f.output[2])
    H.ok(vim.tbl_contains(f.output, "[stderr]"), "stream headers are kept as [stderr]")
    H.no_match(text_of(f), "running 1 test", true)
    H.no_match(text_of(f), "test result:", true)
    H.no_match(text_of(f), "failures:", true)
    H.eq({}, of(p, "alpha", "tests::passes").output)
  end)

  it("a line a test printed that looks like a status line stays output", function()
    H.is_nil(of(p, "alpha", "tests::not_a_test"))
    H.match(text_of(of(p, "alpha", "tests::prints_and_passes")), "alpha tests::not_a_test", true)
  end)

  it("abort, Err result, leak, slow and ignored tests are what nextest says they are", function()
    local a = of(p, "beta", "tests::aborts")
    H.eq({ "failed", "SIGABRT" }, { a.status, a.raw_status })
    H.match(T.failure_reason(a), "aborted with signal 6", true)
    local e = of(p, "alpha", "tests::returns_err")
    H.eq("failed", e.status)
    H.eq('Error: "the operation failed"', T.failure_reason(e))
    H.eq({ "passed", true }, { of(p, "beta", "tests::leaky").status, of(p, "beta", "tests::leaky").leaky })
    H.eq({ "passed", true }, { of(p, "beta", "tests::slow_one").status, of(p, "beta", "tests::slow_one").slow })
    H.eq("ignored", of(p, "alpha", "tests::ignored_one").status)
  end)

  it("the end-of-run recap line does not duplicate or wipe the test", function()
    local n = 0
    for _, t in ipairs(p.tests) do
      if t.crate == "alpha" and t.name == "tests::vec_mismatch" then
        n = n + 1
      end
    end
    H.eq(1, n)
    H.ok(#of(p, "alpha", "tests::vec_mismatch").output > 3)
  end)

  it("assert_eq! output is found in nextest's indented stderr too", function()
    H.ok(T.assert_diff(of(p, "alpha", "tests::vec_mismatch").output), "diff")
  end)

  it("retries (profile ci): flaky passes with the failed attempt's output, a time-out fails", function()
    local ci = T.parse(read("nextest-ci.txt"))
    H.eq("ci", ci.profile)
    H.eq({ failed = 10, passed = 14, ignored = 1 }, counts(ci))
    H.eq(10, ci.summary.failed)
    H.eq(1, ci.summary.timed_out)
    local flaky = of(ci, "beta", "tests::flaky")
    H.eq({ "passed", true, 2 }, { flaky.status, flaky.flaky, flaky.tries })
    H.eq("[attempt 1: FAIL]", flaky.output[1])
    H.match(text_of(flaky), "first attempt fails", true)
    local hangs = of(ci, "beta", "tests::hangs")
    H.eq({ "failed", true, 3 }, { hangs.status, hangs.timed_out, hangs.tries })
    local aborts = of(ci, "beta", "tests::aborts")
    H.eq({ "failed", "ABRT", 3 }, { aborts.status, aborts.raw_status, aborts.tries })
    -- three identical attempts: one output
    local _, panics = text_of(of(ci, "alpha", "tests::vec_mismatch")):gsub("panicked at", "")
    H.eq(1, panics)
  end)

  it("a pty capture with colours and terminal progress escapes reads the same", function()
    local tty = T.parse(read("nextest-pty.txt"))
    H.eq(counts(p), counts(tty))
    for _, t in ipairs(tty.tests) do
      H.eq(of(p, t.crate, t.name).status, t.status, t.name)
      H.no_match(text_of(t), "\27", true)
    end
  end)

  it("a run stopped half way lists no unfinished test as passed", function()
    local whole = read("nextest-ci.txt")
    local cut = whole:sub(1, whole:find("SLOW [>", 1, true) + 80)
    local half = T.parse(cut)
    H.eq(false, half.complete)
    H.is_nil(of(half, "beta", "tests::hangs"))
  end)

  it("status line forms: counter column, skip, retry words, output indented by four", function()
    local st = T.nextest_status
    H.eq("beta", st("        FAIL [   0.010s] ( 4/24) beta tests::flaky").binary, "the (n/m) column is not the binary")
    H.eq("x::y", st("        SKIP [         ] (───) alpha x::y").name)
    H.eq("ignored", st("        SKIP [         ] alpha x::y").status)
    H.eq("failed", st("   TRY 3 TMT [   2.003s] beta tests::hangs").status)
    H.eq("failed", st("TRY 2 LKFAIL [   0.100s] beta a").status)
    H.eq("failed", st("      SIG 35 [   0.100s] beta a").status)
    H.eq("failed", st("   LEAK-FAIL [   0.300s] beta a").status)
    H.eq("passed", st("TIMEOUT-PASS [   3.000s] beta a").status)
    H.eq(true, st("        SLOW [>  1.000s] (─────) beta a").marker)
    H.eq(true, st("TRY 1 TRMNTG [>  2.000s] beta a").marker)
    H.is_nil(st("            FAIL [   9.999s] alpha tests::not_a_test"))
    H.is_nil(st("    PASS [   0.004s] alpha tests::printed_by_a_test"))
  end)

  it("a build error: no tests, the located compiler error instead", function()
    local b = T.parse(read("nextest-build-error.txt"))
    H.eq(0, #b.tests)
    H.eq(false, b.complete)
    H.eq(1, #b.errors)
    H.eq("alpha/src/lib.rs", b.errors[1].file)
    H.match(b.errors[1].message, "error[E0308]", true)
    local r = T.render({ parsed = b })
    H.match(r.lines[1], "did not run", true)
    H.no_match(r.lines[1], "0 failed", true)
    local row
    for i, l in ipairs(r.lines) do
      if l:match("^  error%[E0308%]") then
        row = i
      end
    end
    H.eq(b.errors[1].line, r.entries[row].line)
  end)
end)

describe("parse: cargo test across a workspace", function()
  local p = T.parse(read("cargo-test-ws.txt"))

  it("is read as libtest although a test printed a nextest-like line", function()
    H.eq("libtest", p.format)
    for _, t in ipairs(p.tests) do
      H.ok(t.name ~= "tests::not_a_test", "a printed line is not a test")
    end
  end)

  it("a same-named test of the next binary does not overwrite the result of the first", function()
    local n, failed = 0, 0
    for _, t in ipairs(p.tests) do
      if t.name == "tests::passes" or t.name == "adds_through_api" then
        n = n + 1
      end
      failed = failed + (t.status == "failed" and 1 or 0)
    end
    H.eq(4, n)
    H.eq(p.summary.failed, failed)
  end)

  it("--show-output: passed tests keep their output and stay passed; should_panic keeps its name", function()
    local t = by_name(p, "tests::expected_panic")
    H.eq("passed", t.status)
    H.match(text_of(t), "boom", true)
    H.eq("needs a network", by_name(p, "tests::ignored_one").reason)
  end)

  it("doc-tests are their own group, one entry each (compile_fail output included)", function()
    local n = 0
    for _, t in ipairs(p.tests) do
      if t.crate == "doc-tests" and t.name:find("alpha", 1, true) then
        n = n + 1
      end
    end
    H.eq(5, n)
  end)
end)

describe("render: a workspace", function()
  local p = T.parse(read("nextest-ci.txt"))

  it("header with the marks, one group per binary, groups with failures first", function()
    local r = T.render({ parsed = p })
    H.match(r.lines[1], "10 failed (1 timed out)  14 passed (1 slow, 1 flaky, 1 leaky)  1 skipped", true)
    H.match(r.lines[1], "nextest profile ci", true)
    local groups = {}
    for _, l in ipairs(r.lines) do
      local g = l:match("^(%S+)  %d+ failed  %d+ passed  %d+ skipped  [%d.]+s$")
      if g then
        groups[#groups + 1] = g
      end
    end
    H.eq({ "alpha", "alpha::api", "beta", "beta::api", "beta::bin/beta" }, groups)
    local text = table.concat(r.lines, "\n")
    H.match(text, "flaky (attempt 2)", true)
    H.match(text, "timed out  3 attempts", true)
    H.match(text, "SIGABRT", true)
    H.match(text, "both sides are 2", true)
  end)

  it("slowest first on demand, within each group", function()
    local r = T.render({ parsed = p, by_time = true })
    local beta = {}
    local inside = false
    for _, l in ipairs(r.lines) do
      if l:match("^beta  %d") then
        inside = true
      elseif l:match("^beta::") then
        inside = false
      elseif inside then
        beta[#beta + 1] = l:match("^%a+%s+(%S+)%s+%[beta%]")
      end
    end
    H.eq({ "tests::hangs", "tests::slow_one" }, { beta[1], beta[2] })
  end)

  it("passed tests can be hidden; failures and skips stay", function()
    local r = T.render({ parsed = p, hide_passed = true })
    local text = table.concat(r.lines, "\n")
    H.no_match(text, "\nok   ", true)
    H.match(text, "\nFAIL tests::vec_mismatch", true)
    H.match(text, "\nskip tests::ignored_one", true)
  end)
end)

describe("assert_eq! diff", function()
  local p = T.parse(read("cargo-test.txt"))

  it("a Vec is compared element by element: only the differing element is marked", function()
    local d = T.assert_diff(by_name(p, "more::vec_mismatch").output)
    H.eq("eq", d.kind)
    H.eq("ports differ", d.message)
    local signs = vim.tbl_map(function(x)
      return x.sign .. x.text:gsub("^%s+", "")
    end, d.diff)
    H.eq(
      { "-3", "+4" },
      vim.tbl_filter(function(s)
        return s:sub(1, 1) ~= " "
      end, signs)
    )
    H.ok(#d.diff > 3, "unchanged elements are kept as context")
  end)

  it("two strings: both lines with the differing span", function()
    local d = T.assert_diff(by_name(p, "more::string_mismatch").output)
    H.eq(2, #d.diff)
    H.eq('"connection refused"', d.diff[1].text)
    local l, r = d.diff[1], d.diff[2]
    H.eq("refused", l.text:sub(l.span[1] + 1, l.span[2]))
    H.eq("reset", r.text:sub(r.span[1] + 1, r.span[2]))
  end)

  it("a doc-test failure has one too; a plain panic and a pass have none", function()
    H.ok(T.assert_diff(by_name(p, "src/lib.rs - double (line 140)").output))
    H.is_nil(T.assert_diff(by_name(p, "more::plain_panic").output))
  end)

  it("nested structs break into one token per line and diff structurally", function()
    local out = {
      "assertion `left == right` failed",
      '  left: Cfg { name: "a", ports: [1, 2], on: true }',
      ' right: Cfg { name: "a", ports: [1, 3], on: true }',
    }
    local d = T.assert_diff(out)
    local changed = vim.tbl_filter(function(x)
      return x.sign ~= " "
    end, d.diff)
    H.eq({ "-", "+" }, { changed[1].sign, changed[2].sign })
    H.eq("2", vim.trim(changed[1].text))
    H.eq("3", vim.trim(changed[2].text))
  end)

  it("assert_ne! is recognised", function()
    local d = T.assert_diff({ "assertion `left != right` failed", "  left: 1", " right: 1" })
    H.eq("ne", d.kind)
  end)

  it("commas and brackets inside quoted strings do not split", function()
    H.eq({ '"a, b [c]"' }, T.pretty('"a, b [c]"'))
  end)
end)

describe("render", function()
  local p = T.parse(read("cargo-test.txt"))
  local r = T.render({ parsed = p, wall = 2.5, profile = "ci", coverage = { pct = 87.25, found = 80 } })
  local text = table.concat(r.lines, "\n")

  it("header: counts, time, profile, coverage; failure summary lists each failed test with file:line", function()
    H.match(r.lines[1], "4 failed  6 passed", true)
    -- one duration, not the runner's and the wall clock's side by side
    H.match(r.lines[1], "took 2.500s", true)
    H.eq(1, select(2, r.lines[1]:gsub("%d+%.%d+s", "")), r.lines[1])
    H.match(r.lines[1], "nextest profile ci", true)
    H.match(r.lines[1], "coverage 87.2%", true)
    H.match(text, "FAIL more::vec_mismatch  src/lib.rs:154  assert_eq!: ports differ", true)
    H.match(text, "FAIL more::plain_panic  src/lib.rs:165  index out of bounds", true)
  end)

  it("failed tests come first, passed ones after, each failed one has an open fold with its output", function()
    local first_fail, first_ok
    for i, l in ipairs(r.lines) do
      if l:match("^FAIL ") then
        first_fail = first_fail or i
      end
      if l:match("^ok   ") then
        first_ok = first_ok or i
      end
    end
    H.ok(first_fail < first_ok)
    local open = 0
    for _, f in ipairs(r.folds) do
      if f.open then
        open = open + 1
      end
    end
    H.eq(4, open)
  end)

  it("the diff block uses DiffDelete / DiffAdd", function()
    local groups = {}
    for _, h in ipairs(r.hl) do
      groups[h[4]] = true
    end
    H.ok(groups.DiffDelete and groups.DiffAdd and groups.DiffText)
  end)
end)

describe("test history", function()
  after_each(function()
    T.close()
    T.state.history = {}
  end)

  it("an earlier run can be brought back into the panel; only the last ten are kept", function()
    local first = { parsed = T.parse(read("cargo-test.txt")) }
    local second = { parsed = T.parse(read("nextest.txt")) }
    T.state.history = {}
    for _ = 1, 9 do
      T.remember(second)
    end
    T.remember(first)
    T.remember(second)
    H.eq(10, #T.state.history)
    local select = vim.ui.select
    local offered
    vim.ui.select = function(items, opts, choose)
      offered = vim.tbl_map(opts.format_item, items)
      choose(items[2])
    end
    T.pick_run()
    vim.ui.select = select
    H.match(offered[2], "4 failed  6 passed", true)
    H.eq(first, T.state.run)
    H.match(table.concat(vim.api.nvim_buf_get_lines(T.state.buf, 0, -1, false), "\n"), "more::vec_mismatch", true)
  end)
end)

describe("panel window (real grid)", function()
  after_each(function()
    T.close()
  end)
  it("opens a bottom split with the failures expanded and passed output folded", function()
    local p = T.parse(read("cargo-test.txt"))
    T.show({ parsed = p, wall = 1 }, { enter = true })
    local w = T.state.win
    H.ok(vim.api.nvim_win_is_valid(w))
    local b = vim.api.nvim_win_get_buf(w)
    local lines = vim.api.nvim_buf_get_lines(b, 0, -1, false)
    local row
    for i, l in ipairs(lines) do
      if l:match("^FAIL more::vec_mismatch") then
        row = i
      end
    end
    H.ok(row)
    -- the fold under the failed test is open: its first output line is visible
    vim.api.nvim_win_call(w, function()
      H.eq(-1, vim.fn.foldclosed(row + 1), "fold under a failed test is open")
    end)
    -- an `ok` row has no output
    H.eq(false, vim.bo[b].modifiable)
  end)

  it("a fold with output of a passing test (--success-output) starts closed", function()
    local p = T.parse(
      "test a ... ok\n\ntest result: ok. 1 passed; 0 failed; 0 ignored; 0 measured; 0 filtered out; finished in 0.00s\n"
    )
    p.tests[1].output = { "hello", "world" }
    T.show({ parsed = p }, { enter = true })
    local w = T.state.win
    local b = vim.api.nvim_win_get_buf(w)
    local row
    for i, l in ipairs(vim.api.nvim_buf_get_lines(b, 0, -1, false)) do
      if l:match("^ok   a") then
        row = i
      end
    end
    vim.api.nvim_win_call(w, function()
      H.ok(vim.fn.foldclosed(row + 1) ~= -1, "closed")
    end)
  end)
end)

describe("nextest profiles, lcov total", function()
  it("lists the profiles of .config/nextest.toml, default first", function()
    local dir = H.tmpdir()
    vim.fn.mkdir(dir .. "/.config", "p")
    vim.fn.writefile(
      { "[profile.ci]", "retries = 2", '[profile."slow-net"]', "[profile.default]" },
      dir .. "/.config/nextest.toml"
    )
    H.eq({ "default", "ci", "slow-net" }, T.profiles(dir))
    H.eq({ "default" }, T.profiles(H.tmpdir()))
  end)

  it("lcov: totals and the weakest file first", function()
    local f = H.tmpdir() .. "/lcov.info"
    vim.fn.writefile({ "SF:/a.rs", "LF:10", "LH:10", "end_of_record", "SF:/b.rs", "LF:10", "LH:5", "end_of_record" }, f)
    local s = T.lcov_summary(f)
    H.eq(75, s.pct)
    H.eq("/b.rs", s.files[1].path)
    H.is_nil(T.lcov_summary("/nonexistent"))
  end)
end)

describe(
  "parse: --nocapture output (what neotest's rustaceanvim adapter captures: ANSI, OSC, CR, no per-test sections)",
  function()
    local p = T.parse(read("neotest-nocapture.txt"))
    it("panic blocks are attributed to the test named by the thread", function()
      H.eq("libtest", p.format)
      H.eq(4, #p.tests)
      local v = by_name(p, "tests::vec_mismatch")
      H.eq("failed", v.status)
      H.match(table.concat(v.output, "\n"), "left: [1, 2, 3]", true)
      local d = T.assert_diff(v.output)
      H.eq("ports differ", d.message)
      H.eq("passed", by_name(p, "tests::doubles").status)
      H.eq("failed", by_name(p, "tests::plain_panic").status, "status word glued to the test's own print")
      H.eq(3, p.summary.failed)
      H.eq(1, p.summary.passed)
    end)
    it("no escape sequence survives into the output lines", function()
      for _, t in ipairs(p.tests) do
        for _, l in ipairs(t.output) do
          H.no_match(l, "\27", true)
          H.no_match(l, "\r", true)
        end
      end
    end)
  end
)

describe("doc-test failures point at the doc comment, not the generated file", function()
  it("src/lib.rs - double (line 140) -> src/lib.rs:140", function()
    local p = T.parse(read("cargo-test.txt"))
    local r = T.render({ parsed = p })
    H.match(table.concat(r.lines, "\n"), "FAIL src/lib.rs - double (line 140)  src/lib.rs:140", true)
  end)
end)

describe("lcov total from a real cargo-llvm-cov report", function()
  it(
    "tests/fixtures/test-output/lcov.info (failing-tests, one failing run): lines found / hit and the percentage",
    function()
      local s = T.lcov_summary(H.fixtures .. "/test-output/lcov.info")
      H.eq(1, #s.files)
      H.eq("/work/failing-tests/src/lib.rs", s.files[1].path)
      H.ok(s.found > 0 and s.hit > 0 and s.hit < s.found, vim.inspect({ s.found, s.hit }))
      H.eq(s.hit / s.found * 100, s.pct)
    end
  )
end)

-- Windows runs tests in a pseudo console that repaints instead of passing bytes on. The two streams are what
-- neotest wrote on windows-latest (Neovim 0.12.5, cargo-nextest 0.9.152, a screen of 76 x 20) for
-- tests/fixtures/failing-tests.
describe("a run through a Windows pseudo console (ConPTY)", function()
  local function raw(name)
    local f = assert(io.open(H.fixtures .. "/test-output/" .. name, "rb"))
    local s = f:read("*a")
    f:close()
    return s
  end
  local want = {
    ["tests::string_mismatch"] = { 35, "assertion `left == right` failed" },
    ["tests::vec_mismatch"] = { 30, "assertion `left == right` failed: ports differ" },
    ["tests::plain_panic"] = { 41, "index out of bounds: the len is 0 but the index is 3" },
  }

  for _, name in ipairs({ "conpty-nextest.txt", "conpty-cargo.txt" }) do
    it(name .. ": every failure has its location and message, and wrapped lines are whole", function()
      local stream = raw(name)
      H.ok(T.is_conpty(stream))
      local text = T.conpty_text(stream, 20, 76)
      H.no_match(text, "\27", true)
      H.match(text, "test tests::vec_mismatch ...", true)
      H.match(text, "finished in 0.00s", true)
      local p = T.parse(text)
      H.eq(1, p.summary.passed)
      H.eq(3, p.summary.failed)
      local seen = 0
      for _, t in ipairs(p.tests) do
        if want[t.name] then
          local pn = T.panic_of(t.output)
          H.ok(pn, t.name .. " has no panic: " .. vim.inspect(t.output))
          H.eq({ "src\\lib.rs", want[t.name][1], want[t.name][2] }, { pn.file, pn.line, pn.message }, t.name)
          seen = seen + 1
        end
      end
      H.eq(3, seen)
    end)
  end

  it("moves, erases, wide characters and wrapped lines", function()
    H.eq("ab\n\n  cd", T.conpty_text("ab\27[3;3Hcd", 24, 80))
    H.eq("axy", T.conpty_text("abc\r\27[Cxy", 24, 80))
    H.eq("ab", T.conpty_text("abcdef\r\27[2C\27[K", 24, 80))
    H.eq("漢x!", T.conpty_text("漢字\r\27[2Cx!\27[K", 24, 80))
    -- a screen of 2 rows that scrolled: row 1 is then the second line
    H.eq("one\nTWO\nthree", T.conpty_text("one\r\ntwo\r\nthree\27[1;1HTWO", 2, 80))
    -- 5 columns: the long line is one line, and the row after it is the third of the screen
    H.eq("abcdefgh\nnext", T.conpty_text("abcdefgh\r\nnext", 24, 5))
    H.eq("abcdefgh\nNext", T.conpty_text("abcdefgh\r\nnext\27[3;1HN", 24, 5))
    -- ConPTY's way of finishing a line that reached the last column: back to it, and write on
    H.eq("abcdefg", T.conpty_text("abcde\r\n\27[1;5Hefg", 24, 5))
    H.ok(not T.is_conpty("running 1 test\n"))
  end)
end)
