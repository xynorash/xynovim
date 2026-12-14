-- Neovim alone: a terminal whose process ends at once, hidden or on screen
local shown = vim.env.PROBE_SHOWN == "1"
for i = 1, 40 do
  local buf = vim.api.nvim_create_buf(false, true)
  if shown then
    vim.cmd("botright 10split")
    vim.api.nvim_win_set_buf(0, vim.api.nvim_create_buf(false, true))
  end
  local win = vim.api.nvim_get_current_win()
  vim.api.nvim_buf_call(buf, function()
    vim.fn.jobstart({ "cmd.exe", "/c", "echo hi" }, { term = true, width = vim.o.columns, height = 12 })
  end)
  if shown then
    vim.api.nvim_win_set_buf(win, buf)
  end
  vim.wait(700)
  if shown then
    vim.api.nvim_win_close(win, true)
  end
  vim.api.nvim_buf_delete(buf, { force = true })
  io.stdout:write("PROBE cycle " .. i .. "\n")
  io.stdout:flush()
end
vim.cmd("qa!")
