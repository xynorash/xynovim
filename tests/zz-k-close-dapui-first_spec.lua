-- TEMPORARY Windows probe
local H = require("xynotest.helpers")
local function say(s)
  io.stdout:write("DIAG " .. s .. "\n")
  io.stdout:flush()
end
local function setup()
  H.need_rust()
  local dir = vim.uv.fs_realpath(H.tmpdir())
  vim.fn.system({ "cp", "-r", H.fixtures .. "/debug-values/.", dir })
  vim.cmd.cd(vim.fn.fnameescape(dir))
  vim.cmd.edit(vim.fn.fnameescape(dir .. "/src/main.rs"))
  H.very_lazy()
  H.eq(0, vim.system({ "cargo", "build" }, { cwd = dir, text = true }):wait(180000).code)
  local line
  for i, l in ipairs(vim.fn.readfile(dir .. "/src/main.rs")) do
    if l:find("// STOP", 1, true) then
      line = i
    end
  end
  local spec = require("lazy.core.config").plugins["mason-nvim-dap.nvim"]
  spec.opts.handlers.codelldb({
    name = "codelldb",
    adapters = require("mason-nvim-dap.mappings.adapters").codelldb,
    configurations = require("mason-nvim-dap.mappings.configurations").codelldb,
    filetypes = require("mason-nvim-dap.mappings.filetypes").codelldb,
  })
  local dap = require("dap")
  dap.listeners.after.event_output["zz"] = function(_, b)
    io.stdout:write(b.output)
    io.stdout:flush()
  end
  local cfg = vim.deepcopy(dap.configurations.rust[1])
  cfg.program = dir .. "/target/debug/debug-values" .. (H.is_win and ".exe" or "")
  return dap, cfg, line, vim.api.nvim_get_current_buf()
end

describe("zz k-close-dapui-first", function()
  it("k-close-dapui-first", function()
    local dap, cfg, line, buf = setup()
    cfg.console = "integratedTerminal"
    local drop = function()
      return false
    end
    require("dap.breakpoints").set({}, buf, line)
    for i = 1, 3 do
      say("run " .. i)
      dap.run(vim.deepcopy(cfg))
      local ok = vim.wait(60000, function()
        local x = dap.session()
        return x ~= nil and x.stopped_thread_id ~= nil
      end, 50)
      say("stopped " .. i .. " " .. tostring(ok))
      vim.wait(1500)
      for _, when in ipairs({ "before", "after" }) do
        for ev, t in pairs(dap.listeners[when]) do
          for k in pairs(t) do
            if i == 1 then
              say("listener " .. when .. " " .. ev .. " " .. tostring(k))
            end
            if tostring(k) ~= "zz" and drop(tostring(k)) then
              t[k] = nil
              say("dropped " .. ev .. " " .. tostring(k))
            end
          end
        end
      end
      require("dapui").close()
      vim.wait(1000)
      say("closed dapui")
      say("terminate " .. i)
      dap.terminate()
      say("waiting for end " .. i)
      vim.wait(20000, function()
        return dap.session() == nil
      end, 50)
      vim.wait(1000)
      say("ended " .. i)
    end
  end)
end)
