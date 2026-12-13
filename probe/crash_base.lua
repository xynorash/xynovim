local M = dofile(vim.env.PROBE_DIR .. "/common.lua")
it("sessions base", function()
  if vim.env.PROBE_WIDE == "1" then
    vim.o.columns, vim.o.lines = 200, 50
  end
  local dir = M.fixture()
  local dap = M.dap(true)
  for i = 1, 6 do
    M.OUT("cycle", i)
    local s = M.run(dap, dir, {})
    M.finish(dap)
    if "base" == "wipe" and s and s.term_buf and vim.api.nvim_buf_is_valid(s.term_buf) then
      vim.api.nvim_buf_delete(s.term_buf, { force = true })
      M.OUT("wiped")
      vim.wait(500)
    end
  end
  M.OUT("done all cycles")
end)
