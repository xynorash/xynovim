-- UI conveniences: right-click menu for Rust buffers, Neovide, and an opt-in
-- colourblind-safe diagnostic palette.
local M = {}

--- Press <leader><suffix> as if typed, so menu entries reuse the real keymaps
--- (keymaps.lua) instead of duplicating their logic.
function M.leader(suffix)
  vim.api.nvim_feedkeys(vim.keycode("<leader>") .. suffix, "mt", false)
end

-- Diagnostic virtual text --------------------------------------------------

--- First line of a message.
local function head(message)
  return vim.split(message or "", "\n", { plain = true, trimempty = true })[1] or ""
end

--- What identifies a problem across the two tiers: the rustc error code
--- (rust-analyzer sets `code`, clippy's rendered message has `error[E0308]:`),
--- else the first line without its `error: ` prefix, case and end punctuation.
--- rust-analyzer names a lint-level problem by its lint (`code = "unsafe_op_in_unsafe_fn"`)
--- where clippy's rendering carries the error code (`warning[E0133]: ...`) and words it
--- differently, so the two never matched; known pairs.
local LINT_CODES = { unsafe_op_in_unsafe_fn = "E0133" }

-- The naming lints. rust-analyzer words them "Function `BadName` should have snake_case name, e.g.
-- `bad_name`" with `code = "non_snake_case"`; rustc/clippy (bacon-ls, no `code`) "function `BadName`
-- should have a snake case name". Same lint and identifier on one line: one problem (field test: both
-- were shown). rustc's phrase picks the lint.
local NAMING_LINTS = { non_camel_case_types = true, non_snake_case = true, non_upper_case_globals = true }
local NAMING_PHRASES = {
  ["upper camel case"] = "non_camel_case_types",
  ["snake case"] = "non_snake_case",
  ["upper case"] = "non_upper_case_globals",
}

--- "<lint>:<identifier>" for a naming-lint diagnostic of either tier, else nil.
local function naming_key(d)
  local first = head(d.message)
  local ident = first:match("`([^`]+)`")
  if not ident then
    return nil
  end
  if type(d.code) == "string" and NAMING_LINTS[d.code] then
    return d.code .. ":" .. ident
  end
  local phrase = first:match("should have an? (.-) name")
  local lint = phrase and NAMING_PHRASES[phrase]
  return lint and (lint .. ":" .. ident) or nil
end

local function same_key(d)
  local code = type(d.code) == "string" and (d.code:match("^E%d+$") or LINT_CODES[d.code])
    or head(d.message):match("^%a+%[(E%d+)%]")
  return code or naming_key(d) or (head(d.message):gsub("^%a+: ", ""):gsub("[%s%p]+$", ""):lower())
end

--- virtual_text.format: only the first line (clippy sends the whole rendered
--- cargo message, ~14 lines, on one nowrap line) followed by [source]. A
--- problem both tiers report on the same line (E0308 from rust-analyzer and
--- from clippy) is shown once: the diagnostic with a `code` (rust-analyzer's,
--- the more specific text), else the one from the earlier namespace.
function M.base_text(d)
  if d.bufnr and vim.api.nvim_buf_is_valid(d.bufnr) then
    local key = same_key(d)
    for _, o in ipairs(vim.diagnostic.get(d.bufnr, { lnum = d.lnum })) do
      if o.namespace ~= d.namespace and same_key(o) == key then
        local o_coded, d_coded = o.code ~= nil, d.code ~= nil
        if o_coded ~= d_coded then
          if o_coded then
            return nil
          end
        elseif o.namespace < d.namespace then
          return nil
        end
      end
    end
  end
  local text = head(d.message)
  return d.source and (text .. " [" .. d.source .. "]") or text
end

--- virtual_text.format: base_text, then the cursor-line-first policy, the severity filter and the width of
--- the line (config/ui.lua); a message that does not fit beside a long cursor line is drawn under it instead.
function M.diagnostic_text(d)
  local text = M.base_text(d)
  if text == nil then
    return nil
  end
  return require("config.ui").shape_text(d, text)
end

-- Completion -----------------------------------------------------------------

