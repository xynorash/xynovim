local M = dofile(vim.env.PROBE_DIR .. "/common.lua")
local variant = vim.env.PROBE_VARIANT
it("sessions " .. variant, function()
  if variant:find("^wide") then
    vim.o.columns, vim.o.lines = 200, 50
  end
  variant = variant:gsub("^wide", "")
  local dir = M.fixture()
  local dap = M.dap(true)
  local dapui = require("dapui")
  if variant == "keepui" then
    dapui.close = function() end -- the UI stays open through the end of the session
  end
  if variant == "nowin" then
    dapui.setup({ layouts = { { elements = { "scopes", "stacks" }, position = "bottom", size = 10 } }, controls = { enabled = false } })
  end
  for i = 1, 6 do
    M.OUT("cycle", i)
    local s = M.run(dap, dir)
    local term = s and s.term_buf
    if variant == "unshow" and term then
      -- take the terminal out of its window before the session ends
      for _, w in ipairs(vim.fn.win_findbuf(term)) do
        vim.wo[w].winfixbuf = false
        local scratch = vim.api.nvim_create_buf(false, true)
        pcall(vim.api.nvim_win_set_buf, w, scratch)
      end
      M.OUT("unshown", #vim.fn.win_findbuf(term))
      vim.wait(500)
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
