-- An XDG state or cache directory that cannot be written (a read-only home, a full or root-owned
-- ~/.local/state) made lazy.nvim raise E739 out of init.lua: Neovim came up with no configuration at all.
-- Each such directory is replaced for this session by one inside nvim's own temporary directory (private to
-- the user, removed on exit) and a warning says which one and what to run. Must be called before anything
-- that asks stdpath() for a path.
local M = {}

local function writable(dir)
  pcall(vim.fn.mkdir, dir, "p")
  return vim.fn.filewritable(dir) == 2
end

--- Returns the list of { var, dir } that were redirected.
function M.setup()
  local moved = {}
  for _, kind in ipairs({ "state", "cache" }) do
    local dir = vim.fn.stdpath(kind)
    if not writable(dir) then
      local var = "XDG_" .. kind:upper() .. "_HOME"
      local base = vim.fn.tempname() .. "-" .. kind
      vim.env[var] = base
      vim.fn.mkdir(vim.fn.stdpath(kind), "p", "0700")
      moved[#moved + 1] = { var = var, dir = dir, kind = kind }
    end
  end
  if #moved == 0 then
    return moved
  end
  for _, m in ipairs(moved) do
    if m.kind == "state" then
      -- these defaults were expanded from the old state directory when nvim started
      local state = vim.fn.stdpath("state")
      vim.o.shadafile = state .. "/main.shada"
      for _, o in ipairs({ { "undodir", "undo" }, { "directory", "swap" }, { "backupdir", "backup" } }) do
        vim.fn.mkdir(state .. "/" .. o[2], "p", "0700")
        vim.o[o[1]] = state .. "/" .. o[2] .. "//"
      end
      vim.o.viewdir = state .. "/view//"
    end
  end
  vim.schedule(function()
    for _, m in ipairs(moved) do
      vim.notify(
        ("%s cannot be written: this session keeps its %s in a temporary directory (nothing is remembered).\n"
          .. "Fix it with: sudo chown -R \"$USER\" %s && chmod -R u+rwX %s"):format(
          m.dir,
          m.kind,
          vim.fn.shellescape(m.dir),
          vim.fn.shellescape(m.dir)
        ),
        vim.log.levels.WARN,
        { title = "xynovim" }
      )
    end
  end)
  return moved
end

return M
