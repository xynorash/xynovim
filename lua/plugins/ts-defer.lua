-- Treesitter highlighting, indents and folds of the files named on the command line start after the
-- first paint (lua/config/ts_defer.lua). LazyVim's config runs unchanged, its FileType handler is held
-- back while a terminal UI starts.
return {
  {
    "nvim-treesitter/nvim-treesitter",
    config = function(plugin, opts)
      require("config.ts_defer").config(plugin, opts)
    end,
    init = function()
      vim.api.nvim_create_autocmd("User", {
        pattern = "VeryLazy",
        once = true,
        callback = function()
          require("config.ts_defer").prewarm()
        end,
      })
    end,
  },
  {
    -- snacks' quickfile starts treesitter from its own setup, before the first screen, and redraws: the
    -- Rust queries compile there (35 ms highlights + 21 ms injections). Its indent guides do the same: the
    -- first scope check parses the buffer. Both wait for the first paint (config/ts_defer.lua).
    "folke/snacks.nvim",
    init = function()
      require("config.ts_defer").later(function()
        if _G.Snacks and Snacks.indent and not Snacks.indent.enabled and vim.g.snacks_indent ~= false then
          Snacks.indent.enable()
        end
      end)
    end,
    opts = function(_, opts)
      local deferred = vim.g.xynovim_ts_defer ~= false
      opts.quickfile = vim.tbl_deep_extend("force", opts.quickfile or {}, { enabled = not deferred })
      if deferred and opts.indent and opts.indent.enabled ~= false then
        opts.indent.enabled = false
      end
    end,
  },
}
