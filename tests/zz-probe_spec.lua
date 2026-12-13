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
  it("streams of the failing runs", function()
    H.console_for_ptys()
    local dir = vim.fs.joinpath(vim.uv.fs_realpath(H.tmpdir()), "ws")
    vim.fn.system({ "cp", "-r", H.fixtures .. "/nextest-ws", dir })
    vim.cmd.cd(vim.fn.fnameescape(dir))
    vim.cmd.edit(vim.fn.fnameescape(dir .. "/alpha/src/extra.rs"))
    H.very_lazy()
    H.wait_lsp("rust-analyzer", vim.api.nvim_get_current_buf(), 120000)
    local status = require("xyno_rust.lsp_status")
    vim.wait(180000, function()
      return status.component():match("^RA ready") ~= nil
    end, 200)
    local T = require("config.test_ui")
    local A = require("config.test_adapter")
    local real = T.conpty_text
    T.conpty_text = function(raw, rows)
      say("rows", rows, "bytes", #raw)
      for i = 1, math.min(#raw, 12000), 800 do
        say("raw", vim.inspect(raw:sub(i, i + 799)))
      end
      local out = real(raw, rows)
      say("rendered", out)
      return out
    end
    local realr = A.results
    A.results = function(spec, sr)
      say("strategy", spec.strategy, "command", table.concat(spec.command, " "))
      local r = realr(spec, sr)
      for id, v in pairs(r) do
        say("result", id, v.status)
      end
      return r
    end
    local function run(id)
      T.state.run = nil
      require("nio").run(function()
        require("neotest").run.run(id)
      end)
      vim.wait(100000, function()
        return T.state.run ~= nil
      end, 200)
      vim.wait(3000)
    end
    run(H.native(dir .. "/alpha/src/extra.rs"))
  end)
end)
