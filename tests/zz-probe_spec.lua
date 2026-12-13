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
  it("the raw output of a neotest run on windows", function()
    vim.env.RUST_TEST_THREADS = "1"
    local dir = vim.uv.fs_realpath(H.tmpdir())
    vim.fn.system({ "cp", "-r", H.fixtures .. "/failing-tests/.", dir })
    vim.cmd.cd(vim.fn.fnameescape(dir))
    vim.cmd.edit("src/lib.rs")
    H.very_lazy()
    local buf = vim.api.nvim_get_current_buf()
    H.wait_lsp("rust-analyzer", buf, 120000)
    local status = require("xyno_rust.lsp_status")
    vim.wait(180000, function()
      return status.component():match("^RA ready") ~= nil
    end, 200)
    local T = require("config.test_ui")
    local A = require("config.test_adapter")
    local real = A.results
    A.results = function(spec, strategy_result)
      require("nio").scheduler()
      local f = io.open(strategy_result.output, "rb")
      local text = f:read("*a")
      f:close()
      say("command", spec.command)
      say("output bytes", #text)
      for i = 1, math.min(#text, 6000), 600 do
        say("raw", vim.inspect(text:sub(i, i + 599)))
      end
      local p = T.parse(text)
      say("parsed", p.summary, #p.tests, p.errors and #p.errors)
      return real(spec, strategy_result)
    end
    for _, nextest in ipairs({ true, false }) do
      say("nextest", nextest)
      if not nextest then
        A.use_nextest = function()
          return false
        end
      end
      T.state.run = nil
      require("nio").run(function()
        require("neotest").run.run(vim.fn.expand("%"))
      end)
      vim.wait(150000, function()
        return T.state.run ~= nil
      end, 200)
      say("summary", T.state.run and T.state.run.parsed.summary or "nil")
      vim.wait(5000)
    end
  end)
end)
