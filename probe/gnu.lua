local M = dofile(vim.env.PROBE_DIR .. "/common.lua")
local H = require("xynotest.helpers")
it("gnu toolchain: DWARF, types and the async view", function()
  local dir = vim.uv.fs_realpath(H.tmpdir())
  for name, t in vim.fs.dir(H.fixtures .. "/async-tasks", { depth = 8 }) do
    if t ~= "directory" then
      vim.fn.mkdir(vim.fs.dirname(dir .. "/" .. name), "p")
      assert(vim.uv.fs_copyfile(H.fixtures .. "/async-tasks/" .. name, dir .. "/" .. name))
    end
  end
  local b = vim.system({ "cargo", "build", "--target", "x86_64-pc-windows-gnu" }, { cwd = dir, text = true }):wait(600000)
  M.OUT("build", b.code, b.stderr and b.stderr:sub(-800))
  local dap = M.dap(false)
  local main = dir .. "/src/main.rs"
  vim.cmd.cd(vim.fn.fnameescape(dir))
  vim.cmd.edit(vim.fn.fnameescape(main))
  local line
  for i, l in ipairs(vim.fn.readfile(main)) do
    if l:match("// JOINED$") or (not line and l:match("// [A-Z_]+$")) then
      line = i
    end
  end
  require("dap.breakpoints").set({}, vim.api.nvim_get_current_buf(), line)
  local cfg = vim.deepcopy(dap.configurations.rust[1])
  cfg.program = dir .. "/target/x86_64-pc-windows-gnu/debug/async-tasks.exe"
  cfg.console = "internalConsole"
  dap.run(cfg)
  local ok = vim.wait(120000, function()
    local x = dap.session()
    return x ~= nil and x.stopped_thread_id ~= nil and x.current_frame ~= nil
  end, 50)
  M.OUT("stopped", ok, line)
  if not ok then
    return
  end
  local s = dap.session()
  for _, sc in ipairs(M.req(s, "scopes", { frameId = s.current_frame.id }, 60000).scopes) do
    if sc.name:find("Local") then
      local body = M.req(s, "variables", { variablesReference = sc.variablesReference }, 60000)
      for _, v in ipairs(body and body.variables or {}) do
        M.OUT("var", v.name, "type=" .. tostring(v.type))
      end
    end
  end
  local data
  require("config.dap_async").fetch(function(d)
    data = d
  end)
  vim.wait(90000, function()
    return data ~= nil
  end, 50)
  if data then
    for _, l in ipairs((require("config.dap_async").render(data))) do
      M.OUT("async", l)
    end
    M.OUT("async err", data.error)
  else
    M.OUT("async NO ANSWER")
  end
  M.finish(dap)
end)
