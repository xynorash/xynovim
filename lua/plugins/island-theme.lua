-- Island Dark is the theme (colors/island-dark.lua, lua/island/); :XynoSettings can keep its light variant
-- instead. The config directory is on the runtimepath, so the colorscheme needs no plugin.

return {
  {
    "LazyVim/LazyVim",
    opts = function(_, opts)
      opts.colorscheme = require("config.settings").theme()
    end,
  },
  {
    "nvim-lualine/lualine.nvim",
    opts = function(_, opts)
      opts.options = opts.options or {}
      opts.options.theme = "island-dark"
    end,
  },
}
