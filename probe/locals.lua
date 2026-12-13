local M = dofile(vim.env.PROBE_DIR .. "/common.lua")
local H = require("xynotest.helpers")
it("locals of the unmodified fixture on MSVC", function()
  local dir = vim.uv.fs_realpath(H.tmpdir())
  vim.fn.mkdir(dir .. "/src", "p")
  for _, f in ipairs({ "Cargo.toml", "src/main.rs" }) do
    assert(vim.uv.fs_copyfile(H.fixtures .. "/debug-values/" .. f, dir .. "/" .. f))
  end
  M.OUT("build", vim.system({ "cargo", "build" }, { cwd = dir, text = true }):wait(400000).code)
  vim.cmd.cd(vim.fn.fnameescape(dir))
  vim.cmd.edit(vim.fn.fnameescape(dir .. "/src/main.rs"))
  local dap = M.dap(false)
  local out = {}
  dap.listeners.after.event_output.probe = function(_, b)
    out[#out + 1] = b.output
  end
  local s = M.run(dap, dir)
  local frame = s.current_frame.id
  for _, sc in ipairs(M.req(s, "scopes", { frameId = frame }).scopes) do
    if sc.name:find("Local") then
      local vars = M.req(s, "variables", { variablesReference = sc.variablesReference }).variables
      for _, v in ipairs(vars) do
        M.OUT("var", v.name, "type=" .. tostring(v.type), v.value:sub(1, 30))
      end
    end
  end
  for _, c in ipairs({
    "frame variable --show-declaration --no-summary-depth 0 long",
    "image lookup -v -a $pc",
    "image dump line-table debug-values\\src/main.rs",
    "frame variable",
    "script print('pc', hex(lldb.frame.pc), 'names', [v.name for v in lldb.frame.GetVariables(True, True, False, True)])",
    "disassemble --pc --count 3",
  }) do
    out = {}
    M.req(s, "evaluate", { expression = "`" .. c, context = "repl", frameId = frame }, 30000)
    vim.wait(1500)
    for _, l in ipairs(vim.split(table.concat(out), "\n")) do
      M.OUT("cmd", l)
    end
  end
  s:set_breakpoints({})
  for _, e in ipairs({ "long", "no_such_variable_here" }) do
    local body = M.req(s, "evaluate", { expression = e, context = "hover", frameId = frame }, 30000)
    M.OUT("eval", e, body and body.type or "", body and body.result and body.result:sub(1, 60) or "")
  end
  M.finish(dap)
end)
