-- Rust server readiness (rust-analyzer indexing / ready, bacon-ls clippy
-- running / stale) in the lualine x section; see xyno_rust.lsp_status (xyno-rust.nvim). The hint kinds,
-- the 99 sandbox, the disk guard and local history are appended after the stock lualine_x items
-- (config/ui.lua).
return {
  "nvim-lualine/lualine.nvim",
  opts = function(_, opts)
    local ui = require("config.ui")
    -- narrow windows: components drop by priority (config/ui.lua PRIORITY); the file name, the
    -- server state and the mode never do
    ui.lualine(opts)
    -- a line that does not fit is rebuilt with less in it; the file name is never cut
    require("config.statusline_fit").install()
    if ui.ascii_active() then
      opts.options = opts.options or {}
      opts.options.section_separators = ""
      opts.options.component_separators = "|"
      opts.options.icons_enabled = false -- the branch glyph and the file-type icon (found on a real capture)
    else
      -- lualine's own defaults, said again so that `:XynoIcons nerd` undoes the ascii separators
      opts.options = opts.options or {}
      opts.options.icons_enabled = true
      opts.options.section_separators = { left = "\xee\x82\xb0", right = "\xee\x82\xb2" } -- U+E0B0, U+E0B2
      opts.options.component_separators = { left = "\xee\x82\xb1", right = "\xee\x82\xb3" } -- U+E0B1, U+E0B3
    end
    local status = require("xyno_rust.lsp_status")
    require("config.workspace_trust").patch_status() -- RESTRICTED marker (wraps the pinned plugin's component first)
    table.insert(opts.sections.lualine_x, 1, {
      status.component,
      cond = function()
        return status.component() ~= ""
      end,
    })
    -- an agent session of this Neovim that works or waits for your answer (<leader>aS: the panel).
    -- Nothing is loaded for it, and no on_click: lualine's click registry calls a deprecated function.
    local function agent()
      local sessions = package.loaded["xynovim.sessions"]
      return sessions and sessions.statusline() or ""
    end
    table.insert(opts.sections.lualine_x, {
      agent,
      cond = function()
        return agent() ~= ""
      end,
      color = function()
        return agent():find("need") and "XynoStatusWarn" or nil
      end,
    })
    -- Inlay-hint kinds, sandbox state of the 99 agent (on / checking / OFF / refused), auto-save
    -- guard and local-history failures. Each shows only when it has something to say and the
    -- window is wide enough; none loads its plugin (config/ui.lua).
    for _, c in ipairs(ui.lualine_x_components()) do
      table.insert(opts.sections.lualine_x, c)
    end
    -- the stored Cargo features / target, only while they differ from the defaults
    local context = require("config.rust_context_guard")
    table.insert(opts.sections.lualine_x, {
      context.status,
      cond = function()
        return ui.width() >= ui.PRIORITY.root and context.status() ~= ""
      end,
      color = "XynoStatusWarn",
    })
  end,
}
