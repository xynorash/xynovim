-- The file tree in a narrow editor (config/narrow.lua): a width that follows the editor's, and the tree closes
-- once a file is picked there. (Its icons, error colour and root label: ui-icons.lua, config/ui_chrome.lua.)
return {
  "nvim-neo-tree/neo-tree.nvim",
  opts = function(_, opts)
    local narrow = require("config.narrow")
    opts.window = opts.window or {}
    opts.window.width = function()
      return narrow.tree_width()
    end
    opts.event_handlers = opts.event_handlers or {}
    table.insert(opts.event_handlers, { event = "file_opened", handler = narrow.tree_file_opened })
    narrow.follow_tree()
  end,
}
