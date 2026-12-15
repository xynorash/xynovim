-- rust-analyzer's worker threads follow the machine: the numbers were set on a 16-core box (8 for the main loop,
-- 4 for the startup cache priming), which on a 4-core machine is 12 busy threads next to Neovim, bacon-ls and
-- cargo. Measured on the 4-core Windows CI runner: with 8 + 4 threads about every second run of the 98 UI specs
-- stalled (Neovim stopped getting what the server wrote, a finished git never reported back, the specs waited
-- until the 240 s limit); with 2 + 1, one run in 16. So: half the cores for the main loop, a quarter for priming,
-- never more than the 16-core numbers.
local M = {}

--- @param cores? integer  default: this machine
--- @return integer main, integer priming
function M.for_cores(cores)
  cores = cores or vim.uv.available_parallelism() or 16
  return math.max(2, math.min(8, math.floor(cores / 2))), math.max(1, math.min(4, math.floor(cores / 4)))
end

return M
