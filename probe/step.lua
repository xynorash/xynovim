local M = dofile(vim.env.PROBE_DIR .. "/common.lua")
local H = require("xynotest.helpers")
it("step over a loop line of an MSVC build", function()
  local dir = M.fixture()
  local dap = M.dap(false)
  local out = {}
  dap.listeners.after.event_output.probe = function(_, b)
    out[#out + 1] = b.output
  end
  local line
  for i, l in ipairs(vim.fn.readfile(dir .. "/src/main.rs")) do
    if l:find("// LOOP", 1, true) then
      line = i
    end
  end
  require("dap.breakpoints").set({}, vim.fn.bufnr(dir .. "/src/main.rs"), line)
  local cfg = vim.deepcopy(dap.configurations.rust[1])
  cfg.program = dir .. "/target/debug/debug-values.exe"
  dap.run(cfg)
  vim.wait(90000, function()
    local x = dap.session()
    return x ~= nil and x.stopped_thread_id ~= nil and x.current_frame ~= nil
  end, 50)
  local s = dap.session()
  local function cmd(c)
    out = {}
    M.req(s, "evaluate", { expression = "`" .. c, context = "repl", frameId = s.current_frame.id }, 30000)
    vim.wait(1500)
    for _, l in ipairs(vim.split(table.concat(out), "\n")) do
      M.OUT("cmd", l)
    end
  end
  cmd("script print('before pc', hex(lldb.frame.pc), 'line', lldb.frame.line_entry.line)")
  cmd("disassemble --frame -m")
  dap.clear_breakpoints()
  s:set_breakpoints({})
  vim.wait(1000)
  for i = 1, 4 do
    local before = s.current_frame
    dap.step_over()
    vim.wait(20000, function()
      return s.stopped_thread_id and s.current_frame and s.current_frame ~= before
    end, 50)
    M.OUT("step", i, "line", s.current_frame.line, s.current_frame.name, s.current_frame.instructionPointerReference)
  end
  M.finish(dap)
end)
