-- claudecode.nvim (the LazyVim extra ai.claudecode, keys under <leader>a) with its agent in the same
-- sandbox as 99: config/claude_sandbox.lua decides how claude starts, config/claude_ide.lua what the
-- editor integration answers to it.
return {
  "coder/claudecode.nvim",
  dependencies = { "xynorash/xyno-sandbox.nvim", "xynorash/xyno-history.nvim" },
  opts = function(_, opts)
    return require("config.claude_sandbox").opts(opts)
  end,
  config = function(_, opts)
    require("config.claude_ide").install()
    require("config.claude_sandbox").lock_providers()
    require("claudecode").setup(opts)
  end,
}
