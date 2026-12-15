-- Island Dark: maps the resolved JetBrains scheme (island/palette.lua, generated
-- by tools/icls2nvim.py from my own export, which is not distributed) onto Neovim highlight groups.
-- Only palette colours are used; where the scheme has no entry for something,
-- the closest scheme colour is taken (noted inline).
local M = {}

local P = require("island.palette")
local A, C, D = P.attrs, P.colors, P.derived

--- palette attribute -> nvim_set_hl spec (fg, bg, bold, italic, effect), with overrides
local function at(key, extra)
  local a = A[key] or {}
  local t = { fg = a.fg, bg = a.bg, bold = a.bold, italic = a.italic }
  if a.effect == "underline" then
    t.underline, t.sp = true, a.effect_color
  elseif a.effect == "undercurl" then
    t.undercurl, t.sp = true, a.effect_color
  elseif a.effect == "underdotted" then
    t.underdotted, t.sp = true, a.effect_color
  elseif a.effect == "strikethrough" then
    t.strikethrough = true
  end
  return vim.tbl_extend("force", t, extra or {})
end

-- WCAG 2.x contrast helpers, used to lift the few scheme colours that fall
-- short of the legibility targets (see README, Theme: "Legibility lifts").
local function lum(hex)
  local ch = {}
  for i = 1, 3 do
    local c = tonumber(hex:sub(2 * i, 2 * i + 1), 16) / 255
    ch[i] = c <= 0.03928 and c / 12.92 or ((c + 0.055) / 1.055) ^ 2.4
  end
  return 0.2126 * ch[1] + 0.7152 * ch[2] + 0.0722 * ch[3]
end

local function ratio(a, b)
  local x, y = lum(a), lum(b)
  if x < y then
    x, y = y, x
  end
  return (x + 0.05) / (y + 0.05)
end

--- `fg` mixed towards white in 1% steps until it reaches `target`:1 on `on`
--- (unchanged when it already does; keeps the hue as far as possible)
local function lift(fg, on, target)
  local f = {}
  for i = 1, 3 do
    f[i] = tonumber(fg:sub(2 * i, 2 * i + 1), 16)
  end
  local function mix(t)
    return string.format(
      "#%02x%02x%02x",
      f[1] + (255 - f[1]) * t / 100 + 0.5,
      f[2] + (255 - f[2]) * t / 100 + 0.5,
      f[3] + (255 - f[3]) * t / 100 + 0.5
    )
  end
  local out = mix(0)
  if ratio(out, on) >= target then
    return out
  end
  if lum(out) >= lum(on) then
    -- text lighter than its surface: the ratio only grows with t, so the first t that reaches the target
    -- is found by bisection (7 steps instead of up to 100; startup runs ~30 of these)
    local lo, hi = 0, 100
    while hi - lo > 1 do
      local mid = math.floor((lo + hi) / 2)
      if ratio(mix(mid), on) >= target then
        hi = mid
      else
        lo = mid
      end
    end
    return mix(hi)
  end
  for t = 1, 100 do
    out = mix(t)
    if ratio(out, on) >= target then
      break
    end
  end
  return out
end

M.ratio, M.lift = ratio, lift

local function fgof(key)
  return (A[key] or {}).fg
end

--- Groups whose text the high-contrast variant lifts to 7:1 (see M.setup).
M.HIGH_CONTRAST_GROUPS = {
  "Comment",
  "@comment",
  "@comment.documentation",
  "LineNr",
  "LineNrAbove",
  "LineNrBelow",
  "XynoLineNrAbs",
  "XynoLineNrRel",
  "XynoLineNrCurrent",
  "NonText",
  "Whitespace",
  "SpecialKey",
  "Conceal",
  "SignColumn",
  "FoldColumn",
  "LspInlayHint",
  "LspCodeLens",
  "DiagnosticHint",
  "DiagnosticVirtualTextHint",
  "DiagnosticFloatingHint",
  "DiagnosticSignHint",
  "DiagnosticUnnecessary",
  "FloatFooter",
  "StatusLineNC",
  "TabLine",
  "WinBarNC",
  "XynoPopupFooter",
  "XynoPopupMuted",
  "XynoHistoryAge",
  "XynoHistoryHint",
  "XynoMacrosDim",
  "XynoRenderedGutter",
  "XynoStatusMuted",
  "XynoStatusBusy",
  "SnacksDashboardDir",
  "ComplHint",
  "ComplHintMore",
  "PmenuExtra",
  "PmenuKind",
  "Directory",
  "CursorLineNr",
}

--- Group names that are lines, frames or fills rather than text: lifted to 4.5:1 (WCAG non-text is 3:1)
--- instead of 7:1.
local DECORATIVE = { "Border", "Separator", "Split", "Indent", "Backdrop", "Guide", "Progress" }

