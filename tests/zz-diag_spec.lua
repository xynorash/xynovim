-- TEMPORARY: what lldb calls the types and the panic symbol on this platform
local H = require("xynotest.helpers")

describe("zz diag", function()
  it("lldb names", function()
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
    end
    require("dap.breakpoints").set({}, vim.api.nvim_get_current_buf(), line)
    local cfg = vim.deepcopy(dap.configurations.rust[1])
    cfg.program = dir .. "/target/debug/debug-values" .. (H.is_win and ".exe" or "")
    cfg.console = "internalConsole"
    dap.run(cfg)
    local s = H.wait_for(function()
      local x = dap.session()
      return x and x.stopped_thread_id and x.current_frame and x
    end, 90000, "stop")
    local function cmd(c)
      local res
      s:request("evaluate", { expression = c, context = "repl", frameId = s.current_frame.id }, function(e, r)
        res = { e, r }
      end)
      H.wait_for(function()
        return res
      end, 60000, c)
      vim.wait(1000)
      io.stdout:write("DIAG> " .. c .. " => " .. tostring(res[2] and res[2].result or vim.inspect(res[1])) .. "\n")
    end
    cmd(
      "script print([lldb.frame.FindVariable(n).GetTypeName() for n in ['slice','v','m','rc','arc','cell','owned','borrowed','shape','some']])"
    )
    cmd("script print([lldb.frame.FindVariable(n).GetDisplayTypeName() for n in ['slice','v','borrowed']])")
    cmd("script print([lldb.frame.FindVariable(n).GetSummary() for n in ['slice','v','borrowed']])")
    cmd("breakpoint set -n rust_panic")
    cmd("breakpoint set -r rust_panic")
    cmd("breakpoint set -r __rust_start_panic")
    cmd("breakpoint list")
    cmd("image lookup -r -s rust_panic")
    cmd("image lookup -r -n rust_panic")
    dap.terminate()
  end)
end)
