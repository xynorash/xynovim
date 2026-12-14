-- Keymaps are automatically loaded on the VeryLazy event
-- Default keymaps that are always set: https://github.com/LazyVim/LazyVim/blob/main/lua/lazyvim/config/keymaps.lua
-- Add any additional keymaps here

-- `u` / <C-r> after a multi-file LSP edit (rename...) go through all the files it changed
require("config.rename_undo").setup()

-- agent sessions: :AgentSessions, :AgentNew, :AgentReview, :AgentSend (<leader>a...)
require("config.agent_sessions").setup()

-- Global <leader>r<key> stubs: the r* maps below are buffer-local (rust-analyzer attached), so
-- in Cargo.toml / Lua / markdown buffers (and for a key nothing binds) Vim parsed <Space>rv as
-- `l` + `rv`, replaced a character and auto-save wrote it. A real buffer-local map wins. These
-- are per-key stubs, not one `<leader>r` leaf blocking in getcharstr(): such a leaf made which-key
-- skip its popup when `Space r` was typed at normal speed. which_key_ignore keeps them out of it.
local function not_bound(key)
  return function()
    local what = vim.bo.filetype == "rust" and " is not bound" or ": Rust maps work in Rust buffers only"
    vim.notify("<leader>r" .. key .. what, vim.log.levels.INFO)
  end
end
for _, key in
  ipairs(
    vim.split("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!@#$%^&*()-_=+[]{};:'\",.<>/?|~`", "")
  )
do
  vim.keymap.set({ "n", "x" }, "<leader>r" .. key, not_bound(key), { desc = "which_key_ignore" })
end

-- One stub is visible to which-key on purpose. With only hidden maps under <leader>r it had nothing to show for
-- `Space r`, gave the keys back after 'timeoutlen', and Vim read `l` + `r<key>` again: a key typed after a pause
-- replaced a character and auto-save wrote it (reproduced: `hello` became `hvllo`). With one entry to show,
-- which-key keeps the popup open and takes the next key itself.
vim.keymap.set({ "n", "x" }, "<leader>r?", not_bound("?"), { desc = "Rust maps work in Rust buffers" })

-- "run current", one key that repeats: the current file's cargo target; in the run terminal, Cargo.toml or any
-- other buffer the last run again. Global for that reason (xyno-rust.nvim; an older pin has no such command).
if vim.fn.exists(":RustRunCurrent") == 2 then
  vim.keymap.set("n", "<leader>r.", "<cmd>RustRunCurrent<cr>", { desc = "Run current target (elsewhere: repeat)" })
end

