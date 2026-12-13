-- The dashboard entry of :XynoSettings (lua/config/settings.lua), above Quit. In a file that sorts after
-- ui-icons.lua and xyno-new.lua so their entries are already there.
return {
  {
    "folke/snacks.nvim",
    opts = function(_, opts)
      opts.dashboard = opts.dashboard or {}
      opts.dashboard.preset = opts.dashboard.preset or {}
      local keys = opts.dashboard.preset.keys or {}
      local entry = {
        icon = require("config.ui").ascii_active() and "> " or " ",
        key = "o",
        desc = "Settings",
        action = ":XynoSettings",
      }
      local at = #keys + 1
      for i, k in ipairs(keys) do
        if k.key == "q" then
          at = i
        end
      end
      table.insert(keys, at, entry)
      opts.dashboard.preset.keys = keys
    end,
  },
}
