-- codelldb on Windows, as Mason installs it. LazyVim's rust extra picks liblldb by `uname`, which Windows does
-- not have, and names `opt/lldb/lib/liblldb.dylib` there: a file that does not exist. The mason/bin/codelldb
-- link is a .cmd wrapper (a cmd.exe between nvim and the adapter, which outlives it when it is stopped). Both
-- are answered with the files of the package itself.
local M = {}

--- The adapter executable and its liblldb on Windows; nil elsewhere, or when the package is not installed.
function M.windows(win)
  if win == nil then
    win = vim.fn.has("win32") == 1
  end
  if not win then
    return nil
  end
  local mason = vim.env.MASON or (vim.fn.stdpath("data") .. "/mason")
  local root = mason .. "/packages/codelldb/extension/"
  local exe, lib = root .. "adapter/codelldb.exe", root .. "lldb/bin/liblldb.dll"
  if vim.uv.fs_stat(exe) and vim.uv.fs_stat(lib) then
    return exe, lib
  end
  return nil
end

return M
