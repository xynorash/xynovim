-- neotest runs through overseer's strategy here, and overseer's `on_output_write_file` wrote the file neotest
-- reads with a line break in front of EVERY chunk the job delivered (its `i == 0` branch never runs in Lua):
-- a status line or a panic message cut wherever a read happened to end, so a result could get lost or a failed
-- test show no output (seen once in 25 runs of the nextest fixture). lua/plugins/overseer-quiet.lua writes
-- the chunks as the job sent them: only the elements inside one chunk are line breaks.
local H = require("xynotest.helpers")

local function written(chunks)
  require("lazy").load({ plugins = { "overseer.nvim" } })
  local path = vim.fn.tempname()
  local component = require("overseer.component.on_output_write_file").constructor({ filename = path })
  component.on_init(component)
  for _, data in ipairs(chunks) do
    component.on_output(component, {}, data)
  end
  component.on_complete(component)
  component.on_dispose(component)
  local f = assert(io.open(path, "rb"))
  local text = f:read("*a")
  f:close()
  return text
end

describe("overseer writes a job's output as it was", function()
  it("a line cut by two chunks stays one line (jobstart: the first item continues the last line)", function()
    H.eq(
      "        FAIL [   0.004s] alpha tests::a\r\n  stdout\r\n",
      written({ { "        FAIL [   0.0" }, { "04s] alpha tests::a\r", "  std" }, { "out\r", "" }, { "" } })
    )
  end)

  it("through a real overseer task: a long line written in two halves arrives whole", function()
    if vim.fn.has("win32") == 1 then
      return skip("needs sh")
    end
    require("lazy").load({ plugins = { "overseer.nvim" } })
    local path = vim.fn.tempname()
    local task = require("overseer").new_task({
      cmd = { "sh", "-c", "printf 'first half, '; sleep 0.5; printf 'second half\\n'" },
      components = { { "on_output_write_file", filename = path }, "on_exit_set_status" },
    })
    task:start()
    H.wait_for(function()
      return task:is_complete()
    end, 30000, "the task to finish")
    local text = table.concat(vim.fn.readfile(path), "\n")
    task:dispose(true)
    H.match(text, "first half, second half", true)
  end)
end)
