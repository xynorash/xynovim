-- The results panel fed by REAL neotest runs (rustaceanvim adapter with config/test_adapter.lua; cargo-nextest
-- where installed, else `cargo test`) and a real `cargo test --doc`, on tests/fixtures/failing-tests (3 failing
-- unit tests, 1 failing doc-test). The nextest workspace is tests/test-nextest_spec.lua.
local H = require("xynotest.helpers")
local T = require("config.test_ui")

local function setup()
  H.need_rust()
  H.console_for_ptys()
  -- parallel `cargo test` threads print into one stream when nothing captures them (the debugger)
  vim.env.RUST_TEST_THREADS = "1"
  local dir = vim.uv.fs_realpath(H.tmpdir())
  vim.fn.system({ "cp", "-r", H.fixtures .. "/failing-tests/.", dir })
  vim.cmd.cd(vim.fn.fnameescape(dir))
  vim.cmd.edit(vim.fn.fnameescape(H.native(dir .. "/src/lib.rs"))) -- as a picker or the tree opens it
  H.very_lazy()
  local buf = vim.api.nvim_get_current_buf()
  H.wait_lsp("rust-analyzer", buf, 120000)
  -- runnables are empty until rust-analyzer has loaded the workspace
  local status = require("xyno_rust.lsp_status")
  H.wait_for(function()
    local c = status.component()
    return c:match("^RA ready") ~= nil
  end, 120000, "rust-analyzer ready")
  return dir, buf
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
    end, 90000, "the results to come back")
    if ok then
      return T.state.run
    end
  end
  error("neotest never ran " .. id .. ": " .. vim.inspect(T.state.run and T.state.run.parsed.summary))
end

local function run_file(dir)
  return run_position(dir .. "/src/lib.rs", function(parsed)
    -- three failing unit tests and the failing doc-test
    return parsed.summary.failed >= 4
  end)
end

local function panel_text()
  local w = T.state.win
  if not (w and vim.api.nvim_win_is_valid(w)) then
    return nil
  end
  return table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), 0, -1, false), "\n")
end

describe("neotest run -> results panel", function()
  local dir
  it("a failing run opens the panel by itself: counts, failure summary, assert diff, wall time", function()
    dir = setup()
    run_file(dir)
    local text = H.wait_for(panel_text, 180000, "the panel to open after the run")
    -- "run file" runs what the file holds: its unit tests and its two doc-tests
    H.match(text, "4 failed  2 passed", true)
    local header = vim.split(text, "\n")[1]
    H.match(header, "took %d")
    H.eq(1, select(2, header:gsub("%d+%.%d+s", "")), "two durations in " .. header)
    -- one status mark per test: the gutter sign, nothing at the end of the line
    local function same(name) -- the platform's separators and, there, any case of the drive letter
      local a, b = vim.fs.normalize(name), vim.fs.normalize(dir .. "/src/lib.rs")
      return H.is_win and a:lower() == b:lower() or a == b
    end
    local buf = vim.tbl_filter(function(b)
      return same(vim.api.nvim_buf_get_name(b))
    end, vim.api.nvim_list_bufs())[1]
    H.ok(buf, "the test's file is not in a buffer")
    local marked = 0
    local ok, err = pcall(H.wait_for, function()
      marked = #vim.fn.sign_getplaced(buf, { group = "neotest-status" })[1].signs
      return marked > 0
    end, 30000, "no neotest signs")
    local seen = {}
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
      seen[#seen + 1] = { b, vim.api.nvim_buf_get_name(b), vim.fn.sign_getplaced(b, { group = "*" })[1].signs }
    end
    H.ok(ok, tostring(err) .. "\n buffers and their signs: " .. vim.inspect(seen))
    -- (signs are extmarks too: the ones that would repeat them carry virtual text)
    local texts = vim.tbl_filter(function(m)
      return m[4].virt_text ~= nil
    end, vim.api.nvim_buf_get_extmarks(buf, -1, 0, -1, { details = true, type = "virt_text" }))
    for _, m in ipairs(texts) do
      H.not_ok(
        m[4].ns_id == vim.api.nvim_get_namespaces()["neotest-status"],
        "status printed twice: " .. vim.inspect(m[4].virt_text)
      )
    end
    local lib = H.native("src/lib.rs") -- the panel spells paths as cargo prints them
    H.match(text, "FAIL tests::vec_mismatch  " .. lib .. ":", true)
    H.match(text, "assert_eq!: ports differ", true)
    H.match(text, "-   3", true)
    H.match(text, "+   4", true)
    H.match(text, '- "refused"', true)
    H.match(text, "ok   tests::doubles", true)
    H.match(text, "FAIL " .. lib .. " - double (line 7)", true)
    H.eq(4, #T.state.failed_ids)
  end)

  it("<CR> on a failure row jumps to the test; the failed ids are what `r` reruns", function()
    local w = T.state.win
    H.ok(w and vim.api.nvim_win_is_valid(w))
    vim.api.nvim_set_current_win(w)
    local row
    for i, l in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
      if l:match("^FAIL tests::string_mismatch") then
        row = i
      end
    end
    vim.api.nvim_win_set_cursor(0, { row, 0 })
    T.jump()
    H.match(vim.fs.normalize(vim.api.nvim_buf_get_name(0)), "src/lib.rs", true)
    local line = vim.api.nvim_win_get_cursor(0)[1]
    H.match(vim.api.nvim_buf_get_lines(0, line - 1, line, false)[1], "fn string_mismatch", true)
  end)

  it("rerun failed runs the failed tests again and keeps the rest of the run", function()
    local before = T.state.run
    T.rerun_failed()
    H.wait_for(function()
      return T.state.run ~= before and not T.state.rerunning
    end, 180000, "the rerun to finish")
    H.wait_for(function()
      return panel_text():find("last rerun", 1, true)
    end, 30000, "the merged panel")
    H.eq(4, T.state.run.parsed.summary.failed)
    H.eq(2, T.state.run.parsed.summary.passed)
    H.eq(4, #T.state.failed_ids)
    H.match(panel_text(), "FAIL tests::plain_panic", true)
    H.match(panel_text(), "ok   tests::doubles", true)
  end)
end)

describe("doc-tests -> results panel", function()
  it("<leader>tE: per-doctest rows, the failing one with its assert diff", function()
    setup()
    T.close()
    T.run_doctests()
    local text = H.wait_for(function()
      local t = panel_text()
      return t and t:find("Doc-tests", 1, true) and t
    end, 180000, "the doc-test panel")
    H.match(text, "1 failed  1 passed", true)
    local lib = H.native("src/lib.rs")
    H.match(text, "FAIL " .. lib .. " - double (line 7)", true)
    H.match(text, "ok   " .. lib .. " - double (line 3)", true)
    H.match(text, "- 4", true)
    H.match(text, "+ 5", true)
  end)
end)
