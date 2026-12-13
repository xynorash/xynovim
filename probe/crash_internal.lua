local M = dofile(vim.env.PROBE_DIR .. "/common.lua")
it("sessions internal", function()
  local dir = M.fixture()
  local dap = M.dap(true)
  for i = 1, 4 do
    M.OUT("cycle", i)
    local s = M.run(dap, dir, { console = "internalConsole" })
    M.finish(dap)
    if "internal" == "wipe" and s and s.term_buf and vim.api.nvim_buf_is_valid(s.term_buf) then
      vim.api.nvim_buf_delete(s.term_buf, { force = true })
      M.OUT("wiped")
      vim.wait(500)
    end
  end
  M.OUT("done all cycles")
end)
