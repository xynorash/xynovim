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
  local ps = "Get-CimInstance Win32_Process | Where-Object { $_.Name -match 'cargo|rust|nvim|git|bacon|proc-macro' } | "
    .. "ForEach-Object { '{0} ppid={1} {2} cpu={3} start={4} :: {5}' -f $_.ProcessId,$_.ParentProcessId,$_.Name,"
    .. "(($_.KernelModeTime+$_.UserModeTime)/1e7),$_.CreationDate.ToUniversalTime().ToString('T'),$_.CommandLine }"
  sh({ "powershell", "-NoProfile", "-Command", ps }, 60000)
  for _, c in ipairs(vim.lsp.get_clients()) do
    w("client", c.id, c.name, "root", c.root_dir, "init", c.initialized, "stopped", c:is_stopped())
    w("buffers", vim.inspect(vim.tbl_keys(c.attached_buffers)))
    for p in c.progress do
      w("progress", vim.inspect(p.value))
    end
    w("pending", vim.inspect(c.requests))
    if c.name == "rust-analyzer" then
      for b in pairs(c.attached_buffers) do
        local r, e = c:request_sync("rust-analyzer/analyzerStatus", { textDocument = vim.lsp.util.make_text_document_params(b) }, 15000, b)
        w("analyzerStatus", e or (r and (r.result or vim.inspect(r.err))))
        local l, le = c:request_sync("textDocument/codeLens", { textDocument = vim.lsp.util.make_text_document_params(b) }, 15000, b)
        w("codeLens", le or vim.inspect(l):sub(1, 1500))
        w("buf", vim.api.nvim_buf_get_name(b), "version", vim.lsp.util.buf_versions[b], "enabled", vim.lsp.codelens.is_enabled({ bufnr = b }))
        w("drawn", vim.inspect(vim.lsp.codelens.get({ bufnr = b })):sub(1, 800))
      end
      if c.root_dir then
        sh({ "cargo", "metadata", "--no-deps", "--format-version", "1", "--offline" }, 30000, { cwd = c.root_dir, stdout = false })
      end
    end
  end
  w("--- messages")
  w(vim.api.nvim_exec2("messages", { output = true }).output)
  w("--- lsp.log")
  local lf = io.open(vim.lsp.log.get_filename())
  if lf then
    local all = lf:read("*a")
    lf:close()
    w(all:sub(-30000))
    os.remove(vim.lsp.log.get_filename())
  end
  f:close()
end
