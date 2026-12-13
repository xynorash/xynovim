-- 99 opens its log with "w": every new nvim session threw the previous one away, so the log of the request
-- that went wrong was gone after a restart. The old files are shifted aside before it opens a new one.
local M = {}

--- path -> path.1 -> path.2 ... path.<keep>; an empty or missing log moves nothing.
function M.rotate(path, keep)
  local st = vim.uv.fs_stat(path)
  if not st or st.size == 0 then
    return
  end
  for i = (keep or 3) - 1, 1, -1 do
    vim.uv.fs_rename(path .. "." .. i, path .. "." .. (i + 1))
  end
  vim.uv.fs_rename(path, path .. ".1")
end

return M