-- rust-analyzer commands that rustaceanvim exposes but nothing bound.
-- Buffer-local, set on rust-analyzer attach (scheduled so we also win over
-- the lang.rust extra's own on_attach maps). <leader>r is free: the
-- editor.refactoring extra is not enabled.
-- lang.rust's on_attach rebinds <leader>cR to RustLsp codeAction, LazyVim's LSP keys bind it to
-- Snacks' rename (an fs rename that overwrote an existing destination). Ours asks first; it is set
-- again when another client (bacon-ls) attaches later, because LazyVim's keys follow every attach.
local function set_rename(buf)
  vim.keymap.set("n", "<leader>cR", function()
    require("config.rust_assist").rename_file()
  end, { buffer = buf, desc = "Rename File" })
end

vim.api.nvim_create_autocmd("LspAttach", {
  group = vim.api.nvim_create_augroup("xynovim_rust_keymaps", { clear = true }),
  callback = function(ev)
    local client = vim.lsp.get_client_by_id(ev.data.client_id)
    if
      client
      and client.name ~= "rust-analyzer"
      and #vim.lsp.get_clients({ bufnr = ev.buf, name = "rust-analyzer" }) > 0
    then
      vim.schedule(function()
        if vim.api.nvim_buf_is_valid(ev.buf) then
          set_rename(ev.buf)
        end
      end)
    end
    if not (client and client.name == "rust-analyzer") then
      return
    end
    vim.schedule(function()
      if not vim.api.nvim_buf_is_valid(ev.buf) then
        return
      end
      local function map(mode, lhs, rhs, desc)
        vim.keymap.set(mode, lhs, rhs, { buffer = ev.buf, desc = desc })
      end
      local function rust(cmd)
        return function()
          vim.cmd.RustLsp(cmd)
        end
      end
      -- Apply a rust-analyzer assist by title (first match), no menu.
      local function assist(pattern)
        return function()
          vim.lsp.buf.code_action({
            apply = true,
            filter = function(a)
              return a.title:find(pattern) ~= nil
            end,
          })
        end
      end

      -- Refactor
      map({ "n", "x" }, "<leader>ra", "<cmd>RustRefactor<cr>", "Refactor menu (diff preview)")
      map({ "n", "x" }, "<leader>rv", assist("^Extract into variable"), "Extract variable")
      map({ "n", "x" }, "<leader>rf", assist("^Extract into function"), "Extract function")
      map({ "n", "x" }, "<leader>rc", assist("^Extract into constant"), "Extract constant")
      -- rust-analyzer offers Extract Module only for a selection, so visual only.
      map("x", "<leader>rM", assist("^Extract [Mm]odule"), "Extract module (visual)")
      -- Without a mapping `<leader>r` + `M` is cursor-right plus `r M`: it
      -- replaced the character under the cursor and auto-save wrote it.
      map("n", "<leader>rM", function()
        vim.notify("Extract module: select code first (visual mode)", vim.log.levels.INFO)
      end, "Extract module (visual only)")
      -- "Inline macro" (cursor on println!) expanded silently: not matched.
      -- "Inline into all callers" (cursor on the fn declaration) deletes the definition and
      -- rewrote every call site silently (`helper(1) as usize` became `1 + 1 as usize`: rust-analyzer
      -- does not parenthesise), so that variant asks first.
      map({ "n", "x" }, "<leader>ri", function()
        vim.lsp.buf.code_action({
          apply = true,
          filter = function(a)
            if a.title:find("^Inline [^m]") == nil then
              return false
            end
            if a.title:find("all callers", 1, true) then
              return vim.fn.confirm(a.title .. "? The definition is deleted.", "&Yes\n&No", 2) == 1
            end
            return true
          end,
        })
      end, "Inline")
      -- Own prompt (rustaceanvim's reads the query before Snacks answers).
      map("n", "<leader>rs", function()
        require("config.rust_assist").ssr()
      end, "Structural search & replace")
      map("x", "<leader>rs", function()
        require("config.rust_assist").ssr(true)
      end, "Structural search & replace (selection)")
      map("n", "<leader>rj", rust("joinLines"), "Join lines (semantic)")
      map("x", "<leader>rj", ":RustLsp joinLines<CR>", "Join lines (semantic)")
      -- own request: :RustLsp moveItem expanded `$name` in the moved item as snippet variables
      map("n", "<A-j>", function()
        require("config.rust_assist").move_item("Down")
      end, "Move item down")
      map("n", "<A-k>", function()
        require("config.rust_assist").move_item("Up")
      end, "Move item up")

      -- Inspect
      map("n", "<leader>rm", function()
        require("config.rust_assist").expand_macro()
      end, "Expand macro (recursive)")
      map("n", "<leader>rh", function()
        vim.cmd.RustLsp({ "view", "hir" })
      end, "View HIR")
      map("n", "<leader>rH", function()
        vim.cmd.RustLsp({ "view", "mir" })
      end, "View MIR")
      map("n", "<leader>rS", function()
        require("config.rust_assist").syntax_tree()
      end, "Syntax tree")
      map("n", "<leader>rp", rust("parentModule"), "Parent module")
      map("n", "<leader>rt", rust("relatedTests"), "Related tests")
      map("n", "<leader>rC", rust("openCargo"), "Open Cargo.toml")
      map("n", "<leader>rd", function()
        require("config.rust_assist").open_docs()
      end, "Open docs (local rustup, else docs.rs)")
      map("n", "<leader>rE", function()
        require("config.rust_assist").open_docs()
      end, "Open docs (same as rd)")
      map("x", "<leader>rk", function()
        vim.cmd.RustLsp({ "hover", "range" })
      end, "Hover range (type of selection)")
      map("n", "<leader>rk", function()
        vim.notify("Hover range: select code first (visual mode)", vim.log.levels.INFO)
      end, "Hover range (visual only)")

      -- Explain the E-code of any diagnostic on the line (rustc --explain)
      map("n", "<leader>re", function()
        require("config.rust_assist").explain_error()
      end, "Explain error code")

      -- Symbols: workspace only vs. including dependencies
      map("n", "<leader>rw", function()
        require("config.rust_assist").workspace_symbol()
      end, "Workspace symbol")
      map("n", "<leader>rW", function()
        require("config.rust_assist").workspace_symbol(true)
      end, "Workspace symbol (+ dependencies, all kinds)")

      -- the doc-tests in a terminal (nextest cannot run them; <leader>tt / tT run them after the other tests)
      map("n", "<leader>tD", function()
        require("xyno_rust.rust_tasks").doctests()
      end, "Doctests (cargo test --doc)")

      -- usages in tests are always found; this hides them from the grouped view (still counted)
      map("n", "<leader>rT", function()
        require("config.rust_assist").toggle_test_usages()
      end, "Toggle tests in find usages")

      map("n", "<leader>ru", function()
        require("xyno_rust.rust_nav").goto_super()
      end, "Go to super method (trait item)")
      map("n", "<leader>rl", function()
        require("xyno_rust.rust_nav").local_usages()
      end, "Usages in file (R/W)")

      -- newer xyno-rust.nvim commands (rename preview, grouped usages, profile view, tokio-console);
      -- a pinned older plugin lacks them, so each key is set only when its command exists
      for _, k in ipairs({
        { "<leader>rn", "RustRename", "Rename with a diff preview (tick each edit)" },
        { "<leader>rU", "RustUsages", "Usages in the workspace, grouped (code / imports / tests / docs)" },
        { "<leader>rY", "RustProfile", "Profile view (hot functions, call tree, flame, heat)" },
        { "<leader>ry", "RustProfile record", "Profile: record a target with perf" },
        { "<leader>rA", "TokioConsole", "Async: tokio-console check / launch" },
      }) do
        -- (RustRenameUndo came with :RustProfile record: an older plugin has no subcommands)
        local cmd = k[2]:match("^%S+")
        if vim.fn.exists(":" .. cmd) == 2 and (cmd == k[2] or vim.fn.exists(":RustRenameUndo") == 2) then
          map("n", k[1], "<cmd>" .. k[2] .. "<cr>", k[3])
        end
      end

      map("n", "<leader>rF", "<cmd>RustContext<cr>", "Cargo features / target (both diagnostic tiers)")
      map("n", "<leader>rX", "<cmd>RustTargets<cr>", "Cargo targets: run / test / bench")
      -- run configurations saved per project (args, env, profiler): xyno-rust.nvim, :RustRun
      map("n", "<leader>rb", "<cmd>RustRun<cr>", "Run configurations (args, env, profiler)")
      map("n", "<leader>rB", "<cmd>RustRunLast<cr>", "Run the last configuration again")
      map("n", "<leader>rQ", "<cmd>RustFixAll<cr>", "Quick-fix all (preferred fixes, one undo step)")

      map("n", "<leader>rZ", "<cmd>RustTools<cr>", "Cargo tools (deny, audit, bloat, timings, ...)")
      map("n", "<leader>rN", "<cmd>RustRoutes<cr>", "HTTP routes (axum / actix / rocket)")

      -- Server
      map("n", "<leader>rR", rust("reloadWorkspace"), "Reload workspace")
      map("n", "<leader>rP", function()
        require("config.rust_assist").rebuild_proc_macros()
      end, "Rebuild proc macros")
      map("n", "<leader>dr", function()
        require("config.rust_assist").debuggables()
      end, "Rust Debuggables")

      -- (code actions: <leader>ca)
      set_rename(ev.buf)

      -- (the "rust" group name of <leader>r comes from which-key's global spec in plugins/editing-ui.lua;
      -- a second, buffer-local copy made :checkhealth which-key report the key as a duplicate)
    end)
  end,
})

-- Safety net: built-in undotree (0.12) and the git-ref based local history.
vim.keymap.set("n", "<leader>uu", function()
  vim.cmd.packadd("nvim.undotree")
  require("undotree").open()
end, { desc = "Undotree" })

-- Organize imports after :w for Rust files, opt-in (vim.g.xynovim_organize_on_save = true); see
-- config/rust_assist.lua. The check is inside the callback, so the option can change at any time.
vim.api.nvim_create_autocmd("BufWritePost", {
  group = vim.api.nvim_create_augroup("xynovim_organize_on_save", { clear = true }),
  pattern = "*.rs",
  callback = function(ev)
    require("config.rust_assist").organize_on_save(ev.buf)
  end,
})

-- Okabe-Ito diagnostic colours (off by default; also :ColorblindDiagnostics).
Snacks.toggle({
  name = "Colourblind diagnostics",
  get = function()
    return require("config.ux").colorblind_enabled()
  end,
  set = function(state)
    require("config.ux").colorblind(state)
  end,
}):map("<leader>uB")

-- Line numbers (lua/config/line_numbers.lua): LazyVim's <leader>ul toggled them and <leader>uL toggled
-- 'relativenumber'; ul is now off / back on, uL cycles the modes.
Snacks.toggle({
  name = "Line Numbers",
  get = function()
    return require("config.line_numbers").mode() ~= "off"
  end,
  set = function(state)
    local ln = require("config.line_numbers")
    if state ~= (ln.mode() ~= "off") then
      ln.toggle()
    end
  end,
}):map("<leader>ul")
vim.keymap.set("n", "<leader>uL", function()
  local mode = require("config.line_numbers").cycle()
  vim.notify("Line numbers: " .. mode)
end, { desc = "Line Numbers: cycle mode" })
-- LazyVim registered "Toggle Relative Number" with which-key for the same key: replace that label
Snacks.util.on_module("which-key", function()
  require("which-key").add({
    { "<leader>uL", desc = "Line Numbers: cycle mode", icon = { icon = "󰉻 ", color = "blue" } },
  })
end)

-- Neovim 0.13 multicursors (Q, <C-LeftMouse>) are cleared with <C-L> by default, and LazyVim maps <C-L> to the
-- window on the right: give <Esc> (LazyVim's "escape and clear hlsearch") that job in normal mode. Not from
-- insert mode: the <Esc> that ends an insert must keep the cursors.
if vim.fn.has("nvim-0.13") == 1 then
  vim.keymap.set({ "i", "n", "s" }, "<esc>", function()
    if vim.fn.mode() == "n" then
      vim.api.nvim_buf_clear_namespace(0, vim.api.nvim_create_namespace("nvim.multicursor"), 0, -1)
    end
    vim.cmd("noh")
    LazyVim.cmp.actions.snippet_stop()
    return "<esc>"
  end, { expr = true, desc = "Escape, clear hlsearch and multicursors" })
end

-- memory and disassembly of the program being debugged (config/dap_memory.lua, config/dap_disasm.lua; also
-- <leader>dm / <leader>dA).
vim.api.nvim_create_user_command("Memory", function(opts)
  require("lazy").load({ plugins = { "nvim-dap" } })
  if opts.args == "" then
    require("config.dap_memory").open_at_cursor()
  else
    require("config.dap_memory").open(opts.args)
  end
end, { nargs = "?", desc = "Memory view: an address or an expression of the current frame" })
vim.api.nvim_create_user_command("Disassembly", function()
  require("lazy").load({ plugins = { "nvim-dap" } })
  require("config.dap_disasm").open()
end, { desc = "Disassembly of the current frame" })

-- every tokio task with its await chain, from the debugger (config/dap_async.lua; also <leader>dT).
vim.api.nvim_create_user_command("AsyncTasks", function()
  require("config.dap_async").open()
end, { desc = "Async tasks of the program being debugged, with await chains" })

-- every option of xynovim in one screen, kept across restarts (config/settings.lua; also on the dashboard)
vim.keymap.set("n", "<leader>uo", function()
  require("config.settings").open()
end, { desc = "xynovim Settings" })
