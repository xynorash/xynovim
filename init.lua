-- an unwritable XDG state/cache directory must not leave nvim without a configuration (config/xdg.lua)
require("config.xdg").setup()
-- bootstrap lazy.nvim, LazyVim and your plugins
require("config.lazy")
