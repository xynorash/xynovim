-- What xynovim changes in rustaceanvim's neotest adapter. Run for real against cargo-nextest, the stock adapter
--   * passed its own `--profile` and `--config-file`: the project's .config/nextest.toml (retries, timeouts,
--     leak rules, default filter) and the picked profile were ignored;
--   * ran "this file" as one module filter picked among the file's modules: the other tests did not run and the
--     file was still reported passed;
--   * ran a single test by substring (`tests::a` also ran `tests::a_b`);
--   * reported a test that returned `Err`, aborted or timed out as skipped, and so every failing doc-test;
--   * read one junit.xml that all runs of a project share (stale after a build error, overwritten by the files
--     neotest runs side by side).
-- So the command is built here and the results come from the run's own output, through the parser of the
-- results panel (config/test_ui.lua): the signs, the summary window and the panel cannot disagree.
local M = {}

local function ui()
  return require("config.test_ui")
end

local live_stream -- defined below, next to the reading of the output

--- Whether tests run through cargo-nextest (rustaceanvim's own rule).
function M.use_nextest()
  local ok, config = pcall(require, "rustaceanvim.config.internal")
  return vim.fn.executable("cargo-nextest") == 1
    and (not ok or (config.tools.enable_nextest ~= false and not config.tools.cargo_override))
end

--- What rust-analyzer's runnable says about a test position, or nil (no runnable, not a cargo one).
function M.test_info(data)
  local runnable = data.runnable
  if not runnable then
    return nil
  end
  local cargo = require("rustaceanvim.runnables").as_cargo_runnable(runnable)
  local args = cargo and cargo.args
  if not (args and args.cargoArgs and args.cargoArgs[1] == "test") then
    return nil
  end
  local flags = vim.list_slice(args.cargoArgs, 2)
  vim.list_extend(flags, args.cargoExtraArgs or {})
  local doc = (cargo.label or ""):match("^doctest") ~= nil or vim.tbl_contains(flags, "--doc")
  return {
    id = data.id,
    path = data.path,
    range = data.range,
    name = args.executableArgs and args.executableArgs[1],
    doc = doc,
    flags = flags,
    root = args.workspaceRoot,
    env = args.environment,
    binary = not doc and M.binary_id(flags) or nil,
  }
end

local TARGET = { ["--test"] = "", ["--bin"] = "bin/", ["--example"] = "example/", ["--bench"] = "bench/" }
--- Flags that pick targets: dropped where only the package and the build configuration matter.
local SELECTS = { ["--lib"] = 0, ["--doc"] = 0, ["--all-targets"] = 0, ["--bins"] = 0, ["--tests"] = 0 }
for flag in pairs(TARGET) do
  SELECTS[flag] = 1
end

--- nextest's name of the test binary these cargo flags select: `pkg`, `pkg::it`, `pkg::bin/x`.
function M.binary_id(flags)
  local pkg, kind, target
  for i, f in ipairs(flags) do
    if f == "--package" or f == "-p" then
      pkg = (flags[i + 1] or ""):gsub("@.*$", "")
    elseif TARGET[f] then
      kind, target = TARGET[f], flags[i + 1]
    end
  end
  if not pkg then
    return nil
  end
  return target and (pkg .. "::" .. kind .. target) or pkg
end

--- The union of several tests' cargo flags: every package and target once, every other flag once.
function M.merge_flags(infos)
  local out, seen = {}, {}
  for _, info in ipairs(infos) do
    local i, flags = 1, info.flags
    while i <= #flags do
      local f = flags[i]
      local takes = (f == "--package" or f == "-p" or TARGET[f] or f == "--features" or f == "--target") and 1 or 0
      local key = f .. "\0" .. (takes == 1 and (flags[i + 1] or "") or "")
      if not seen[key] then
        seen[key] = true
        out[#out + 1] = f
        if takes == 1 then
          out[#out + 1] = flags[i + 1]
        end
      end
      i = i + 1 + takes
    end
  end
  return out
end

--- Only the packages and the build configuration (features, target) of `flags`.
local function without_selectors(flags)
  local out, i = {}, 1
  while i <= #flags do
    local skip = SELECTS[flags[i]]
    if skip then
      i = i + 1 + skip
    else
      out[#out + 1] = flags[i]
      i = i + 1
    end
  end
  return out
end

-- The commands below run project code. None is spawned here without config.workspace_trust: neotest runs them
-- behind workspace_trust.guard_neotest, the doc-tests go through workspace_trust.system (run_doctests).

--- `cargo nextest run` of `flags`, restricted to `names` (exact).
---@param o { all: boolean?, single: boolean?, profile: string? }
function M.nextest_command(flags, names, o)
  local cmd = { "cargo", "nextest", "run" }
  for _, f in ipairs(flags) do
    -- cargo's --profile is nextest's --cargo-profile
    cmd[#cmd + 1] = f == "--profile" and "--cargo-profile" or f
  end
  -- what the parser needs whatever the profile says: every result line, skipped ones only when nothing is
  -- filtered by name (the others would list the whole crate), and the output under its test
  vim.list_extend(cmd, {
    "--no-fail-fast",
    "--status-level",
    o.all and "skip" or "pass",
    "--failure-output",
    "immediate",
    "--success-output",
    "immediate",
  })
  if o.profile then
    vim.list_extend(cmd, { "--profile", o.profile })
  end
  -- a test someone points at runs, whatever the profile's default filter leaves out
  if o.single then
    cmd[#cmd + 1] = "--ignore-default-filter"
  end
  if #names > 0 then
    vim.list_extend(cmd, { "--", "--exact" })
    vim.list_extend(cmd, names)
    if o.single then
      cmd[#cmd + 1] = "--include-ignored"
    end
  end
  return cmd
end

--- `cargo test` (no nextest) of `flags`, restricted to `names` (exact).
function M.cargo_test_command(flags, names, o)
  local cmd = { "cargo", "test" }
  vim.list_extend(cmd, flags)
  cmd[#cmd + 1] = "--no-fail-fast"
  cmd[#cmd + 1] = "--"
  if #names > 0 then
    cmd[#cmd + 1] = "--exact"
    vim.list_extend(cmd, names)
    if o.single then
      cmd[#cmd + 1] = "--include-ignored"
    end
  end
  cmd[#cmd + 1] = "--show-output"
  return cmd
end

--- `cargo test --doc` for the doc-tests `names` (substrings, as libtest filters them; none = all).
function M.doctest_command(flags, names)
  local cmd = { "cargo", "test", "--doc" }
  vim.list_extend(cmd, without_selectors(flags))
  vim.list_extend(cmd, { "--no-fail-fast", "--" })
  vim.list_extend(cmd, names)
  cmd[#cmd + 1] = "--show-output"
  return cmd
end

--- The picked profile when this workspace does not have it (nextest would refuse to run): "default" instead.
local function profile_for(root)
  local picked = vim.env.NEXTEST_PROFILE
  if not picked or picked == "" or vim.tbl_contains(ui().profiles(root), picked) then
    return nil
  end
  vim.schedule(function()
    vim.notify(
      ("nextest profile %q is not in this workspace's .config/nextest.toml: using default"):format(picked),
      vim.log.levels.WARN,
      { title = "tests" }
    )
  end)
  return "default"
end

local function unique(list)
  local out, seen = {}, {}
  for _, v in ipairs(list) do
    if v and v ~= "" and not seen[v] then
      seen[v] = true
      out[#out + 1] = v
    end
  end
  return out
end

local function realpath(p)
  return p and vim.fs.normalize(vim.uv.fs_realpath(p) or p)
end

--- The run spec of a position, or nil to leave it to the stock adapter.
---@param run_args neotest.RunArgs
function M.plan(run_args)
  local tree = run_args.tree
  local pos = tree:data()
  local infos, positions = {}, {}
  for _, node in tree:iter_nodes() do
    local data = node:data()
    if data.type == "test" then
      positions[#positions + 1] = data
      local info = M.test_info(data)
      if info then
        infos[#infos + 1] = info
      end
    end
  end
  local nextest = M.use_nextest()
  local plain = vim.tbl_filter(function(i)
    return not i.doc
  end, infos)
  local docs = vim.tbl_filter(function(i)
    return i.doc
  end, infos)
  local single = pos.type == "test"
  local command, doc_command, root, env

  if pos.type == "dir" then
    -- one run for a whole workspace or package (what "run all" means); other directories: file by file
    if not (nextest and vim.uv.fs_stat(pos.path .. "/Cargo.toml")) then
      return nil
    end
    local rc = require("xyno_rust.rust_context")
    local ws = rc.root(pos.path .. "/Cargo.toml") or pos.path
    root = ws
    local flags = rc.cargo_flags(rc.get(ws))
    if realpath(ws) == realpath(pos.path) then
      table.insert(flags, 1, "--workspace")
    else
      vim.list_extend(flags, { "--manifest-path", pos.path .. "/Cargo.toml" })
    end
    command = M.nextest_command(flags, {}, { all = true, profile = profile_for(ws) })
    if #docs > 0 then
      doc_command = M.doctest_command(flags, {})
    end
  elseif #infos == 0 then
    return nil
  else
    root, env = infos[1].root, infos[1].env
    local doc_names = unique(vim.tbl_map(function(i)
      return i.name
    end, docs))
    if #plain > 0 then
      local names = unique(vim.tbl_map(function(i)
        return i.name
      end, plain))
      local flags = M.merge_flags(plain)
      if nextest then
        command = M.nextest_command(flags, names, { single = single, profile = profile_for(root) })
      else
        command = M.cargo_test_command(flags, names, { single = single })
      end
      if #docs > 0 then
        doc_command = M.doctest_command(M.merge_flags(docs), doc_names)
      end
    else
      command = M.doctest_command(M.merge_flags(docs), doc_names)
    end
  end

  -- Windows: the pseudo console repaints (test_ui.conpty_text reads it back), which needs its size. neotest's
  -- runs go through overseer here (LazyVim's extra), which starts them at the screen's size less 4; neotest's own
  -- strategy takes the size from the spec
  local strategy, pty
  if vim.fn.has("win32") == 1 then
    if run_args.strategy == "overseer" then
      pty = { width = vim.o.columns - 4, height = vim.o.lines - 4 }
    else
      strategy = { width = 1000, height = 40 }
      pty = strategy
    end
  end

  return {
    command = command,
    cwd = root,
    env = env,
    strategy = strategy,
    stream = live_stream(infos),
    context = {
      pos_id = pos.id,
      type = pos.type,
      file = pos.path,
      workspace_root = root,
      xyno = {
        infos = infos,
        positions = positions,
        root = root,
        doc_command = doc_command,
        pty = pty,
      },
    },
  }
end

--- The doc-test processes that are running: stopping the tests stops them too.
M.doctests = {}

function M.stop_doctests()
  for process in pairs(M.doctests) do
    M.doctests[process] = false
    -- its own process group (detach): rustdoc and the test binary go with cargo
    if vim.fn.has("win32") == 1 or not pcall(vim.uv.kill, -process.pid, "sigterm") then
      process:kill("sigterm")
    end
  end
end

--- Append the doc-tests' output to the run's log and return it (nio context: waits for cargo); nil when they
--- were stopped or not allowed to run.
local function run_doctests(command, root, log)
  local future = require("nio").control.future()
  local process
  vim.schedule(function()
    require("config.workspace_trust").system(command, {
      cwd = root,
      text = true,
      detach = vim.fn.has("win32") == 0,
      on_spawn = function(p)
        process = p
        M.doctests[p] = true
      end,
    }, function(o)
      future.set(o)
    end, "doc-tests (" .. table.concat(command, " ") .. ")")
  end)
  local o = future.wait()
  -- woken by vim.system's exit callback: back to the main loop before anything touches the editor
  require("nio").scheduler()
  local stopped = process and M.doctests[process] == false
  if process then
    M.doctests[process] = nil
  end
  if o.denied or stopped then
    return nil
  end
  local text = (o.stdout or "") .. "\n" .. (o.stderr or "")
  local f = io.open(log, "ab")
  if f then
    f:write("\n$ " .. table.concat(command, " ") .. "\n" .. text)
    f:close()
  end
  return text
end

local function read(path)
  local f = path and io.open(path, "rb")
  if not f then
    return ""
  end
  local text = f:read("*a")
  f:close()
  return text
end

--- The parsed doc-tests that belong to a doc-test position: those of the same file whose line is inside the item.
local function doc_matches(info, parsed, root)
  local path, base = realpath(info.path), realpath(root)
  local out = {}
  for _, t in ipairs(parsed.tests) do
    local file, line = t.name:match("^(.-) %- .-%(line (%d+)%)")
    line = tonumber(line)
    file = file and (file:gsub("\\", "/")) -- cargo names it src\lib.rs on Windows; `path` has forward slashes
    if file and path and base and (path == base .. "/" .. file or vim.endswith(path, "/" .. file)) then
      -- rustaceanvim's range rows: 1-based first line, 1-based last line of the documented item
      if not info.range or (line >= info.range[1] and line <= info.range[3] + 1) then
        out[#out + 1] = t
      end
    end
  end
  return out
end

--- What a position's matched tests amount to.
local function status_of(tests)
  local passed
  for _, t in ipairs(tests) do
    if t.status == "failed" then
      return "failed", t
    elseif t.status == "passed" then
      passed = passed or t
    end
  end
  if passed then
    return "passed", passed
  end
  return "skipped", tests[1]
end

--- A temp file with one test's own output (`<leader>to` on a test shows its output, not the whole run's).
local function output_file(tests)
  local lines = {}
  for _, t in ipairs(tests) do
    lines[#lines + 1] = ("%s: %s%s"):format(
      t.name,
      t.raw_status or t.status,
      t.time and (" in " .. t.time .. "s") or ""
    )
    vim.list_extend(lines, t.output)
    lines[#lines + 1] = ""
  end
  local path = vim.fn.tempname()
  local f = io.open(path, "wb")
  if not f then
    return nil
  end
  f:write(table.concat(lines, "\n"))
  f:close()
  return path
end

--- The positions that finished among `lines` of a running test command: id -> { status }.
---@param ids table<string, string|false> by binary and name, and by name alone (false: two binaries have it)
function M.live_results(lines, ids)
  local T = ui()
  local out = {}
  for _, raw in ipairs(lines) do
    local line = T.clean_line(raw)
    local st = T.nextest_status(line)
    local id, status
    if st then
      if not st.marker and st.status ~= "ignored" then
        id, status = ids[T.key(st.binary, st.name)], st.status
      end
    else
      local name, word = line:match("^test (.-) %.%.%. (%a+)")
      if name then
        id = ids[(name:gsub(" %- should panic$", ""))]
        status = (word == "ok" and "passed") or (word == "FAILED" and "failed") or nil
      end
    end
    if id and status then
      out[id] = { status = status }
    end
  end
  return out
end

--- Ticks and crosses while the run is going, as in an IDE's test tree: each test is marked when the runner
--- reports it, not when the whole run ends. The final results replace these.
function live_stream(infos)
  return function(output_stream)
    local T = ui()
    local ids = {}
    for _, i in ipairs(infos) do
      if not i.doc and i.name then
        ids[T.key(i.binary, i.name)] = i.id
        if ids[i.name] == nil then
          ids[i.name] = i.id
        else
          ids[i.name] = false
        end
      end
    end
    return function()
      while true do
        local lines = output_stream()
        if not lines then
          return nil
        end
        local found = M.live_results(lines, ids)
        if next(found) then
          return found
        end
      end
    end
  end
end

--- neotest results of a run planned by `M.plan`, from the run's output.
function M.results(spec, strategy_result)
  -- neotest may call this from a process callback: the editor API needs the main loop
  if vim.in_fast_event() then
    require("nio").scheduler()
  end
  local T = ui()
  local x = spec.context.xyno
  local log = strategy_result.output
  -- Windows: the pseudo console repainted the output; make the log the text its screen showed (neotest's own
  -- output window and the panel's log show it too)
  local raw = read(log)
  if T.is_conpty(raw) then
    local pty = x.pty or { width = vim.o.columns - 4, height = vim.o.lines - 4 }
    raw = T.conpty_text(raw, pty.height, pty.width)
    local f = io.open(log, "wb")
    if f then
      f:write(raw)
      f:close()
    end
  end
  -- a debugged program whose streams went to files (see capture_output): they belong to the run's log
  if x.stdio then
    for _, file in ipairs(x.stdio) do
      raw = raw .. "\n" .. read(file):gsub("\r\n", "\n")
      os.remove(file)
    end
    local f = io.open(log, "wb")
    if f then
      f:write(raw)
      f:close()
    end
  end
  local parsed = T.parse(raw)
  -- the doc-tests after the others, unless those did not finish (stopped, or the build failed: the same error)
  local skipped_docs = false
  if x.doc_command then
    local out
    if parsed.complete and not parsed.summary.not_run then
      out = run_doctests(x.doc_command, x.root, log)
    end
    if out then
      local doc = T.parse(out)
      parsed.errors = vim.list_extend(parsed.errors, doc.errors)
      vim.list_extend(parsed.tests, doc.tests)
      parsed.complete = parsed.complete and doc.complete
    else
      skipped_docs = true
    end
  end

  local by_key, by_name = {}, {}
  for _, t in ipairs(parsed.tests) do
    by_key[T.key(t.crate, t.name)] = t
    by_name[t.name] = by_name[t.name] or t
  end

  local results, any_failed = {}, false
  local built = parsed.complete or #parsed.tests > 0
  -- a run that was stopped (<leader>tS) or cancelled did not get to every test: those are not "skipped"
  local ran_all = parsed.complete and not parsed.summary.not_run and not skipped_docs
  local unrun = 0
  local known = {}
  for _, info in ipairs(x.infos) do
    known[info.id] = true
    local matches
    if info.doc then
      matches = doc_matches(info, parsed, x.root)
    else
      local t = by_key[T.key(info.binary, info.name)]
      if not t then
        t = by_name[info.name]
        -- libtest output does not name the binary: the position does
        if t and t.crate and info.binary then
          t = nil
        end
        if t then
          t.crate = info.binary
        end
      end
      matches = t and { t } or {}
    end
    local result
    -- a debugged test whose output did not say (the debugger was stopped, the program killed): the exit code does
    if #matches == 0 and x.dap and info.name then
      local t = {
        name = info.name,
        crate = info.binary,
        status = strategy_result.code == 0 and "passed" or "failed",
        output = { ("the debugged test ended with exit code %s"):format(tostring(strategy_result.code)) },
      }
      parsed.tests[#parsed.tests + 1] = t
      matches = { t }
    end
    -- one test was debugged: all the program printed is that test's output (libtest ran with --nocapture)
    if x.dap and #matches == 1 then
      local all = T.one_test_output(read(log), info.name)
      if #all > #matches[1].output then
        matches[1].output = all
      end
    end
    if #matches > 0 then
      local status, t = status_of(matches)
      result = {
        status = status,
        output = output_file(matches),
        xyno_test = { binary = t.crate, name = t.name },
      }
      if status == "failed" then
        any_failed = true
        local panic = T.panic_of(t.output)
        local why = T.failure_reason(t, T.assert_diff(t.output), panic)
        local ad = T.assert_diff(t.output)
        if ad then
          why = why .. "\n  left: " .. ad.left .. "\n right: " .. ad.right
        end
        local line = info.range and info.range[1] or 0
        -- a doc-test panics in a generated file: its own name says which block of the source it is
        local fence = info.doc and tonumber(t.name:match("%(line (%d+)%)"))
        if fence then
          line = fence - 1
        elseif panic and vim.endswith(realpath(info.path) or "", "/" .. (panic.file:gsub("\\", "/"))) then
          line = panic.line - 1
        end
        result.short = t.name .. ": " .. why
        result.errors = { { message = why, line = line } }
      end
    else
      -- not reported by a run that finished: ignored (or left out by the profile's filter)
      result = { status = "skipped" }
      if built and not ran_all then
        unrun = unrun + 1
      elseif built and not info.doc and info.name then
        parsed.tests[#parsed.tests + 1] = { name = info.name, crate = info.binary, status = "ignored", output = {} }
        result.xyno_test = { binary = info.binary, name = info.name }
      end
    end
    results[info.id] = result
  end
  -- positions without a runnable did not run
  for _, data in ipairs(x.positions) do
    if not known[data.id] then
      results[data.id] = { status = "skipped" }
    end
  end

  local raw_failed = parsed.summary.failed or 0
  local count = T.count(parsed.tests)
  parsed.summary = vim.tbl_extend("force", count, {
    time = parsed.summary.time,
    not_run = parsed.summary.not_run or (unrun > 0 and unrun or nil),
    unparsed = not x.doc_command and raw_failed > count.failed and (raw_failed - count.failed) or nil,
  })

  -- 4: nextest ran nothing (everything filtered out or ignored)
  local code = strategy_result.code
  local broke = code ~= 0 and code ~= 4 and count.failed == 0
  local own = results[spec.context.pos_id] or {}
  local status = (any_failed or count.failed > 0 or broke) and "failed"
    or ((count.passed > 0 or #x.infos == 0) and "passed" or "skipped")
  own.status = own.status or status
  own.output = own.output or log
  if broke and #parsed.errors > 0 then
    own.short = parsed.errors[1].message
  end
  own.xyno_run = { parsed = parsed, log = log, root = x.root }
  results[spec.context.pos_id] = own
  return results
end

--- Windows: LLDB has no pseudo terminal for the debugged program there, so nothing it prints reaches the debug
--- console, which is what neotest records; codelldb applies a launch's `stdio` only when it has a terminal. LLDB's
--- own settings redirect the two streams, each to a file of its own (one file opened twice is overwritten).
--- Changes `config`, returns the two files.
function M.capture_output(config)
  local files = { vim.fn.tempname(), vim.fn.tempname() }
  -- a copy: rustaceanvim keeps its configs
  config.preRunCommands = vim.list_extend(vim.list_extend({}, config.preRunCommands or {}), {
    ('settings set target.output-path "%s"'):format(vim.fs.normalize(files[1])),
    ('settings set target.error-path "%s"'):format(vim.fs.normalize(files[2])),
  })
  return files
end

--- A debugged test runs as `cargo test` runs it. rustaceanvim launches the test binary in the WORKSPACE root and
--- without cargo's runtime variables: in a workspace member every path relative to the crate was wrong under the
--- debugger only. Wraps rustaceanvim.dap.start (neotest, :RustLsp debuggables and the Debug codelens all pass
--- through it); the runnable's `cwd` is the package directory.
function M.wrap_dap()
  local ok, rdap = pcall(require, "rustaceanvim.dap")
  if not ok or rdap._xyno then
    return
  end
  rdap._xyno = true
  local start = rdap.start
  rdap.start = function(args, verbose, callback, on_error)
    local cargo_args = args and args.cargoArgs or {}
    if args and args.cwd and cargo_args[1] == "test" then
      local run = type(callback) == "function" and callback or nil
      callback = function(config)
        config.cwd = args.cwd
        config.env = vim.tbl_extend("keep", config.env or {}, { CARGO_MANIFEST_DIR = args.cwd })
        return (run or require("dap").run)(config)
      end
    end
    return start(args, verbose, callback, on_error)
  end
end

--- `cargo test ...` of a rust-analyzer runnable -> `nextest run ...` for the Run codelens, :RustLsp testables /
--- runnables. rustaceanvim adds its own `--profile rustaceanvim --config-file`, which replaces the project's
--- .config/nextest.toml and overrules the picked profile, and drops `--exact` (running `tests::a` also ran
--- `tests::a_b`). The terminal those run in shows the output, so nothing needs its junit profile.
function M.runnable_command(args)
  local split = #args + 1
  for i, a in ipairs(args) do
    if a == "--" then
      split = i
      break
    end
  end
  local cmd = { "nextest", "run" }
  for i = 2, split - 1 do
    cmd[#cmd + 1] = args[i] == "--profile" and "--cargo-profile" or args[i]
  end
  local names, exact, ignored = {}, false, false
  for i = split + 1, #args do
    local a = args[i]
    if a == "--exact" then
      exact = true
    elseif a == "--include-ignored" then
      ignored = true
    elseif a ~= "" and not a:match("^%-%-") then
      names[#names + 1] = a
    end
  end
  cmd[#cmd + 1] = "--no-fail-fast"
  if exact then
    -- the one test that was pointed at: it runs whatever the default filter says, and its prints show
    vim.list_extend(cmd, { "--no-capture", "--ignore-default-filter" })
  end
  if #names > 0 then
    cmd[#cmd + 1] = "--"
    if exact then
      cmd[#cmd + 1] = "--exact"
    end
    vim.list_extend(cmd, names)
    if ignored then
      cmd[#cmd + 1] = "--include-ignored"
    end
  end
  return cmd
end

--- Both changes to rustaceanvim itself (once).
function M.wrap_rustaceanvim()
  M.wrap_dap()
  local ok, overrides = pcall(require, "rustaceanvim.overrides")
  if ok and not overrides._xyno then
    overrides._xyno = true
    local stock = overrides.maybe_nextest_transform
    overrides.maybe_nextest_transform = function(args)
      if vim.fn.executable("cargo-nextest") == 1 and args[1] == "test" then
        return M.runnable_command(args)
      end
      return stock(args)
    end
  end
end

--- Put the above in front of rustaceanvim's adapter (once; the module table neotest holds).
function M.wrap(adapter)
  if adapter._xyno then
    return adapter
  end
  adapter._xyno = true
  M.wrap_rustaceanvim()
  local stock_build, stock_results = adapter.build_spec, adapter.results

  adapter.build_spec = function(run_args)
    if not (run_args and run_args.tree) then
      return stock_build(run_args)
    end
    if run_args.strategy == "dap" then
      -- the debugger launches the test binary (libtest): rustaceanvim prepares it, the output is read here
      local spec = stock_build(run_args)
      local data = run_args.tree:data()
      local info = data.type == "test" and M.test_info(data)
      if spec and spec.context and info then
        spec.context.xyno = { infos = { info }, positions = { data }, root = info.root, dap = true }
        if type(spec.strategy) == "table" then
          if M.use_nextest() then
            -- what nextest tells the tests it runs; one test, one process, as here
            spec.strategy.env = vim.tbl_extend("keep", spec.strategy.env or {}, {
              NEXTEST = "1",
              NEXTEST_EXECUTION_MODE = "process-per-test",
            })
          end
          -- the adapter's default is a terminal buffer that neotest never sees, so a failing test came back with
          -- no output at all: the program writes to the debug console (REPL) and neotest records it
          if spec.strategy.type == "lldb" then
            spec.strategy.console = "internalConsole"
          else
            spec.strategy.terminal = "console"
          end
          if vim.fn.has("win32") == 1 and not vim.env.XYNO_NO_REDIRECT then
            spec.context.xyno.stdio = M.capture_output(spec.strategy)
          end
        end
      end
      return spec
    end
    local ok, spec = pcall(M.plan, run_args)
    if not ok then
      vim.schedule(function()
        vim.notify("test command: " .. tostring(spec), vim.log.levels.ERROR, { title = "tests" })
      end)
      return stock_build(run_args)
    end
    if spec then
      return spec
    end
    if run_args.tree:data().type == "dir" then
      return nil
    end
    return stock_build(run_args)
  end

  adapter.results = function(spec, strategy_result, tree)
    if not (spec.context and spec.context.xyno) then
      return stock_results(spec, strategy_result, tree)
    end
    return M.results(spec, strategy_result)
  end
  return adapter
end

return M
