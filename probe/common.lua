-- TEMPORARY probe helpers (branch probe/windows-codelldb)
local H = require("xynotest.helpers")
local M = {}
function M.OUT(...)
  io.stdout:write("PROBE " .. table.concat(vim.tbl_map(tostring, { ... }), " ") .. "\n")
  io.stdout:flush()
end
local OUT = M.OUT
function M.fixture()
  local dir = vim.uv.fs_realpath(H.tmpdir())
  vim.fn.mkdir(dir .. "/src", "p")
  for _, f in ipairs({ "Cargo.toml", "src/main.rs" }) do
    assert(vim.uv.fs_copyfile(H.fixtures .. "/debug-values/" .. f, dir .. "/" .. f))
  end
  local src = vim.fn.readfile(dir .. "/src/main.rs")
  for i, l in ipairs(src) do
    if l:find("let long =", 1, true) then
      table.insert(src, i + 1, '    let longer = "y".repeat(3);')
      table.insert(src, i + 2, '    std::hint::black_box(&longer);')
      break
    end
  end
  vim.fn.writefile(src, dir .. "/src/main.rs")
  local b = vim.system({ "cargo", "build" }, { cwd = dir, text = true }):wait(400000)
  OUT("build", b.code)
  vim.cmd.cd(vim.fn.fnameescape(dir))
  vim.cmd.edit(vim.fn.fnameescape(dir .. "/src/main.rs"))
  return dir
end
function M.dap(ui)
  H.very_lazy()
  require("lazy").load({ plugins = { "nvim-dap", "mason-nvim-dap.nvim" } })
  require("lazy.core.config").plugins["mason-nvim-dap.nvim"].opts.handlers.codelldb({
    name = "codelldb",
    adapters = require("mason-nvim-dap.mappings.adapters").codelldb,
    configurations = require("mason-nvim-dap.mappings.configurations").codelldb,
    filetypes = require("mason-nvim-dap.mappings.filetypes").codelldb,
  })
  local dap = require("dap")
  if not ui then
    for _, when in ipairs({ "before", "after" }) do
      for ev, t in pairs(dap.listeners[when]) do
        if type(t) == "table" then
          t.dapui_config = nil
          t.xynovim_controls = nil
        end
      end
    end
  end
  return dap
end
function M.run(dap, dir, extra)
  require("dap.breakpoints").clear()
  local line
  for i, l in ipairs(vim.fn.readfile(dir .. "/src/main.rs")) do
    if l:find("// STOP", 1, true) then
      line = i
    end
  end
  require("dap.breakpoints").set({}, vim.fn.bufnr(dir .. "/src/main.rs"), line)
  local cfg = vim.tbl_extend("force", vim.deepcopy(dap.configurations.rust[1]), extra or {})
  cfg.program = dir .. "/target/debug/debug-values.exe"
  dap.run(cfg)
  local ok = vim.wait(90000, function()
    local x = dap.session()
    return x ~= nil and x.stopped_thread_id ~= nil and x.current_frame ~= nil
  end, 50)
  local term = dap.session() and dap.session().term_buf
  OUT("stopped", ok, "term_buf", tostring(term), "shown in", term and #vim.fn.win_findbuf(term) or 0, "cols", vim.o.columns)
  return ok and dap.session()
end
function M.finish(dap)
  OUT("terminate")
  dap.terminate()
  local ok = vim.wait(20000, function()
    return dap.session() == nil
  end, 50)
  OUT("terminated", ok)
  vim.wait(1500)
  OUT("alive")
end
function M.req(s, cmd, args, timeout)
  local res
  local t0 = vim.uv.hrtime()
  s:request(cmd, args, function(err, body)
    res = { err = err, body = body }
  end)
  local ok = vim.wait(timeout or 30000, function()
    return res ~= nil
  end, 20)
  OUT("request", cmd, args.expression or "", ok and "answered" or "NO ANSWER", ("%.2fs"):format((vim.uv.hrtime() - t0) / 1e9), res and res.err and res.err.message or "")
  return res and res.body
end
return M