--- blink.cmp snippets provider guard: false after a `.` (method position),
--- inside strings and comments and in expression positions (call arguments,
--- struct literals, macro token trees: Enter on `bench` expanded `#[bench] fn`
--- inside `call(a, b`).
--- Whether the innermost bracket still open between the start of the (error) node and the
--- cursor is a `(` or `[`.
function M.unclosed_paren(node, ctx)
  local srow, scol = node:start()
  if srow ~= ctx.cursor[1] - 1 then
    return false
  end
  local stack = {}
  for ch in ctx.line:sub(scol + 1, ctx.cursor[2]):gmatch("[%(%)%[%]{}]") do
    if ch == "(" or ch == "[" or ch == "{" then
      stack[#stack + 1] = ch
    else
      stack[#stack] = nil
    end
  end
  return stack[#stack] == "(" or stack[#stack] == "["
end

local EXPRESSION_NODES = { arguments = true, field_initializer_list = true, token_tree = true }

function M.snippets_allowed(ctx)
  local before = ctx.line:sub(1, ctx.cursor[2])
  if before:match("[^%.]%.[%w_]*$") then
    return false
  end
  -- get_node reads the last parsed tree: right after typing `//` or a quote it was still the old one (no
  -- comment, no string there) and the guard let a snippet through. Parse the cursor line first.
  pcall(function()
    vim.treesitter.get_parser(ctx.bufnr):parse({ ctx.cursor[1] - 1, ctx.cursor[1] })
  end)
  local ok, node = pcall(vim.treesitter.get_node, {
    bufnr = ctx.bufnr,
    pos = { ctx.cursor[1] - 1, math.max(ctx.cursor[2] - 1, 0) },
  })
  while ok and node do
    local t = node:type()
    local _, _, erow, ecol = node:range()
    -- a literal ends at its closing quote: the cursor behind it is outside
    local behind = t:find("literal$") and erow == ctx.cursor[1] - 1 and ecol <= ctx.cursor[2]
    if (t:find("string") or t:find("comment")) and not behind then
      return false
    end
    if t == "block" then
      break -- statement position (a closure body inside call arguments)
    end
    if EXPRESSION_NODES[t] then
      return false
    end
    if t == "ERROR" and M.unclosed_paren(node, ctx) then
      return false -- `call(a, be` while typing: the parser has no `arguments` node yet
    end
    node = node:parent()
  end
  return true
end

--- Whether the cursor of a completion context is inside a string or a comment.
function M.in_literal(ctx)
  pcall(function()
    vim.treesitter.get_parser(ctx.bufnr):parse({ ctx.cursor[1] - 1, ctx.cursor[1] })
  end)
  local ok, node = pcall(vim.treesitter.get_node, {
    bufnr = ctx.bufnr,
    pos = { ctx.cursor[1] - 1, math.max(ctx.cursor[2] - 1, 0) },
  })
  while ok and node do
    local t = node:type()
    local _, _, erow, ecol = node:range()
    local behind = t:find("literal$") and erow == ctx.cursor[1] - 1 and ecol <= ctx.cursor[2]
    if (t:find("string") or t:find("comment")) and not behind then
      return true
    end
    node = node:parent()
  end
  return false
end

--- Whether <CR> takes the highlighted completion item. An item you moved to yourself: always. An item the menu
--- only preselected: not inside a string or comment (prose: Enter means a new line), and only if what you typed
--- is how it starts; a fuzzy match (`abt` for `alphabet`) is not something Enter may put into the buffer.
--- With nothing typed (right after `.` or `::`) the preselected item is taken as before.
---@param explicit boolean you selected the item
---@param item { label: string, filterText?: string }
---@param keyword string what has been typed of the word
---@param literal boolean the cursor is in a string or comment
function M.enter_accepts(explicit, item, keyword, literal)
  if explicit then
    return true
  end
  if literal then
    return false
  end
  keyword = keyword:lower()
  for _, text in pairs({ item.filterText, item.label }) do
    if text:lower():sub(1, #keyword) == keyword then
      return true
    end
  end
  return false
end

--- blink.cmp's <CR>: accept or fall through to the newline.
function M.blink_enter(cmp)
  if not cmp.is_menu_visible() then
    return
  end
  local list = require("blink.cmp.completion.list")
  local item = list.get_selected_item()
  if not item then
    return
  end
  local context = require("blink.cmp.completion.trigger.context")
  local cursor = vim.api.nvim_win_get_cursor(0)
  local literal = M.in_literal({ bufnr = vim.api.nvim_get_current_buf(), cursor = cursor })
  if M.enter_accepts(list.is_explicitly_selected, item, context.get_keyword(), literal) then
    return cmp.accept()
  end
end

-- Right-click menu --------------------------------------------------------

-- { menu path, <leader> suffix | Lua expression }
local RUST_MENU = {
  { "Rust.Rename", "lua vim.lsp.buf.rename()" },
  { "Rust.Find\\ Usages", "lua require('config.rust_assist').references()" },
  { "Rust.Refactor.Actions\\ \\.\\.\\.", "ra" },
  { "Rust.Refactor.Extract\\ Variable", "rv" },
  { "Rust.Refactor.Extract\\ Function", "rf" },
  { "Rust.Refactor.Extract\\ Constant", "rc" },
  { "Rust.Refactor.Extract\\ Module", "rM" },
  { "Rust.Refactor.Inline", "ri" },
  { "Rust.Expand\\ Macro", "rm" },
  { "Rust.Run\\ Target\\ \\.\\.\\.", "rX" },
}

local function rust_menu()
  vim.cmd("silent! aunmenu PopUp.Rust")
  if vim.bo.filetype ~= "rust" then
    return
  end
  for _, item in ipairs(RUST_MENU) do
    local rhs = item[2]:find("^lua ") and item[2] or ("lua require('config.ux').leader('" .. item[2] .. "')")
    vim.cmd(("anoremenu PopUp.%s <Cmd>%s<CR>"):format(item[1], rhs))
  end
end

-- Colourblind-safe diagnostics ---------------------------------------------

-- Okabe-Ito: distinguishable under deuteranopia, protanopia and tritanopia.
local OKABE_ITO = {
  Error = "#E06A0E", -- vermillion, lifted from Okabe-Ito #D55E00 (4.26:1 on the theme background) to 4.5:1 and more
  Warn = "#F0E442", -- yellow
  Info = "#56B4E9", -- sky blue
  Hint = "#009E73", -- bluish green
  Ok = "#0072B2", -- blue
}

local enabled = false

local function apply_palette()
  for kind, color in pairs(OKABE_ITO) do
    -- fg for text/sign/float groups, sp for underlines; virtual text/lines
    -- lose their theme-tinted bg (it was derived from the old colour).
    for _, prefix in ipairs({
      "Diagnostic",
      "DiagnosticSign",
      "DiagnosticFloating",
      "DiagnosticVirtualText",
      "DiagnosticVirtualLines",
    }) do
      local name = prefix .. kind
      local hl = vim.api.nvim_get_hl(0, { name = name, link = false })
      hl.fg = tonumber(color:sub(2), 16)
      if prefix:find("Virtual") then
        hl.bg = nil
      end
      vim.api.nvim_set_hl(0, name, hl)
    end
    local ul = vim.api.nvim_get_hl(0, { name = "DiagnosticUnderline" .. kind, link = false })
    ul.sp = tonumber(color:sub(2), 16)
    vim.api.nvim_set_hl(0, "DiagnosticUnderline" .. kind, ul)
  end
end

function M.colorblind(on)
  if on == nil then
    on = not enabled
  end
  enabled = on
  if on then
    apply_palette()
  elseif vim.g.colors_name then
    -- Re-run the colorscheme to drop the overrides; its ColorScheme event
    -- re-applies transparency etc.
    pcall(vim.cmd.colorscheme, vim.g.colors_name)
  end
  return enabled
end

function M.colorblind_enabled()
  return enabled
end

function M.setup()
  local group = vim.api.nvim_create_augroup("xynovim_ux", { clear = true })
  vim.api.nvim_create_autocmd("MenuPopup", { group = group, callback = rust_menu })

  -- Virtual text is rendered per namespace, when that namespace changes; the
  -- duplicate check in diagnostic_text needs the other tier's diagnostics, so
  -- when one arrives (or goes) later, render the buffer's namespaces again.
  local redraw = {}
  vim.api.nvim_create_autocmd("DiagnosticChanged", {
    group = group,
    callback = function(args)
      local buf = args.buf
      if redraw[buf] then
        return
      end
      redraw[buf] = true
      -- a short delay while typing (ui-community.md item 11): the instant tier keeps arriving
      -- (update_in_insert), the virtual text is redrawn once it settles
      local delay = vim.fn.mode():find("^[iR]") and 80 or 0
      local function show()
        redraw[buf] = nil
        if vim.api.nvim_buf_is_valid(buf) then
          vim.diagnostic.show(nil, buf)
        end
      end
      if delay > 0 then
        vim.defer_fn(show, delay)
      else
        vim.schedule(show)
      end
    end,
  })

  -- Re-apply after every colorscheme load (a theme switch may
  -- `highlight clear` first).
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = group,
    callback = function()
      if enabled then
        apply_palette()
      end
    end,
  })
  vim.api.nvim_create_user_command("ColorblindDiagnostics", function()
    vim.notify("colourblind diagnostics " .. (M.colorblind() and "on" or "off"))
  end, { desc = "Toggle the Okabe-Ito diagnostic palette" })

  require("config.ui").setup()

  -- Opt in permanently with `vim.g.xynovim_colorblind = true` (set before
  -- this runs, e.g. at the top of options.lua).
  if vim.g.xynovim_colorblind then
    enabled = true
  end

  -- Neovide: no animations (same choice as the Snacks scroll/animate settings
  -- and the cursor), and a translucent background like transparency.lua.
  if vim.g.neovide then
    vim.g.neovide_position_animation_length = 0
    vim.g.neovide_scroll_animation_length = 0
    vim.g.neovide_cursor_animation_length = 0
    vim.g.neovide_cursor_trail_size = 0
    vim.g.neovide_cursor_animate_in_insert_mode = false
    vim.g.neovide_cursor_animate_command_line = false
    vim.g.neovide_opacity = 0.9
  end
end

return M
