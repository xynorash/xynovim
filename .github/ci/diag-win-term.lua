-- TEMPORARY: does a second terminal job in the same buffer (what nvim-dap does) kill nvim on Windows?
local function say(s)
  io.stdout:write(s, "\n")
  io.stdout:flush()
end
local mode = vim.env.TERM_MODE or "reuse"
local buf
for i = 1, 6 do
  if mode == "reuse" then
    buf = buf or vim.api.nvim_create_buf(true, false)
  else
    buf = vim.api.nvim_create_buf(true, false)
  end
  say(mode .. " start " .. i)
  vim.bo[buf].modified = false
  local done = false
  vim.api.nvim_buf_call(buf, function()
    vim.fn.jobstart({ "cmd.exe", "/c", "echo hello " .. i }, {
      term = true,
      on_exit = function()
        done = true
      end,
    })
  end)
  vim.wait(10000, function()
    return done
  end, 20)
  vim.wait(500)
  say(mode .. " done " .. i .. " " .. tostring(done))
end
vim.cmd("qa!")
