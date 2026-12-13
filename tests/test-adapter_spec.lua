-- lua/config/test_adapter.lua: the test command and the statuses neotest gets. No cargo here: the results are
-- read from the REAL captured outputs of tests/fixtures/nextest-ws (tests/fixtures/test-output/capture.sh); the
-- live run of the same crate through neotest is tests/test-ui-neotest_spec.lua.
local H = require("xynotest.helpers")
local A = require("config.test_adapter")

local root = "/ws"

--- A test position as `A.test_info` describes it.
local function info(binary, name, extra)
  return vim.tbl_extend("force", {
    id = binary .. "|" .. name,
    path = root .. "/alpha/src/lib.rs",
    range = { 40, 0, 45, 0 },
    name = name,
    binary = binary,
    flags = { "--package", binary, "--lib" },
  }, extra or {})
end

--- neotest's `results` of a run whose output is `text`.
local function results(text, code, infos, x)
  local log = vim.fn.tempname()
  vim.fn.writefile(vim.split(text, "\n", { plain = true }), log)
  local positions = vim.tbl_map(function(i)
    return { id = i.id }
  end, infos)
  local spec = {
    context = {
      pos_id = "file",
      xyno = vim.tbl_extend("force", { infos = infos, positions = positions, root = root }, x or {}),
    },
  }
  return A.results(spec, { code = code, output = log })
end

local function captured(name)
  return table.concat(vim.fn.readfile(H.fixtures .. "/test-output/" .. name), "\n")
end

