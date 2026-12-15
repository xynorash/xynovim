-- Utilities for spec files. `local H = require("xynotest.helpers")`.
--
-- Assertions   H.eq H.ok H.not_ok H.is_nil H.match H.no_match H.has H.throws
-- Waiting      H.wait_for(pred, timeout_ms, msg) H.wait_lsp(name, bufnr, ms)
-- Editor       H.feed(keys) H.open(path) H.clients() H.diagnostics(source)
--              H.messages() H.clear_messages() H.capture_notify()
-- Fixtures     H.fixture(name, {git=true}) H.open_fixture(name, rel) H.git(...)
-- Processes    H.sandbox_sh(script, project) H.tmux(...) H.spawn(cmd)
-- Skipping     H.skip_file(reason) H.need_rust() H.need_sandbox() H.need_tmux()
--              H.need_os({ "linux", "macos" }, reason) H.need_posix(reason)
--              and, in a spec's first 15 lines, `-- xyno-os: linux (reason)` (tests/runner.lua)
-- Cleanup      H.cleanup() (the runner calls it at the end; registered
--              resources are temp dirs, jobs, tmux sockets, LSP clients)
local harness = require("xynotest.harness")

if vim.env.XYNO_PROBE then
  vim.lsp.log.set_level(vim.log.levels.DEBUG)
  -- the pipes of the language servers, to ask the OS what waits in them
  _G.__xyno_pipes = {}
  local system = vim.system
  vim.system = function(cmd, opts, on_exit)
    local obj = system(cmd, opts, on_exit)
    if type(cmd) == "table" and tostring(cmd[1]):find("rust%-analyzer") and obj and obj._state then
      _G.__xyno_pipes[#_G.__xyno_pipes + 1] = { pid = obj.pid, stdout = obj._state.stdout, stderr = obj._state.stderr, stdin = obj._state.stdin }
    end
    return obj
  end
  -- what really arrives on each server's stdout
  local rpc = require("vim.lsp.rpc")
  local orig = rpc.create_read_loop
  _G.__xyno_streams = {}
  rpc.create_read_loop = function(handle_body, on_exit, on_error)
    local st = { chunks = {}, n = 0, bodies = 0, errors = {} }
    _G.__xyno_streams[#_G.__xyno_streams + 1] = st
    local read = orig(function(body)
      st.bodies = st.bodies + 1
      st.last_body = body:sub(1, 300)
      local ok, e = xpcall(handle_body, debug.traceback, body)
      if not ok then
        st.errors[#st.errors + 1] = e
        error(e, 0)
      end
    end, on_exit, function(err, kind)
      st.errors[#st.errors + 1] = tostring(err) .. " kind " .. tostring(kind)
      return on_error and on_error(err, kind)
    end)
    return function(err, chunk)
      if chunk then
        st.n = st.n + 1
        st.chunks[#st.chunks + 1] = chunk
        st.last_at = os.date("!%T")
      end
      if err then
        st.errors[#st.errors + 1] = "read error " .. tostring(err)
      end
      return read(err, chunk)
    end
  end
end

local H = {}
local repo = vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, "S").source:sub(2)))
H.repo = repo
H.fixtures = repo .. "/tests/fixtures"

-- ---------------------------------------------------------------- assertions

local function fail(msg, level)
  error(msg, (level or 1) + 1)
end

-- Windows spells one path several ways (D:\\a, D:/a, d:/a): compare the
-- canonical form (forward slashes, lower-case drive letter) there.
local function canon(v)
  if type(v) == "string" then
    if v:find("%f[%a]%a:[/\\]") then
      -- also drive paths embedded in a message ("coverage loaded (D:\\x\\y)")
      return (v:gsub("\\", "/"):gsub("%f[%a](%a):/", function(d)
        return d:lower() .. ":/"
      end))
    end
    return v
  elseif type(v) == "table" then
    local t = {}
    for k, x in pairs(v) do
      t[k] = canon(x)
    end
    return t
  end
  return v
end

function H.eq(expected, actual, msg)
  local same = vim.deep_equal(expected, actual)
  if not same and vim.fn.has("win32") == 1 then
    same = vim.deep_equal(canon(expected), canon(actual))
  end
  if not same then
    fail(
      ("%sexpected %s\n  actual   %s"):format(msg and (msg .. ": ") or "", vim.inspect(expected), vim.inspect(actual)),
      2
    )
  end
end

function H.ok(v, msg)
  if not v then
    fail(msg or ("expected a truthy value, got " .. vim.inspect(v)), 2)
  end
  return v
end

function H.not_ok(v, msg)
  if v then
    fail(msg or ("expected a falsy value, got " .. vim.inspect(v)), 2)
  end
end

function H.is_nil(v, msg)
  if v ~= nil then
    fail((msg and (msg .. ": ") or "") .. "expected nil, got " .. vim.inspect(v), 2)
  end
end

--- Lua pattern match (plain = true for a literal substring).
function H.match(str, pat, plain, msg)
  if type(str) ~= "string" or not str:find(pat, 1, plain) then
    fail((msg and (msg .. ": ") or "") .. ("%s does not match %q"):format(vim.inspect(str), pat), 2)
  end
end

function H.no_match(str, pat, plain, msg)
  if type(str) == "string" and str:find(pat, 1, plain) then
    fail((msg and (msg .. ": ") or "") .. ("%s unexpectedly matches %q"):format(vim.inspect(str), pat), 2)
  end
end

--- A list contains `item` (deep compare), or a string contains the substring.
function H.has(container, item, msg)
  local found = false
  if type(container) == "string" then
    found = container:find(item, 1, true) ~= nil
  else
    for _, v in ipairs(container) do
      if vim.deep_equal(v, item) then
        found = true
        break
      end
    end
  end
  if not found then
    fail(
      (msg and (msg .. ": ") or "") .. ("%s does not contain %s"):format(vim.inspect(container), vim.inspect(item)),
      2
    )
  end
end

--- fn must raise an error (matching `pat`, a Lua pattern, when given).
function H.throws(fn, pat)
  local ok, e = pcall(fn)
  if ok then
    fail("expected an error, none raised", 2)
  end
  if pat and not tostring(e):find(pat) then
    fail(("error %q does not match %q"):format(tostring(e), pat), 2)
  end
end

-- ------------------------------------------------------------------ waiting

--- Wait until pred() is truthy (vim.wait, the event loop keeps running).
--- Returns its value; raises `msg` on timeout.
function H.wait_for(pred, timeout_ms, msg)
  local value
  local done = vim.wait(timeout_ms or 5000, function()
    value = pred()
    return value and true or false
  end, 20)
  if not done then
    if vim.env.XYNO_PROBE and (timeout_ms or 0) >= 10000 then
      pcall(function()
        dofile(H.repo .. "/tests/probe.lua")(msg)
      end)
    end
    fail("timed out waiting for " .. (msg or "condition"), 2)
  end
  return value
end

--- `:checkhealth <name>` and its report lines. Neovim 0.13 runs the checks asynchronously and sets
--- filetype=checkhealth only when all of them have run (0.12 ran them before the command returned), so a
--- spec that reads the buffer at once sees an empty or partial report.
function H.checkhealth(name, timeout_ms)
  vim.cmd("checkhealth " .. (name or ""))
  local buf = vim.api.nvim_get_current_buf()
  H.wait_for(function()
    return vim.bo[buf].filetype == "checkhealth"
  end, timeout_ms or 60000, ":checkhealth " .. (name or ""))
  -- LazyVim maps `q` in the report from a scheduled callback: run it now, or it hits the wiped buffer later
  vim.wait(100)
  return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
end

function H.clients(bufnr, name)
  return vim.lsp.get_clients({ bufnr = bufnr, name = name })
end

--- Wait for LSP client `name` attached to `bufnr` (default current buffer).
function H.wait_lsp(name, bufnr, timeout_ms)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  return H.wait_for(function()
    return H.clients(bufnr, name)[1]
  end, timeout_ms or 60000, "LSP client " .. name)
end

--- Diagnostics of a buffer, optionally only those of `source`
--- (vim.diagnostic `source` field, e.g. "rustc", "rust-analyzer", "clippy").
function H.diagnostics(source, bufnr)
  local out = {}
  for _, d in ipairs(vim.diagnostic.get(bufnr or 0)) do
    if not source or d.source == source or (d.source or ""):find(source, 1, true) then
      out[#out + 1] = d
    end
  end
  return out
end

-- ------------------------------------------------------------------- editor

--- Type keys as if typed (mappings apply). Processes them before returning.
function H.feed(keys, mode)
  local k = vim.api.nvim_replace_termcodes(keys, true, false, true)
  vim.api.nvim_feedkeys(k, mode or "x", false)
end

--- :edit a file and fire VeryLazy (never fires headless; LazyVim's setup
--- hangs off it). Returns the buffer number.
function H.open(path)
  -- Callbacks an earlier test left scheduled for buffers it wiped (nvim's undotree, LazyVim's autocmds: "Invalid
  -- buffer id") must not run inside :edit: xyno-rust.nvim waits for cargo in its FileType autocmd, which pumps the
  -- event loop, and the error would surface as an error of :edit. Run them here, where an error is harmless.
  pcall(vim.wait, 50)
  vim.cmd.edit(vim.fn.fnameescape(path))
  H.very_lazy()
  return vim.api.nvim_get_current_buf()
end

local very_lazy_done = false
--- Fire User VeryLazy and, the first time, wait for the notify replacement that
--- noice queues from it (vim.notify wrappers installed later made specs that
--- capture vim.notify flaky: "vim.notify has been overwritten by another plugin").
function H.very_lazy()
  local before = vim.notify
  vim.cmd("doautocmd User VeryLazy")
  if not very_lazy_done then
    very_lazy_done = true
    vim.wait(2000, function()
      return vim.notify ~= before
    end, 20)
    vim.wait(300) -- the rest of the queued callbacks
  end
end

--- README.md followed by the pages under docs/ (the claims the specs verify
--- live in whichever of them states them).
function H.docs_text()
  local parts = {}
  for _, f in ipairs({ "README.md", "docs/DETAILS.md", "docs/TESTING.md", "docs/KNOWN_ISSUES.md", "docs/HISTORY.md" }) do
    local fh = io.open(H.repo .. "/" .. f)
    if fh then
      parts[#parts + 1] = fh:read("*a")
      fh:close()
    end
  end
  return table.concat(parts, "\n")
end

--- Text of :messages.
function H.messages()
  return vim.api.nvim_exec2("messages", { output = true }).output
end

function H.clear_messages()
  vim.cmd("messages clear")
end

--- LazyVim.lazy_notify() parks vim.notify in a collecting function for the first 500 ms and then
--- replays what it collected with `for _, n in ipairs(notifs) do vim.notify(n) end`. A stub that
--- saved the collector as "the original" and restored it later put it back for good: the replay
--- then appended to the table it was iterating over and never ended (a spec hanging at 100% CPU in
--- LazyVim/util/init.lua notify, seen as the hang of rust-context_spec with XYNOVIM_DEV_PLUGINS,
--- where the config starts faster). A spec that captures notifications while it runs early calls
--- H.settle_notify() first. (Not done inside capture_notify for every spec: the earlier replay made
--- the snippets/completion spec hang in the snacks notifier with the dev plugins.)
function H.settle_notify()
  local function parked()
    local info = debug.getinfo(vim.notify, "S")
    return info and info.short_src:find("lazyvim/util/init.lua", 1, true) ~= nil
  end
  if parked() then
    vim.wait(2000, function()
      return not parked()
    end, 10)
    vim.wait(20) -- the replay is scheduled: let it run
  end
end

--- Replace vim.notify; returns { list = {{msg, level}...}, restore = fn }.
function H.capture_notify()
  local orig = vim.notify
  local cap = { list = {} }
  vim.notify = function(msg, level)
    if type(msg) == "string" and msg:find("has been overwritten by another plugin", 1, true) then
      return -- noice's late check (timing dependent, seen on macOS runners)
    end
    if type(msg) == "string" and msg:find("^xyno%-clipboard: no clipboard tool found") then
      return -- the one-time startup hint on a machine without wl-clipboard/xclip, replayed late by the notifier
    end
    cap.list[#cap.list + 1] = { msg = msg, level = level }
  end
  cap.restore = function()
    vim.notify = orig
  end
  H._restore[#H._restore + 1] = cap.restore
  return cap
end

-- ----------------------------------------------------------------- tool probes

--- Both rust-analyzer (a real one, not rustup's proxy stub) and cargo work.
function H.rust_available()
  if vim.env.XYNO_TEST_SKIP_RUST == "1" then
    return false, "XYNO_TEST_SKIP_RUST=1"
  end
  if vim.fn.executable("cargo") ~= 1 then
    return false, "cargo not found"
  end
  if vim.fn.executable("rust-analyzer") ~= 1 then
    return false, "rust-analyzer not found"
  end
  if vim.system({ "rust-analyzer", "--version" }):wait(10000).code ~= 0 then
    return false, "rust-analyzer is only a rustup proxy (rustup component add rust-analyzer)"
  end
  return true
end

function H.sandbox_available()
  if vim.fn.executable("bwrap") ~= 1 then
    return false, "bwrap not found"
  end
  local dir = H.tmpdir()
  local prev = vim.fn.chdir(dir)
  local cmd, err = require("xyno_sandbox").wrap({ "true" }, dir, dir)
  vim.fn.chdir(prev)
  if not cmd then
    return false, err
  end
  local r = vim.system(cmd, { cwd = dir }):wait(10000)
  if r.code ~= 0 then
    return false, "bwrap cannot create a sandbox here: " .. vim.trim(r.stderr or "")
  end
  return true
end

function H.tmux_available()
  if vim.fn.executable("tmux") ~= 1 then
    return false, "tmux not found"
  end
  return true
end

--- bash by absolute path (specs that run bootstrap.sh with a cleared environment).
H.bash = vim.uv.fs_stat("/usr/bin/bash") and "/usr/bin/bash" or vim.fn.exepath("bash")
if vim.fn.has("win32") == 1 then
  -- Git's bash: `bash` on PATH can be the WSL launcher of System32, which has no distribution behind it
  local git = vim.fs.normalize(vim.fn.exepath("git"))
  local root = vim.fs.dirname(vim.fs.dirname(git))
  for _, p in ipairs({ root .. "/bin/bash.exe", vim.fs.dirname(root) .. "/bin/bash.exe" }) do
    if git ~= "" and vim.uv.fs_stat(p) then
      H.bash = p
      break
    end
  end
end

--- The command Mason links for `name` (mason/bin/<name>, or its .cmd / .exe on Windows), nil when not there.
function H.mason_bin(name)
  local base = vim.fn.stdpath("data") .. "/mason/bin/" .. name
  for _, suffix in ipairs(vim.fn.has("win32") == 1 and { ".cmd", ".exe" } or { "" }) do
    if vim.uv.fs_stat(base .. suffix) then
      return base .. suffix
    end
  end
  return nil
end

--- "linux", "macos" or "windows".
H.os = vim.fn.has("win32") == 1 and "windows" or vim.fn.has("mac") == 1 and "macos" or "linux"
H.is_win = H.os == "windows"

--- Skip the test (or, at load time, the file) unless this platform is in `list`.
function H.need_os(list, reason)
  if not vim.tbl_contains(list, H.os) then
    harness.skip(("needs %s, this is %s: %s"):format(table.concat(list, " or "), H.os, reason))
  end
end

--- Skip the test on the platforms in `list`: a failure seen in a CI run that is
--- not diagnosed or fixed yet. Always names the reason; listed in docs/KNOWN_ISSUES.md.
function H.known_issue(list, reason)
  if vim.tbl_contains(list, H.os) then
    harness.skip(("known issue on %s: %s"):format(H.os, reason))
  end
end

--- Skip on Windows (shell scripts, chmod bits, signals, symlinks without privileges).
function H.need_posix(reason)
  H.need_os({ "linux", "macos" }, reason)
end

--- A path as the platform spells it. neotest's position ids on Windows use backslashes, and a path with forward
--- slashes (or both) is not found.
function H.native(path)
  return H.is_win and (path:gsub("/", "\\")) or path
end

--- Windows, headless: a job with a terminal (neotest's runs, :terminal) writes into this process's redirected
--- stdout instead of its pseudo console, so neotest read an empty output and no result ever came back. A real
--- session does not have this: Neovim's server replaces its standard handles with CONIN$ / CONOUT$ for exactly
--- that reason ("ConPTY doesn't work if stdin and stdout are pipes", channel.c, embedded mode). Do the same for
--- the children of this headless run; what the spec prints (io.write) still goes where it went.
local console_done = false
function H.console_for_ptys()
  if not H.is_win or console_done then
    return
  end
  console_done = true
  local ffi = require("ffi")
  pcall(
    ffi.cdef,
    [[
    void *CreateFileA(const char *, unsigned long, unsigned long, void *, unsigned long, unsigned long, void *);
    int SetStdHandle(unsigned long, void *);
  ]]
  )
  local function open(name)
    -- GENERIC_READ | GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE, OPEN_EXISTING
    local h = ffi.C.CreateFileA(name, 0xC0000000, 3, nil, 3, 0, nil)
    assert(ffi.cast("intptr_t", h) ~= -1, "no console: cannot open " .. name)
    return h
  end
  local out = open("CONOUT$")
  ffi.C.SetStdHandle(ffi.cast("unsigned long", -10), open("CONIN$")) -- STD_INPUT_HANDLE
  ffi.C.SetStdHandle(ffi.cast("unsigned long", -11), out) -- STD_OUTPUT_HANDLE
  ffi.C.SetStdHandle(ffi.cast("unsigned long", -12), out) -- STD_ERROR_HANDLE
end

function H.skip_file(reason)
  harness.skip(reason)
end

local function need(probe)
  local ok, why = probe()
  if not ok then
    harness.skip(why)
  end
end
function H.need_rust()
  need(H.rust_available)
end
function H.need_sandbox()
  need(H.sandbox_available)
end
function H.need_tmux()
  need(H.tmux_available)
end

-- ----------------------------------------------------------- stand-in programs

--- An executable `name` in `dir` that a test puts on PATH in place of the real tool: the sh script on Linux
--- and macOS; on Windows, where only a real .exe is found by that name, the same behaviour in Rust, compiled
--- there (the Rust tools are a prerequisite of this config; skips without rustc).
function H.fake_program(dir, name, sh_body, rust_body)
  if not H.is_win then
    local f = assert(io.open(dir .. "/" .. name, "wb"))
    f:write("#!/bin/sh\n" .. sh_body .. "\n")
    f:close()
    assert(vim.uv.fs_chmod(dir .. "/" .. name, 493))
    return
  end
  if vim.fn.executable("rustc") ~= 1 then
    harness.skip("rustc not found (the stand-in " .. name .. " is compiled)")
  end
  local src = dir .. "/" .. name:gsub("%W", "_") .. ".rs"
  local f = assert(io.open(src, "wb"))
  f:write("#![allow(unused_imports)]\nuse std::io::Write;\nfn main() {\n" .. rust_body .. "\n}\n")
  f:close()
  local r = vim
    .system({ "rustc", "--edition", "2021", "-o", dir .. "/" .. name .. ".exe", src }, { text = true })
    :wait(120000)
  assert(r.code == 0, "compiling the stand-in " .. name .. ": " .. (r.stderr or ""))
end

--- `dir` in front of PATH, with the platform's separator.
function H.path_prepend(dir)
  vim.env.PATH = dir .. (H.is_win and ";" or ":") .. vim.env.PATH
end

-- ---------------------------------------------------------------- processes

--- Every process of the machine as { pid, ppid, cmd }: POSIX ps (Linux and macOS alike; /proc exists only on
--- Linux), CIM on Windows. Errors when the list does not hold this nvim, so "no such child" cannot pass on a
--- machine where nothing was looked at.
function H.processes()
  local cmd = H.is_win
      and {
        "powershell",
        "-NoProfile",
        "-Command",
        'Get-CimInstance Win32_Process | ForEach-Object { "$($_.ProcessId) $($_.ParentProcessId) $($_.CommandLine)" }',
      }
    or { "ps", "-A", "-ww", "-o", "pid=,ppid=,args=" }
  local r = vim.system(cmd, { text = true }):wait(60000)
  assert(r.code == 0, "listing processes: " .. (r.stderr or ""))
  local out, me = {}, false
  for line in (r.stdout or ""):gmatch("[^\r\n]+") do
    local pid, ppid, args = line:match("^%s*(%d+)%s+(%d+)%s*(.*)$")
    if pid then
      out[#out + 1] = { pid = tonumber(pid), ppid = tonumber(ppid), cmd = args }
      me = me or tonumber(pid) == vim.uv.os_getpid()
    end
  end
  assert(me, "the process list does not hold this nvim")
  return out
end

--- The processes below this nvim in the process tree.
function H.descendants()
  local by_pid, out = {}, {}
  local all = H.processes()
  for _, p in ipairs(all) do
    by_pid[p.pid] = p
  end
  local me = vim.uv.os_getpid()
  for _, p in ipairs(all) do
    local up, depth = p.ppid, 0
    while up and depth < 20 do
      if up == me then
        out[#out + 1] = p
        break
      end
      up, depth = by_pid[up] and by_pid[up].ppid, depth + 1
    end
  end
  return out
end

-- -------------------------------------------------------------- temp + cleanup

H._dirs, H._jobs, H._restore, H._tmux = {}, {}, {}, {}

--- Write a small synthetic JetBrains .icls to `path`, built from the committed
--- palette (lua/island/palette.lua): same colours and attributes, in the file
--- format the converter reads. My real export is not distributed.
function H.write_icls(path)
  local P = dofile(H.repo .. "/lua/island/palette.lua")
  local function raw(h)
    return h:sub(2)
  end
  local fx = { underline = 1, undercurl = 2, strikethrough = 3, underdotted = 5 }
  local out = {
    '<scheme name="' .. P.name .. '" version="142" parent_scheme="Darcula">',
    '<metaInfo><property name="ide">TestIDE</property><property name="ideVersion">1.0</property></metaInfo>',
    "<colors>",
  }
  local names = vim.tbl_keys(P.colors)
  table.sort(names)
  for _, n in ipairs(names) do
    out[#out + 1] = ('<option name="%s" value="%s"/>'):format(n, raw(P.colors[n]))
  end
  out[#out + 1] = "</colors><attributes>"
  names = vim.tbl_keys(P.attrs)
  table.sort(names)
  for _, n in ipairs(names) do
    local a, v = P.attrs[n], {}
    if a.fg then
      v[#v + 1] = ('<option name="FOREGROUND" value="%s"/>'):format(raw(a.fg))
    end
    if a.bg then
      v[#v + 1] = ('<option name="BACKGROUND" value="%s"/>'):format(raw(a.bg))
    end
    local font = (a.bold and 1 or 0) + (a.italic and 2 or 0)
    if font > 0 then
      v[#v + 1] = ('<option name="FONT_TYPE" value="%d"/>'):format(font)
    end
    if a.effect then
      v[#v + 1] = ('<option name="EFFECT_TYPE" value="%d"/>'):format(fx[a.effect])
    end
    if a.effect_color then
      v[#v + 1] = ('<option name="EFFECT_COLOR" value="%s"/>'):format(raw(a.effect_color))
    end
    if a.stripe then
      v[#v + 1] = ('<option name="ERROR_STRIPE_COLOR" value="%s"/>'):format(raw(a.stripe))
    end
    out[#out + 1] = ('<option name="%s"><value>%s</value></option>'):format(n, table.concat(v))
  end
  out[#out + 1] = "</attributes></scheme>"
  local f = assert(io.open(path, "wb"))
  f:write(table.concat(out, "\n"))
  f:close()
end

local trusted_base

--- Workspace trust (xyno-rust.nvim >= the trust gate): running a target, test or cargo tool in an untrusted
--- workspace asks first, and in a headless spec nobody can answer (vim.ui.select waits for ever). The temp
--- directory of the run is this spec's own, so it is trusted once, recursively (state lives in the temp
--- XDG_STATE_HOME). Specs that test the prompt itself stub it. Older plugin versions have no trust module.
local function trust_base(base)
  if trusted_base == base then
    return
  end
  trusted_base = base
  pcall(function()
    local trust = require("config.workspace_trust").store() -- xyno_rust.trust, or the vendored fallback
    trust.trust(base, { recursive = true })
  end)
end

--- A fresh empty directory, removed by cleanup().
function H.tmpdir()
  local base = vim.env.XYNO_TEST_TMP
  if not base or base == "" then
    base = vim.fs.dirname(vim.fn.tempname())
  end
  trust_base(base)
  local dir = assert(vim.uv.fs_mkdtemp(base .. "/spec-XXXXXX"))
  H._dirs[#H._dirs + 1] = dir
  if H.os ~= "linux" then
    -- one spelling of the path: macOS /var is /private/var (cargo prints the
    -- latter), Windows has short 8.3 names and backslashes
    dir = vim.fs.normalize(vim.uv.fs_realpath(dir) or dir)
  end
  return dir
end

local function run(cmd, opts)
  local r = vim.system(cmd, vim.tbl_extend("force", { text = true }, opts or {})):wait(60000)
  return r
end

--- Run git in `dir` with a fixed identity; returns trimmed stdout, raises on failure.
function H.git(dir, ...)
  local cmd = { "git", "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", ... }
  local r = run(cmd, { cwd = dir })
  if r.code ~= 0 then
    error(("git %s failed (%d): %s"):format(table.concat({ ... }, " "), r.code, r.stderr), 2)
  end
  return vim.trim(r.stdout)
end

--- git init + one commit of everything in `dir`.
function H.git_init(dir)
  H.git(dir, "init", "-q", "-b", "main")
  H.git(dir, "add", "-A")
  H.git(dir, "commit", "-q", "-m", "init")
  return dir
end

--- Recursive copy of a file or directory (modes kept by libuv, symlinks recreated).
function H.copy_tree(src, dest)
  local st = assert(vim.uv.fs_lstat(src))
  if st.type == "directory" then
    vim.fn.mkdir(dest, "p")
    for name in vim.fs.dir(src) do
      H.copy_tree(src .. "/" .. name, dest .. "/" .. name)
    end
  elseif st.type == "link" then
    assert(vim.uv.fs_symlink(assert(vim.uv.fs_readlink(src)), dest))
  else
    assert(vim.uv.fs_copyfile(src, dest))
  end
end

--- Copy tests/fixtures/<name> (a crate directory or a single .rs file) into a
--- fresh temp dir. Returns the path of the copy (directory, or file path).
--- opts.git = true makes the crate a git repository with one commit.
function H.fixture(name, opts)
  opts = opts or {}
  local src = H.fixtures .. "/" .. name
  local dir = H.tmpdir()
  if H.os == "linux" then
    local r = run({ "cp", "-a", "--no-preserve=ownership", src, dir .. "/" })
    assert(r.code == 0, "copying fixture " .. name .. ": " .. (r.stderr or ""))
  else
    local ok, err = pcall(H.copy_tree, src, dir .. "/" .. name) -- BSD cp lacks --no-preserve, Windows has no cp
    assert(ok, "copying fixture " .. name .. ": " .. tostring(err))
  end
  local dest = dir .. "/" .. name
  if opts.git then
    H.git_init(vim.fn.isdirectory(dest) == 1 and dest or dir)
  end
  return dest
end

--- Copy a fixture, cd into the crate, open `rel` (default src/main.rs or the
--- file itself). Returns dir, bufnr.
function H.open_fixture(name, rel, opts)
  local dest = H.fixture(name, opts)
  if vim.fn.isdirectory(dest) == 1 then
    vim.cmd.cd(vim.fn.fnameescape(dest))
    return dest, H.open(dest .. "/" .. (rel or "src/main.rs"))
  end
  vim.cmd.cd(vim.fn.fnameescape(vim.fs.dirname(dest)))
  return vim.fs.dirname(dest), H.open(dest)
end

--- Run a bash script inside the 99 sandbox wrapper (xyno_sandbox)
--- with `project` writable. Returns vim.system's result {code, stdout, stderr}.
function H.sandbox_sh(script, project, opts)
  H.need_sandbox()
  local tmp = H.tmpdir()
  -- wrap() runs the command in nvim's cwd, which 99 sets to the project
  local prev = vim.fn.chdir(project)
  local cmd = assert(require("xyno_sandbox").wrap({ "bash", "-c", script }, project, tmp))
  vim.fn.chdir(prev)
  return run(cmd, vim.tbl_extend("force", { cwd = project }, opts or {}))
end

--- Start a background process (killed by cleanup). Returns the vim.SystemObj.
function H.spawn(cmd, opts)
  local obj = vim.system(cmd, opts or {})
  H._jobs[#H._jobs + 1] = obj
  return obj
end

--- Run tmux on a private socket (one per call site key); the server is killed
--- by cleanup. First argument may be a socket-name suffix table {sock="x"}.
function H.tmux(args, sock)
  H.need_tmux()
  sock = ("%s-%s"):format(vim.env.XYNO_TMUX_PREFIX or ("xynotest-" .. vim.uv.os_getpid()), sock or "main")
  H._tmux[sock] = true
  local cmd = { "tmux", "-L", sock }
  vim.list_extend(cmd, args)
  return run(cmd)
end

--- Stop LSP clients, close buffers, kill jobs and tmux servers, delete temp dirs.
function H.cleanup()
  for _, fn in ipairs(H._restore) do
    pcall(fn)
  end
  H._restore = {}
  -- bufferline recomputes its tabline (quadratic in the buffer count) on every
  -- event while the LSP clients are waited for: a spec that had listed many
  -- buffers then spun for minutes and nvim never got to exit. Drop the tabline
  -- and the buffers (without autocmds) before anything waits.
  pcall(function()
    vim.o.showtabline = 0
    vim.o.tabline = ""
    vim.cmd("noautocmd silent! %bwipeout!")
  end)
  pcall(function()
    -- also the ones still initializing: get_clients() hides them by default
    for _, c in ipairs(vim.lsp.get_clients({ _uninitialized = true })) do
      c:stop(true)
    end
    vim.wait(2000, function()
      return #vim.lsp.get_clients({ _uninitialized = true }) == 0
    end, 20)
  end)
  for sock in pairs(H._tmux) do
    pcall(function()
      vim.system({ "tmux", "-L", sock, "kill-server" }):wait(5000)
    end)
  end
  H._tmux = {}
  for _, j in ipairs(H._jobs) do
    pcall(function()
      j:kill(15)
      j:wait(2000)
    end)
  end
  H._jobs = {}
  pcall(vim.cmd, "silent! %bwipeout!")
  pcall(vim.cmd, "cd " .. vim.fn.fnameescape(vim.env.HOME or "/"))
  for _, d in ipairs(H._dirs) do
    -- xyno_sandbox.wrap() leaves an empty ~/.claude/projects/<dir>/memory
    -- behind (the mask's mount point): remove what a spec's temp dir caused
    -- (rmdir only: a directory with anything in it stays)
    local name = (vim.uv.fs_realpath(d) or d):gsub("[^%w]", "-")
    local proj = vim.uv.os_homedir() .. "/.claude/projects/" .. name
    -- (also the ones of a project below the temp dir, e.g. <dir>/basic: field test, the
    -- sandbox specs had left 33 of them in the real ~/.claude/projects)
    for _, p in ipairs(vim.list_extend({ proj }, vim.fn.glob(proj .. "-*", true, true))) do
      vim.uv.fs_rmdir(p .. "/memory")
      vim.uv.fs_rmdir(p)
    end
    vim.fn.delete(d, "rf")
  end
  H._dirs = {}
end

return H
