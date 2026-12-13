-- xyno-timeout: 900
local H = require("xynotest.helpers")
local function say(...)
  local t = {}
  for i = 1, select("#", ...) do
    local v = select(i, ...)
    t[#t + 1] = type(v) == "string" and v or vim.inspect(v)
  end
  io.stdout:write("PROBE " .. table.concat(t, " ") .. "\n")
  io.stdout:flush()
end

describe("probe", function()
  it("how neotest starts its job", function()
    H.console_for_ptys()
    local real = vim.fn.jobstart
    vim.fn.jobstart = function(cmd, o)
      if o and o.pty then
        say("jobstart", cmd[1], cmd[2], "width", o.width, "height", o.height, "columns", vim.o.columns, "lines", vim.o.lines)
      end
      return real(cmd, o)
    end
    local realr = vim.fn.jobresize
    vim.fn.jobresize = function(id, w, h)
      say("jobresize", w, h)
      return realr(id, w, h)
    end
    local dir = vim.uv.fs_realpath(H.tmpdir())
    vim.fn.system({ "cp", "-r", H.fixtures .. "/failing-tests/.", dir })
    vim.cmd.cd(vim.fn.fnameescape(dir))
    vim.cmd.edit("src/lib.rs")
    H.very_lazy()
    H.wait_lsp("rust-analyzer", vim.api.nvim_get_current_buf(), 120000)
    local status = require("xyno_rust.lsp_status")
    vim.wait(180000, function()
      return status.component():match("^RA ready") ~= nil
    end, 200)
    local T = require("config.test_ui")
    local A = require("config.test_adapter")
    local real_results = A.results
    A.results = function(spec, sr)
      say("strategy", spec.strategy)
      return real_results(spec, sr)
    end
    require("nio").run(function()
      require("neotest").run.run(vim.fn.expand("%"))
    end)
    vim.wait(150000, function()
      return T.state.run ~= nil
    end, 200)
    say("summary", T.state.run and T.state.run.parsed.summary or "nil")
  end)
end)
