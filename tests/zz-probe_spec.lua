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
  it("which ids neotest finds on windows", function()
    vim.env.RUST_TEST_THREADS = "1"
    local dir = vim.uv.fs_realpath(H.tmpdir())
    vim.fn.system({ "cp", "-r", H.fixtures .. "/failing-tests/.", dir })
    vim.cmd.cd(vim.fn.fnameescape(dir))
    vim.cmd.edit("src/lib.rs") -- as a user would: nvim src/lib.rs
    H.very_lazy()
    local buf = vim.api.nvim_get_current_buf()
    H.wait_lsp("rust-analyzer", buf, 120000)
    local status = require("xyno_rust.lsp_status")
    vim.wait(180000, function()
      return status.component():match("^RA ready") ~= nil
    end, 200)
    say("cwd", vim.uv.cwd(), "bufname", vim.api.nvim_buf_get_name(buf), "expand", vim.fn.expand("%"), "p", vim.fn.fnamemodify(vim.fn.expand("%"), ":p"))
    local T = require("config.test_ui")
    local nio = require("nio")
    local nt = require("neotest")
    local captured = {}
    local notify = vim.notify
    vim.notify = function(m, l, o)
      captured[#captured + 1] = tostring(m)
      return notify(m, l, o)
    end
    local function try(label, id)
      T.state.run = nil
      captured = {}
      local t0 = vim.uv.hrtime()
      nio.run(function()
        nt.run.run(id)
      end, function(ok, err)
        if not ok then
          say("error", tostring(err))
        end
      end)
      vim.wait(120000, function()
        return T.state.run ~= nil
      end, 200)
      say(label, id or "nil", "->", T.state.run and T.state.run.parsed.summary or "nil", (vim.uv.hrtime() - t0) / 1e9, captured)
      vim.wait(3000)
    end
    try("expand", vim.fn.expand("%"))
    try("full", vim.fn.fnamemodify(vim.fn.expand("%"), ":p"))
    try("backslash", (vim.fn.fnamemodify(vim.fn.expand("%"), ":p"):gsub("/", "\\")))
    try("cwd", vim.uv.cwd())
    vim.api.nvim_win_set_cursor(0, { 34, 4 })
    try("nearest", nil)
    for _, a in ipairs(nt.state.adapter_ids()) do
      say("adapter", a)
    end
    local panel = T.state.win and vim.api.nvim_win_is_valid(T.state.win)
      and vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(T.state.win), 0, -1, false)
    say("panel", panel or "closed")
  end)
end)
