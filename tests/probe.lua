-- TEMPORARY (probe branch only): what is running and what rust-analyzer says when a wait times out.
return function(msg)
  local out = vim.env.XYNO_PROBE
  local f = assert(io.open(out, "a"))
  local function w(...)
    f:write(table.concat(vim.tbl_map(tostring, { ... }), " "), "\n")
    f:flush()
  end
  local function sh(cmd, ms, opts)
    local ok, r = pcall(function()
      return vim.system(cmd, vim.tbl_extend("force", { text = true }, opts or {})):wait(ms)
    end)
    w("$", table.concat(cmd, " "), "->", ok and r.code or r)
    if ok then
      w(r.stdout or "")
      w(r.stderr or "")
    end
  end
  w("=================== timeout:", msg, os.date("!%T"))
  local ps = "Get-CimInstance Win32_Process | Where-Object { $_.Name -notmatch '^(svchost|System|Registry|smss|csrss|wininit|services|lsass|winlogon|fontdrvhost|dwm|conhost|powershell|pwsh|WmiPrvSE|MsMpEng|dllhost|sihost|ctfmon|RuntimeBroker|SearchIndexer|spoolsv|taskhostw|explorer|Runner|Agent|Idle|Memory|node|Microsoft|msedge|MoUso|NisSrv|SecurityHealth|wlms|vm|Sysmon|audiodg|cmd)' } | "
    .. "ForEach-Object { '{0} ppid={1} {2} cpu={3} start={4} :: {5}' -f $_.ProcessId,$_.ParentProcessId,$_.Name,"
    .. "(($_.KernelModeTime+$_.UserModeTime)/1e7),$_.CreationDate.ToUniversalTime().ToString('T'),$_.CommandLine }"
  sh({ "powershell", "-NoProfile", "-Command", ps }, 60000)
  local stacks = [[
    $cdb = 'C:\Program Files (x86)\Windows Kits\10\Debuggers\x64\cdb.exe'
    if (-not (Test-Path $cdb)) { 'no cdb'; exit }
    $env:_NT_SYMBOL_PATH = 'srv*C:\sym*https://msdl.microsoft.com/download/symbols'
    foreach ($p in Get-CimInstance Win32_Process | Where-Object { $_.Name -match '^rust|^cargo|^nvim' -and $_.CommandLine -notmatch 'test.lua' }) {
      "######## $($p.Name) $($p.ProcessId) ppid=$($p.ParentProcessId)"
      & $cdb -pv -p $p.ProcessId -c '~*kn 30; qd' 2>&1 | Select-String -Pattern '^\s*[0-9a-f]{2} |Id: ' | ForEach-Object { $_.Line -replace '^\s*([0-9a-f]{2}) [0-9a-f`]+ [0-9a-f`]+ ', '$1 ' }
    }
  ]]
  sh({ "powershell", "-NoProfile", "-Command", stacks }, 180000)
  for _, c in ipairs(vim.lsp.get_clients({ name = "rust-analyzer" })) do
    w("client", c.id, "pending", vim.tbl_count(c.requests))
    local r, e = c:request_sync("rust-analyzer/analyzerStatus", vim.empty_dict(), 10000)
    w("analyzerStatus", c.id, e or vim.inspect(r):sub(1, 1500))
  end
  for i, st in ipairs(_G.__xyno_streams or {}) do
    local all = table.concat(st.chunks)
    local pos, msgs, bad = 1, 0, nil
    while pos <= #all do
      local s, e, len = all:find("^Content%-Length: (%d+)\r\n\r\n", pos)
      if not s then
        bad = ("no header at byte %d"):format(pos)
        break
      end
      if e + tonumber(len) > #all then
        bad = ("message at byte %d announces %s bytes, %d present"):format(pos, len, #all - e)
        break
      end
      pos, msgs = e + tonumber(len) + 1, msgs + 1
    end
    w("stream", i, "chunks", st.n, "bytes", #all, "framed", msgs, "handled", st.bodies, "last chunk", st.last_at, "bad", bad)
    w("errors", vim.inspect(st.errors):sub(1, 3000))
    w("last body", st.last_body)
    if bad then
      w("around", vim.inspect(all:sub(math.max(1, pos - 400), pos + 1200)))
    end
  end
  for i, p in ipairs(_G.__xyno_pipes or {}) do
    local out = {}
    for _, name in ipairs({ "stdout", "stderr" }) do
      local pipe = p[name]
      local ok, fd = pcall(vim.uv.fileno, pipe)
      local res = "no handle"
      if ok and fd then
        local file = vim.fn.tempname()
        local th = vim.uv.new_thread(function(h, path)
          local ffi = require("ffi")
          pcall(ffi.cdef, "int PeekNamedPipe(void*, void*, unsigned long, unsigned long*, unsigned long*, unsigned long*); unsigned long GetLastError(void);")
          local avail = ffi.new("unsigned long[1]")
          local r = ffi.C.PeekNamedPipe(ffi.cast("void*", h), nil, 0, nil, avail, nil)
          local f = io.open(path, "w")
          f:write(("ret=%d avail=%d err=%d"):format(r, tonumber(avail[0]), tonumber(ffi.C.GetLastError())))
          f:close()
        end, fd, file)
        vim.wait(5000, function() return vim.uv.fs_stat(file) ~= nil end, 50)
        local f = io.open(file)
        res = f and f:read("*a") or "PeekNamedPipe did not return in 5 s (blocked)"
        if f then f:close() end
      end
      out[#out + 1] = name .. ": " .. res .. " fd=" .. tostring(fd)
    end
    w("pipe of rust-analyzer pid", p.pid, table.concat(out, " | "))
    if out[1] and out[1]:find("avail=[1-9]") then
      local got = 0
      local r1 = { pcall(p.stdout.read_start, p.stdout, function(err, data) got = got + #(data or "") end) }
      w("nudge 1: read_start again ->", vim.inspect(r1), "bytes after 3 s:", (function() vim.wait(3000, function() return got > 0 end, 50) return got end)())
      if got == 0 then
        local r2 = { pcall(p.stdout.read_stop, p.stdout) }
        local r3 = { pcall(p.stdout.read_start, p.stdout, function(err, data) got = got + #(data or "") end) }
        w("nudge 2: read_stop ->", vim.inspect(r2), "read_start ->", vim.inspect(r3), "bytes after 3 s:", (function() vim.wait(3000, function() return got > 0 end, 50) return got end)())
      end
      w("is_active", tostring(p.stdout:is_active()), "is_readable", tostring(p.stdout:is_readable()), "is_closing", tostring(p.stdout:is_closing()))
    end
  end
  w("--- ra logs (filtered)")
  for _, path in ipairs(vim.fn.glob(vim.fn.fnamemodify(vim.fn.tempname(), ":h") .. "/*rust-analyzer*.log", true, true)) do
    w("--- ra log", path)
    local keep = {}
    for line in io.lines(path) do
      if line:find("^%d%d%d%d%-") and not line:find("Body::", 1, true) and not line:find("executing query", 1, true) and not line:find("SymbolCollector", 1, true) then
        keep[#keep + 1] = line:sub(1, 260)
      end
    end
    for i = math.max(1, #keep - 250), #keep do
      w(keep[i])
    end
  end
  w("--- messages")
  w(vim.api.nvim_exec2("messages", { output = true }).output)
  w("--- lsp.log")
  local lf = io.open(vim.lsp.log.get_filename())
  if lf then
    local keep = {}
    for line in lf:lines() do
      if line:find("rpc.send", 1, true) or line:find("rpc.receive", 1, true) or line:find("ERROR", 1, true) or line:find("WARN", 1, true) or line:find("LSP[", 1, true) then
        if not line:find('"$/progress"', 1, true) and not line:find("publishDiagnostics", 1, true) then
          keep[#keep + 1] = line:sub(1, 260)
        end
      end
    end
    lf:close()
    for i = math.max(1, #keep - 400), #keep do
      w(keep[i])
    end
  end
  f:close()
end
