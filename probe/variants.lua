local M = dofile(vim.env.PROBE_DIR .. "/common.lua")
local variant = vim.env.PROBE_VARIANT
it("sessions " .. variant, function()
  local dir = M.fixture()
  local dap = M.dap(true)
  local dapui = require("dapui")
  if variant == "keepui" then
    -- terminate without closing the UI first
    package.loaded["config.dap_values"].close_ui_on_terminate = function() end
    local orig = dap.terminate
    dap.terminate = function(...)
      return require("dap").__orig_terminate and require("dap").__orig_terminate(...) or orig(...)
    end
  end
  if variant == "nowin" then
    dapui.setup({ layouts = { { elements = { "scopes", "stacks" }, position = "bottom", size = 10 } }, controls = { enabled = false } })
  end
  for i = 1, 6 do
    M.OUT("cycle", i)
    local s = M.run(dap, dir)
    local term = s and s.term_buf
    if variant == "keepui" then
      for _, key in ipairs({ "xynovim_controls", "xynovim_panel" }) do
        dap.listeners.after.event_terminated[key] = nil
      end
    end
    if variant == "stopjob" and term then
      local job = vim.b[term].terminal_job_id
      vim.fn.jobstop(job)
      M.OUT("jobstop", vim.fn.jobwait({ job }, 5000)[1])
      vim.wait(1000)
      M.OUT("alive after jobstop")
    end
    if variant == "closelater" then
      local orig = dap.terminate
      M.OUT("terminate (ui open)")
      dap.listeners.after.event_terminated.probe = nil
      -- end the session with the UI open, close it once the job is gone
      local ui_close = dapui.close
      dapui.close = function() end
      dap.terminate()
      vim.wait(20000, function()
        return dap.session() == nil
      end, 50)
      if term then
        M.OUT("jobwait", vim.fn.jobwait({ vim.b[term].terminal_job_id }, 5000)[1])
      end
      vim.wait(500)
      dapui.close = ui_close
      dapui.close()
      vim.wait(1000)
      M.OUT("closed later, alive")
    else
      M.finish(dap)
    end
  end
  M.OUT("done all cycles")
end)
