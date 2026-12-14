local M = dofile(vim.env.PROBE_DIR .. "/common.lua")
it("logpoint sessions that run to their end", function()
  local dir = M.fixture()
  local dap = M.dap(true)
  local line
  for i, l in ipairs(vim.fn.readfile(dir .. "/src/main.rs")) do
    if l:find("// LOOP", 1, true) then
      line = i
    end
  end
  local function T(...)
    M.OUT("T", ...)
  end
  vim.api.nvim_create_autocmd({ "TermOpen", "TermClose", "WinNew", "WinClosed", "WinResized", "BufWinEnter" }, {
    callback = function(a)
      local term = {}
      for _, w in ipairs(vim.api.nvim_list_wins()) do
        local b = vim.api.nvim_win_get_buf(w)
        if vim.bo[b].buftype == "terminal" then
          term[#term + 1] = w .. ":" .. b
        end
      end
      T("au", a.event, a.buf, "termwins", table.concat(term, ","))
    end,
  })
  for _, ev in ipairs({ "event_initialized", "event_terminated", "event_exited" }) do
    dap.listeners.before[ev].probe = function()
      T("dap", ev)
    end
  end
  require("dap.breakpoints").set({ log_message = "loop i={i}" }, vim.fn.bufnr(dir .. "/src/main.rs"), line)
  for i = 1, 25 do
    T("cycle", i, "cols", vim.o.columns)
    if vim.env.PROBE_VARIANT == "wipe" then
      for _, b in ipairs(vim.api.nvim_list_bufs()) do
        if vim.b[b]["dap-type"] and vim.bo[b].buftype == "terminal" then
          vim.api.nvim_buf_delete(b, { force = true })
        end
      end
    end
    local cfg = vim.deepcopy(dap.configurations.rust[1])
    cfg.program = dir .. "/target/debug/debug-values.exe"
    dap.run(cfg)
    vim.wait(30000, function()
      return dap.session() ~= nil
    end, 10)
    vim.wait(60000, function()
      return dap.session() == nil
    end, 10)
    T("cycle done", i)
  end
end)