local function alpha_infos()
  local out = {}
  for _, n in ipairs({ "passes", "vec_mismatch", "returns_err", "multiline_message", "ignored_one" }) do
    out[#out + 1] = info("alpha", "tests::" .. n)
  end
  return out
end

describe("cargo target flags", function()
  it("name the nextest binary", function()
    H.eq("alpha", A.binary_id({ "--package", "alpha", "--lib" }))
    H.eq("alpha::api", A.binary_id({ "--package", "alpha", "--test", "api", "--all-features" }))
    H.eq("beta::bin/beta", A.binary_id({ "-p", "beta", "--bin", "beta" }))
    H.eq("beta::example/x", A.binary_id({ "--package", "beta@0.1.0", "--example", "x" }))
  end)

  it("of several tests are merged: every package and target once", function()
    local flags = A.merge_flags({
      { flags = { "--package", "p", "--lib", "--features", "a" } },
      { flags = { "--package", "p", "--lib", "--features", "a" } },
      { flags = { "--package", "p", "--bin", "p", "--features", "a" } },
    })
    H.eq({ "--package", "p", "--lib", "--features", "a", "--bin", "p" }, flags)
  end)
end)

describe("commands", function()
  local flags = { "--package", "p", "--lib", "--all-features" }

  it("nextest: the project's configuration stays in force, names are exact, output is asked for", function()
    local cmd = A.nextest_command(flags, { "tests::a", "tests::b" }, {})
    local line = table.concat(cmd, " ")
    H.match(line, "cargo nextest run --package p --lib --all-features --no-fail-fast", true)
    H.match(line, "--success-output immediate", true)
    H.match(line, "-- --exact tests::a tests::b", true)
    H.no_match(line, "--config-file", true)
    H.no_match(line, "--profile", true)
    H.no_match(line, "--include-ignored", true)
  end)

  it("nextest, one test: it runs even when ignored or left out by the default filter", function()
    local line = table.concat(A.nextest_command(flags, { "tests::a" }, { single = true }), " ")
    H.match(line, "--ignore-default-filter -- --exact tests::a --include-ignored", true)
  end)

  it("nextest, everything: skipped tests are listed; cargo's --profile is --cargo-profile", function()
    local cmd = A.nextest_command({ "--workspace", "--profile", "rel" }, {}, { all = true, profile = "default" })
    local line = table.concat(cmd, " ")
    H.match(line, "--workspace --cargo-profile rel", true)
    H.match(line, "--status-level skip", true)
    H.match(line, "--profile default", true)
    H.eq("immediate", cmd[#cmd - 2], "no name filter")
  end)

  it("cargo test (no nextest): exact names, every test's output kept", function()
    H.eq(
      { "cargo", "test", "--package", "p", "--lib", "--all-features", "--no-fail-fast", "--", "--exact", "tests::a" },
      vim.list_slice(A.cargo_test_command(flags, { "tests::a" }, {}), 1, 10)
    )
    H.eq("--show-output", table.remove(A.cargo_test_command(flags, {}, {})))
  end)

  it("doc-tests: the package and the build configuration, no target selection", function()
    H.eq(
      { "cargo", "test", "--doc", "--package", "p", "--all-features", "--no-fail-fast", "--", "f", "--show-output" },
      A.doctest_command(flags, { "f" })
    )
  end)
end)

describe("the Run codelens / testables command", function()
  local function line(args)
    return table.concat(A.runnable_command(args), " ")
  end

  it("one test: exact, output shown, no config file or profile of its own", function()
    H.eq(
      "nextest run --package p --lib --all-features --no-fail-fast --no-capture --ignore-default-filter"
        .. " -- --exact tests::a --include-ignored",
      line({
        "test",
        "--package",
        "p",
        "--lib",
        "--all-features",
        "--",
        "tests::a",
        "--exact",
        "--nocapture",
        "--include-ignored",
      })
    )
  end)

  it("a module or a whole target: the filter as it is, the crate root none", function()
    H.eq(
      "nextest run --package p --lib --no-fail-fast -- tests",
      line({ "test", "--package", "p", "--lib", "--", "tests", "--nocapture" })
    )
    H.eq(
      "nextest run --package p --test api --no-fail-fast",
      line({ "test", "--package", "p", "--test", "api", "--", "", "--show-output" })
    )
  end)

  it("rustaceanvim uses it: its runnables command keeps the project's settings", function()
    if vim.fn.executable("cargo-nextest") ~= 1 then
      return skip("cargo-nextest is not installed")
    end
    A.wrap_rustaceanvim()
    local out =
      require("rustaceanvim.overrides").maybe_nextest_transform({ "test", "--package", "p", "--", "t::a", "--exact" })
    H.no_match(table.concat(out, " "), "--config-file", true)
    H.match(table.concat(out, " "), "-- --exact t::a", true)
  end)
end)

describe("live marks while a run is going", function()
  local T = require("config.test_ui")
  local ids = {
    [T.key("alpha", "tests::passes")] = "A",
    [T.key("beta", "tests::flaky")] = "F",
    ["tests::passes"] = false,
    ["tests::plain"] = "P",
  }

  it("a status line marks its test, colours or not; progress, skips and test output mark nothing", function()
    H.eq(
      { A = { status = "passed" }, F = { status = "failed" } },
      A.live_results({
        "\27[32;1m        PASS\27[0m [   0.004s] \27[35;1malpha\27[0m tests::passes\r",
        "        SLOW [>  1.000s] beta tests::flaky",
        "  TRY 1 FAIL [   0.018s] beta tests::flaky",
        "            PASS [   0.004s] beta tests::flaky",
        "        SKIP [         ] alpha tests::passes",
      }, ids)
    )
  end)

  it("cargo test: by name, never for a name two binaries share", function()
    H.eq(
      { P = { status = "failed" } },
      A.live_results({ "test tests::plain ... FAILED", "test tests::passes ... ok" }, ids)
    )
  end)
end)

describe("results from a nextest run's output", function()
  it("Err and abort fail, ignored is skipped, every failure has a message, a line and its own output", function()
    local infos = alpha_infos()
    infos[#infos + 1] = info("beta", "tests::aborts", { path = root .. "/beta/src/lib.rs" })
    local r = results(captured("nextest.txt"), 100, infos)
    H.eq("passed", r["alpha|tests::passes"].status)
    H.eq("failed", r["alpha|tests::returns_err"].status)
    H.eq("failed", r["beta|tests::aborts"].status)
    H.eq("skipped", r["alpha|tests::ignored_one"].status)
    local v = r["alpha|tests::vec_mismatch"]
    H.eq("failed", v.status)
    H.match(v.errors[1].message, "assert_eq!: ports differ", true)
    H.match(v.errors[1].message, "left: [1, 2, 3]", true)
    local panic_line = tonumber(captured("nextest.txt"):match("tests::vec_mismatch' %(%d+%) panicked at [^:]+:(%d+)"))
    H.eq(panic_line - 1, v.errors[1].line)
    local own = table.concat(vim.fn.readfile(v.output), "\n")
    H.match(own, "probing before the check", true)
    H.no_match(own, "multiline", true)
    H.eq({ binary = "alpha", name = "tests::vec_mismatch" }, v.xyno_test)
    H.eq("failed", r.file.status)
    H.ok(r.file.xyno_run.parsed.tests)
  end)

  it("a build error fails the position and runs no test: nothing is marked passed or failed", function()
    local r = results(captured("nextest-build-error.txt"), 101, alpha_infos())
    H.eq("failed", r.file.status)
    H.match(r.file.short, "error[E0308]", true)
    for _, i in ipairs(alpha_infos()) do
      H.eq("skipped", r[i.id].status, i.id)
    end
  end)

  it("a stopped run: what did not run is counted as not run, not as ignored", function()
    local whole = captured("nextest-ci.txt")
    local cut = whole:sub(1, whole:find("SLOW [>", 1, true) + 80)
    local r = results(cut, 129, { info("beta", "tests::hangs"), info("beta", "tests::flaky") })
    H.eq("skipped", r["beta|tests::hangs"].status)
    local s = r.file.xyno_run.parsed.summary
    H.eq(1, s.not_run)
    for _, t in ipairs(r.file.xyno_run.parsed.tests) do
      H.ok(not (t.name == "tests::hangs" and t.crate == "beta"), "not listed as a result")
    end
  end)

  it("a debugged test without any output is judged by the exit code", function()
    local r = results("", 101, { info("alpha", "tests::x") }, { dap = true })
    H.eq("failed", r["alpha|tests::x"].status)
    r = results("", 0, { info("alpha", "tests::x") }, { dap = true })
    H.eq("passed", r["alpha|tests::x"].status)
  end)

  -- Windows: LLDB has no pseudo terminal for the program, and codelldb applies `stdio` to a terminal only, so the
  -- streams of a debugged test are redirected by LLDB's own settings and read back
  it("a debugged program's streams are redirected to two files by LLDB itself", function()
    local config = { type = "codelldb", preRunCommands = { "settings set target.auto-source-map-relative true" } }
    local kept = config.preRunCommands
    local files = A.capture_output(config)
    H.eq(2, #files)
    H.ok(files[1] ~= files[2], "one file opened twice would be overwritten")
    H.eq({
      "settings set target.auto-source-map-relative true",
      ('settings set target.output-path "%s"'):format(vim.fs.normalize(files[1])),
      ('settings set target.error-path "%s"'):format(vim.fs.normalize(files[2])),
    }, config.preRunCommands)
    H.eq(1, #kept, "the config's own list is not changed")
    H.is_nil(config.stdio)
  end)

  it("a debugged test's output is read from the files its streams went to, which are removed", function()
    local out, err = vim.fn.tempname(), vim.fn.tempname()
    vim.fn.writefile({ "", "running 1 test", "probing before the check\r", "test tests::x ... FAILED" }, out)
    vim.fn.writefile({ "thread 'tests::x' panicked at src\\lib.rs:41:9:\r", "boom\r" }, err)
    local r = results("", 101, { info("alpha", "tests::x") }, { dap = true, stdio = { out, err } })
    H.eq("failed", r["alpha|tests::x"].status)
    local shown = table.concat(r.file.xyno_run.parsed.tests[1].output, "\n")
    H.match(shown, "probing before the check", true)
    H.match(shown, "boom", true)
    H.no_match(shown, "\r", true)
    H.is_nil(vim.uv.fs_stat(out))
    H.is_nil(vim.uv.fs_stat(err))
  end)

  it("a doc-test position takes the result of the blocks inside its item, the line of the failing one", function()
    local doc = info("alpha", "double", { id = "double", doc = true, binary = nil, range = { 3, 0, 25, 0 } })
    local r = results(captured("cargo-test-ws.txt"), 101, { doc })
    H.eq("failed", r.double.status)
    local line = tonumber(captured("cargo-test-ws.txt"):match("double %(line (%d+)%) %.%.%. FAILED"))
    H.eq(line - 1, r.double.errors[1].line)
  end)

  it("a doc-test named with backslashes (cargo on Windows) belongs to its position too", function()
    local doc = info("alpha", "double", { id = "double", doc = true, binary = nil, range = { 3, 0, 25, 0 } })
    local text = captured("cargo-test-ws.txt"):gsub("src/lib%.rs %- ", "src\\lib.rs - ")
    H.match(text, "src\\lib.rs - double", true)
    local r = results(text, 101, { doc })
    H.eq("failed", r.double.status)
  end)
end)

describe("results of a run in a Windows pseudo console", function()
  it("are read from what the screen showed, and the log is rewritten as text", function()
    local f = assert(io.open(H.fixtures .. "/test-output/conpty-nextest.txt", "rb"))
    local stream = f:read("*a")
    f:close()
    local log = vim.fn.tempname()
    local out = assert(io.open(log, "wb"))
    out:write(stream)
    out:close()
    local i = info("failing-tests", "tests::vec_mismatch")
    local pty = { width = 76, height = 20 } -- the size of the run that wrote the stream
    local spec =
      { context = { pos_id = "file", xyno = { infos = { i }, positions = { { id = i.id } }, root = root, pty = pty } } }
    local r = A.results(spec, { code = 100, output = log })
    H.eq("failed", r[i.id].status)
    H.eq(29, r[i.id].errors[1].line)
    H.match(r[i.id].errors[1].message, "ports differ", true)
    local text = table.concat(vim.fn.readfile(log), "\n")
    H.no_match(text, "\27", true)
    H.match(text, "finished in 0.00s", true)
  end)
end)
