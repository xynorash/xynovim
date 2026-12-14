local H = require("xynotest.helpers")
local M = dofile(vim.env.PROBE_DIR .. "/common.lua")
it("debugging a test through neotest", function()
  local dir = M.fixture()
  local dap = M.dap(true)
  H.wait_lsp("rust-analyzer", vim.api.nvim_get_current_buf(), 120000)
  H.wait_for(function()
    return require("xyno_rust.lsp_status").component():match("^RA ready") ~= nil
  end, 120000, "rust-analyzer ready")
  local line
  for i, l in ipairs(vim.fn.readfile(dir .. "/src/main.rs")) do
    if l:find("// IN_TEST", 1, true) then
      line = i
    end
  end
  require("dap.breakpoints").set({}, vim.api.nvim_get_current_buf(), line)
  local nt = require("neotest")
  require("neotest.logging"):set_level(vim.log.levels.DEBUG)
  local nio = require("nio")
  M.OUT("bufname", vim.api.nvim_buf_get_name(0), "cwd", vim.uv.cwd())
  vim.wait(20000)
  for _, id in ipairs(nt.state.adapter_ids()) do
    M.OUT("adapter", id)
    local tree = nt.state.positions(id)
    for _, node in tree and tree:iter_nodes() or function() end do
      M.OUT("position", node:data().type, node:data().id)
    end
  end
  local done
  nio.run(function()
    local ok, err = pcall(nt.run.run, { vim.api.nvim_buf_get_name(0) .. "::tests::adds", strategy = "dap" })
    done = true
    M.OUT("run returned", ok, tostring(err))
  end)
  local stopped = vim.wait(60000, function()
    local x = dap.session()
    return x ~= nil and x.stopped_thread_id ~= nil
  end, 100)
  M.OUT("stopped", stopped, "done", done)
  for _, f in ipairs({ "neotest.log", "rustaceanvim.log" }) do
    local path = vim.fn.stdpath("log") .. "/" .. f
    if vim.uv.fs_stat(path) then
      local l = vim.fn.readfile(path)
      for _, x in ipairs(vim.list_slice(l, math.max(1, #l - 30))) do
        M.OUT(f, x:sub(1, 400))
      end
    end
  end
  M.OUT("messages", vim.api.nvim_exec2("messages", { output = true }).output:sub(-1500))
end)
