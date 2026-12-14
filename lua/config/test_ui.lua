-- Test results panel (<leader>tp) on top of neotest, nextest and `cargo test --doc`:
--   * one buffer for a whole run: header with counts / wall time / nextest profile / coverage,
--     a failure summary (message + file:line per failed test), then one fold per test holding its
--     output (failed tests open, passed ones closed; `za` toggles, `zM` / `zR` all),
--   * assert_eq! / assert_ne! failures rendered as a structural diff of left and right,
--   * rerun failed (`r`), run / debug the test under the cursor (`t` / `d`), run again (`R`), jump to the
--     failure or the test (`<CR>`), next / previous failure (`]f` / `[f`), passed tests on / off (`p`), raw log (`o`),
--   * build errors of a run that never reached the tests,
--   * nextest profile picker (<leader>tP), doc-tests (<leader>tD) and the coverage total.
-- parse / assert_diff / render are pure (text in, lines out) and are what tests/test-ui_spec.lua covers.
local M = {}

local ns = vim.api.nvim_create_namespace("xyno_test_ui")

--- Escape sequences out (CSI colours / erase, OSC titles and progress `ESC ] 9 ; 4 ; ... ST` that cargo
--- emits into a pty), then what a terminal would show of a line with carriage returns: the text after the last one.
local function strip_ansi(s)
  s = s:gsub("\27%].-\27\\", ""):gsub("\27%].-\7", "")
  s = s:gsub("\27%[[%d;?]*[A-Za-z]", "")
  return s
end

