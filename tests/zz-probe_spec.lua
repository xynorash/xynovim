-- xyno-timeout: 600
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
  it("the size of a job's pseudo console", function()
    H.console_for_ptys()
    local function run(cmd, opts)
      local out = {}
      local id = vim.fn.jobstart(cmd, vim.tbl_extend("force", { pty = true, on_stdout = function(_, d)
        out[#out + 1] = table.concat(d, "\n")
      end }, opts))
      vim.fn.jobwait({ id }, 30000)
      vim.wait(500)
      return table.concat(out)
    end
    local cmd = { "powershell", "-NoProfile", "-Command", "'SIZE ' + [Console]::WindowWidth + 'x' + [Console]::WindowHeight + ' buffer ' + [Console]::BufferWidth + 'x' + [Console]::BufferHeight" }
    say("120x40", vim.inspect(run(cmd, { width = 120, height = 40 })))
    say("none", vim.inspect(run(cmd, {})))
    say("1000x50", vim.inspect(run(cmd, { width = 1000, height = 50 })))
    require("lazy").load({ plugins = { "neotest" } })
    say("strategies", require("neotest.config").strategies)
    local lines = {}
    for i = 1, 60 do
      lines[#lines + 1] = "Write-Host line" .. i .. "; "
    end
    say("scroll", vim.inspect(run({ "powershell", "-NoProfile", "-Command", table.concat(lines) .. "Write-Host; Write-Host; Write-Host end" }, { width = 120, height = 40 })))
  end)
end)
