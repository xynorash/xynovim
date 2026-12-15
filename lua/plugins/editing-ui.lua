-- Editing and UI details from the field test: diagnostic virtual text, the
-- snippet source, Cargo.toml schema, which-key group names.
return {
  -- Virtual text: the first line plus [source] (config.ux.diagnostic_text);
  -- bacon-ls sends the whole rendered clippy message (about 14 lines).
  {
    "neovim/nvim-lspconfig",
    opts = {
      diagnostics = {
        -- LazyVim's default is false: rust-analyzer's instant tier only showed
        -- after <Esc>
        update_in_insert = true,
        virtual_text = {
          -- the source is part of the format ("if_many" put it in front)
          source = false,
          -- a glyph per severity (shape, not only colour), config/ui.lua
          prefix = function(d, i, total)
            return require("config.ui").prefix(d, i, total)
          end,
          format = function(d)
            return require("config.ux").diagnostic_text(d)
          end,
        },
      },
      servers = {
        taplo = {
          -- Cargo.toml itself is a root (a lone crate without .git used to
          -- give no root: "this document has been excluded").
          root_markers = { ".taplo.toml", "taplo.toml", "Cargo.toml", ".git" },
          -- not for Cargo.lock (also filetype toml): taplo answered "this document
          -- has been excluded" there
          root_dir = function(bufnr, on_dir)
            if vim.fs.basename(vim.api.nvim_buf_get_name(bufnr)) == "Cargo.lock" then
              return
            end
            local root = vim.fs.root(bufnr, { ".taplo.toml", "taplo.toml", "Cargo.toml", ".git" })
            if root then
              on_dir(root)
            end
          end,
          settings = {
            evenBetterToml = {
              schema = {
                -- taplo 0.10.0 cannot parse the current SchemaStore catalog,
                -- and its default catalog URL is a 404. The "failed to fetch
                -- catalog" line in lsp.log stays: taplo fetches at initialize,
                -- before it reads these settings (init_options did not
                -- reach it). The one schema that matters is associated by
                -- hand: key completion, hover and `edtion = ...` errors.
                associations = {
                  ["^(.*/)?Cargo\\.toml$"] = "https://json.schemastore.org/cargo.json",
                },
              },
            },
          },
        },
      },
    },
  },

  -- Snippets: never after `.` (friendly-snippets' `if` outranked
  -- rust-analyzer's `.if` postfix and expanded to `ok.if condition {`) and
  -- never inside strings or comments.
  {
    "saghen/blink.cmp",
    -- a timer of blink's own must not close the menu on the item you just chose (config/blink_events.lua)
    init = function()
      vim.api.nvim_create_autocmd("User", {
        pattern = "LazyLoad",
        callback = function(ev)
          if ev.data == "blink.cmp" then
            require("config.blink_events").install()
            return true
          end
        end,
      })
    end,
    opts = {
      -- <CR> takes a completion you chose, or one that starts with what you typed; see config.ux.enter_accepts
      keymap = {
        ["<CR>"] = {
          function(cmp)
            return require("config.ux").blink_enter(cmp)
          end,
          "fallback",
        },
      },
      sources = {
        providers = {
          snippets = {
            should_show_items = function(ctx)
              return require("config.ux").snippets_allowed(ctx)
            end,
          },
        },
      },
    },
  },

  {
    "folke/noice.nvim",
    opts = function(_, opts)
      -- noice renders hover and signature help itself, so winborder does not
      -- reach them; this preset gives those floats the rounded border too.
      opts.presets = opts.presets or {}
      opts.presets.lsp_doc_border = true

      -- The statusline "showcmd" component (pending keys) never cleared:
      -- noice drops an empty msg_showmode but only stores an empty
      -- msg_showcmd, and the status API reads the history, so the last
      -- pending key stayed in the statusline. Remove it like showmode does.
      local Msg = require("noice.ui.msg")
      if not Msg.xynovim_showcmd then
        Msg.xynovim_showcmd = true
        local on_showcmd = Msg.on_showcmd
        Msg.on_showcmd = function(event, content)
          on_showcmd(event, content)
          if vim.tbl_isempty(content) then
            require("noice.message.manager").remove(Msg.get(event))
          end
        end
      end

      -- Without a UI, Neovim sets its hit-return flag on any message that reaches
      -- the end of the screen line and never clears it. Once noice turns
      -- ext_messages on, the next message then waits for a key that nobody can
      -- press: a headless nvim hung in print(). :redraw clears the flag. It has
      -- to run right before the attach, which noice does from a scheduled
      -- callback, after other messages may have arrived. With a UI the prompt
      -- clears the flag itself, so nothing is done there.
      local Ui = require("noice.ui")
      if not Ui.xynovim_hit_return then
        Ui.xynovim_hit_return = true
        local enable = Ui.enable
        Ui.enable = function(...)
          if #vim.api.nvim_list_uis() == 0 then
            vim.cmd("redraw")
          end
          return enable(...)
        end
      end
    end,
  },

  -- Dashboard: the stock layout (6 header lines, a blank line between the entries) needs 2n + 11
  -- rows for n entries (41 for today's 15; 39 for 14 was measured, the footer is the last line to disappear;
  -- 36 for the stock 10 entries); at 80x24 the last entries and the footer were cut off. On a
  -- shorter window the entries sit on consecutive lines (n + 12 rows with the header: 26), and
  -- below that the header goes, so every entry and its key stay on screen down to about 18 rows.
  {
    "folke/snacks.nvim",
    opts = function(_, opts)
      local function entries()
        return #((opts.dashboard.preset or {}).keys or {})
      end
      local function tall()
        return vim.o.lines >= 2 * entries() + 11
      end
      opts.dashboard = opts.dashboard or {}
      opts.dashboard.sections = {
        {
          section = "header",
          enabled = function()
            return vim.o.lines >= entries() + 12
          end,
        },
        { section = "keys", gap = 1, padding = 1, enabled = tall },
        {
          section = "keys",
          gap = 0,
          padding = 1,
          enabled = function()
            return not tall()
          end,
        },
        { section = "startup", icon = require("config.ui").ascii_active() and "" or "⚡ " },
      }
      -- Pickers: below 120 columns snacks uses its `vertical` layout, which asks for
      -- min_height = 30 and puts the preview in the lower 40%; at 80x24 the preview's
      -- last line overdrew the border row. A short window gets the preview-less
      -- `select` layout instead (snacks' `<A-p>` toggles the preview).
      opts.picker = opts.picker or {}
      -- Without a .gitignore (no git, or a fresh crate) the file picker listed all of
      -- target/ (313 of 318 items); anchored, so src/target/ stays.
      opts.picker.sources = vim.tbl_deep_extend("force", opts.picker.sources or {}, {
        files = { exclude = { "/target" } },
        grep = { exclude = { "/target" } },
      })
      opts.picker.layout = vim.tbl_deep_extend("force", opts.picker.layout or {}, {
        preset = function()
          if vim.o.columns >= 120 then
            return "default"
          end
          return vim.o.lines < 30 and "select" or "vertical"
        end,
      })
    end,
  },

  -- Document outline (<leader>cs / <leader>ss): rust-analyzer reports `impl Trait for X` as
  -- SymbolKind Object, which LazyVim's default kind filter drops, so the methods of every
  -- impl showed up at the top level without their owner.
  {
    "LazyVim/LazyVim",
    opts = function(_, opts)
      opts.kind_filter = opts.kind_filter or {}
      opts.kind_filter.rust = {
        "Class",
        "Constructor",
        "Enum",
        "Field",
        "Function",
        "Interface",
        "Method",
        "Module",
        "Namespace",
        "Object",
        "Package",
        "Property",
        "Struct",
        "Trait",
      }
    end,
  },

  -- Problems panel: one line per problem. A bacon-ls item carries the whole rendered rustc text (about 14
  -- lines) and Trouble drew all of them for every entry; the full text is in the float (<leader>cd) and in the
  -- preview of the location.
  {
    "folke/trouble.nvim",
    opts = function(_, opts)
      opts.formatters = opts.formatters or {}
      opts.formatters.xyno_message = function(ctx)
        local head = vim.split(ctx.item.message or "", "\n", { plain = true, trimempty = true })[1] or ""
        return { text = head }
      end
      opts.modes = opts.modes or {}
      opts.modes.diagnostics = vim.tbl_deep_extend("force", opts.modes.diagnostics or {}, {
        format = "{severity_icon} {xyno_message} {item.source} {code} {pos}",
      })
    end,
  },

  -- <leader>9 is the 99 agent (ninety-nine.lua); it had no group name.
  -- LazyVim's extras declare empty-rhs `keys` stubs for the group prefixes (neotest
  -- <leader>t, claudecode <leader>a, kulala <leader>R). lazy.nvim turns each into a real
  -- no-op mapping that shadowed which-key's trigger: typed fast (`Space t` in one send-keys)
  -- no popup appeared (deleting the mapping brought it back). The stubs are switched off
  -- here, the groups are named through which-key's spec below.
  -- LazyVim's LSP keymaps bind <leader>cR to Snacks' rename (an fs rename that overwrote an
  -- existing destination) and re-apply it on every (dynamic) capability registration; the same
  -- key here replaces it (keys merge by lhs). keymaps.lua sets it on rust-analyzer attach too.
  {
    "neovim/nvim-lspconfig",
    opts = {
      servers = {
        ["*"] = {
          keys = {
            {
              "<leader>cR",
              function()
                require("config.rust_assist").rename_file()
              end,
              desc = "Rename File",
              mode = { "n" },
              has = { "workspace/didRenameFiles", "workspace/willRenameFiles" },
            },
            -- gr: in a Rust buffer "find usages" is the grouped view (nothing dropped, imports and tests
            -- labelled and counted); elsewhere LazyVim's references picker, as before.
            {
              "gr",
              function()
                require("config.rust_assist").references()
              end,
              desc = "References",
              nowait = true,
              mode = { "n" },
            },
            -- <leader>ca: in a Rust buffer the code actions come with a diff preview (xyno-rust.nvim,
            -- :RustActions); everywhere else LazyVim's vim.lsp.buf.code_action. Same description, so
            -- which-key and the existing mapping tests see no change.
            {
              "<leader>ca",
              function()
                if vim.bo.filetype == "rust" and vim.fn.exists(":RustActions") == 2 then
                  vim.cmd("RustActions")
                else
                  vim.lsp.buf.code_action()
                end
              end,
              desc = "Code Action",
              mode = { "n", "x" },
              has = "codeAction",
            },
          },
        },
      },
    },
  },
  { "nvim-neotest/neotest", keys = { { "<leader>t", false } } },
  { "coder/claudecode.nvim", keys = { { "<leader>a", false, mode = { "n", "v" } } } },
  { "mistweaverco/kulala.nvim", keys = { { "<leader>R", false } } },
  {
    "folke/which-key.nvim",
    opts = {
      spec = {
        { "<leader>9", group = "99 (agent)" },
        { "<leader>t", group = "test" },
        { "<leader>a", group = "ai", mode = { "n", "v" } },
        { "<leader>R", group = "rest" },
        { "<leader>r", group = "rust", mode = { "n", "x" } },
      },
    },
  },
  {
    -- :checkhealth render-markdown warned "latex parser: not installed" and "none installed: utftex,
    -- latex2text" for a feature that cannot render here. Switched on only when a converter exists
    -- (install utftex or latex2text, plus `:TSInstall latex`, to get formulas drawn).
    "MeanderingProgrammer/render-markdown.nvim",
    opts = function(_, opts)
      local have = vim.fn.executable("utftex") == 1 or vim.fn.executable("latex2text") == 1
      opts.latex = vim.tbl_deep_extend("force", opts.latex or {}, { enabled = have })
    end,
  },
}
