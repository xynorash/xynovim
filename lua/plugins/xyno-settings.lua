-- The dashboard entry of :XynoSettings (lua/config/settings.lua), after Config. In a file that sorts after
-- ui-icons.lua and xyno-new.lua so their entries are already there.
return {
  {
    "folke/snacks.nvim",
    opts = function(_, opts)
      opts.dashboard = opts.dashboard or {}
      opts.dashboard.preset = opts.dashboard.preset or {}
      -- opts functions run again when the icon set changes (config/ui_chrome.lua) over the same list:
      -- build a new one and never add a second entry
      local keys = vim.tbl_filter(function(k)
        return k.action ~= ":XynoSettings"
      end, opts.dashboard.preset.keys or {})
      -- right after "Config" (the New Rust / egui entries stay next to Quit)
      local at = #keys + 1
      for i, k in ipairs(keys) do
        if k.key == "c" then
          at = i + 1
          break
        elseif k.key == "q" then
          at = i
        end
      end
      table.insert(keys, at, {
        icon = require("config.ui").ascii_active() and "> " or " ",
        key = "o",
        desc = "Settings",
        action = ":XynoSettings",
      })
      opts.dashboard.preset.keys = keys
    end,
  },
}
