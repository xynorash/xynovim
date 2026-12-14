local M = dofile(vim.env.PROBE_DIR .. "/common.lua")
it("restarts in one session", function()
  local dir = M.fixture()
  local dap = M.dap(true)
  local s = M.run(dap, dir)
  M.OUT("restart supported", s.capabilities.supportsRestartRequest)
  for i = 1, 8 do
    local before = s.current_frame
    require("config.dap_controls").actions.restart()
    local ok = vim.wait(30000, function()
      local x = dap.session()
      return x ~= nil and x.stopped_thread_id ~= nil and x.current_frame ~= nil and x.current_frame ~= before
    end, 20)
    s = dap.session()
    M.OUT("restart", i, ok, s and tostring(s.term_buf))
    if not ok then
      break
    end
  end
  M.finish(dap)
end)
