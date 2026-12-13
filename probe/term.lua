-- Neovim alone, no plugins: a terminal window resized just before its process ends
local settle = vim.env.PROBE_SETTLE == "1"
for i = 1, 20 do
  vim.cmd("botright 10new")
  local job = vim.fn.jobstart({ "cmd.exe", "/c", "ping -n 30 127.0.0.1" }, { term = true })
  vim.wait(700)
  vim.cmd("resize 14")
  if settle then
    vim.wait(50)
  end
  vim.fn.jobstop(job)
  vim.wait(700)
  vim.cmd("bwipeout!")
  io.stdout:write("PROBE cycle " .. i .. "\n")
  io.stdout:flush()
end
vim.cmd("qa!")
