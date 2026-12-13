-- An XDG state directory that cannot be written (a read-only home, a root-owned ~/.local/state) made
-- lazy.nvim raise E739 out of init.lua: Neovim came up with no configuration at all. It is replaced for this
-- session by one inside nvim's own temporary directory (private to the user, removed on exit) and a warning
-- says which one and what to run. Must run before anything asks stdpath("state") for a path. (An unwritable
-- cache directory only needs lazy's module cache off, see config/lazy.lua.)
local M = {}

local function writable(dir)
  pcall(vim.fn.mkdir, dir, "p")
  return vim.fn.filewritable(dir) == 2
end

--- Redirects an unwritable state directory; returns the unwritable path, or nil when nothing was done.
function M.setup()
  local dir = vim.fn.stdpath("state")
  if writable(dir) then
    return nil
  end
  vim.env.XDG_STATE_HOME = vim.fn.tempname() .. "-state"
  local state = vim.fn.stdpath("state")
  vim.fn.mkdir(state, "p", "0700")
  -- these defaults were expanded from the old state directory when nvim started
  vim.o.shadafile = state .. "/main.shada"
  for _, o in ipairs({ { "undodir", "undo" }, { "directory", "swap" }, { "backupdir", "backup" } }) do
    vim.fn.mkdir(state .. "/" .. o[2], "p", "0700")
    vim.o[o[1]] = state .. "/" .. o[2] .. "//"
  end
  vim.o.viewdir = state .. "/view//"
  vim.schedule(function()
    local quoted = vim.fn.shellescape(dir)
    vim.notify(
      (
        "%s cannot be written: this session keeps its state in a temporary directory (nothing is remembered).\n"
        .. 'Fix it with: sudo chown -R "$USER" %s && chmod -R u+rwX %s'
      ):format(dir, quoted, quoted),
      vim.log.levels.WARN,
      { title = "xynovim" }
    )
  end)
  return dir
end

return M
