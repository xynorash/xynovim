local M = dofile(vim.env.PROBE_DIR .. "/common.lua")
it("step over a loop line with the breakpoint kept", function()
  local dir = M.fixture()
  local dap = M.dap(true)
  local line
  for i, l in ipairs(vim.fn.readfile(dir .. "/src/main.rs")) do
    if l:find("// LOOP", 1, true) then
      line = i
    end
  end
  require("dap.breakpoints").set({}, vim.fn.bufnr(dir .. "/src/main.rs"), line)
  local cfg = vim.deepcopy(dap.configurations.rust[1])
  cfg.program = dir .. "/target/debug/debug-values.exe"
  dap.listeners.after.event_stopped.probe = function(_, b)
    M.OUT("stopped reason", b.reason, b.description, b.hitBreakpointIds and vim.inspect(b.hitBreakpointIds))
  end
  dap.listeners.after.scopes.probe = function(s)
    local f = s.current_frame
    M.OUT("frame", f and f.line, f and f.name, f and f.instructionPointerReference, "reason", s.xyno_stop_reason, "from", s.xyno_step_from and s.xyno_step_from.line)
  end
  dap.listeners.after.breakpointLocations.probe = function() end
  dap.listeners.after.setBreakpoints.probe = function(_, _, resp)
    M.OUT("bps", vim.inspect(resp and resp.breakpoints):gsub("%s+", " "))
  end
  dap.run(cfg)
  vim.wait(90000, function()
    local x = dap.session()
    return x ~= nil and x.stopped_thread_id ~= nil and x.current_frame ~= nil
  end, 50)
  vim.wait(1000)
  for i = 1, 3 do
    M.OUT("STEP", i)
    dap.step_over()
    vim.wait(5000)
  end
  M.finish(dap)
end)