local function lines_of(text)
  local out = {}
  for l in (strip_ansi(text) .. "\n"):gmatch("(.-)\n") do
    local last = l:match("([^\r]*)\r*$")
    out[#out + 1] = (last ~= "" and last) or l:gsub("\r", "")
  end
  return out
end

--- One line of a terminal's output without its escape sequences and carriage returns.
function M.clean_line(line)
  return lines_of(line)[1] or ""
end

-- ------------------------------------------------------------------ Windows pseudo console

--- Whether `text` came through a Windows pseudo console (ConPTY announces its input mode first).
function M.is_conpty(text)
  return text:find("^\27%[%?9001h") ~= nil
end

--- The text a ConPTY stream puts on a screen of `height` x `width` cells and its scroll-back. ConPTY does not
--- pass a program's bytes on: it repaints, so a blank line is a cursor move and a long line is written in pieces
--- placed by row and column, relying on the terminal to wrap it. Reading such a stream line by line lost the
--- failure locations and messages, and even statuses. Wrapped rows are joined again.
---@param text string
---@param height integer rows of the pseudo console: the size the job was started with
---@param width integer its columns
---@return string
function M.conpty_text(text, height, width)
  local rows, wrapped, last = {}, {}, 1
  -- `row` counts from the first line ever, `top` is the screen's first row; `full` is the terminal's pending
  -- wrap: the last column is written and the next character goes to the next row
  local top, row, col, full = 1, 1, 1, false

  local function down()
    row = row + 1
    top = math.max(top, row - height + 1)
    last = math.max(last, row)
  end

  local function goto_cell(r, c)
    row, col, full = math.max(top, math.min(top + height - 1, r)), math.max(1, math.min(width, c)), false
  end

  local function cells()
    local c = rows[row]
    if not c then
      c = {}
      rows[row] = c
    end
    last = math.max(last, row)
    return c
  end

  local function put_char(ch, cols)
    if full or col + cols - 1 > width then
      wrapped[row] = true
      col, full = 1, false
      down()
    end
    local c = cells()
    for i = #c + 1, col - 1 do
      c[i] = " "
    end
    c[col] = ch
    for i = 1, cols - 1 do
      c[col + i] = ""
    end
    col = col + cols
    if col > width then
      col, full = width, true
    end
  end

  local function put(run)
    if not run:find("[\128-\255]") then
      for i = 1, #run do
        put_char(run:sub(i, i), 1)
      end
      return
    end
    for ch in run:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
      put_char(ch, math.max(1, vim.api.nvim_strwidth(ch)))
    end
  end

  local function cut(r, from)
    local c = rows[r]
    for i = c and #c or 0, from, -1 do
      c[i] = nil
    end
    wrapped[r] = nil
  end

  local function csi(params, final)
    if params:sub(1, 1) == "?" or final == "m" then
      return -- private modes, colours
    end
    local a, b = params:match("^(%d*);?(%d*)")
    local n, m = tonumber(a), tonumber(b)
    if final == "H" or final == "f" then
      goto_cell(top + (n or 1) - 1, m or 1)
    elseif final == "d" then
      goto_cell(top + (n or 1) - 1, col)
    elseif final == "G" then
      goto_cell(row, n or 1)
    elseif final == "A" then
      goto_cell(row - (n or 1), col)
    elseif final == "B" then
      goto_cell(row + (n or 1), col)
    elseif final == "C" then
      goto_cell(row, col + (n or 1))
    elseif final == "D" then
      goto_cell(row, col - (n or 1))
    elseif final == "K" then
      if not n or n == 0 then
        cut(row, col)
      elseif n == 2 then
        cut(row, 1)
      end
    elseif final == "X" then
      local c = rows[row]
      for i = col, col + (n or 1) - 1 do
        if c and c[i] then
          c[i] = " "
        end
      end
    elseif final == "J" then
      if n == 2 or n == 3 then
        for r = top, last do
          cut(r, 1)
        end
      else
        cut(row, col)
        for r = row + 1, last do
          cut(r, 1)
        end
      end
    end
  end

  local i, size = 1, #text
  while i <= size do
    local b = text:byte(i)
    if b == 27 then
      local params, final, stop = text:match("^%[([%d;?]*)([@-~])()", i + 1)
      if final then
        csi(params, final)
        i = stop
      elseif text:byte(i + 1) == 93 then -- OSC: the window title, up to BEL or ST
        local e = text:find("[\7\27]", i + 2)
        i = e and (text:byte(e) == 7 and e + 1 or e + 2) or size + 1
      else
        i = i + 2
      end
    elseif b == 13 then
      col, full, i = 1, false, i + 1
    elseif b == 10 then
      full = false
      down()
      i = i + 1
    elseif b == 8 then
      goto_cell(row, col - 1)
      i = i + 1
    elseif b == 9 then
      goto_cell(row, col + 8 - (col - 1) % 8)
      i = i + 1
    elseif b == 7 then
      i = i + 1
    else
      local stop = text:find("[\7\8\9\10\13\27]", i) or size + 1
      put(text:sub(i, stop - 1))
      i = stop
    end
  end

  local out, line = {}, {}
  for r = 1, last do
    line[#line + 1] = table.concat(rows[r] or {})
    if not wrapped[r] or r == last then
      out[#out + 1] = (table.concat(line):gsub("%s+$", ""))
      line = {}
    end
  end
  return table.concat(out, "\n")
end

-- ------------------------------------------------------------------ parsing

-- Status words of nextest's status lines (cargo-nextest 0.9.152, `reporter/displayer`): the long form of a
-- test's only / first attempt, the short form after `TRY n`, and the words of the end-of-run recap.
local NEXTEST_STATUS = {
  PASS = "passed",
  LEAK = "passed",
  ["TIMEOUT-PASS"] = "passed",
  TMPASS = "passed",
  SLOW = "passed", -- recap only; `SLOW [>` while running is a progress line
  ["SLOW + LEAK"] = "passed",
  ["SLOW+TMPASS"] = "passed",
  FAIL = "failed",
  ["FAIL + LEAK"] = "failed",
  ["FL+LK"] = "failed",
  ["LEAK-FAIL"] = "failed",
  LKFAIL = "failed",
  TIMEOUT = "failed",
  TMT = "failed",
  XFAIL = "failed",
  EXECFAIL = "failed",
  ABORT = "failed",
  SKIP = "ignored",
}

--- Signal names as nextest prints them after `TRY n` (without the SIG prefix).
local SIGNALS = {
  HUP = true,
  INT = true,
  QUIT = true,
  ILL = true,
  TRAP = true,
  ABRT = true,
  BUS = true,
  FPE = true,
  KILL = true,
  USR1 = true,
  SEGV = true,
  USR2 = true,
  PIPE = true,
  ALRM = true,
  TERM = true,
  SYS = true,
}

--- One line of nextest's status column, or nil. The status is right-aligned in 12 columns, which is what
--- tells it from a line a test printed (output is indented by 4 and would have to be padded exactly alike).
---@return table? { status, word, try, slow_marker, time, binary, name }
function M.nextest_status(line)
  local indent, status, gt, secs_, rest = line:match("^( *)([%u%d][%u%d +/_%-]-) %[(>?) *([%d.]*)s?%] (.*)$")
  if not status then
    return nil
  end
  if #indent + #status ~= 12 and not (#indent == 0 and #status > 12) then
    return nil
  end
  local try, word = status:match("^TRY (%d+) (.+)$")
  word = word or status
  local st = { raw = status, word = word, try = tonumber(try), time = tonumber(secs_) }
  local flaky_at = word:match("^FLAKY (%d+)/%d+$")
  local flaky_fail = word:match("^FLKY%-FL (%d+)/%d+$")
  if (word == "SLOW" and gt == ">") or word == "TERMINATING" or word == "TRMNTG" then
    st.marker = true
  elseif flaky_at then
    st.status, st.flaky, st.try = "passed", true, tonumber(flaky_at)
  elseif flaky_fail then
    st.status, st.flaky, st.try = "failed", true, tonumber(flaky_fail)
  elseif NEXTEST_STATUS[word] then
    st.status = NEXTEST_STATUS[word]
  elseif word:match("^SIG") or word:match("^ABORT SIG") or (try and SIGNALS[word]) then
    st.status = "failed"
  else
    return nil
  end
  -- `(3/21)`, `( 3/21)`, `(───)`: the counter column, when nextest shows one
  rest = rest:gsub("^%b()%s+", "")
  local binary, name = rest:match("^(%S+)%s+(.+)$")
  st.binary, st.name = binary, (name or rest):gsub("%s+%(retry.*$", "")
  return st
end

--- Trim leading and trailing blank lines.
local function trim_blank(t)
  while #t > 0 and t[#t]:match("^%s*$") do
    t[#t] = nil
  end
  while #t > 0 and t[1]:match("^%s*$") do
    table.remove(t, 1)
  end
  return t
end

--- `  stdout ───`, `  stderr ───`, `  output ───` (or ASCII dashes) above a test's captured output.
local function stream_header(line)
  local hdr, rule = line:match("^  (%a+) (%S+)%s*$")
  if (hdr == "stdout" or hdr == "stderr" or hdr == "output") and (rule:find("^\226\148\128") or rule:find("^%-%-")) then
    return hdr
  end
end

--- nextest runs every test as its own `test <name> --exact` process, so its captured stdout is wrapped in
--- libtest's own report ("running 1 test", "test x ... FAILED", "failures:", "test result:"): none of that is
--- the test's output. What the test printed (also without a final newline) stays.
local function strip_harness(lines, name)
  local out = {}
  local marker = "test " .. name
  for _, l in ipairs(lines) do
    local from = l:find(marker, 1, true)
    if from and l:find(" ... ", from + #marker, true) then
      l = l:sub(1, from - 1)
      if l ~= "" then
        out[#out + 1] = l
      end
    elseif
      not (
        l:match("^running %d+ tests?$")
        or l:match("^test result: ")
        or l == "failures:"
        or l == "successes:"
        or l == "    " .. name
      )
    then
      out[#out + 1] = l
    end
  end
  return trim_blank(out)
end

--- The output of a libtest run of exactly one test (a debugged test): everything it printed, without the report
--- around it.
function M.one_test_output(text, name)
  return strip_harness(lines_of(text), name)
end

--- A nextest output block -> the lines shown under the test: `[stdout]` / `[stderr]` sections that have
--- something in them.
local function nextest_output(block, name)
  local sections, cur = {}, { lines = {} }
  for _, l in ipairs(block) do
    local hdr = stream_header(l)
    if hdr then
      sections[#sections + 1] = cur
      cur = { header = hdr, lines = {} }
    else
      cur.lines[#cur.lines + 1] = (l:gsub("^    ", ""))
    end
  end
  sections[#sections + 1] = cur
  local out = {}
  for _, sec in ipairs(sections) do
    local body = sec.header == "stdout" and strip_harness(sec.lines, name) or trim_blank(sec.lines)
    if #body > 0 then
      if sec.header then
        out[#out + 1] = "[" .. sec.header .. "]"
      end
      vim.list_extend(out, body)
    end
  end
  return out
end

--- The key of a test in a run: two crates (or binaries) may have a test of the same name.
function M.key(binary, name)
  return (binary or "") .. "\0" .. name
end

--- Counts of a list of tests.
function M.count(tests)
  local c = { passed = 0, failed = 0, ignored = 0, slow = 0, flaky = 0, leaky = 0, timed_out = 0, total = #tests }
  for _, t in ipairs(tests) do
    c[t.status] = c[t.status] + 1
    for _, mark in ipairs({ "slow", "flaky", "leaky", "timed_out" }) do
      if t[mark] then
        c[mark] = c[mark] + 1
      end
    end
  end
  return c
end

--- Compiler errors of a run that did not get as far as running tests:
--- { message, file, line, col, text } per `error[..]: ..` + `--> file:line:col` block.
local function build_errors(lines)
  local errors = {}
  for i, l in ipairs(lines) do
    if l:match("^error[%[:]") and not l:match("^error: test run failed") and not l:match("^error: test failed") then
      local e = { message = l, text = { l } }
      for k = i + 1, math.min(i + 40, #lines) do
        local x = lines[k]
        if x == "" or x:match("^error[%[:]") or x:match("^warning[%[:]") then
          break
        end
        e.text[#e.text + 1] = x
        if not e.file then
          local file, ln, col = x:match("^%s*%-%-> (.-):(%d+):(%d+)%s*$")
          if file then
            e.file, e.line, e.col = file, tonumber(ln), tonumber(col)
          end
        end
      end
      errors[#errors + 1] = e
    end
  end
  -- errors that point at source make cargo's "could not compile" / "process didn't exit" echoes noise
  local located = vim.tbl_filter(function(e)
    return e.file ~= nil
  end, errors)
  return #located > 0 and located or errors
end

--- Parse cargo test (libtest) or cargo nextest output.
---@return { format: string, tests: table[], summary: table, errors: table[], profile: string?, complete: boolean }
function M.parse(text)
  local lines = lines_of(text or "")
  local res = {
    format = "unknown",
    tests = {},
    summary = { passed = 0, failed = 0, ignored = 0, time = nil },
    errors = {},
    complete = false, -- a summary / result line was seen: the run got to its end
  }
  local by_key = {}
  local function test(name, crate)
    local key = M.key(crate, name)
    if not by_key[key] then
      by_key[key] = { name = name, crate = crate, status = "passed", output = {} }
      res.tests[#res.tests + 1] = by_key[key]
    end
    return by_key[key]
  end

  local i = 1
  local slow = {} -- tests nextest reported as slow while they ran
  local cur -- the libtest test whose output section is being read
  local block -- the nextest output block being read: { test, lines, attempt, status }
  local blocks = {} -- test -> the blocks of its attempts
  local libtest_time = 0
  local saw_result_line = false
  local successes = false -- in libtest's "successes:" sections (--show-output): output of passed tests

  -- Which runner wrote this: nextest announces itself before anything else, libtest says "running N tests".
  -- Only nextest output is searched for status lines: a test under `cargo test` can print anything.
  local nextest = false
  for _, l in ipairs(lines) do
    if
      l:match("Nextest run ID ")
      or l:match("^%s*Starting %d+ tests? across %d+ binar")
      or l:match("^%s*Summary %[")
    then
      nextest = true
      break
    elseif l:match("^running %d+ tests?$") then
      break
    end
  end

  local function close_block()
    if block then
      local out = nextest_output(block.lines, block.test.name)
      if #out > 0 then
        blocks[block.test] = blocks[block.test] or {}
        table.insert(blocks[block.test], { lines = out, attempt = block.attempt, status = block.status })
      end
      block = nil
    end
  end

  while i <= #lines do
    local l = lines[i]
    local st = nextest and M.nextest_status(l)
    if st then
      res.format = "nextest"
      close_block()
      cur = nil
      if st.marker then
        -- "still running": no result. A run stopped before one came must not list the test as passed
        if st.word == "SLOW" then
          slow[M.key(st.binary, st.name)] = true
        end
      else
        local t = test(st.name, st.binary)
        t.slow = t.slow or slow[M.key(st.binary, st.name)] or nil
        -- the end-of-run recap repeats a status line: it must not turn a result into a new one
        if st.status == "ignored" then
          t.status = "ignored"
        else
          t.status = st.status
          t.time = st.time
          t.raw_status = st.word
          t.tries = st.try or t.tries
          t.flaky = t.flaky or st.flaky or (st.try and st.try > 1 and st.status == "passed") or nil
          t.leaky = t.leaky or st.word:find("LEAK") ~= nil or st.word == "FL+LK" or st.word == "LKFAIL" or nil
          t.slow = t.slow or st.word:find("^SLOW") ~= nil or nil
          t.timed_out = st.word == "TIMEOUT" or st.word == "TMT" or nil
          block = { test = t, lines = {}, attempt = st.try, status = st.word }
        end
      end
    elseif l:match("^%-%-%- STD%u+:") and res.format ~= "libtest" then
      -- nextest before 0.9.9x
      local crate, name = l:match("^%-%-%- STD%u+:%s+(%S+)%s+(.-)%s*%-%-%-$")
      if name then
        close_block()
        block = { test = test(name, crate), lines = {} }
      end
    elseif l:match("^%s*Summary%s+%[") then
      res.format = "nextest"
      res.complete = true
      close_block()
      local secs2, rest2 = l:match("Summary%s+%[%s*([%d.]+)s%]%s+(.*)$")
      if rest2 then
        local s = res.summary
        s.time = tonumber(secs2)
        local run, of = rest2:match("(%d+)/(%d+) tests? run")
        s.total = tonumber(run or rest2:match("(%d+) tests? run"))
        s.not_run = of and (tonumber(of) - tonumber(run)) or nil
        s.passed = tonumber(rest2:match("(%d+) passed")) or 0
        s.timed_out = tonumber(rest2:match("(%d+) timed out")) or 0
        s.failed = (tonumber(rest2:match("(%d+) failed")) or 0)
          + (tonumber(rest2:match("(%d+) exec failed")) or 0)
          + s.timed_out
        s.ignored = tonumber(rest2:match("(%d+) skipped")) or 0
        s.slow = tonumber(rest2:match("(%d+) slow"))
        s.flaky = tonumber(rest2:match("(%d+) flaky"))
        s.leaky = tonumber(rest2:match("(%d+) leaky"))
      end
    elseif l:match("Nextest run ID %S+ with nextest profile: ") then
      res.format = "nextest"
      res.profile = l:match("with nextest profile: (%S+)")
    elseif block then
      if l == "" or l:match("^    ") or stream_header(l) then
        block.lines[#block.lines + 1] = l
      else
        close_block()
      end
    elseif l:match("^test .+ %.%.%.%s*.*$") and res.format ~= "nextest" then
      -- libtest: `test tests::foo ... ok`, `... FAILED`, `... ignored, reason`, optional ` <0.002s>`
      res.format = "libtest"
      local name, status = l:match("^test (.-) %.%.%.%s*(.*)$")
      name = name:gsub(" %- should panic$", "")
      local secs3 = status:match("<([%d.]+)s>")
      -- with --nocapture a test's own prints are glued to the status word ("FAILEDprobing ...")
      local word = status:match("^(FAILED)")
        or status:match("^(ok)")
        or status:match("^(ignored)")
        or status:match("^(%a+)")
      local t = test(name)
      -- one binary reports a test once: a second report of a name is another binary's test of that name
      if t.listed then
        t = { name = name, status = "passed", output = {} }
        by_key[M.key(nil, name)] = t
        res.tests[#res.tests + 1] = t
      end
      t.listed = true
      -- no status word: a parallel test printed between "test x ... " and its "ok"; it did not fail
      -- (a failure prints FAILED on that line), so it keeps what it had
      if word then
        t.status = word == "ok" and "passed"
          or (word == "ignored" and "ignored" or (word == "FAILED" and "failed" or "passed"))
        t.reason = word == "ignored" and status:match("^ignored, (.-)%s*$") or t.reason
      end
      t.time = tonumber(secs3)
      cur = nil
    elseif l == "successes:" or l == "failures:" then
      successes = l == "successes:"
      cur = nil
    elseif l:match("^---- .- stdout ----$") then
      local name = l:match("^%-%-%-%- (.-) stdout %-%-%-%-$")
      -- a doc-test's section header drops the "- compile" / "- compile fail" its result line carries
      if not by_key[M.key(nil, name)] then
        by_key[M.key(nil, name)] = by_key[M.key(nil, name .. " - compile fail")]
          or by_key[M.key(nil, name .. " - compile")]
      end
      cur = test(name)
      cur.output = {}
      if not successes then
        cur.status = "failed"
      end
    elseif l:match("^test result: ") then
      res.format = res.format == "unknown" and "libtest" or res.format
      res.complete = true
      saw_result_line = true
      successes = false
      local p = tonumber(l:match("(%d+) passed")) or 0
      local f = tonumber(l:match("(%d+) failed")) or 0
      local ig = tonumber(l:match("(%d+) ignored")) or 0
      res.summary.passed = (res.summary.passed or 0) + p
      res.summary.failed = (res.summary.failed or 0) + f
      res.summary.ignored = (res.summary.ignored or 0) + ig
      libtest_time = libtest_time + (tonumber(l:match("finished in ([%d.]+)s")) or 0)
      cur = nil
    elseif cur and l:match("^running %d+ test") then
      cur = nil
    elseif cur then
      cur.output[#cur.output + 1] = l
    end
    i = i + 1
  end
  close_block()
  for t, bl in pairs(blocks) do
    if t.flaky and t.status == "passed" and bl[1].status ~= "PASS" then
      -- the attempt that failed is the one worth reading
      t.output = { ("[attempt %d: %s]"):format(bl[1].attempt or 1, bl[1].status) }
      vim.list_extend(t.output, bl[1].lines)
    else
      t.output = bl[#bl].lines
    end
  end
  -- --nocapture (neotest's rustaceanvim adapter): no per-test sections, the panic text is printed in the
  -- stream under the thread's name, which is the test's path; status lines of other tests can sit inside
  -- such a block (parallel tests), they are skipped
  for idx, l in ipairs(lines) do
    local name = l:match("^thread '(.-)'.-panicked at ")
    local t = name and res.format == "libtest" and by_key[M.key(nil, name)]
    if t and #t.output == 0 then
      t.output[1] = l
      t.status = "failed"
      local n = 0
      for k = idx + 1, math.min(idx + 12, #lines) do
        local x = lines[k]
        -- parallel tests can print a blank line right after the header: a block is not over before it has a message
        if x:match("^thread '") or (x == "" and #t.output >= 2) then
          break
        end
        if x ~= "" and not x:match("^test .+ %.%.%. ") then
          t.output[#t.output + 1] = x
        end
        n = n + 1
      end
    end
  end
  for _, t in ipairs(res.tests) do
    trim_blank(t.output)
    -- doc-tests are named by file and line, not by a test binary: their own group in the panel
    if not t.crate and t.name:match("^.- %- .-%(line %d+%)") then
      t.crate = "doc-tests"
    end
  end
  if saw_result_line then
    res.summary.time = libtest_time
  end
  -- counts from the tests when the summary line was missing (a killed run)
  if not res.summary.total then
    local c = M.count(res.tests)
    if saw_result_line then
      res.summary.total = res.summary.passed + res.summary.failed + res.summary.ignored
    else
      res.summary.passed, res.summary.failed, res.summary.ignored = c.passed, c.failed, c.ignored
      res.summary.total = #res.tests
    end
  end
  if #res.tests == 0 or not res.complete then
    res.errors = build_errors(lines)
  end
  return res
end

--- `thread 'x' panicked at src/lib.rs:12:5:` + message of a failed test's output:
--- { file, line, message } or nil.
function M.panic_of(output)
  for idx, l in ipairs(output) do
    local file, ln = l:match("panicked at ([^:]+):(%d+):%d+")
    if file then
      local msg = output[idx + 1] or ""
      if msg:match("^note: run with") then
        msg = ""
      end
      return { file = file, line = tonumber(ln), message = msg }
    end
  end
end

--- One line saying why a test failed, for the failure summary.
function M.failure_reason(t, assertion, panic)
  if assertion then
    return "assert_" .. assertion.kind .. "!" .. (assertion.message and (": " .. assertion.message) or "")
  end
  if panic and vim.trim(panic.message) ~= "" then
    return vim.trim(panic.message)
  end
  local first
  for _, l in ipairs(t.output) do
    if l:match("^Error: ") then
      return vim.trim(l)
    end
    local aborted = l:match("^%s*%(test (aborted .*)%)$")
    if aborted then
      return aborted
    end
    if not first and vim.trim(l) ~= "" and not l:match("^%[%a+%]$") then
      first = vim.trim(l)
    end
  end
  if t.timed_out then
    return "timed out"
  end
  return first or t.raw_status or ""
end

--- Several outputs of one run (neotest runs a file or a target at a time) as one parsed result.
function M.merge(list)
  local res = {
    format = "unknown",
    tests = {},
    errors = {},
    complete = #list > 0,
    summary = {},
  }
  local at = {}
  local not_run, unparsed = 0, 0
  for _, p in ipairs(list) do
    res.format = res.format == "unknown" and p.format or res.format
    res.profile = res.profile or p.profile
    res.complete = res.complete and p.complete
    vim.list_extend(res.errors, p.errors or {})
    for _, t in ipairs(p.tests) do
      local k = M.key(t.crate, t.name)
      if at[k] then
        res.tests[at[k]] = t
      else
        res.tests[#res.tests + 1] = t
        at[k] = #res.tests
      end
    end
    not_run = not_run + (p.summary.not_run or 0)
    unparsed = unparsed + (p.summary.unparsed or 0)
  end
  res.summary = M.count(res.tests)
  -- runs side by side: their times do not add up, the wall time of the consumer is the figure
  res.summary.time = #list == 1 and list[1].summary.time or nil
  res.summary.not_run = not_run > 0 and not_run or nil
  res.summary.unparsed = unparsed > 0 and unparsed or nil
  return res
end

-- ------------------------------------------------------------------ assert diff

--- Break a Debug-printed value into one token per line, indented by nesting: `Foo { a: 1, b: [1, 2] }`
--- becomes lines a structural line diff can work on. Quoted strings are kept whole.
function M.pretty(text)
  local out, cur, depth, i, n = {}, "", 0, 1, #text
  local function flush()
    if cur:match("%S") then
      out[#out + 1] = string.rep("  ", depth) .. vim.trim(cur)
    end
    cur = ""
  end
  while i <= n do
    local c = text:sub(i, i)
    if c == '"' then
      local j = i + 1
      while j <= n do
        local d = text:sub(j, j)
        if d == "\\" then
          j = j + 1
        elseif d == '"' then
          break
        end
        j = j + 1
      end
      cur = cur .. text:sub(i, j)
      i = j
    elseif c == "{" or c == "[" or c == "(" then
      cur = cur .. c
      flush()
      depth = depth + 1
    elseif c == "}" or c == "]" or c == ")" then
      flush()
      depth = math.max(0, depth - 1)
      cur = c
      -- keep a trailing comma with its bracket
      if text:sub(i + 1, i + 1) == "," then
        cur = cur .. ","
        i = i + 1
      end
      flush()
    elseif c == "," then
      cur = cur .. c
      flush()
      if text:sub(i + 1, i + 1) == " " then
        i = i + 1
      end
    else
      cur = cur .. c
    end
    i = i + 1
  end
  flush()
  return out
end

--- Common prefix and suffix trimmed from a pair: returns the (start, end) byte ranges that differ.
local function changed_span(a, b)
  local p = 0
  local m = math.min(#a, #b)
  while p < m and a:byte(p + 1) == b:byte(p + 1) do
    p = p + 1
  end
  -- start the span at the beginning of the word ("re|fused" -> "refused")
  while p > 0 and a:sub(p, p):match("[%w_]") do
    p = p - 1
  end
  local s = 0
  while s < m - p and a:byte(#a - s) == b:byte(#b - s) do
    s = s + 1
  end
  return { p, #a - s }, { p, #b - s }
end

--- Find an assert_eq! / assert_ne! failure in a test's output.
---@return { kind: string, message: string?, left: string, right: string, diff: table[] }|nil
function M.assert_diff(output)
  for idx, l in ipairs(output) do
    local op = l:match("assertion `left ([=!]=) right` failed")
    op = op and op:sub(1, 1)
    if op then
      local message = l:match("assertion `left [=!]= right` failed: (.+)$")
      local left, right
      for k = idx + 1, math.min(idx + 6, #output) do
        left = left or output[k]:match("^%s*left: (.*)$")
        right = right or output[k]:match("^%s*right: (.*)$")
      end
      if left and right then
        local a, b = M.pretty(left), M.pretty(right)
        local diff = {}
        if #a == 1 and #b == 1 then
          -- scalars / one string: show the differing span
          local sa, sb = changed_span(a[1], b[1])
          diff[#diff + 1] = { sign = "-", text = vim.trim(a[1]), span = { sa[1], sa[2] } }
          diff[#diff + 1] = { sign = "+", text = vim.trim(b[1]), span = { sb[1], sb[2] } }
        else
          local hunks = vim.text.diff(
            table.concat(a, "\n") .. "\n",
            table.concat(b, "\n") .. "\n",
            { result_type = "indices", algorithm = "myers" }
          )
          local ia, ib = 1, 1
          local function same(upto_a, upto_b)
            while ia <= upto_a and ib <= upto_b do
              diff[#diff + 1] = { sign = " ", text = a[ia] }
              ia, ib = ia + 1, ib + 1
            end
          end
          for _, h in ipairs(hunks) do
            local sa, ca, sb, cb = h[1], h[2], h[3], h[4]
            -- vim.text.diff reports the line before an insertion/deletion when the count is 0
            local a_from = ca == 0 and sa + 1 or sa
            local b_from = cb == 0 and sb + 1 or sb
            same(a_from - 1, b_from - 1)
            for _ = 1, ca do
              diff[#diff + 1] = { sign = "-", text = a[ia] }
              ia = ia + 1
            end
            for _ = 1, cb do
              diff[#diff + 1] = { sign = "+", text = b[ib] }
              ib = ib + 1
            end
          end
          same(#a, #b)
        end
        return { kind = op == "=" and "eq" or "ne", message = message, left = left, right = right, diff = diff }
      end
    end
  end
end

-- ------------------------------------------------------------------ rendering

local function secs(t)
  return t and (t < 10 and ("%.3fs"):format(t) or ("%.1fs"):format(t)) or ""
end

local LABEL = { passed = "ok  ", failed = "FAIL", ignored = "skip" }
local ORDER = { failed = 1, passed = 2, ignored = 3 }
local HELP = "<CR> jump   t run   d debug   r rerun failed   R run again   p passed on/off   s slowest first"
  .. "   H history   ]f [f failures   za fold   o log   q close"

--- "4.015s", slow / flaky / leaky / timed out / signal: what a row says after the name.
local function row_marks(t)
  local marks = {}
  if t.time then
    marks[#marks + 1] = secs(t.time)
  end
  if t.timed_out then
    marks[#marks + 1] = "timed out"
  elseif t.status == "failed" and (t.raw_status or ""):match("^[SA]") and t.raw_status ~= "SLOW" then
    marks[#marks + 1] = (t.raw_status:match("^SIG") or t.raw_status == "ABORT") and t.raw_status
      or ("SIG" .. t.raw_status)
  end
  if t.slow and not t.timed_out then
    marks[#marks + 1] = "slow"
  end
  if t.flaky then
    marks[#marks + 1] = "flaky" .. (t.tries and (" (attempt " .. t.tries .. ")") or "")
  elseif t.tries and t.tries > 1 then
    marks[#marks + 1] = t.tries .. " attempts"
  end
  if t.leaky then
    marks[#marks + 1] = "leaky"
  end
  if t.reason then
    marks[#marks + 1] = t.reason
  end
  return marks
end

--- "(2 slow, 1 flaky)" or "".
local function paren(s, fields)
  local bits = {}
  for _, f in ipairs(fields) do
    if (s[f[1]] or 0) > 0 then
      bits[#bits + 1] = s[f[1]] .. " " .. f[2]
    end
  end
  return #bits > 0 and (" (" .. table.concat(bits, ", ") .. ")") or ""
end

--- The location a failure points at: the panic's, or the doc-test's own line (its panic is in a generated file).
local function failure_location(t)
  local pn = M.panic_of(t.output)
  local dfile, dline = t.name:match("^(.-) %- .-%(line (%d+)%)")
  if dfile then
    pn = pn or { message = "" }
    pn.file, pn.line = dfile, tonumber(dline)
  end
  return pn
end

--- Build the panel text from a run.
---@param run { parsed: table, wall: number?, profile: string?, coverage: table?, ids: table?, title: string?,
---  hide_passed: boolean?, by_time: boolean? }
---@return { lines: string[], hl: table[], folds: table[], entries: table<integer, table> }
function M.render(run)
  local p = run.parsed
  local lines, hl, folds, entries = {}, {}, {}, {}
  local function add(text, group, entry)
    -- a test may print anything: a line of the buffer cannot hold a newline or a NUL
    lines[#lines + 1] = (text:gsub("[%z\n\r]", " "))
    if group then
      hl[#hl + 1] = { #lines - 1, 0, -1, group }
    end
    if entry then
      entries[#lines] = entry
    end
    return #lines
  end
  local s = p.summary
  local errors = p.errors or {}
  local broken = #errors > 0 and #p.tests == 0
  local head = broken and ((run.title or "Tests") .. "  did not run: build or runner error")
    or ("%s  %d failed%s  %d passed%s  %d skipped%s"):format(
      run.title or "Tests",
      s.failed or 0,
      paren(s, { { "timed_out", "timed out" } }),
      s.passed or 0,
      paren(s, { { "slow", "slow" }, { "flaky", "flaky" }, { "leaky", "leaky" } }),
      s.ignored or 0,
      (s.not_run or 0) > 0 and ("  " .. s.not_run .. " not run") or ""
    )
  local bits = {}
  if run.rerun_wall then
    bits[#bits + 1] = "last rerun " .. secs(run.rerun_wall)
  elseif s.time or run.wall then
    -- one duration, what was waited for (build and run); the runner's own time when nobody timed the run. The
    -- tests' own times are on their rows
    bits[#bits + 1] = "took " .. secs(run.wall or s.time)
  end
  local profile = p.profile or run.profile
  if profile then
    bits[#bits + 1] = "nextest profile " .. profile
  end
  if run.coverage then
    bits[#bits + 1] = ("coverage %.1f%% of %d lines"):format(run.coverage.pct, run.coverage.found)
  end
  add(
    head .. (#bits > 0 and ("   " .. table.concat(bits, "   ")) or ""),
    (broken or (s.failed or 0) > 0) and "DiagnosticError" or "DiagnosticOk"
  )
  add(HELP, "Comment")
  if (s.unparsed or 0) > 0 then
    add(s.unparsed .. " more failure(s) the runner counted are not listed: o opens the raw log", "DiagnosticWarn")
  end
  add("")

  if broken then
    add("Errors", "Title")
    for _, e in ipairs(errors) do
      local at = e.file and ("  " .. e.file .. ":" .. e.line) or ""
      local entry = { file = e.file, line = e.line, col = e.col }
      local msg = #e.message > 300 and (e.message:sub(1, 300) .. " ...") or e.message
      local row = add("  " .. msg .. at, "DiagnosticError", entry)
      for k = 2, #(e.text or {}) do
        -- a linker command line is kilobytes long: the raw log (o) has all of it
        local x = e.text[k]
        add("    " .. (#x > 300 and (x:sub(1, 300) .. " ...") or x), "Comment", entry)
      end
      if #lines > row then
        folds[#folds + 1] = { row + 1, #lines, open = true }
      end
    end
    return { lines = lines, hl = hl, folds = folds, entries = entries }
  end

  local function id_of(t)
    local ids = run.ids
    return ids and (ids[M.key(t.crate, t.name)] or ids[t.name])
  end

  local failed = vim.tbl_filter(function(t)
    return t.status == "failed"
  end, p.tests)
  if #failed > 0 then
    add("Failures", "Title")
    table.sort(failed, function(a, b)
      if a.name ~= b.name then
        return a.name < b.name
      end
      return (a.crate or "") < (b.crate or "")
    end)
    for _, t in ipairs(failed) do
      local pn = failure_location(t)
      local why = M.failure_reason(t, M.assert_diff(t.output), pn)
      add(
        ("  FAIL %s%s  %s"):format(t.name, pn and ("  " .. pn.file .. ":" .. pn.line) or "", why),
        "DiagnosticError",
        { test = t, id = id_of(t), file = pn and pn.file, line = pn and pn.line, failure = true }
      )
    end
    add("")
  end

  add("Tests", "Title")
  -- one group per test binary when there is more than one (the crate / target tree of an IDE), failures first
  local groups, by_binary = {}, {}
  for _, t in ipairs(p.tests) do
    local k = t.crate or ""
    if not by_binary[k] then
      by_binary[k] = { binary = k, tests = {} }
      groups[#groups + 1] = by_binary[k]
    end
    table.insert(by_binary[k].tests, t)
  end
  for _, g in ipairs(groups) do
    g.count = M.count(g.tests)
    -- stable: failures first, then passed, then skipped, in the order the runner reported them
    local sorted = {}
    for rank = 1, 3 do
      for _, t in ipairs(g.tests) do
        if ORDER[t.status] == rank then
          sorted[#sorted + 1] = t
        end
      end
    end
    if run.by_time then
      -- "sort by duration": the slowest first, whatever their result (a stable tie break: the order above)
      local at = {}
      for i, t in ipairs(sorted) do
        at[t] = i
      end
      table.sort(sorted, function(a, b)
        if (a.time or -1) ~= (b.time or -1) then
          return (a.time or -1) > (b.time or -1)
        end
        return at[a] < at[b]
      end)
    end
    g.tests = sorted
  end
  if #groups > 1 then
    table.sort(groups, function(a, b)
      local fa, fb = a.count.failed > 0, b.count.failed > 0
      if fa ~= fb then
        return fa
      end
      return a.binary < b.binary
    end)
  end
  for _, g in ipairs(groups) do
    if #groups > 1 then
      local spent = 0
      for _, t in ipairs(g.tests) do
        spent = spent + (t.time or 0)
      end
      add(
        ("%s  %d failed  %d passed  %d skipped%s"):format(
          g.binary ~= "" and g.binary or "(other)",
          g.count.failed,
          g.count.passed,
          g.count.ignored,
          spent > 0 and ("  " .. secs(spent)) or ""
        ),
        "Directory"
      )
    end
    for _, t in ipairs(g.tests) do
      if not (run.hide_passed and t.status == "passed") then
        local marks = row_marks(t)
        local entry = { test = t, id = id_of(t) }
        local row = add(
          ("%s %s%s%s"):format(
            LABEL[t.status],
            t.name,
            t.crate and ("  [" .. t.crate .. "]") or "",
            #marks > 0 and ("  " .. table.concat(marks, "  ")) or ""
          ),
          t.status == "failed" and "DiagnosticError"
            or (t.status == "ignored" and "Comment")
            or ((t.flaky or t.leaky or t.slow) and "DiagnosticWarn" or nil),
          entry
        )
        if t.status ~= "passed" or #t.output > 0 then
          local ad = t.status == "failed" and M.assert_diff(t.output)
          if ad and ad.kind == "ne" then
            -- assert_ne! failed because the two are the same: there is no difference to show
            add(
              ("  assert_ne! failed%s: both sides are %s"):format(ad.message and (": " .. ad.message) or "", ad.left),
              "Special",
              entry
            )
            add("")
          elseif ad then
            add(("  assert_%s! failed%s"):format(ad.kind, ad.message and (": " .. ad.message) or ""), "Special", entry)
            for _, d in ipairs(ad.diff) do
              local r = add(
                ("  %s %s"):format(d.sign, d.text),
                d.sign == "-" and "DiffDelete" or (d.sign == "+" and "DiffAdd" or "Comment"),
                entry
              )
              if d.span then
                -- the changed span within the line (2 columns of "  X " prefix)
                hl[#hl + 1] = { r - 1, 4 + d.span[1], 4 + d.span[2], "DiffText" }
              end
            end
            add("")
          end
          for _, o in ipairs(t.output) do
            add("    " .. o, "Comment", entry)
          end
          if t.status == "failed" or #t.output > 0 then
            folds[#folds + 1] = { row + 1, #lines, open = t.status == "failed" }
          end
        end
      end
    end
  end
  if #p.tests == 0 then
    add("no test results in the output", "Comment")
  end
  return { lines = lines, hl = hl, folds = folds, entries = entries }
end

-- ------------------------------------------------------------------ the panel

M.state = { run = nil, log = nil, failed_ids = {}, coverage = nil, win = nil, buf = nil, history = {} }

--- How many runs `H` in the panel offers (the test history of an IDE).
M.history_size = 10

--- Keep a finished run with what the panel needs to work on it again.
function M.remember(run)
  local h = M.state.history
  table.insert(h, 1, {
    run = run,
    at = os.date("%H:%M:%S"),
    log = M.state.log,
    failed_ids = M.state.failed_ids,
    positions = M.state.positions,
  })
  h[M.history_size + 1] = nil
end

--- `H`: an earlier run of this session back into the panel.
function M.pick_run()
  local h = M.state.history
  if #h == 0 then
    return vim.notify("no earlier run", vim.log.levels.INFO, { title = "tests" })
  end
  vim.ui.select(h, {
    prompt = "Test history",
    format_item = function(e)
      local s = e.run.parsed.summary
      return ("%s  %d failed  %d passed  %d skipped  %s"):format(
        e.at,
        s.failed or 0,
        s.passed or 0,
        s.ignored or 0,
        e.run.title or "Tests"
      )
    end,
  }, function(e)
    if not e then
      return
    end
    M.state.log, M.state.failed_ids, M.state.positions = e.log, e.failed_ids, e.positions
    M.show(e.run, { enter = true })
  end)
end

function M.foldtext()
  local first = vim.fn.getline(vim.v.foldstart)
  return ("    ... %d lines of output"):format(vim.v.foldend - vim.v.foldstart + 1)
    .. (first:match("panicked") and "  (panic)" or "")
end

local function panel_buf()
  local b = M.state.buf
  if b and vim.api.nvim_buf_is_valid(b) then
    return b
  end
  b = vim.api.nvim_create_buf(false, true)
  vim.bo[b].buftype = "nofile"
  vim.bo[b].bufhidden = "hide"
  vim.bo[b].swapfile = false
  vim.bo[b].filetype = "xynotests"
  pcall(vim.api.nvim_buf_set_name, b, "xyno://tests")
  M.state.buf = b
  local function map(lhs, fn, desc)
    vim.keymap.set("n", lhs, fn, { buffer = b, nowait = true, desc = desc })
  end
  map("q", function()
    M.close()
  end, "Close test panel")
  map("<CR>", function()
    M.jump()
  end, "Jump to test")
  map("r", function()
    M.rerun_failed()
  end, "Rerun failed tests")
  map("R", function()
    M.run_again()
  end, "Run the last run again")
  map("t", function()
    M.run_at_cursor()
  end, "Run the test under the cursor")
  map("d", function()
    M.run_at_cursor("dap")
  end, "Debug the test under the cursor")
  map("p", function()
    M.toggle_passed()
  end, "Show / hide passed tests")
  map("H", function()
    M.pick_run()
  end, "Test history")
  map("s", function()
    M.toggle_sort()
  end, "Slowest tests first / failures first")
  map("]f", function()
    M.goto_failure(1)
  end, "Next failure")
  map("[f", function()
    M.goto_failure(-1)
  end, "Previous failure")
  map("o", function()
    M.open_log()
  end, "Open raw log")
  return b
end

--- Show a run in the panel and open it (focus stays where it was unless enter).
function M.show(run, opts)
  opts = opts or {}
  M.state.run = run
  local b = panel_buf()
  run.hide_passed = M.state.hide_passed
  run.by_time = M.state.by_time
  local r = M.render(run)
  M.state.rendered = r
  vim.bo[b].modifiable = true
  vim.api.nvim_buf_set_lines(b, 0, -1, false, r.lines)
  vim.bo[b].modifiable = false
  vim.api.nvim_buf_clear_namespace(b, ns, 0, -1)
  for _, h in ipairs(r.hl) do
    pcall(
      vim.api.nvim_buf_set_extmark,
      b,
      ns,
      h[1],
      h[2],
      h[3] == -1 and { line_hl_group = h[4] } or { end_col = h[3], hl_group = h[4] }
    )
  end
  local win = M.state.win
  if not (win and vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) == b) then
    local cur = vim.api.nvim_get_current_win()
    vim.cmd("botright 16split")
    win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(win, b)
    M.state.win = win
    if not opts.enter then
      vim.api.nvim_set_current_win(cur)
    end
  elseif opts.enter then
    vim.api.nvim_set_current_win(win)
  end
  vim.wo[win].wrap = true
  vim.wo[win].foldmethod = "manual"
  vim.wo[win].foldtext = "v:lua.require'config.test_ui'.foldtext()"
  vim.wo[win].foldcolumn = "0"
  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].signcolumn = "no"
  -- test output is indented text: trailing-space markers would draw "----" on its blank lines
  vim.wo[win].list = false
  vim.api.nvim_win_call(win, function()
    vim.cmd("silent! normal! zE")
    for _, f in ipairs(r.folds) do
      if f[2] >= f[1] then
        vim.cmd(("silent! %d,%dfold"):format(f[1], f[2]))
        if f.open then
          vim.cmd(("silent! %dfoldopen"):format(f[1]))
        end
      end
    end
    vim.cmd("silent! normal! gg")
  end)
  return r
end

function M.close()
  local w = M.state.win
  if w and vim.api.nvim_win_is_valid(w) then
    pcall(vim.api.nvim_win_close, w, true)
  end
  M.state.win = nil
end

function M.toggle()
  local w = M.state.win
  if w and vim.api.nvim_win_is_valid(w) then
    return M.close()
  end
  if not M.state.run then
    return vim.notify("no test run yet (<leader>tr, <leader>tt, <leader>tD)", vim.log.levels.INFO, { title = "tests" })
  end
  M.show(M.state.run, { enter = true })
end

--- A window of the current tab that shows a normal file buffer (not the panel), else the current one.
local function code_window()
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if w ~= M.state.win and vim.bo[vim.api.nvim_win_get_buf(w)].buftype == "" then
      return w
    end
  end
end

local function entry_at_cursor()
  local r = M.state.rendered
  return r and r.entries[vim.api.nvim_win_get_cursor(0)[1]]
end

--- <CR>: a failure row (and the rows of a failed test without a discovered position) to where it failed, a test
--- row to the test.
function M.jump()
  local e = entry_at_cursor()
  if not e then
    return
  end
  local file, line, col = e.file, e.line, e.col
  local pos = e.id and M.state.positions and M.state.positions[e.id]
  if not file and pos then
    file, line = pos.path, pos.line
  end
  if not file and e.test and e.test.status == "failed" then
    local pn = M.panic_of(e.test.output)
    file, line = pn and pn.file, pn and pn.line
  end
  if not file then
    return vim.notify("no source location for this entry", vim.log.levels.INFO, { title = "tests" })
  end
  -- paths in the output are relative to the workspace the tests ran in
  local root = (M.state.run and M.state.run.root) or require("xyno_rust.rust_context").root() or vim.uv.cwd()
  if not vim.uv.fs_stat(file) and vim.uv.fs_stat(root .. "/" .. file) then
    file = root .. "/" .. file
  end
  local target = code_window()
  if target then
    vim.api.nvim_set_current_win(target)
  end
  vim.cmd.edit(vim.fn.fnameescape(file))
  pcall(vim.api.nvim_win_set_cursor, 0, { line or 1, col and math.max(col - 1, 0) or 0 })
end

--- `t` / `d`: run (or debug) the test under the cursor; the other rows of the panel stay.
function M.run_at_cursor(strategy)
  local e = entry_at_cursor()
  if not (e and e.id) then
    return vim.notify(
      "no neotest position for this row: open the test's file, or rerun it from the source",
      vim.log.levels.INFO,
      { title = "tests" }
    )
  end
  M.state.rerunning = true
  local target = code_window()
  if strategy and target then
    -- the debugger jumps to source lines: not inside the panel
    vim.api.nvim_set_current_win(target)
  end
  require("nio").run(function()
    require("neotest").run.run({ e.id, strategy = strategy })
    M.state.rerunning = false
  end)
end

--- `R`: the last run again (all of it, not only the failures).
function M.run_again()
  M.state.rerunning = false
  require("neotest").run.run_last()
end

--- `p`: passed tests out of / back into the list.
function M.toggle_passed()
  M.state.hide_passed = not M.state.hide_passed
  if M.state.run then
    M.show(M.state.run, {})
  end
end

--- `s`: the slowest tests first within their group / failures first again.
function M.toggle_sort()
  M.state.by_time = not M.state.by_time
  if M.state.run then
    M.show(M.state.run, {})
  end
end

--- `]f` / `[f`: the next / previous failed test.
function M.goto_failure(dir)
  local r = M.state.rendered
  if not r then
    return
  end
  local rows = {}
  for row, text in ipairs(r.lines) do
    if text:match("^FAIL ") then
      rows[#rows + 1] = row
    end
  end
  if #rows == 0 then
    return
  end
  local at = vim.api.nvim_win_get_cursor(0)[1]
  local to
  if dir > 0 then
    for _, row in ipairs(rows) do
      if row > at then
        to = row
        break
      end
    end
    to = to or rows[1]
  else
    for i = #rows, 1, -1 do
      if rows[i] < at then
        to = rows[i]
        break
      end
    end
    to = to or rows[#rows]
  end
  vim.api.nvim_win_set_cursor(0, { to, 0 })
end

function M.open_log()
  local log = M.state.log
  if not log or not vim.uv.fs_stat(log) then
    return vim.notify("no raw log for this run", vim.log.levels.INFO, { title = "tests" })
  end
  vim.cmd("botright split " .. vim.fn.fnameescape(log))
end

-- ------------------------------------------------------------------ neotest + doctests

--- Failed neotest position ids of the last run (set by the neotest consumer).
function M.rerun_failed()
  local ids = M.state.failed_ids
  if not ids or #ids == 0 then
    return vim.notify("no failed tests to rerun", vim.log.levels.INFO, { title = "tests" })
  end
  local ok, nio = pcall(require, "nio")
  if not ok then
    return
  end
  M.state.rerunning = true
  nio.run(function()
    for _, id in ipairs(ids) do
      require("neotest").run.run(id)
    end
    M.state.rerunning = false
  end)
end

--- neotest consumer: build the panel when a run finishes.
M.slow_after_s = 60

function M.consumer(client)
  -- stopping a run (<leader>tS) stops the doc-tests that run after it too
  if type(client.stop) == "function" then
    local stop = client.stop
    client.stop = function(self, ...)
      require("config.test_adapter").stop_doctests()
      return stop(self, ...)
    end
  end
  local started
  client.listeners.run = function()
    started = started or vim.uv.hrtime()
    -- a test that never ends (a deadlock, a loop) leaves the summary on "running" for ever: say how to get out
    local mine = started
    vim.defer_fn(function()
      if started == mine then
        vim.notify(
          "tests still running after "
            .. M.slow_after_s
            .. " s: <leader>tS stops them, <leader>to shows the output so far",
          vim.log.levels.WARN,
          { title = "tests" }
        )
      end
    end, M.slow_after_s * 1000)
    return {}
  end
  client.listeners.results = function(adapter_id, results, partial)
    if partial then
      return {}
    end
    local wall = started and (vim.uv.hrtime() - started) / 1e9
    started = nil
    -- the runs the adapter parsed (config/test_adapter.lua), one per spec neotest ran; else the output files
    local runs, seen = {}, {}
    local failed_ids, ids, positions = {}, {}, {}
    local position_ids = vim.tbl_keys(results)
    table.sort(position_ids)
    for _, id in ipairs(position_ids) do
      local result = results[id]
      local run = result.xyno_run
      if run and not seen[run] then
        seen[run] = true
        runs[#runs + 1] = run
      end
      local pos = client:get_position(id, { adapter = adapter_id })
      local d = pos and pos:data()
      if d and d.type == "test" then
        if result.status == "failed" then
          failed_ids[#failed_ids + 1] = id
        end
        local of = result.xyno_test
        -- libtest names are module paths: without the adapter's answer, match the id's tail
        local name = of and of.name or id:match("::(.+)$")
        if name then
          if of then
            ids[M.key(of.binary, name)] = id
          end
          ids[name] = ids[name] or id
          positions[id] = { path = d.path, line = d.range and d.range[1] + 1 or 1 }
        end
      end
    end
    local parsed_list, log, root = {}, nil, nil
    for _, run in ipairs(runs) do
      parsed_list[#parsed_list + 1] = run.parsed
      log, root = log or run.log, root or run.root
    end
    if #parsed_list == 0 then
      local read = {}
      for _, id in ipairs(position_ids) do
        local path = results[id].output
        if path and not read[path] then
          read[path] = true
          local f = io.open(path, "rb")
          if f then
            parsed_list[#parsed_list + 1] = M.parse(f:read("*a"))
            f:close()
            log = log or path
          end
        end
      end
    end
    local parsed = M.merge(parsed_list)
    -- a test the output shows as failed is rerunnable, whatever status its position got
    do
      local have = {}
      for _, id in ipairs(failed_ids) do
        have[id] = true
      end
      for _, tt in ipairs(parsed.tests) do
        local id = tt.status == "failed" and (ids[M.key(tt.crate, tt.name)] or ids[tt.name])
        if id and not have[id] then
          have[id] = true
          failed_ids[#failed_ids + 1] = id
        end
      end
      table.sort(failed_ids)
    end
    -- read now: `rerun_failed` clears the flag as soon as neotest returns, before the scheduled part runs
    local rerun = M.state.rerunning
    vim.schedule(function()
      local prev = M.state.run
      if rerun and prev then
        -- a rerun of some tests: they replace their old rows, the rest of the run stays
        parsed, ids, positions, failed_ids = M.merge_rerun(prev, parsed, ids, positions)
        root = root or prev.root
      end
      M.state.failed_ids = failed_ids
      M.state.positions = positions
      M.state.log = log
      local run = {
        parsed = parsed,
        -- after a rerun of some tests the run's duration is not this one's
        rerun_wall = rerun and prev and wall or nil,
        wall = not (rerun and prev) and wall or nil,
        profile = parsed.profile,
        coverage = M.state.coverage,
        ids = ids,
        root = root,
      }
      local s = parsed.summary
      if #parsed.tests > 0 or #parsed.errors > 0 then
        M.remember(run)
      end
      if (s.failed or 0) > 0 or #parsed.errors > 0 or (M.state.win and vim.api.nvim_win_is_valid(M.state.win)) then
        M.show(run, {})
      elseif #parsed.tests == 0 then
        -- nothing came back (stopped, no test matched, an adapter error): not a green run
        M.state.run = run
        vim.notify(
          "tests: no results; <leader>to shows the output, <leader>tp the panel",
          vim.log.levels.WARN,
          { title = "tests" }
        )
      else
        -- a green run does not take screen space; <leader>tp shows it
        M.state.run = run
        vim.notify(
          ("tests: %d passed%s%s%s"):format(
            s.passed or 0,
            (s.ignored or 0) > 0 and (", " .. s.ignored .. " skipped") or "",
            (s.flaky or 0) > 0 and (", " .. s.flaky .. " flaky") or "",
            wall and (" in " .. secs(wall)) or ""
          ),
          vim.log.levels.INFO,
          { title = "tests" }
        )
      end
    end)
    return {}
  end
end

--- The previous run with the tests of `parsed` (a rerun of some of it) put in place of their old rows.
function M.merge_rerun(prev, parsed, ids, positions)
  local old = prev.parsed
  local at = {}
  for i, t in ipairs(old.tests) do
    at[M.key(t.crate, t.name)] = i
  end
  local tests = vim.list_extend({}, old.tests)
  for _, t in ipairs(parsed.tests) do
    local i = at[M.key(t.crate, t.name)]
    if i then
      tests[i] = t
    else
      tests[#tests + 1] = t
    end
  end
  local merged = vim.tbl_extend("force", old, { tests = tests, errors = parsed.errors or {} })
  merged.summary = M.count(tests)
  ids = vim.tbl_extend("force", prev.ids or {}, ids)
  positions = vim.tbl_extend("force", M.state.positions or {}, positions)
  local failed_ids = {}
  for _, t in ipairs(tests) do
    local id = t.status == "failed" and (ids[M.key(t.crate, t.name)] or ids[t.name])
    if id then
      failed_ids[#failed_ids + 1] = id
    end
  end
  table.sort(failed_ids)
  return merged, ids, positions, failed_ids
end

--- The tests a coverage run ran are test results like any other ("Run with Coverage" in an IDE shows both): the
--- panel gets them from the run's output. It opens by itself for a failure or a build error, else it is only
--- kept (<leader>tp) or refreshed where open.
---@param text string what `cargo llvm-cov [nextest]` printed
function M.coverage_results(text, root, coverage)
  M.state.coverage = coverage or M.state.coverage
  local parsed = M.parse(text)
  local open = M.state.win and vim.api.nvim_win_is_valid(M.state.win)
  if #parsed.tests == 0 and #parsed.errors == 0 then
    if M.state.run then
      M.state.run.coverage = coverage or M.state.run.coverage
      if open then
        M.show(M.state.run, {})
      end
    end
    return
  end
  -- libtest reports no Summary line's worth of names for the header: count what was read
  if parsed.format ~= "nextest" then
    parsed.summary = vim.tbl_extend("force", M.count(parsed.tests), { time = parsed.summary.time })
  end
  local log = vim.fn.tempname()
  vim.fn.writefile(vim.split(text, "\n", { plain = true }), log)
  M.state.log = log
  M.state.failed_ids = {}
  local run = { parsed = parsed, title = "Tests (coverage run)", coverage = M.state.coverage, ids = {}, root = root }
  M.remember(run)
  if (parsed.summary.failed or 0) > 0 or #parsed.errors > 0 or open then
    M.show(run, {})
  else
    M.state.run = run
  end
end

--- `cargo test --doc` in the workspace, shown in the panel.
function M.run_doctests()
  local rc = require("xyno_rust.rust_context")
  local root = rc.root()
  if not root then
    return vim.notify("no Cargo.toml found", vim.log.levels.WARN, { title = "tests" })
  end
  local cmd = { "cargo", "test", "--doc", "--workspace" }
  vim.list_extend(cmd, rc.cargo_flags(require("config.rust_context_guard").get(root)))
  local t0 = vim.uv.hrtime()
  local tmp = vim.fn.tempname()
  -- doctests compile and run the workspace's code (build.rs, proc macros, the examples): workspace trust first
  require("config.workspace_trust").system(cmd, {
    cwd = root,
    text = true,
    on_start = function()
      vim.notify("doc-tests: " .. table.concat(cmd, " "), vim.log.levels.INFO, { title = "tests" })
    end,
  }, function(o)
    vim.schedule(function()
      if o.denied then
        return
      end
      local text = (o.stdout or "") .. "\n" .. (o.stderr or "")
      vim.fn.writefile(vim.split(text, "\n", { plain = true }), tmp)
      local parsed = M.parse(text)
      if #parsed.tests == 0 and #parsed.errors == 0 and o.code ~= 0 then
        return vim.notify("doc-tests did not run:\n" .. text:sub(-600), vim.log.levels.ERROR, { title = "tests" })
      end
      M.state.failed_ids = {}
      M.state.log = tmp
      local run = {
        parsed = parsed,
        wall = (vim.uv.hrtime() - t0) / 1e9,
        title = "Doc-tests",
        coverage = nil,
        ids = {},
        root = root,
      }
      M.remember(run)
      M.show(run, { enter = false })
    end)
  end, "doc-tests (" .. table.concat(cmd, " ") .. ")")
end

-- ------------------------------------------------------------------ nextest profiles

--- Profile names declared in <root>/.config/nextest.toml (plus `default`).
function M.profiles(root)
  local names, seen = { "default" }, { default = true }
  local f = (root or "") .. "/.config/nextest.toml"
  if vim.uv.fs_stat(f) then
    for _, l in ipairs(vim.fn.readfile(f)) do
      local n = l:match("^%[profile%.([%w_%-]+)%]") or l:match('^%[profile%."([^"]+)"%]')
      if n and n ~= "default" and not seen[n] then
        seen[n] = true
        names[#names + 1] = n
      end
    end
  end
  return names
end

--- The profile NEXTEST_PROFILE selects ("default" when unset).
function M.profile()
  return vim.env.NEXTEST_PROFILE or "default"
end

--- Pick the nextest profile for the neotest runs of this session.
function M.pick_profile()
  if vim.fn.executable("cargo-nextest") ~= 1 then
    -- profiles belong to nextest; without it neotest runs `cargo test`, which has none: picking one
    -- would change nothing and say nothing
    vim.notify(
      "cargo-nextest is not installed: tests run with `cargo test`, which has no profiles."
        .. " Install it (`cargo install cargo-nextest --locked`, or your package manager) to use them.",
      vim.log.levels.WARN,
      { title = "tests" }
    )
    return
  end
  local root = require("xyno_rust.rust_context").root() or vim.uv.cwd()
  local names = M.profiles(root)
  vim.ui.select(names, { prompt = "nextest profile (now: " .. M.profile() .. ")" }, function(choice)
    if not choice then
      return
    end
    vim.env.NEXTEST_PROFILE = choice ~= "default" and choice or nil
    vim.notify("nextest profile: " .. choice, vim.log.levels.INFO, { title = "tests" })
  end)
end

-- ------------------------------------------------------------------ coverage

--- Totals of an lcov file: { found, hit, pct, files = { { path, found, hit, pct } } } or nil.
function M.lcov_summary(path)
  if not (path and vim.uv.fs_stat(path)) then
    return nil
  end
  local files, cur = {}, nil
  for _, l in ipairs(vim.fn.readfile(path)) do
    local sf = l:match("^SF:(.+)$")
    if sf then
      cur = { path = sf, found = 0, hit = 0 }
      files[#files + 1] = cur
    elseif cur then
      local lf = l:match("^LF:(%d+)")
      local lh = l:match("^LH:(%d+)")
      if lf then
        cur.found = tonumber(lf)
      elseif lh then
        cur.hit = tonumber(lh)
      end
    end
  end
  local found, hit = 0, 0
  for _, f in ipairs(files) do
    f.pct = f.found > 0 and f.hit / f.found * 100 or 100
    found, hit = found + f.found, hit + f.hit
  end
  table.sort(files, function(a, b)
    return a.pct < b.pct
  end)
  return { found = found, hit = hit, pct = found > 0 and hit / found * 100 or 0, files = files }
end

return M