--- Text groups that plugins derive themselves after every ColorScheme (bufferline tints its diagnostic
--- counts and tab labels from Normal: its error count measured 2.55:1) are floored at 4.5:1 against their
--- own background. Runs once after the ColorScheme event, for both variants, before the high-contrast pass.
function M.late()
  local L = require("island.light")
  local function hx(n)
    return n and string.format("#%06x", n) or nil
  end
  local nbg = hx(vim.api.nvim_get_hl(0, { name = "Normal", link = false }).bg)
    or (vim.g.colors_name == "island-light" and "#ffffff" or "#1e1f22")
  local n = 0
  -- a tab group without its own background is drawn on whatever the tabline is: TabLineFill / TabLine
  local function bg_of(name)
    return hx(vim.api.nvim_get_hl(0, { name = name, link = false }).bg)
  end
  local fallbacks = {}
  for _, c in ipairs({ bg_of("TabLineFill"), bg_of("TabLine"), nbg }) do
    fallbacks[#fallbacks + 1] = c
  end
  for name in pairs(vim.api.nvim_get_hl(0, {})) do
    if name:find("^BufferLine") and not name:find("Separator") and not name:find("Indicator") then
      local h = vim.api.nvim_get_hl(0, { name = name, link = false })
      if h.fg then
        local backs = h.bg and { hx(h.bg) } or fallbacks
        local fg, changed = hx(h.fg), false
        for _ = 1, 2 do
          for _, on in ipairs(backs) do
            local r = L.ratio(fg, on)
            if r > 1.3 and r < 4.5 then
              local dark_on = L.ratio(on, "#000000") < L.ratio(on, "#ffffff")
              fg = dark_on and L.lighten_to(fg, on, 4.5) or L.darken_to(fg, on, 4.5)
              changed = true
            end
          end
        end
        if changed then
          h.fg = tonumber(fg:sub(2), 16)
          h.default = nil
          vim.api.nvim_set_hl(0, name, h)
          n = n + 1
        end
      end
    end
  end
  return n + M.apply_high_contrast()
end

--- High-contrast variant: every highlight group with a foreground reaches 7:1 (AAA) against its own
--- background, or the editor background when it has none; frames and separators 4.5:1. Hue is kept
--- (OKLab lightness moves only). Groups that are invisible on purpose (foreground equal to the
--- background, below 1.2:1: EndOfBuffer, the built-in Nvim* markers) are left alone. Runs inside
--- `setup()` and once more after the ColorScheme event, so groups plugins define later are lifted too.
function M.apply_high_contrast()
  if vim.g.xynovim_contrast ~= "high" then
    return 0
  end
  local L = require("island.light")
  local function hx(n)
    return n and string.format("#%06x", n) or nil
  end
  local normal = vim.api.nvim_get_hl(0, { name = "Normal", link = false })
  local nbg = hx(normal.bg)
  nbg = nbg or (vim.g.colors_name == "island-light" and "#ffffff" or "#1e1f22")
  local changed = 0
  for name in pairs(vim.api.nvim_get_hl(0, {})) do
    local h = vim.api.nvim_get_hl(0, { name = name, link = false })
    if h.fg and not h.reverse then
      local on = hx(h.bg) or nbg
      local fg = hx(h.fg)
      local r = L.ratio(fg, on)
      local target = 7.0
      for _, w in ipairs(DECORATIVE) do
        if name:find(w, 1, true) then
          target = 4.5
          break
        end
      end
      if r >= 1.2 and r < target then
        local dark_on = L.ratio(on, "#000000") < L.ratio(on, "#ffffff")
        h.fg = tonumber((dark_on and L.lighten_to(fg, on, target) or L.darken_to(fg, on, target)):sub(2), 16)
        if h.bg and L.ratio(hx(h.fg), on) < target then
          -- text already as dark (or light) as it can get on a coloured pill: move the pill instead
          local fg_dark = L.ratio(hx(h.fg), "#000000") < L.ratio(hx(h.fg), "#ffffff")
          local moved = fg_dark and L.lighten_to(on, hx(h.fg), target) or L.darken_to(on, hx(h.fg), target)
          h.bg = tonumber(moved:sub(2), 16)
        end
        h.default = nil -- bufferline & co. define their groups `default`: a default set would be ignored
        vim.api.nvim_set_hl(0, name, h)
        changed = changed + 1
      end
    end
  end
  return changed
end

function M.setup()
  local set = function(name, spec)
    vim.api.nvim_set_hl(0, name, spec)
  end
  local link = function(name, to)
    vim.api.nvim_set_hl(0, name, { link = to })
  end

  -- Roles -----------------------------------------------------------------
  local bg, fg = A.TEXT.bg, A.TEXT.fg
  local float_bg = C.LOOKUP_COLOR -- popup/lookup background
  local line_bg = C.CARET_ROW_COLOR
  -- the scheme's caret row (#26282e) is only 1.12:1 on the background; its own
  -- darkest blue annotation colour (#242d42) reads as a band (1.20:1)
  local cl_bg = C.VCS_ANNOTATIONS_COLOR_4
  local sel_bg = D.SELECTION_BACKGROUND
  local border = D.BORDER
  local muted = C.WHITESPACES -- 6f737a, the scheme's "disabled" grey
  local dim = C.LINE_NUMBERS_COLOR
  local num = C.WHITESPACES -- line numbers: scheme #4b5059 is 2.0:1; its "whitespace" grey is 3.5:1
  local sub = fgof("BREADCRUMBS_DEFAULT") -- secondary text
  local bright = fgof("BREADCRUMBS_CURRENT")
  -- comments (#7a7e85, 4.0:1) and doc comments (#5f826b, 3.8:1) lifted to 4.5:1
  local comment_fg = lift(fgof("DEFAULT_LINE_COMMENT"), bg, 4.5)
  local doc_fg = lift(fgof("DEFAULT_DOC_COMMENT"), bg, 4.5)
  local guide, guide_sel = C.INDENT_GUIDE, C.SELECTED_INDENT_GUIDE
  local red, yellow = fgof("CONSOLE_ERROR_OUTPUT"), fgof("LOG_INFO_OUTPUT")
  local blue = fgof("DEFAULT_FUNCTION_DECLARATION")
  local green = fgof("DEFAULT_STRING")
  local orange = fgof("DEFAULT_KEYWORD")
  local purple = fgof("DEFAULT_CONSTANT")
  local cyan = fgof("DEFAULT_NUMBER")
  local gold = fgof("org.rust.MACRO")
  local err_c, warn_c = A.ERRORS_ATTRIBUTES.effect_color, A.WARNING_ATTRIBUTES.effect_color
  local err_stripe, warn_stripe = A.ERRORS_ATTRIBUTES.stripe, A.WARNING_ATTRIBUTES.stripe
  local info_c = blue
  local hint_c = C.ANNOTATIONS_COLOR
  -- "modified" uses the scheme's file-status blue (6.0:1); MODIFIED_LINES_COLOR
  -- #375fad is 2.2-2.7:1 as a sign / lualine count
  local add, chg, del = C.ADDED_LINES_COLOR, C.FILESTATUS_MODIFIED, C.DELETED_LINES_COLOR
  local st_add, st_mod, st_del = C.FILESTATUS_ADDED, C.FILESTATUS_MODIFIED, C.FILESTATUS_UNKNOWN
  local st_ign, st_conf, st_merge =
    C.FILESTATUS_IDEA_FILESTATUS_IGNORED, C.FILESTATUS_MERGED_WITH_CONFLICTS, C.FILESTATUS_MERGED

  -- Editor UI -------------------------------------------------------------
  local ui = {
    Normal = { fg = fg, bg = bg },
    NormalNC = { fg = fg, bg = bg },
    NormalFloat = { fg = fg, bg = float_bg },
    FloatBorder = { fg = border, bg = float_bg },
    FloatTitle = { fg = bright, bg = float_bg, bold = true },
    FloatFooter = { fg = sub, bg = float_bg },
    Cursor = { fg = bg, bg = C.CARET_COLOR },
    lCursor = { link = "Cursor" },
    CursorIM = { link = "Cursor" },
    TermCursor = { link = "Cursor" },
    CursorLine = { bg = cl_bg },
    CursorColumn = { bg = line_bg },
    ColorColumn = { bg = line_bg },
    CursorLineNr = { fg = C.LINE_NUMBER_ON_CARET_ROW_COLOR, bg = cl_bg },
    CursorLineSign = { bg = cl_bg },
    CursorLineFold = { bg = cl_bg },
    LineNr = { fg = num },
    LineNrAbove = { fg = num },
    LineNrBelow = { fg = num },
    SignColumn = { fg = dim, bg = bg },
    FoldColumn = { fg = dim, bg = bg },
    Folded = at("FOLDED_TEXT_ATTRIBUTES"),
    EndOfBuffer = { fg = bg },
    NonText = { fg = dim },
    Whitespace = { fg = dim },
    SpecialKey = { fg = dim },
    Conceal = { fg = muted },
    Visual = { bg = sel_bg },
    VisualNOS = { bg = sel_bg },
    Search = { bg = A.TEXT_SEARCH_RESULT_ATTRIBUTES.bg },
    CurSearch = { bg = A.TEXT_SEARCH_RESULT_ATTRIBUTES.effect_color, fg = bright, bold = true },
    IncSearch = { bg = A.TEXT_SEARCH_RESULT_ATTRIBUTES.effect_color, fg = bright, bold = true },
    Substitute = at("WRITE_SEARCH_RESULT_ATTRIBUTES"),
    MatchParen = at("MATCHED_BRACE_ATTRIBUTES"),
    Pmenu = { fg = fg, bg = float_bg },
    PmenuSel = { fg = bright, bg = sel_bg },
    PmenuKind = { fg = sub, bg = float_bg },
    PmenuKindSel = { fg = bright, bg = sel_bg },
    PmenuExtra = { fg = sub, bg = float_bg },
    PmenuExtraSel = { fg = sub, bg = sel_bg },
    PmenuMatch = { fg = blue, bg = float_bg, bold = true },
    PmenuMatchSel = { fg = blue, bg = sel_bg, bold = true },
    PmenuSbar = { bg = C.RIGHT_MARGIN_COLOR },
    PmenuThumb = { bg = guide_sel },
    PmenuBorder = { fg = border, bg = float_bg },
    WildMenu = { fg = bright, bg = sel_bg },
    ComplHint = { fg = muted },
    ComplHintMore = { fg = muted },
    StatusLine = { fg = fg, bg = C.DIFF_SEPARATORS_BACKGROUND },
    StatusLineNC = { fg = sub, bg = C.DIFF_SEPARATORS_BACKGROUND },
    StatusLineTerm = { link = "StatusLine" },
    StatusLineTermNC = { link = "StatusLineNC" },
    WinSeparator = { fg = C.RIGHT_MARGIN_COLOR },
    VertSplit = { link = "WinSeparator" },
    WinBar = { fg = sub, bg = bg },
    -- (the scheme's inactive-breadcrumb grey #6f737a is 3.5:1; winbars show file names and panel titles)
    WinBarNC = { fg = lift(A.BREADCRUMBS_INACTIVE.fg, bg, 4.5), bg = bg },
    TabLine = { fg = sub, bg = C.DIFF_SEPARATORS_BACKGROUND },
    TabLineSel = { fg = bright, bg = bg, bold = true },
    TabLineFill = { bg = C.DIFF_SEPARATORS_BACKGROUND },
    Title = { fg = bright, bold = true },
    Directory = { fg = blue },
    Question = { fg = green },
    MoreMsg = { fg = green },
    ModeMsg = { fg = fg, bold = true },
    MsgArea = { fg = fg },
    MsgSeparator = { fg = border, bg = C.DIFF_SEPARATORS_BACKGROUND },
    ErrorMsg = { fg = red },
    WarningMsg = { fg = yellow },
    QuickFixLine = { bg = sel_bg, bold = true },
    qfLineNr = { fg = dim },
    qfFileName = { fg = blue },
    Underlined = { fg = A.HYPERLINK_ATTRIBUTES.fg, underline = true },
    SpellBad = { undercurl = true, sp = A.TYPO.effect_color },
    SpellCap = { undercurl = true, sp = warn_c },
    SpellRare = { undercurl = true, sp = A.INFO_ATTRIBUTES.effect_color },
    SpellLocal = { undercurl = true, sp = A.INFO_ATTRIBUTES.effect_color },
    -- Diff mode (line backgrounds: scheme's own NEXT_EDIT / notification tints)
    DiffAdd = { bg = C["NEXT_EDIT.DIFF_AFTER_BACKGROUND"] },
    DiffChange = { bg = C.NOTIFICATION_BACKGROUND },
    DiffDelete = { fg = C.DELETED_LINES_COLOR, bg = C["NEXT_EDIT.REMOVAL_BACKGROUND"] },
    DiffText = { bg = D.SELECTION_STRONG },
    Added = { fg = st_add },
    Changed = { fg = st_mod },
    Removed = { fg = st_del },
    -- Diagnostics
    DiagnosticError = { fg = red },
    DiagnosticWarn = { fg = yellow },
    DiagnosticInfo = { fg = info_c },
    DiagnosticHint = { fg = hint_c },
    DiagnosticOk = { fg = green },
    DiagnosticUnnecessary = { fg = A.NOT_USED_ELEMENT_ATTRIBUTES.fg },
    DiagnosticDeprecated = at("DEPRECATED_ATTRIBUTES", { fg = muted }),
    DiagnosticUnderlineError = { undercurl = true, sp = err_c },
    -- Severity is not carried by colour alone (ui-community.md item 4): each severity has its own
    -- underline STYLE (error curly, warning dashed, info dotted, hint plain line). A terminal
    -- without that style falls back to a plain underline, the colour still differs.
    DiagnosticUnderlineWarn = { underdashed = true, sp = warn_c },
    DiagnosticUnderlineInfo = { underdotted = true, sp = A.INFO_ATTRIBUTES.effect_color },
    DiagnosticUnderlineHint = { underline = true, sp = hint_c },
    DiagnosticUnderlineOk = { undercurl = true, sp = green },
    DiagnosticVirtualTextError = { fg = lift(red, C.ERROR_HINT, 4.5), bg = C.ERROR_HINT },
    DiagnosticVirtualTextWarn = { fg = yellow },
    DiagnosticVirtualTextInfo = { fg = info_c },
    DiagnosticVirtualTextHint = { fg = hint_c },
    DiagnosticVirtualTextOk = { fg = green },
    DiagnosticSignError = { fg = red },
    DiagnosticSignWarn = { fg = yellow },
    DiagnosticSignInfo = { fg = info_c },
    DiagnosticSignHint = { fg = hint_c },
    DiagnosticSignOk = { fg = green },
    DiagnosticFloatingError = { fg = lift(red, float_bg, 4.5) },
    DiagnosticFloatingWarn = { fg = yellow },
    DiagnosticFloatingInfo = { fg = info_c },
    DiagnosticFloatingHint = { fg = hint_c },
    DiagnosticFloatingOk = { fg = green },
  }
  for name, spec in pairs(ui) do
    set(name, spec)
  end

  -- Classic syntax groups ---------------------------------------------------
  local syn = {
    Comment = at("DEFAULT_LINE_COMMENT", { fg = comment_fg }),
    SpecialComment = at("DEFAULT_DOC_COMMENT_TAG"),
    Constant = at("DEFAULT_CONSTANT"),
    String = at("DEFAULT_STRING"),
    Character = at("DEFAULT_STRING"),
    Number = at("DEFAULT_NUMBER"),
    Float = at("DEFAULT_NUMBER"),
    Boolean = at("DEFAULT_KEYWORD"),
    Identifier = { fg = fg },
    Function = at("DEFAULT_FUNCTION_DECLARATION"),
    Statement = at("DEFAULT_KEYWORD"),
    Conditional = at("DEFAULT_KEYWORD"),
    Repeat = at("DEFAULT_KEYWORD"),
    Label = at("DEFAULT_KEYWORD"),
    Operator = at("DEFAULT_OPERATION_SIGN"),
    Keyword = at("DEFAULT_KEYWORD"),
    Exception = at("DEFAULT_KEYWORD"),
    PreProc = at("DEFAULT_METADATA"),
    Include = at("DEFAULT_KEYWORD"),
    Define = at("DEFAULT_KEYWORD"),
    Macro = at("org.rust.MACRO"),
    PreCondit = at("DEFAULT_METADATA"),
    Type = at("org.rust.STRUCT"),
    StorageClass = at("DEFAULT_KEYWORD"),
    Structure = at("org.rust.STRUCT"),
    Typedef = at("org.rust.TYPE_ALIAS"),
    Special = at("DEFAULT_VALID_STRING_ESCAPE"),
    SpecialChar = at("DEFAULT_VALID_STRING_ESCAPE"),
    Tag = at("DEFAULT_TAG", { fg = fgof("HTML_TAG") }),
    Delimiter = at("DEFAULT_BRACKETS"),
    Debug = at("DEFAULT_KEYWORD"),
    Todo = at("TODO_DEFAULT_ATTRIBUTES"),
    Error = { fg = fgof("BAD_CHARACTER") },
    Ignore = { fg = muted },
    Bold = { bold = true },
    Italic = { italic = true },
    Underline = { underline = true },
    Strikethrough = { strikethrough = true },
    -- Treesitter
    ["@variable"] = { fg = fg },
    ["@variable.builtin"] = at("org.rust.SELF_PARAMETER"),
    ["@variable.parameter"] = { fg = fg },
    ["@variable.parameter.builtin"] = at("org.rust.SELF_PARAMETER"),
    ["@variable.member"] = at("DEFAULT_INSTANCE_FIELD"),
    ["@constant"] = at("DEFAULT_CONSTANT"),
    ["@constant.builtin"] = at("DEFAULT_KEYWORD"),
    ["@constant.macro"] = at("org.rust.MACRO"),
    ["@module"] = { fg = fg },
    ["@module.builtin"] = at("DEFAULT_KEYWORD"),
    ["@label"] = at("org.rust.TYPE_PARAMETER"),
    ["@string"] = at("DEFAULT_STRING"),
    ["@string.documentation"] = at("DEFAULT_DOC_COMMENT", { fg = doc_fg }),
    ["@string.regexp"] = at("JS.REGEXP"),
    ["@string.escape"] = at("DEFAULT_VALID_STRING_ESCAPE"),
    ["@string.special"] = at("DEFAULT_VALID_STRING_ESCAPE"),
    ["@string.special.symbol"] = at("DEFAULT_CONSTANT"),
    ["@string.special.url"] = at("HYPERLINK_ATTRIBUTES"),
    ["@string.special.path"] = at("DEFAULT_STRING"),
    ["@character"] = at("DEFAULT_STRING"),
    ["@character.special"] = at("DEFAULT_VALID_STRING_ESCAPE"),
    ["@boolean"] = at("DEFAULT_KEYWORD"),
    ["@number"] = at("DEFAULT_NUMBER"),
    ["@number.float"] = at("DEFAULT_NUMBER"),
    ["@type"] = at("org.rust.STRUCT"),
    ["@type.builtin"] = at("DEFAULT_KEYWORD"),
    ["@type.definition"] = at("org.rust.TYPE_ALIAS"),
    ["@attribute"] = at("DEFAULT_METADATA"),
    ["@attribute.builtin"] = at("DEFAULT_METADATA"),
    ["@property"] = at("DEFAULT_INSTANCE_FIELD"),
    ["@function"] = at("org.rust.FUNCTION"),
    ["@function.builtin"] = at("org.rust.FUNCTION"),
    ["@function.call"] = at("org.rust.FUNCTION_CALL"),
    ["@function.macro"] = at("org.rust.MACRO"),
    ["@function.method"] = at("org.rust.METHOD"),
    ["@function.method.call"] = at("org.rust.METHOD_CALL"),
    ["@constructor"] = at("org.rust.STRUCT"),
    ["@operator"] = at("DEFAULT_OPERATION_SIGN"),
    ["@keyword"] = at("DEFAULT_KEYWORD"),
    ["@keyword.coroutine"] = at("DEFAULT_KEYWORD"),
    ["@keyword.function"] = at("DEFAULT_KEYWORD"),
    ["@keyword.operator"] = at("DEFAULT_KEYWORD"),
    ["@keyword.import"] = at("DEFAULT_KEYWORD"),
    ["@keyword.type"] = at("DEFAULT_KEYWORD"),
    ["@keyword.modifier"] = at("DEFAULT_KEYWORD"),
    ["@keyword.repeat"] = at("DEFAULT_KEYWORD"),
    ["@keyword.return"] = at("DEFAULT_KEYWORD"),
    ["@keyword.debug"] = at("DEFAULT_KEYWORD"),
    ["@keyword.exception"] = at("DEFAULT_KEYWORD"),
    ["@keyword.conditional"] = at("DEFAULT_KEYWORD"),
    ["@keyword.conditional.ternary"] = at("DEFAULT_OPERATION_SIGN"),
    ["@keyword.directive"] = at("DEFAULT_METADATA"),
    ["@keyword.directive.define"] = at("DEFAULT_METADATA"),
    ["@punctuation.delimiter"] = at("DEFAULT_COMMA"),
    ["@punctuation.bracket"] = at("DEFAULT_BRACKETS"),
    ["@punctuation.special"] = at("org.rust.Q_OPERATOR"),
    ["@comment"] = at("DEFAULT_LINE_COMMENT", { fg = comment_fg }),
    ["@comment.documentation"] = at("DEFAULT_DOC_COMMENT", { fg = doc_fg }),
    ["@comment.error"] = { fg = red, bold = true },
    ["@comment.warning"] = { fg = yellow, bold = true },
    ["@comment.todo"] = at("TODO_DEFAULT_ATTRIBUTES"),
    ["@comment.note"] = { fg = info_c, bold = true },
    ["@markup.strong"] = { bold = true },
    ["@markup.italic"] = { italic = true },
    ["@markup.strikethrough"] = { strikethrough = true },
    ["@markup.underline"] = { underline = true },
    ["@markup.heading"] = { fg = orange, bold = true },
    ["@markup.heading.1"] = { fg = orange, bold = true },
    ["@markup.heading.2"] = { fg = gold, bold = true },
    ["@markup.heading.3"] = { fg = green, bold = true },
    ["@markup.heading.4"] = { fg = blue, bold = true },
    ["@markup.heading.5"] = { fg = purple, bold = true },
    ["@markup.heading.6"] = { fg = cyan, bold = true },
    ["@markup.quote"] = { fg = muted, italic = true },
    ["@markup.math"] = { fg = cyan },
    ["@markup.link"] = at("MARKDOWN_LINK_TEXT"),
    ["@markup.link.label"] = at("MARKDOWN_LINK_TEXT"),
    ["@markup.link.url"] = at("HYPERLINK_ATTRIBUTES"),
    ["@markup.raw"] = { fg = green, bg = C.DIFF_SEPARATORS_BACKGROUND },
    ["@markup.raw.block"] = { fg = fg },
    ["@markup.list"] = { fg = orange },
    ["@markup.list.checked"] = { fg = green },
    ["@markup.list.unchecked"] = { fg = muted },
    ["@diff.plus"] = { fg = st_add },
    ["@diff.minus"] = { fg = st_del },
    ["@diff.delta"] = { fg = st_mod },
    ["@tag"] = at("HTML_TAG_NAME"),
    ["@tag.builtin"] = at("HTML_TAG_NAME"),
    ["@tag.attribute"] = at("XML_ATTRIBUTE_NAME"),
    ["@tag.delimiter"] = at("HTML_TAG"),
    ["@error"] = { fg = fgof("BAD_CHARACTER") },
    -- Rust treesitter specifics
    ["@keyword.self.rust"] = at("org.rust.SELF_PARAMETER"),
    ["@variable.builtin.rust"] = at("org.rust.SELF_PARAMETER"),
    ["@punctuation.special.rust"] = at("org.rust.Q_OPERATOR"),
    -- Embedded code in docs / markdown
    ["@markup.raw.markdown_inline"] = { fg = fg, bg = A.DOC_CODE_INLINE.bg },
  }
  for name, spec in pairs(syn) do
    set(name, spec)
  end

  -- LSP semantic tokens (generic; rust-analyzer's legend is the Rust plugin's) ----
  local lsp = {
    ["@lsp.type.namespace"] = { fg = fg },
    ["@lsp.type.type"] = at("org.rust.STRUCT"),
    ["@lsp.type.class"] = at("org.rust.STRUCT"),
    ["@lsp.type.struct"] = at("org.rust.STRUCT"),
    ["@lsp.type.union"] = at("org.rust.UNION"),
    ["@lsp.type.enum"] = at("org.rust.ENUM"),
    ["@lsp.type.enumMember"] = at("org.rust.ENUM_VARIANT"),
    ["@lsp.type.interface"] = at("org.rust.STRUCT"), -- traits: the scheme has no TRAIT entry
    ["@lsp.type.typeAlias"] = at("org.rust.TYPE_ALIAS"),
    ["@lsp.type.typeParameter"] = at("org.rust.TYPE_PARAMETER"),
    ["@lsp.type.parameter"] = { fg = fg },
    ["@lsp.type.variable"] = { fg = fg },
    ["@lsp.type.property"] = at("DEFAULT_INSTANCE_FIELD"),
    ["@lsp.type.function"] = at("org.rust.FUNCTION"),
    ["@lsp.type.method"] = at("org.rust.METHOD"),
    ["@lsp.type.macro"] = at("org.rust.MACRO"),
    ["@lsp.type.decorator"] = at("DEFAULT_METADATA"),
    ["@lsp.type.keyword"] = at("DEFAULT_KEYWORD"),
    ["@lsp.type.comment"] = at("DEFAULT_LINE_COMMENT", { fg = comment_fg }),
    ["@lsp.type.string"] = at("DEFAULT_STRING"),
    ["@lsp.type.number"] = at("DEFAULT_NUMBER"),
    ["@lsp.type.operator"] = at("DEFAULT_OPERATION_SIGN"),
    ["@lsp.type.regexp"] = at("JS.REGEXP"),
    -- rust-analyzer token types
    ["@lsp.type.lifetime.rust"] = at("org.rust.TYPE_PARAMETER"), -- no LIFETIME entry: type parameter colour
    ["@lsp.type.label.rust"] = at("org.rust.TYPE_PARAMETER"),
    ["@lsp.type.builtinType.rust"] = at("DEFAULT_KEYWORD"),
    ["@lsp.type.selfKeyword.rust"] = at("org.rust.SELF_PARAMETER"),
    ["@lsp.type.selfTypeKeyword.rust"] = at("DEFAULT_KEYWORD"),
    ["@lsp.type.attributeBracket.rust"] = at("DEFAULT_METADATA"),
    ["@lsp.type.attribute.rust"] = at("DEFAULT_METADATA"),
    ["@lsp.type.derive.rust"] = at("DEFAULT_METADATA"),
    ["@lsp.type.deriveHelper.rust"] = at("DEFAULT_METADATA"),
    ["@lsp.type.static.rust"] = at("org.rust.STATIC"),
    ["@lsp.type.macroBang.rust"] = at("org.rust.MACRO"),
    ["@lsp.type.procMacro.rust"] = at("org.rust.MACRO"),
    ["@lsp.type.builtinAttribute.rust"] = at("DEFAULT_METADATA"),
    ["@lsp.type.toolModule.rust"] = at("DEFAULT_METADATA"),
    ["@lsp.type.negation.rust"] = at("DEFAULT_OPERATION_SIGN"),
    ["@lsp.type.bool.rust"] = at("DEFAULT_KEYWORD"),
    ["@lsp.type.boolean.rust"] = at("DEFAULT_KEYWORD"),
    ["@lsp.type.character.rust"] = at("DEFAULT_STRING"),
    ["@lsp.type.char.rust"] = at("DEFAULT_STRING"),
    ["@lsp.type.escapeSequence.rust"] = at("DEFAULT_VALID_STRING_ESCAPE"),
    ["@lsp.type.invalidEscapeSequence.rust"] = at("DEFAULT_INVALID_STRING_ESCAPE"),
    ["@lsp.type.formatSpecifier.rust"] = at("DEFAULT_VALID_STRING_ESCAPE"),
    ["@lsp.type.generic.rust"] = at("org.rust.TYPE_PARAMETER"),
    ["@lsp.type.const.rust"] = at("DEFAULT_CONSTANT"),
    ["@lsp.type.constParameter.rust"] = at("DEFAULT_CONSTANT"),
    ["@lsp.type.punctuation.rust"] = at("DEFAULT_COMMA"),
    ["@lsp.type.brace.rust"] = at("DEFAULT_BRACES"),
    ["@lsp.type.bracket.rust"] = at("DEFAULT_BRACKETS"),
    ["@lsp.type.parenthesis.rust"] = at("DEFAULT_PARENTHS"),
    ["@lsp.type.angle.rust"] = at("DEFAULT_OPERATION_SIGN"),
    ["@lsp.type.comma.rust"] = at("DEFAULT_COMMA"),
    ["@lsp.type.semicolon.rust"] = at("DEFAULT_SEMICOLON"),
    ["@lsp.type.colon.rust"] = at("DEFAULT_OPERATION_SIGN"),
    ["@lsp.type.dot.rust"] = at("DEFAULT_DOT"),
    ["@lsp.type.arithmetic.rust"] = at("DEFAULT_OPERATION_SIGN"),
    ["@lsp.type.bitwise.rust"] = at("DEFAULT_OPERATION_SIGN"),
    ["@lsp.type.comparison.rust"] = at("DEFAULT_OPERATION_SIGN"),
    ["@lsp.type.logical.rust"] = at("DEFAULT_OPERATION_SIGN"),
    ["@lsp.type.operator.rust"] = at("DEFAULT_OPERATION_SIGN"),
    ["@lsp.type.unresolvedReference.rust"] = at("Unresolved reference access"),
    -- modifiers (a modifier group only adds attributes on top of the token's colour)
    ["@lsp.mod.mutable.rust"] = { underline = true, sp = A["org.rust.MUT_BINDING"].effect_color },
    ["@lsp.mod.deprecated"] = at("DEPRECATED_ATTRIBUTES"),
    ["@lsp.mod.documentation.rust"] = at("DEFAULT_DOC_COMMENT", { fg = doc_fg }),
    ["@lsp.mod.static.rust"] = at("org.rust.STATIC"),
    ["@lsp.mod.intraDocLink.rust"] = { fg = C.DOC_COMMENT_LINK, underline = true },
    -- type + modifier combinations
    ["@lsp.typemod.function.declaration"] = at("org.rust.FUNCTION"),
    ["@lsp.typemod.function.static.rust"] = at("org.rust.ASSOC_FUNCTION"),
    ["@lsp.typemod.function.trait.rust"] = at("org.rust.ASSOC_TRAIT_FUNCTION"),
    ["@lsp.typemod.function.library.rust"] = at("org.rust.FUNCTION_CALL"),
    ["@lsp.typemod.method.declaration"] = at("org.rust.METHOD"),
    ["@lsp.typemod.method.trait.rust"] = at("org.rust.TRAIT_METHOD"),
    ["@lsp.typemod.method.static.rust"] = at("org.rust.ASSOC_FUNCTION"),
    ["@lsp.typemod.variable.static.rust"] = at("org.rust.STATIC"),
    ["@lsp.typemod.variable.constant.rust"] = at("DEFAULT_CONSTANT"),
    ["@lsp.typemod.variable.mutable.rust"] = { underline = true, sp = A["org.rust.MUT_BINDING"].effect_color },
    ["@lsp.typemod.parameter.mutable.rust"] = { underline = true, sp = A["org.rust.MUT_BINDING"].effect_color },
    ["@lsp.typemod.selfKeyword.mutable.rust"] = at("org.rust.MUT_SELF_PARAMETER"),
    ["@lsp.typemod.property.constant.rust"] = at("DEFAULT_STATIC_FIELD"),
    ["@lsp.typemod.property.static.rust"] = at("DEFAULT_STATIC_FIELD"),
    ["@lsp.typemod.macro.library.rust"] = at("org.rust.MACRO"),
    ["@lsp.typemod.macro.defaultLibrary.rust"] = at("org.rust.MACRO"),
    ["@lsp.typemod.builtinType.defaultLibrary.rust"] = at("DEFAULT_KEYWORD"),
    ["@lsp.typemod.enumMember.defaultLibrary.rust"] = at("org.rust.ENUM_VARIANT"),
    ["@lsp.typemod.keyword.controlFlow.rust"] = at("DEFAULT_KEYWORD"),
    ["@lsp.typemod.operator.controlFlow.rust"] = at("org.rust.Q_OPERATOR"), -- the `?` operator
    ["@lsp.typemod.keyword.unsafe.rust"] = at("DEFAULT_KEYWORD"),
    ["@lsp.typemod.comment.documentation.rust"] = at("DEFAULT_DOC_COMMENT", { fg = doc_fg }),
    ["@lsp.typemod.comment.injected.rust"] = at("DEFAULT_DOC_COMMENT", { fg = doc_fg }),
    ["@lsp.typemod.string.documentation.rust"] = at("DEFAULT_DOC_COMMENT", { fg = doc_fg }),
  }
  for name, spec in pairs(lsp) do
    set(name, spec)
  end
  -- unsafe: left to plugin/after/unsafe-highlight.lua (underline). The scheme's
  -- org.rust.UNSAFE_CODE background is a code-wide band and is not applied.
  set("RustUnsafeCode", at("org.rust.UNSAFE_CODE"))
  -- cfg-disabled code: rust-analyzer reports it as an "unnecessary" hint
  set("RustCfgDisabled", at("org.rust.CFG_DISABLED_CODE"))

  -- LSP / editor features ------------------------------------------------------
  local feat = {
    -- Inlay hints (ui-community.md item 3): the scheme's #868a91 on its #393b40 chip is 3.2:1. The chip
    -- is darkened to the statusline bar colour (#2b2d30, still a visible chip on #1e1f22) and the text is
    -- lifted to 6.0:1 on it (VS Code ships 5.3:1, tokyonight 2.5:1). On the old chip 6:1 needed #bcbfc3,
    -- the code text's own colour; here the hint stays visibly dimmer than code (code 8.9:1).
    LspInlayHint = {
      fg = lift(A.INLAY_DEFAULT.fg, C.DIFF_SEPARATORS_BACKGROUND, 6.0),
      bg = C.DIFF_SEPARATORS_BACKGROUND,
    },
    LspReferenceText = { bg = A.IDENTIFIER_UNDER_CARET_ATTRIBUTES.bg },
    LspReferenceRead = { bg = A.IDENTIFIER_UNDER_CARET_ATTRIBUTES.bg },
    LspReferenceWrite = { bg = A.WRITE_IDENTIFIER_UNDER_CARET_ATTRIBUTES.bg },
    LspReferenceTarget = { bg = A.IDENTIFIER_UNDER_CARET_ATTRIBUTES.bg },
    LspCodeLens = { fg = lift(A.INLAY_TEXT_WITHOUT_BACKGROUND.fg, bg, 4.5) }, -- scheme: 3.7:1
    LspCodeLensSeparator = { fg = C.RIGHT_MARGIN_COLOR },
    LspSignatureActiveParameter = at("INLINE_PARAMETER_HINT_HIGHLIGHTED", { bold = true }),
    LspInfoBorder = { link = "FloatBorder" },
    SnippetTabstop = { underline = true, sp = A.LIVE_TEMPLATE_INACTIVE_SEGMENT.effect_color },
    -- coverage signs: scheme stripe colours (the editor's coverage bands are too dim for a sign)
    CoverageCovered = { fg = add },
    CoveragePartial = { fg = warn_stripe },
    CoverageUncovered = { fg = err_stripe },
    CoverageSummaryBorder = { link = "FloatBorder" },
    CoverageSummaryNormal = { link = "NormalFloat" },
    CoverageSummaryHeader = { fg = bright, bold = true },
    CoverageSummaryPass = { fg = green },
    CoverageSummaryFail = { fg = red },
    -- breadcrumbs / navic
    NavicText = { fg = sub },
    NavicSeparator = { fg = A.BREADCRUMBS_INACTIVE.fg },
    -- treesitter-context
    TreesitterContext = { bg = line_bg },
    TreesitterContextLineNumber = { fg = C.LINE_NUMBER_ON_CARET_ROW_COLOR, bg = line_bg },
    TreesitterContextBottom = { underline = true, sp = C.RIGHT_MARGIN_COLOR },
    TreesitterContextLineNumberBottom = { underline = true, sp = C.RIGHT_MARGIN_COLOR },
    TreesitterContextSeparator = { fg = C.RIGHT_MARGIN_COLOR },
    -- flash
    FlashBackdrop = { fg = dim },
    FlashMatch = at("TEXT_SEARCH_RESULT_ATTRIBUTES", { fg = bright }),
    FlashCurrent = { bg = A.TEXT_SEARCH_RESULT_ATTRIBUTES.effect_color, fg = bright, bold = true },
    FlashLabel = { fg = bg, bg = orange, bold = true },
    FlashPrompt = { fg = fg, bg = float_bg },
    FlashPromptIcon = { fg = orange },
    FlashCursor = { link = "Cursor" },
  }
  for name, spec in pairs(feat) do
    set(name, spec)
  end

  -- Git signs, gitsigns, diffview ----------------------------------------------
  local git = {
    GitSignsAdd = { fg = add },
    GitSignsChange = { fg = chg },
    GitSignsDelete = { fg = del },
    GitSignsTopdelete = { fg = del },
    GitSignsChangedelete = { fg = chg },
    GitSignsUntracked = { fg = add },
    GitSignsStagedAdd = { fg = add, blend = 40 },
    GitSignsStagedChange = { fg = chg, blend = 40 },
    GitSignsStagedDelete = { fg = del, blend = 40 },
    GitSignsStagedTopdelete = { fg = del, blend = 40 },
    GitSignsStagedChangedelete = { fg = chg, blend = 40 },
    GitSignsStagedUntracked = { fg = add, blend = 40 },
    GitSignsCurrentLineBlame = { fg = muted, italic = true },
    GitSignsAddInline = { bg = C["NEXT_EDIT.DIFF_AFTER_BACKGROUND"] },
    GitSignsChangeInline = { bg = D.SELECTION_STRONG },
    GitSignsDeleteInline = { bg = C["NEXT_EDIT.REMOVAL_BACKGROUND"] },
    GitSignsAddPreview = { link = "DiffAdd" },
    GitSignsDeletePreview = { link = "DiffDelete" },
    GitSignsAddLnInline = { link = "GitSignsAddInline" },
    GitSignsChangeLnInline = { link = "GitSignsChangeInline" },
    GitSignsDeleteLnInline = { link = "GitSignsDeleteInline" },
    GitSignsDeleteVirtLn = { link = "DiffDelete" },
    GitSignsDeleteVirtLnInline = { link = "GitSignsDeleteInline" },
    GitSignsVirtLnum = { link = "DiffDelete" },
    DiffviewNormal = { link = "Normal" },
    DiffviewCursorLine = { link = "CursorLine" },
    DiffviewWinSeparator = { link = "WinSeparator" },
    DiffviewFilePanelTitle = { fg = blue, bold = true },
    DiffviewFilePanelCounter = { fg = purple, bold = true },
    DiffviewFilePanelFileName = { fg = fg },
    DiffviewFilePanelPath = { fg = muted },
    DiffviewFilePanelRootPath = { fg = blue, bold = true },
    DiffviewFilePanelSelected = { fg = bright, bold = true },
    DiffviewFilePanelInsertions = { fg = st_add },
    DiffviewFilePanelDeletions = { fg = st_del },
    DiffviewFilePanelConflicts = { fg = st_conf },
    DiffviewFolderName = { fg = blue },
    DiffviewFolderSign = { fg = blue },
    DiffviewDim1 = { fg = muted },
    DiffviewPrimary = { fg = blue },
    DiffviewSecondary = { fg = orange },
    DiffviewReference = { fg = purple },
    DiffviewStatusAdded = { fg = st_add },
    DiffviewStatusUntracked = { fg = st_add },
    DiffviewStatusModified = { fg = st_mod },
    DiffviewStatusRenamed = { fg = st_mod },
    DiffviewStatusCopied = { fg = st_add },
    DiffviewStatusTypeChange = { fg = st_mod },
    DiffviewStatusUnmerged = { fg = st_merge },
    DiffviewStatusUnknown = { fg = st_del },
    DiffviewStatusDeleted = { fg = st_del },
    DiffviewStatusBroken = { fg = st_del },
    DiffviewStatusIgnored = { fg = st_ign },
    DiffviewDiffAdd = { link = "DiffAdd" },
    DiffviewDiffDelete = { fg = muted },
    DiffviewDiffAddAsDelete = { link = "DiffDelete" },
    DiffviewDiffChange = { link = "DiffChange" },
    DiffviewDiffText = { link = "DiffText" },
    DiffviewDiffDeleteDim = { fg = guide },
  }
  for name, spec in pairs(git) do
    set(name, spec)
  end

  -- Completion: blink.cmp ---------------------------------------------------------
  local kinds = {
    Text = fg,
    Method = fgof("org.rust.METHOD"),
    Function = fgof("org.rust.FUNCTION"),
    Constructor = fgof("org.rust.STRUCT"),
    Field = fgof("DEFAULT_INSTANCE_FIELD"),
    Variable = fg,
    Class = fgof("org.rust.STRUCT"),
    Interface = fgof("org.rust.STRUCT"),
    Module = fg,
    Property = fgof("DEFAULT_INSTANCE_FIELD"),
    Unit = cyan,
    Value = cyan,
    Enum = fgof("org.rust.ENUM"),
    Keyword = orange,
    Snippet = gold,
    Color = fgof("CSS.COLOR"),
    File = muted,
    Reference = fgof("org.rust.SELF_PARAMETER"),
    Folder = blue,
    EnumMember = fgof("org.rust.ENUM_VARIANT"),
    Constant = purple,
    Struct = fgof("org.rust.STRUCT"),
    Event = gold,
    Operator = fgof("DEFAULT_OPERATION_SIGN"),
    TypeParameter = fgof("org.rust.TYPE_PARAMETER"),
    Copilot = green,
    Codeium = green,
    TabNine = green,
  }
  for name, color in pairs(kinds) do
    set("BlinkCmpKind" .. name, { fg = color })
  end
  local blink = {
    BlinkCmpMenu = { link = "Pmenu" },
    BlinkCmpMenuBorder = { fg = border, bg = float_bg },
    BlinkCmpMenuSelection = { bg = sel_bg },
    BlinkCmpScrollBarThumb = { bg = guide_sel },
    BlinkCmpScrollBarGutter = { bg = C.RIGHT_MARGIN_COLOR },
    BlinkCmpLabel = { fg = fg },
    BlinkCmpLabelDeprecated = { fg = muted, strikethrough = true },
    BlinkCmpLabelMatch = { fg = blue, bold = true },
    BlinkCmpLabelDetail = { fg = sub },
    BlinkCmpLabelDescription = { fg = sub },
    BlinkCmpKind = { fg = sub },
    BlinkCmpSource = { fg = sub },
    BlinkCmpGhostText = { fg = dim },
    BlinkCmpDoc = { fg = fg, bg = float_bg },
    BlinkCmpDocBorder = { fg = border, bg = float_bg },
    BlinkCmpDocSeparator = { fg = border, bg = float_bg },
    BlinkCmpDocCursorLine = { bg = sel_bg },
    BlinkCmpSignatureHelp = { fg = fg, bg = float_bg },
    BlinkCmpSignatureHelpBorder = { fg = border, bg = float_bg },
    BlinkCmpSignatureHelpActiveParameter = { fg = blue, bold = true },
  }
  for name, spec in pairs(blink) do
    set(name, spec)
  end

  -- Snacks ------------------------------------------------------------------------------
  local snacks = {
    SnacksNormal = { link = "NormalFloat" },
    SnacksNormalNC = { link = "NormalFloat" },
    SnacksWinBar = { link = "Title" },
    SnacksBackdrop = { bg = bg },
    SnacksIndent = { fg = guide, nocombine = true },
    SnacksIndentScope = { fg = guide_sel, nocombine = true },
    SnacksIndentChunk = { fg = guide_sel, nocombine = true },
    SnacksIndentBlank = { fg = guide, nocombine = true },
    SnacksScroll = { bg = C.RIGHT_MARGIN_COLOR },
    SnacksNotifierInfo = { fg = info_c, bg = float_bg },
    SnacksNotifierIconInfo = { fg = info_c },
    SnacksNotifierTitleInfo = { fg = info_c, bold = true },
    SnacksNotifierBorderInfo = { fg = info_c, bg = float_bg },
    SnacksNotifierFooterInfo = { fg = sub },
    SnacksNotifierWarn = { fg = yellow, bg = float_bg },
    SnacksNotifierIconWarn = { fg = yellow },
    SnacksNotifierTitleWarn = { fg = yellow, bold = true },
    SnacksNotifierBorderWarn = { fg = yellow, bg = float_bg },
    SnacksNotifierFooterWarn = { fg = sub },
    SnacksNotifierError = { fg = red, bg = float_bg },
    SnacksNotifierIconError = { fg = red },
    SnacksNotifierTitleError = { fg = red, bold = true },
    SnacksNotifierBorderError = { fg = red, bg = float_bg },
    SnacksNotifierFooterError = { fg = sub },
    SnacksNotifierDebug = { fg = muted, bg = float_bg },
    SnacksNotifierIconDebug = { fg = muted },
    SnacksNotifierTitleDebug = { fg = muted, bold = true },
    SnacksNotifierBorderDebug = { fg = muted, bg = float_bg },
    SnacksNotifierFooterDebug = { fg = sub },
    SnacksNotifierTrace = { fg = purple, bg = float_bg },
    SnacksNotifierIconTrace = { fg = purple },
    SnacksNotifierTitleTrace = { fg = purple, bold = true },
    SnacksNotifierBorderTrace = { fg = purple, bg = float_bg },
    SnacksNotifierFooterTrace = { fg = sub },
    SnacksNotifierHistory = { fg = fg, bg = float_bg },
    SnacksNotifierHistoryTitle = { fg = bright, bold = true },
    SnacksNotifierHistoryDateTime = { fg = muted },
    SnacksInputNormal = { fg = fg, bg = float_bg },
    SnacksInputBorder = { fg = blue, bg = float_bg },
    SnacksInputTitle = { fg = blue, bg = float_bg, bold = true },
    SnacksInputIcon = { fg = blue },
    SnacksInputPrompt = { fg = blue },
    SnacksDashboardNormal = { fg = fg },
    SnacksDashboardDesc = { fg = fg },
    SnacksDashboardFile = { fg = blue },
    SnacksDashboardDir = { fg = muted },
    SnacksDashboardFooter = { fg = orange },
    SnacksDashboardHeader = { fg = blue },
    SnacksDashboardIcon = { fg = blue },
    SnacksDashboardKey = { fg = orange },
    SnacksDashboardTerminal = { fg = fg },
    SnacksDashboardSpecial = { fg = purple },
    SnacksPicker = { fg = fg, bg = float_bg },
    SnacksPickerBorder = { fg = border, bg = float_bg },
    SnacksPickerTitle = { fg = blue, bold = true },
    SnacksPickerBoxBorder = { fg = border, bg = float_bg },
    SnacksPickerBoxTitle = { fg = blue, bold = true },
    SnacksPickerInputBorder = { fg = blue, bg = float_bg },
    SnacksPickerInputTitle = { fg = blue, bold = true },
    SnacksPickerInputSearch = { fg = cyan },
    SnacksPickerPrompt = { fg = blue },
    SnacksPickerList = { fg = fg, bg = float_bg },
    SnacksPickerListBorder = { fg = border, bg = float_bg },
    SnacksPickerListTitle = { fg = blue, bold = true },
    SnacksPickerListCursorLine = { bg = sel_bg },
    SnacksPickerPreview = { fg = fg, bg = bg },
    SnacksPickerPreviewBorder = { fg = border, bg = bg },
    SnacksPickerPreviewTitle = { fg = blue, bold = true },
    SnacksPickerPreviewCursorLine = { bg = cl_bg },
    SnacksPickerMatch = { fg = blue, bold = true },
    SnacksPickerDir = { fg = sub },
    SnacksPickerFile = { fg = fg },
    SnacksPickerPathHidden = { fg = muted },
    SnacksPickerPathIgnored = { fg = dim },
    SnacksPickerSpecial = { fg = purple },
    SnacksPickerTotals = { fg = muted },
    SnacksPickerCol = { fg = muted },
    SnacksPickerRow = { fg = muted },
    SnacksPickerIdx = { fg = muted },
    SnacksPickerLabel = { fg = orange },
    SnacksPickerCmd = { fg = orange },
    SnacksPickerKeymapRhs = { fg = muted },
    SnacksPickerKeymapMode = { fg = purple },
    SnacksPickerSelected = { fg = orange },
    SnacksPickerUnselected = { fg = muted },
    SnacksPickerToggle = { fg = green },
    SnacksPickerTree = { fg = guide_sel },
    SnacksPickerGitStatus = { fg = fg },
    SnacksPickerGitStatusAdded = { fg = st_add },
    SnacksPickerGitStatusCopied = { fg = st_add },
    SnacksPickerGitStatusDeleted = { fg = st_del },
    SnacksPickerGitStatusIgnored = { fg = st_ign },
    SnacksPickerGitStatusModified = { fg = st_mod },
    SnacksPickerGitStatusRenamed = { fg = st_mod },
    SnacksPickerGitStatusStaged = { fg = st_add },
    SnacksPickerGitStatusUnmerged = { fg = st_merge },
    SnacksPickerGitStatusUntracked = { fg = st_add },
    SnacksPickerDiagnosticCode = { fg = muted },
    SnacksPickerDiagnosticSource = { fg = muted },
    SnacksPickerDiagnosticError = { fg = red },
    SnacksPickerDiagnosticWarn = { fg = yellow },
    SnacksPickerDiagnosticInfo = { fg = info_c },
    SnacksPickerDiagnosticHint = { fg = hint_c },
    SnacksPickerLspCommand = { fg = blue },
    SnacksPickerLspProgress = { fg = muted },
    SnacksPickerManNormal = { fg = fg },
    SnacksZenIcon = { fg = purple },
    SnacksTerminal = { fg = fg, bg = bg },
    SnacksGhLabel = { fg = blue },
    SnacksGhBorder = { fg = border },
  }
  for name, spec in pairs(snacks) do
    set(name, spec)
  end

  -- which-key, neo-tree, trouble, noice, mini, harpoon, neotest, dap ----------------------
  local accent = {
    Azure = blue,
    Blue = blue,
    Cyan = cyan,
    Green = green,
    Grey = muted,
    Orange = orange,
    Purple = purple,
    Red = red,
    Yellow = yellow,
  }
  for name, color in pairs(accent) do
    set("MiniIcons" .. name, { fg = color })
    set("WhichKeyIcon" .. name, { fg = color })
  end
  local misc = {
    WhichKey = { fg = purple },
    WhichKeyGroup = { fg = blue },
    WhichKeyDesc = { fg = fg },
    WhichKeySeparator = { fg = muted },
    WhichKeyNormal = { link = "NormalFloat" },
    WhichKeyTitle = { fg = blue, bg = float_bg, bold = true },
    WhichKeyBorder = { link = "FloatBorder" },
    WhichKeyValue = { fg = muted },
    WhichKeyIcon = { fg = blue },
    -- neo-tree
    NeoTreeNormal = { fg = fg, bg = bg },
    NeoTreeNormalNC = { fg = fg, bg = bg },
    NeoTreeEndOfBuffer = { fg = bg, bg = bg },
    NeoTreeWinSeparator = { fg = C.RIGHT_MARGIN_COLOR, bg = bg },
    NeoTreeVertSplit = { fg = C.RIGHT_MARGIN_COLOR, bg = bg },
    NeoTreeCursorLine = { bg = sel_bg },
    NeoTreeDirectoryName = { fg = fg },
    NeoTreeDirectoryIcon = { fg = blue },
    NeoTreeRootName = { fg = bright, bold = true },
    NeoTreeFileName = { fg = fg },
    NeoTreeFileNameOpened = { fg = bright, bold = true },
    NeoTreeFileIcon = { fg = fg },
    NeoTreeIndentMarker = { fg = guide },
    NeoTreeExpander = { fg = muted },
    NeoTreeDotfile = { fg = muted },
    NeoTreeDimText = { fg = muted },
    NeoTreeFadeText1 = { fg = muted },
    NeoTreeFadeText2 = { fg = dim },
    NeoTreeMessage = { fg = muted, italic = true },
    NeoTreeModified = { fg = yellow },
    NeoTreeSymbolicLinkTarget = { fg = cyan },
    NeoTreeTitleBar = { fg = bg, bg = blue, bold = true },
    NeoTreeFloatBorder = { link = "FloatBorder" },
    NeoTreeFloatTitle = { fg = blue, bold = true },
    NeoTreeGitAdded = { fg = st_add },
    NeoTreeGitConflict = { fg = st_conf },
    NeoTreeGitDeleted = { fg = st_del },
    NeoTreeGitIgnored = { fg = st_ign },
    NeoTreeGitModified = { fg = st_mod },
    NeoTreeGitRenamed = { fg = st_mod },
    NeoTreeGitStaged = { fg = st_add },
    NeoTreeGitUnstaged = { fg = st_mod },
    NeoTreeGitUntracked = { fg = st_add },
    NeoTreeTabActive = { fg = bright, bg = bg, bold = true },
    NeoTreeTabInactive = { fg = muted, bg = C.DIFF_SEPARATORS_BACKGROUND },
    NeoTreeTabSeparatorActive = { fg = blue, bg = bg },
    NeoTreeTabSeparatorInactive = { fg = C.DIFF_SEPARATORS_BACKGROUND, bg = C.DIFF_SEPARATORS_BACKGROUND },
    -- trouble
    TroubleNormal = { fg = fg, bg = bg },
    TroubleNormalNC = { fg = fg, bg = bg },
    TroubleText = { fg = fg },
    TroubleCount = { fg = purple, bg = C.RIGHT_MARGIN_COLOR },
    TroublePreview = { bg = sel_bg },
    TroubleIndent = { fg = guide },
    TroubleIndentFoldClosed = { fg = blue },
    TroubleIndentFoldOpen = { fg = muted },
    TroubleIndentLast = { fg = guide },
    TroubleIndentMiddle = { fg = guide },
    TroubleIndentTop = { fg = guide },
    TroubleIndentWs = { fg = guide },
    TroublePos = { fg = muted },
    TroubleSource = { fg = muted },
    TroubleCode = { fg = muted },
    TroubleBasename = { fg = fg },
    TroubleDirectory = { fg = muted },
    TroubleFilename = { fg = blue },
    TroubleDescription = { fg = muted },
    TroubleFold = { fg = muted },
    TroubleIconDirectory = { fg = blue },
    -- noice
    NoiceCmdline = { fg = fg },
    NoiceCmdlinePopup = { fg = fg, bg = float_bg },
    NoiceCmdlinePopupBorder = { fg = border, bg = float_bg },
    NoiceCmdlinePopupBorderCmdline = { fg = blue, bg = float_bg },
    NoiceCmdlinePopupBorderSearch = { fg = yellow, bg = float_bg },
    NoiceCmdlinePopupBorderFilter = { fg = purple, bg = float_bg },
    NoiceCmdlinePopupBorderLua = { fg = cyan, bg = float_bg },
    NoiceCmdlinePopupBorderHelp = { fg = green, bg = float_bg },
    NoiceCmdlinePopupBorderInput = { fg = orange, bg = float_bg },
    NoiceCmdlinePopupTitle = { fg = blue, bold = true },
    NoiceCmdlineIcon = { fg = blue },
    NoiceCmdlineIconSearch = { fg = yellow },
    NoiceCmdlineIconFilter = { fg = purple },
    NoiceCmdlineIconLua = { fg = cyan },
    NoiceCmdlineIconHelp = { fg = green },
    NoiceCmdlineIconInput = { fg = orange },
    NoiceConfirm = { fg = fg, bg = float_bg },
    NoiceConfirmBorder = { fg = border, bg = float_bg },
    NoiceCursor = { link = "Cursor" },
    NoiceMini = { fg = fg, bg = C.DIFF_SEPARATORS_BACKGROUND },
    NoicePopup = { fg = fg, bg = float_bg },
    NoicePopupBorder = { fg = border, bg = float_bg },
    NoicePopupmenu = { link = "Pmenu" },
    NoicePopupmenuBorder = { fg = border, bg = float_bg },
    NoicePopupmenuMatch = { fg = blue, bold = true },
    NoicePopupmenuSelected = { link = "PmenuSel" },
    NoiceVirtualText = { fg = info_c },
    NoiceScrollbar = { bg = C.RIGHT_MARGIN_COLOR },
    NoiceScrollbarThumb = { bg = guide_sel },
    NoiceSplit = { fg = fg, bg = bg },
    NoiceSplitBorder = { fg = border, bg = bg },
    NoiceFormatProgressDone = { fg = bg, bg = green },
    NoiceFormatProgressTodo = { fg = muted, bg = C.RIGHT_MARGIN_COLOR },
    NoiceLspProgressClient = { fg = blue },
    NoiceLspProgressSpinner = { fg = purple },
    NoiceLspProgressTitle = { fg = muted },
    -- mini.*
    MiniIndentscopeSymbol = { fg = guide_sel },
    MiniIndentscopePrefix = { nocombine = true },
    MiniCursorword = { underline = true },
    MiniCursorwordCurrent = { underline = true },
    MiniSurround = { fg = bg, bg = purple },
    MiniTrailspace = { bg = red },
    MiniJump = { fg = bg, bg = orange },
    MiniJump2dSpot = { fg = orange, bold = true, nocombine = true },
    MiniOperatorsExchangeFrom = { link = "IncSearch" },
    MiniStatuslineModeNormal = { fg = bg, bg = blue, bold = true },
    MiniStatuslineModeInsert = { fg = bg, bg = green, bold = true },
    MiniStatuslineModeVisual = { fg = bg, bg = purple, bold = true },
    MiniStatuslineModeReplace = { fg = bg, bg = red, bold = true },
    MiniStatuslineModeCommand = { fg = bg, bg = yellow, bold = true },
    MiniStatuslineModeOther = { fg = bg, bg = cyan, bold = true },
    MiniStatuslineDevinfo = { fg = fg, bg = C.RIGHT_MARGIN_COLOR },
    MiniStatuslineFilename = { fg = sub, bg = C.DIFF_SEPARATORS_BACKGROUND },
    MiniStatuslineFileinfo = { fg = fg, bg = C.RIGHT_MARGIN_COLOR },
    MiniStatuslineInactive = { fg = muted, bg = C.DIFF_SEPARATORS_BACKGROUND },
    MiniDiffSignAdd = { fg = add },
    MiniDiffSignChange = { fg = chg },
    MiniDiffSignDelete = { fg = del },
    MiniDiffOverAdd = { link = "DiffAdd" },
    MiniDiffOverChange = { link = "DiffText" },
    MiniDiffOverContext = { link = "DiffChange" },
    MiniDiffOverDelete = { link = "DiffDelete" },
    MiniFilesBorder = { link = "FloatBorder" },
    MiniFilesBorderModified = { fg = yellow, bg = float_bg },
    MiniFilesCursorLine = { bg = sel_bg },
    MiniFilesDirectory = { fg = blue },
    MiniFilesFile = { fg = fg },
    MiniFilesNormal = { link = "NormalFloat" },
    MiniFilesTitle = { fg = blue, bg = float_bg },
    MiniFilesTitleFocused = { fg = bright, bg = float_bg, bold = true },
    MiniPickMatchCurrent = { bg = sel_bg },
    MiniPickMatchMarked = { bg = D.SELECTION_STRONG },
    MiniPickMatchRanges = { fg = blue, bold = true },
    MiniPickBorder = { link = "FloatBorder" },
    MiniPickNormal = { link = "NormalFloat" },
    MiniPickPrompt = { fg = blue, bg = float_bg },
    MiniStarterCurrent = { nocombine = true },
    MiniStarterFooter = { fg = orange },
    MiniStarterHeader = { fg = blue },
    MiniStarterItem = { fg = fg },
    MiniStarterItemBullet = { fg = border },
    MiniStarterItemPrefix = { fg = yellow },
    MiniStarterSection = { fg = purple },
    MiniStarterQuery = { fg = green },
    MiniTablineCurrent = { fg = bright, bg = bg, bold = true },
    MiniTablineVisible = { fg = fg, bg = C.RIGHT_MARGIN_COLOR },
    MiniTablineHidden = { fg = muted, bg = C.DIFF_SEPARATORS_BACKGROUND },
    MiniTablineModifiedCurrent = { fg = yellow, bg = bg, bold = true },
    MiniTablineModifiedVisible = { fg = yellow, bg = C.RIGHT_MARGIN_COLOR },
    MiniTablineModifiedHidden = { fg = yellow, bg = C.DIFF_SEPARATORS_BACKGROUND },
    MiniTablineFill = { bg = C.DIFF_SEPARATORS_BACKGROUND },
    MiniTablineTabpagesection = { fg = bg, bg = blue },
    MiniClueBorder = { link = "FloatBorder" },
    MiniClueDescGroup = { fg = blue },
    MiniClueDescSingle = { fg = fg },
    MiniClueNextKey = { fg = purple },
    MiniClueNextKeyWithPostkeys = { fg = purple, bold = true },
    MiniClueSeparator = { fg = muted },
    MiniClueTitle = { fg = blue, bold = true },
    MiniMapNormal = { fg = fg, bg = float_bg },
    MiniMapSymbolCount = { fg = blue },
    MiniMapSymbolLine = { fg = blue },
    MiniMapSymbolView = { fg = purple },
    MiniTestEmphasis = { bold = true },
    MiniTestFail = { fg = red, bold = true },
    MiniTestPass = { fg = green, bold = true },
    MiniHipatternsFixme = { fg = bg, bg = red, bold = true },
    MiniHipatternsHack = { fg = bg, bg = yellow, bold = true },
    MiniHipatternsNote = { fg = bg, bg = blue, bold = true },
    MiniHipatternsTodo = { fg = bg, bg = cyan, bold = true },
    -- harpoon
    HarpoonWindow = { link = "NormalFloat" },
    HarpoonBorder = { link = "FloatBorder" },
    HarpoonTitle = { fg = blue, bold = true },
    -- neotest
    NeotestPassed = { fg = green },
    NeotestFailed = { fg = red },
    NeotestRunning = { fg = yellow },
    NeotestSkipped = { fg = blue },
    NeotestUnknown = { fg = muted },
    NeotestWatching = { fg = purple },
    NeotestFocused = { bold = true, underline = true },
    NeotestAdapterName = { fg = purple, bold = true },
    NeotestBorder = { fg = border },
    NeotestDir = { fg = blue },
    NeotestExpandMarker = { fg = muted },
    NeotestFile = { fg = blue },
    NeotestIndent = { fg = guide },
    NeotestMarked = { fg = orange, bold = true },
    NeotestNamespace = { fg = purple },
    NeotestTarget = { fg = red },
    NeotestTest = { fg = fg },
    NeotestWinSelect = { fg = blue, bold = true },
    -- DAP
    DapBreakpoint = { fg = red },
    DapBreakpointCondition = { fg = yellow },
    DapBreakpointRejected = { fg = muted },
    DapLogPoint = { fg = blue },
    DapStopped = { fg = green },
    DapStoppedLine = at("EXECUTIONPOINT_ATTRIBUTES"),
    NvimDapVirtualText = { fg = A.INLAY_TEXT_WITHOUT_BACKGROUND.fg, italic = true },
    NvimDapVirtualTextChanged = at("DEBUGGER_INLINED_VALUES_MODIFIED"),
    NvimDapVirtualTextError = { fg = red, italic = true },
    NvimDapVirtualTextInfo = at("DEBUGGER_INLINED_VALUES_EXECUTION_LINE"),
    DapUINormal = { fg = fg, bg = bg },
    DapUIVariable = { fg = fg },
    DapUIScope = { fg = blue },
    DapUIType = { fg = fgof("org.rust.STRUCT") },
    DapUIValue = { fg = cyan },
    DapUIModifiedValue = { fg = fgof("DEBUGGER_INLINED_VALUES_MODIFIED"), bold = true },
    DapUIDecoration = { fg = blue },
    DapUIThread = { fg = green },
    DapUIStoppedThread = { fg = blue },
    DapUIFrameName = { fg = fg },
    DapUISource = { fg = purple },
    DapUILineNumber = { fg = cyan },
    DapUIFloatBorder = { link = "FloatBorder" },
    DapUIWatchesEmpty = { fg = red },
    DapUIWatchesValue = { fg = green },
    DapUIWatchesError = { fg = red },
    DapUIBreakpointsPath = { fg = blue },
    DapUIBreakpointsInfo = { fg = green },
    DapUIBreakpointsCurrentLine = { fg = green, bold = true },
    DapUIBreakpointsLine = { fg = cyan },
    DapUIBreakpointsDisabledLine = { fg = muted },
    DapUIPlayPause = { fg = green },
    DapUIPlayPauseNC = { fg = green },
    DapUIStepOver = { fg = blue },
    DapUIStepOverNC = { fg = blue },
    DapUIStepInto = { fg = blue },
    DapUIStepIntoNC = { fg = blue },
    DapUIStepBack = { fg = blue },
    DapUIStepBackNC = { fg = blue },
    DapUIStepOut = { fg = blue },
    DapUIStepOutNC = { fg = blue },
    DapUIStop = { fg = red },
    DapUIStopNC = { fg = red },
    DapUIRestart = { fg = green },
    DapUIRestartNC = { fg = green },
    DapUIUnavailable = { fg = muted },
    DapUIUnavailableNC = { fg = muted },
    DapUIWinSelect = { fg = blue, bold = true },
    -- satellite
    SatelliteBar = { bg = C.RIGHT_MARGIN_COLOR },
    SatelliteBackground = { link = "Normal" },
    SatelliteCursor = { fg = C.CARET_COLOR },
    SatelliteSearch = { fg = A.TEXT_SEARCH_RESULT_ATTRIBUTES.effect_color },
    SatelliteSearchCurrent = { fg = A.TEXT_SEARCH_RESULT_ATTRIBUTES.effect_color, bold = true },
    SatelliteDiagnosticError = { fg = err_stripe },
    SatelliteDiagnosticWarn = { fg = warn_stripe },
    SatelliteDiagnosticInfo = { fg = info_c },
    SatelliteDiagnosticHint = { fg = hint_c },
    SatelliteGitSignsAdd = { fg = add },
    SatelliteGitSignsChange = { fg = chg },
    SatelliteGitSignsDelete = { fg = del },
    SatelliteMark = { fg = orange },
    SatelliteQuickfix = { fg = yellow },
    -- render-markdown
    RenderMarkdownCode = { bg = A.DOC_CODE_BLOCK.bg },
    RenderMarkdownCodeInline = { bg = A.DOC_CODE_INLINE.bg },
    RenderMarkdownCodeBorder = { bg = A.DOC_CODE_BLOCK.bg },
    RenderMarkdownBullet = { fg = orange },
    RenderMarkdownQuote = { fg = muted },
    RenderMarkdownDash = { fg = border },
    RenderMarkdownLink = { fg = A.MARKDOWN_LINK_TEXT.fg },
    RenderMarkdownSign = { fg = muted },
    RenderMarkdownChecked = { fg = green },
    RenderMarkdownUnchecked = { fg = muted },
    RenderMarkdownTodo = { fg = orange },
    RenderMarkdownTableHead = { fg = blue, bold = true },
    RenderMarkdownTableRow = { fg = fg },
    RenderMarkdownTableFill = { link = "Conceal" },
    RenderMarkdownSuccess = { fg = green },
    RenderMarkdownInfo = { fg = info_c },
    RenderMarkdownHint = { fg = cyan },
    RenderMarkdownWarn = { fg = yellow },
    RenderMarkdownError = { fg = red },
    RenderMarkdownMath = { fg = cyan },
    RenderMarkdownInlineHighlight = { bg = A.TEXT_SEARCH_RESULT_ATTRIBUTES.bg },
  }
  local heading = { orange, gold, green, blue, purple, cyan }
  for i, color in ipairs(heading) do
    misc["RenderMarkdownH" .. i] = { fg = color, bold = true }
    misc["RenderMarkdownH" .. i .. "Bg"] = { bg = C.DIFF_SEPARATORS_BACKGROUND }
  end
  for name, spec in pairs(misc) do
    set(name, spec)
  end

  -- Todo-comments, lazy, mason, misc plugin UI ----------------------------------------------
  local ui2 = {
    TodoBgFIX = { fg = bg, bg = red, bold = true },
    TodoFgFIX = { fg = red },
    TodoSignFIX = { fg = red },
    TodoBgTODO = { fg = bg, bg = blue, bold = true },
    TodoFgTODO = { fg = blue },
    TodoSignTODO = { fg = blue },
    TodoBgHACK = { fg = bg, bg = yellow, bold = true },
    TodoFgHACK = { fg = yellow },
    TodoSignHACK = { fg = yellow },
    TodoBgWARN = { fg = bg, bg = yellow, bold = true },
    TodoFgWARN = { fg = yellow },
    TodoSignWARN = { fg = yellow },
    TodoBgPERF = { fg = bg, bg = purple, bold = true },
    TodoFgPERF = { fg = purple },
    TodoSignPERF = { fg = purple },
    TodoBgNOTE = { fg = bg, bg = green, bold = true },
    TodoFgNOTE = { fg = green },
    TodoSignNOTE = { fg = green },
    TodoBgTEST = { fg = bg, bg = cyan, bold = true },
    TodoFgTEST = { fg = cyan },
    TodoSignTEST = { fg = cyan },
    LazyNormal = { link = "NormalFloat" },
    LazyButton = { fg = fg, bg = C.RIGHT_MARGIN_COLOR },
    LazyButtonActive = { fg = bg, bg = blue, bold = true },
    LazyH1 = { fg = bg, bg = blue, bold = true },
    LazyH2 = { fg = blue, bold = true },
    LazyComment = { fg = muted },
    LazySpecial = { fg = purple },
    LazyReasonPlugin = { fg = orange },
    LazyReasonCmd = { fg = gold },
    LazyReasonEvent = { fg = yellow },
    LazyReasonFt = { fg = purple },
    LazyReasonKeys = { fg = green },
    LazyReasonSource = { fg = cyan },
    LazyReasonStart = { fg = fg },
    LazyDir = { fg = muted },
    LazyUrl = { fg = muted },
    LazyCommit = { fg = green },
    LazyCommitType = { fg = purple },
    LazyCommitIssue = { fg = cyan },
    LazyProp = { fg = muted },
    LazyValue = { fg = cyan },
    LazyProgressDone = { fg = green },
    LazyProgressTodo = { fg = C.RIGHT_MARGIN_COLOR },
    MasonNormal = { link = "NormalFloat" },
    MasonHeader = { fg = bg, bg = blue, bold = true },
    MasonHighlight = { fg = blue },
    MasonHighlightBlock = { fg = bg, bg = blue },
    MasonHighlightBlockBold = { fg = bg, bg = blue, bold = true },
    MasonHighlightSecondary = { fg = yellow },
    MasonHighlightBlockSecondary = { fg = bg, bg = yellow },
    MasonHighlightBlockBoldSecondary = { fg = bg, bg = yellow, bold = true },
    MasonMuted = { fg = muted },
    MasonMutedBlock = { fg = muted, bg = C.RIGHT_MARGIN_COLOR },
    MasonMutedBlockBold = { fg = muted, bg = C.RIGHT_MARGIN_COLOR, bold = true },
    MasonError = { fg = red },
    OverseerPENDING = { fg = muted },
    OverseerRUNNING = { fg = yellow },
    OverseerSUCCESS = { fg = green },
    OverseerFAILURE = { fg = red },
    OverseerCANCELED = { fg = orange },
    OverseerTask = { fg = blue },
    OverseerTaskBorder = { link = "FloatBorder" },
    OverseerOutput = { fg = fg },
    OverseerComponent = { fg = purple },
    BufferLineFill = { bg = C.DIFF_SEPARATORS_BACKGROUND },
    CmpGhostText = { fg = dim },
    CopilotSuggestion = { fg = dim },
    RainbowDelimiterRed = { fg = red },
    RainbowDelimiterYellow = { fg = yellow },
    RainbowDelimiterBlue = { fg = blue },
    RainbowDelimiterOrange = { fg = orange },
    RainbowDelimiterGreen = { fg = green },
    RainbowDelimiterViolet = { fg = purple },
    RainbowDelimiterCyan = { fg = cyan },
    HealthSuccess = { fg = green },
    HealthWarning = { fg = yellow },
    HealthError = { fg = red },
    -- 99, kulala, crates
    CratesNvimLoading = { fg = muted },
    CratesNvimVersion = { fg = cyan },
    CratesNvimPreRelease = { fg = yellow },
    CratesNvimYanked = { fg = red },
    CratesNvimNoMatch = { fg = red },
    CratesNvimUpgrade = { fg = yellow },
    CratesNvimError = { fg = red },
  }
  for name, spec in pairs(ui2) do
    set(name, spec)
  end

  -- Plugin popups and state (ui-community.md; sandbox / history / guard / macros). The popups
  -- are plain floats; config.ui maps their windows onto the Xyno* groups below, the
  -- statusline components use the state groups. All state texts also say the state in words.
  local xyno = {
    XynoPopupNormal = { fg = fg, bg = float_bg },
    XynoPopupBorder = { fg = lift(border, float_bg, 3.0), bg = float_bg }, -- non-text: 3:1
    -- line numbers (config/line_numbers.lua): absolute dimmed (3.5:1), relative brighter (the hint grey,
    -- 5.3:1: it is what counts like 7j are read from), the cursor line bright and bold on the caret band
    XynoLineNrAbs = { fg = num },
    -- high contrast lifts both greys to 7:1, where they look alike: the distance is bold there, so the two
    -- columns do not differ by colour alone
    XynoLineNrRel = { fg = C.ANNOTATIONS_COLOR, bold = vim.g.xynovim_contrast == "high" },
    XynoLineNrAbove = { link = "XynoLineNrRel" },
    XynoLineNrBelow = { link = "XynoLineNrRel" },
    -- no bg: it takes the caret band from CursorLineNr, and the DAP stopped line keeps its own band
    XynoLineNrCurrent = { fg = bright, bold = true },
    -- the debugger's line: the dim grey is 1.7:1 on its blue band (6:1 for `bright`, white in high contrast)
    XynoLineNrStopped = { fg = vim.g.xynovim_contrast == "high" and "#ffffff" or bright },
    XynoPopupTitle = { fg = bright, bg = float_bg, bold = true },
    XynoPopupFooter = { fg = sub, bg = float_bg },
    -- file tree name with an error in it (config/ui_chrome.lua): >= 4.5:1 on the editor background and on the selected row
    XynoTreeError = { fg = lift(red, sel_bg, 4.5), bold = true }, -- also on the selected row (sel_bg)
    -- rustc's rendering in the :DiagnosticRendered float (config/rendered.lua), all >= 4.5:1 on the popup
    XynoRenderedError = { fg = lift(red, float_bg, 4.5), bg = float_bg, bold = true },
    XynoRenderedWarn = { fg = lift(yellow, float_bg, 4.5), bg = float_bg, bold = true },
    XynoRenderedNote = { fg = lift(cyan, float_bg, 4.5), bg = float_bg, bold = true },
    XynoRenderedHelp = { fg = lift(green, float_bg, 4.5), bg = float_bg, bold = true },
    XynoRenderedMessage = { fg = bright, bg = float_bg, bold = true },
    XynoRenderedGutter = { fg = lift(sub, float_bg, 4.5), bg = float_bg },
    XynoRenderedPath = { fg = lift(blue, float_bg, 4.5), bg = float_bg },
    -- The plugin popups' own groups (xyno-history panel, xyno-macros signature popup, xyno-guard): the plugins
    -- only link them to generic groups (`default = true`, so these definitions win), and several of those
    -- fall below 4.5:1 on the surfaces they sit on (found by rendering the real panels, tests/ui-community_spec.lua).
    -- History text sits on the editor background and on the selected row (cl_bg), the lighter of the two.
    XynoHistoryTitle = { fg = bright, bold = true },
    XynoHistoryAge = { fg = lift(sub, cl_bg, 4.5) },
    XynoHistoryHint = { fg = lift(sub, cl_bg, 4.5) },
    XynoHistoryLabel = { fg = lift(orange, cl_bg, 4.5) },
    XynoHistoryAdded = { fg = lift(green, cl_bg, 4.5) },
    XynoHistoryModified = { fg = lift(yellow, cl_bg, 4.5) },
    XynoHistoryDeleted = { fg = lift(red, cl_bg, 4.5) },
    XynoHistoryRenamed = { fg = lift(blue, cl_bg, 4.5) },
    XynoHistoryDiffAdd = { fg = fg, bg = C["NEXT_EDIT.DIFF_AFTER_BACKGROUND"] },
    XynoHistoryDiffDelete = { fg = fg, bg = C["NEXT_EDIT.REMOVAL_BACKGROUND"] },
    XynoHistoryDiffHunk = { fg = fg, bg = C.NOTIFICATION_BACKGROUND },
    XynoHistoryOk = { link = "XynoStatusOk" },
    XynoHistoryPending = { link = "XynoStatusWarn" },
    XynoHistoryFailing = { link = "XynoStatusError" },
    XynoMacrosDim = { fg = lift(sub, float_bg, 4.5), bg = float_bg },
    XynoGuardDependency = { link = "XynoStatusBusy" },
    XynoGuardStale = { link = "XynoStatusWarn" },
    XynoGuardGone = { link = "XynoStatusError" },
    XynoPopupKey = { fg = orange, bg = float_bg, bold = true },
    XynoPopupMuted = { fg = sub, bg = float_bg },
    XynoPopupWarn = { fg = yellow, bg = float_bg, bold = true },
    XynoPopupDanger = { fg = lift(red, float_bg, 4.5), bg = float_bg, bold = true },
    -- on the statusline bar (lualine's c section): >= 4.5:1 there
    XynoStatusOk = { fg = lift(green, C.DIFF_SEPARATORS_BACKGROUND, 4.5) },
    XynoStatusBusy = { fg = lift(hint_c, C.DIFF_SEPARATORS_BACKGROUND, 4.5) },
    XynoStatusWarn = { fg = lift(yellow, C.DIFF_SEPARATORS_BACKGROUND, 4.5), bold = true },
    XynoStatusError = { fg = lift(red, C.DIFF_SEPARATORS_BACKGROUND, 4.5), bold = true },
    XynoStatusMuted = { fg = lift(sub, C.DIFF_SEPARATORS_BACKGROUND, 4.5) },
  }
  for name, spec in pairs(xyno) do
    set(name, spec)
  end

  -- High-contrast variant (ui-community.md item 6): vim.g.xynovim_contrast = "high" (see M.apply_high_contrast)
  if vim.g.xynovim_contrast == "high" then
    M.apply_high_contrast()
  end

  -- Terminal ANSI palette (the scheme's own console colours) -------------------------------
  local ansi = {
    bg,
    red,
    green,
    yellow,
    blue,
    purple,
    cyan,
    fg,
    C.LINE_NUMBERS_COLOR,
    red,
    green,
    yellow,
    blue,
    purple,
    cyan,
    bright,
  }
  for i, color in ipairs(ansi) do
    vim.g["terminal_color_" .. (i - 1)] = color
  end
  vim.g.terminal_color_background = bg
  vim.g.terminal_color_foreground = fg
end

return M
