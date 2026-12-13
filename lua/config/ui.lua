-- UI policy from docs/comparison/ui-community.md (the numbers in the comments are its shortlist
-- items): per-kind inlay hints (1), cursor-line-first diagnostics with width-aware text (2, 10, 11),
-- severity glyphs (4), icon fallback (9), narrow-window statusline (8), state components for the
-- sandbox / guard / history (statusline) and the popup highlight mapping.
--
-- Switches (all `vim.g`, set before the config loads, or at run time through the commands):
--   vim.g.xynovim_hints        { types = true, params = true, lifetimes = true }   :Hints
--   vim.g.xynovim_hints_style  "inline" (default) | "eol" (end of line, code never moves)  :Hints eol|inline
--   vim.g.xynovim_diagnostics  "cursor" (default) | "all" | "off"                 :DiagnosticsView
--   vim.g.xynovim_icons        "auto" (default) | "nerd" | "ascii"  (or $XYNOVIM_ICONS) :XynoIcons
--   vim.g.xynovim_contrast     "normal" (default) | "high"                         :IslandContrast
--   vim.g.xynovim_winbar       false (default) | true                              :XynoWinbar
--   :colorscheme island-light  the light variant (lua/island/light.lua)
local M = {}

-- Width ------------------------------------------------------------------------------------

--- Columns the statusline can use: the whole screen with a global statusline, else the window.
function M.width()
  if vim.o.laststatus == 3 then
    return vim.o.columns
  end
  return vim.api.nvim_win_get_width(0)
end

-- Icons (item 9) -----------------------------------------------------------------------------

-- Plain-text stand-ins. Keys mirror LazyVim.config.icons (the table the lualine, diagnostics and
-- bufferline specs read).
M.ASCII = {
  diagnostics = { Error = "E ", Warn = "W ", Hint = "H ", Info = "I " },
  git = { added = "+", modified = "~", removed = "-" },
  misc = { dots = "..." },
  dap = {
    Stopped = { ">", "DiagnosticWarn", "DapStoppedLine" },
    Breakpoint = "o",
    BreakpointCondition = "?",
    BreakpointRejected = { "x", "DiagnosticError" },
    LogPoint = ".>",
  },
}

--- Characters that mark each severity (distinct shapes, one cell wide). Used as the virtual text
--- prefix and as the sign text, so severity never rests on colour alone (item 4).
M.SEVERITY_GLYPHS = {
  nerd = { [1] = "✗", [2] = "▲", [3] = "●", [4] = "◆" },
  ascii = { [1] = "x", [2] = "!", [3] = "i", [4] = "?" },
}

--- "nerd" | "ascii". `auto` picks ascii only when it is certain the terminal cannot show the
--- glyphs (Linux console, dumb terminal, non-UTF-8 locale); it cannot see the terminal's font, so
--- a missing Nerd Font is reported as a hint (see font_hint), not guessed.
--- @param env? { icons?: string, term?: string, lang?: string } test seam
function M.icon_mode(env)
  env = env or {}
  local want = env.icons or vim.env.XYNOVIM_ICONS or vim.g.xynovim_icons or "auto"
  if want == "nerd" or want == "ascii" then
    return want
  end
  local term = env.term or vim.env.TERM or ""
  local lang = (env.lang or vim.env.LC_ALL or vim.env.LC_CTYPE or vim.env.LANG or ""):lower()
  if term == "linux" or term == "dumb" or (lang ~= "" and lang ~= "c.utf-8" and not lang:find("utf%-?8")) then
    return "ascii"
  end
  return "nerd"
end

--- @param fonts string  output of `fc-list` (or any list of font names)
--- @return boolean
function M.has_nerd_font(fonts)
  fonts = fonts:lower()
  return fonts:find("nerd font", 1, true) ~= nil
    or fonts:find(" nfm", 1, true) ~= nil
    or fonts:find("nerdfont", 1, true) ~= nil
    or fonts:find("symbols nerd", 1, true) ~= nil
end

-- Fonts (fc-list) --------------------------------------------------------------------------------
-- `fc-list` lists every font on the machine (hundreds of ms, megabytes of text). It used to run on the main
-- thread, with a 3 s wait, every time :XynoIcons or :checkhealth asked. Now it runs in the background and
-- the answer (only the Nerd Font lines: that is all the hint needs) is cached in stdpath("cache"), keyed on
-- the modification times of fontconfig's cache and font directories, so it is asked again only after fonts
-- were installed or removed (and fc-cache ran).

local function fonts_cache_file()
  return vim.fs.joinpath(vim.fn.stdpath("cache"), "xynovim-fonts.json")
end

--- A string that changes when the installed fonts change.
function M.fonts_key()
  local home = vim.env.HOME or vim.uv.os_homedir() or ""
  local xdg_cache = vim.env.XDG_CACHE_HOME or vim.fs.joinpath(home, ".cache")
  local xdg_data = vim.env.XDG_DATA_HOME or vim.fs.joinpath(home, ".local", "share")
  local parts = {}
  local font_dirs = {
    "/usr/share/fonts",
    "/usr/local/share/fonts",
    vim.fs.joinpath(xdg_data, "fonts"),
    vim.fs.joinpath(home, ".fonts"),
  }
  for _, path in ipairs({
    "/etc/fonts/fonts.conf",
    "/var/cache/fontconfig",
    "/usr/share/fonts",
    "/usr/local/share/fonts",
    vim.fs.joinpath(xdg_data, "fonts"),
    vim.fs.joinpath(home, ".fonts"),
    vim.fs.joinpath(xdg_cache, "fontconfig"),
  }) do
    local st = vim.uv.fs_stat(path)
    parts[#parts + 1] = st and (st.mtime.sec .. "." .. st.mtime.nsec) or "-"
  end
  -- Fonts are usually installed into a SUBDIRECTORY (~/.local/share/fonts/NerdFonts/...), which does not touch
  -- the mtime of the font directory itself: also stamp the directories two levels down (cheap, capped).
  local budget = 300
  local function stamp_children(dir, depth)
    local handle = vim.uv.fs_scandir(dir)
    while handle and budget > 0 do
      local name, kind = vim.uv.fs_scandir_next(handle)
      if not name then
        break
      end
      if kind == "directory" then
        budget = budget - 1
        local sub = dir .. "/" .. name
        local st = vim.uv.fs_stat(sub)
        parts[#parts + 1] = st and (st.mtime.sec .. "." .. st.mtime.nsec) or "-"
        if depth < 2 then
          stamp_children(sub, depth + 1)
        end
      end
    end
  end
  for _, dir in ipairs(font_dirs) do
    stamp_children(dir, 1)
  end
  return table.concat(parts, "|")
end

M.fonts_negative_ttl = 600 -- seconds a "no Nerd Font" answer is served from the cache (a positive one: until the key changes)

--- Forget the cached fc-list answer (`:XynoIcons`, `:checkhealth` ask afresh).
function M.fonts_forget()
  os.remove(fonts_cache_file())
end

local function read_fonts_cache()
  local f = io.open(fonts_cache_file(), "r")
  if not f then
    return nil
  end
  local ok, data = pcall(vim.json.decode, f:read("*a"))
  f:close()
  if ok and type(data) == "table" and type(data.key) == "string" and type(data.sample) == "string" then
    return data
  end
end

--- The Nerd Font lines of `fc-list` from the cache, or nil when there is no valid entry (nothing is run).
--- @return string?
function M.fonts_cached()
  local c = read_fonts_cache()
  if c and c.key == M.fonts_key() then
    -- "no Nerd Font" is not trusted for long: a font installed by a means the key does not see (a package
    -- hook that does not touch the directories, a font added to another path) would be hidden for ever
    if c.sample == "" and os.time() - (tonumber(c.at) or 0) > M.fonts_negative_ttl then
      return nil
    end
    return c.sample
  end
end

local fonts_waiting -- callbacks of the fc-list run in flight

--- The Nerd Font lines of `fc-list` ("" = fonts exist, none is a Nerd Font), without blocking: cb(sample), or
--- cb(nil) when fontconfig is not installed or fc-list failed. The cache answers at once.
--- @param cb fun(sample: string?)
function M.fonts_async(cb)
  local cached = M.fonts_cached()
  if cached then
    return vim.schedule(function()
      cb(cached)
    end)
  end
  if fonts_waiting then
    table.insert(fonts_waiting, cb)
    return
  end
  if vim.fn.executable("fc-list") ~= 1 then
    return vim.schedule(function()
      cb(nil)
    end)
  end
  fonts_waiting = { cb }
  local key = M.fonts_key() -- before the run: a change during it makes the entry stale, not wrong
  local function done(sample)
    local waiting = fonts_waiting
    fonts_waiting = nil
    for _, f in ipairs(waiting) do
      pcall(f, sample)
    end
  end
  local ok = pcall(
    vim.system,
    { "fc-list" },
    { text = true, timeout = 10000 },
    vim.schedule_wrap(function(o)
      if o.code ~= 0 then
        return done(nil)
      end
      local keep = {}
      for line in (o.stdout or ""):gmatch("[^\n]+") do
        if M.has_nerd_font(line) then
          keep[#keep + 1] = line
          if #keep >= 50 then
            break
          end
        end
      end
      local sample = table.concat(keep, "\n")
      pcall(function()
        vim.fn.mkdir(vim.fs.dirname(fonts_cache_file()), "p")
        local f = assert(io.open(fonts_cache_file(), "w"))
        f:write(vim.json.encode({ key = key, sample = sample, at = os.time() }))
        f:close()
      end)
      done(sample)
    end)
  )
  if not ok then
    done(nil)
  end
end

--- fonts_async for callers that cannot take a callback (:checkhealth): the cache, else waits for the
--- background run for at most `timeout` ms (default 3000).
--- @return string?
function M.fonts_wait(timeout)
  local cached = M.fonts_cached()
  if cached then
    return cached
  end
  local got, finished
  M.fonts_async(function(sample)
    got, finished = sample, true
  end)
  vim.wait(timeout or 3000, function()
    return finished
  end, 10)
  return got
end

local HINT = "No Nerd Font found on this system (fc-list). If icons show as boxes, install one and set the "
  .. 'terminal font to it, or switch to plain text: :XynoIcons ascii (vim.g.xynovim_icons = "ascii").'

--- The detection hint: text when this machine has no Nerd Font installed (via fontconfig), else
--- nil. It is a hint only: the terminal may use a font fontconfig does not list.
--- @param fonts? string test seam, else the cached answer (nothing is run: use font_hint_async to fill it)
--- @return string?
function M.font_hint(fonts)
  fonts = fonts or M.fonts_cached()
  if not fonts or M.has_nerd_font(fonts) then
    return nil
  end
  return HINT
end

--- font_hint without blocking: cb(hint|nil).
function M.font_hint_async(cb)
  M.fonts_async(function(sample)
    cb(sample ~= nil and M.font_hint(sample) or nil)
  end)
end

local icons_original
--- Apply the icon mode to what can change at run time: LazyVim's icon table, diagnostic signs and
--- mini.icons. Plugins that copy icons into their options at load (lualine, bufferline, neo-tree,
--- the dashboard) read ascii_active() in their own specs (lua/plugins/ui-icons.lua).
function M.apply_icons()
  local ok, LazyVim = pcall(function()
    return _G.LazyVim
  end)
  local ascii = M.icon_mode() == "ascii"
  if ok and LazyVim and LazyVim.config and LazyVim.config.icons then
    icons_original = icons_original or vim.deepcopy(LazyVim.config.icons)
    local base = vim.deepcopy(icons_original)
    LazyVim.config.icons = ascii and vim.tbl_deep_extend("force", base, M.ASCII) or base
  end
  if package.loaded["mini.icons"] and _G.MiniIcons and MiniIcons.config then
    local style = ascii and "ascii" or "glyph"
    if MiniIcons.config.style ~= style then
      -- setup() again: mini.icons caches what it returned, a bare config change would not show
      local cfg = vim.deepcopy(MiniIcons.config)
      cfg.style = style
      pcall(MiniIcons.setup, cfg)
      MiniIcons.config.style = style
      if package.loaded["nvim-web-devicons"] and MiniIcons.mock_nvim_web_devicons then
        pcall(MiniIcons.mock_nvim_web_devicons)
      end
    end
  end
  M.apply_signs()
  return ascii and "ascii" or "nerd"
end

function M.ascii_active()
  return M.icon_mode() == "ascii"
end

-- Diagnostics (items 2, 4, 10, 11) --------------------------------------------------------------

--- "cursor" | "all" | "off"
function M.diag_mode()
  local v = vim.g.xynovim_diagnostics
  return (v == "all" or v == "off") and v or "cursor"
end

local function glyphs()
  return M.SEVERITY_GLYPHS[M.icon_mode()]
end

--- Sign text per severity: the shape glyphs above (one cell: the sign column is 2 wide with a
--- space after it).
function M.apply_signs()
  local g = glyphs()
  vim.diagnostic.config({
    signs = {
      text = {
        [vim.diagnostic.severity.ERROR] = g[1],
        [vim.diagnostic.severity.WARN] = g[2],
        [vim.diagnostic.severity.INFO] = g[3],
        [vim.diagnostic.severity.HINT] = g[4],
      },
    },
  })
  if vim.v.vim_did_enter == 1 then
    pcall(vim.diagnostic.show) -- the sign handler reads the config when it draws
  end
end

--- How many glyphs a line shows before it says the number instead.
M.MAX_GLYPHS = 4

--- virtual_text.prefix: the severity glyph. A line with more than MAX_GLYPHS problems showed a run of them with
--- no number; it now starts with the number and shows the first three glyphs.
---@param d vim.Diagnostic
---@param i? integer position of this diagnostic on the line
---@param total? integer how many are drawn on the line
function M.prefix(d, i, total)
  local glyph = glyphs()[d.severity] or "●"
  if not (i and total) or total <= M.MAX_GLYPHS then
    return glyph
  end
  if i == 1 then
    return ("%d %s"):format(total, glyph)
  end
  return i < M.MAX_GLYPHS and glyph or ""
end

local function trunc(text, width)
  if vim.fn.strdisplaywidth(text) <= width then
    return text
  end
  if width <= 1 then
    return width == 1 and "…" or ""
  end
  local out = vim.fn.strcharpart(text, 0, width - 1)
  while vim.fn.strdisplaywidth(out) > width - 1 do
    out = vim.fn.strcharpart(out, 0, vim.fn.strchars(out) - 1)
  end
  return out .. "…"
end
M.truncate = trunc

--- Cells other plugins' virtual text takes on the row: inline inlay hints push the code to the right and
--- end-of-line hints sit before the diagnostic. Diagnostic namespaces are not counted (their text is what is
--- being placed).
local function hint_cells(buf, lnum)
  local skip = {}
  for ns in pairs(vim.diagnostic.get_namespaces()) do
    local vns = vim.diagnostic.get_namespace(ns).user_data
    if vns and vns.virt_text_ns then
      skip[vns.virt_text_ns] = true
    end
  end
  local cells = 0
  for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, -1, { lnum, 0 }, { lnum, -1 }, { details = true })) do
    local det = m[4]
    if not skip[det.ns_id] and det.virt_text and (det.virt_text_pos == "inline" or det.virt_text_pos == "eol") then
      for _, chunk in ipairs(det.virt_text) do
        cells = cells + vim.fn.strdisplaywidth(chunk[1])
      end
    end
  end
  return cells
end

--- Columns left on the line for the message of virtual text.
local function room(d)
  local win = vim.fn.bufwinid(d.bufnr)
  if win == -1 then
    return 200
  end
  local info = vim.fn.getwininfo(win)[1]
  local line = vim.api.nvim_buf_get_lines(d.bufnr, d.lnum, d.lnum + 1, false)[1] or ""
  local used = vim.fn.strdisplaywidth(line:gsub("\t", string.rep(" ", vim.bo[d.bufnr].tabstop)))
    + hint_cells(d.bufnr, d.lnum)
  -- nvim draws one prefix glyph per diagnostic on the line, then the last one's message
  local glyphs_on_line = math.max(#vim.diagnostic.get(d.bufnr, { lnum = d.lnum }), 1)
  -- 4 cells of spacing, the glyph(s), the space before the message, one spare cell
  return info.width - info.textoff - used - 4 - glyphs_on_line - 1 - 1
end

--- Whether the cursor of the window showing d's buffer is on the diagnostic's lines.
local function on_cursor(d)
  local win = vim.fn.bufwinid(d.bufnr)
  if win == -1 then
    return true
  end
  local row = vim.api.nvim_win_get_cursor(win)[1] - 1
  return row >= d.lnum and row <= (d.end_lnum or d.lnum)
end

--- Shortest useful text of a problem for lines the cursor is not on: the rustc/lint code when
--- there is one, else the start of the message.
local function compact(d, text)
  local code = d.code ~= nil and tostring(d.code) or nil
  if code and #code <= 24 then
    return code
  end
  return (text:gsub(" %[[^%]]*%]$", ""))
end

--- Shape the text virtual_text.format returns (config.ux.diagnostic_text calls this last):
--- `cursor` mode shows the full text on the cursor line and, elsewhere, only Error and Warn as
--- a code or a few words; the text is cut with an ellipsis to the room the line has left, and
--- `nil` (nothing drawn) when there is none. The full message stays in the diagnostic float.
--- @param d vim.Diagnostic
--- @param text string
--- @return string?
function M.shape_text(d, text)
  local mode = M.diag_mode()
  if mode == "off" then
    return nil
  end
  if not (d.bufnr and d.lnum and vim.api.nvim_buf_is_valid(d.bufnr)) then
    return text -- not a diagnostic of a buffer: nothing to place it against
  end
  if mode == "cursor" and not on_cursor(d) then
    if d.severity > vim.diagnostic.severity.WARN then
      return nil
    end
    text = compact(d, text)
  end
  local avail = room(d)
  if on_cursor(d) and M.needs_block(d, text, avail) then
    return nil -- drawn under the line by M.block_draw
  end
  if avail < 6 then
    return nil
  end
  return trunc(text, avail)
end

-- A message under a long cursor line ----------------------------------------------------------
-- Beside a long line (or one with inlay hints) the cursor line's message started so far right that a few
-- characters were left (`× expecte`). When less than MIN_INLINE columns are left and the message does not fit
-- whole, it is not drawn at the end of the line; M.block_draw puts it in a virt_lines block under the
-- line instead, wrapped at words to the window, indented like the code. Other lines keep the compact form.
local MIN_INLINE = 20
local MAX_BLOCK_LINES = 6
local block_ns = vim.api.nvim_create_namespace("xynovim_diag_block")
M.block_ns = block_ns

--- Whether `text` of `d` (a diagnostic on the cursor line) goes under the line.
function M.needs_block(d, text, avail)
  avail = avail or room(d)
  return avail < MIN_INLINE and vim.fn.strdisplaywidth(text) > avail
end

--- Wrap `text` at words to `width` cells (a word longer than the width is cut).
local function wrap(text, width)
  local lines, cur = {}, ""
  for word in text:gmatch("%S+") do
    while vim.fn.strdisplaywidth(word) > width do
      local cut = vim.fn.strcharpart(word, 0, width)
      if cur ~= "" then
        lines[#lines + 1] = cur
        cur = ""
      end
      lines[#lines + 1] = cut
      word = vim.fn.strcharpart(word, vim.fn.strchars(cut))
    end
    if cur == "" then
      cur = word
    elseif vim.fn.strdisplaywidth(cur .. " " .. word) <= width then
      cur = cur .. " " .. word
    else
      lines[#lines + 1] = cur
      cur = word
    end
  end
  if cur ~= "" then
    lines[#lines + 1] = cur
  end
  return lines
end

local SEV_HL = {
  "DiagnosticVirtualTextError",
  "DiagnosticVirtualTextWarn",
  "DiagnosticVirtualTextInfo",
  "DiagnosticVirtualTextHint",
}

--- Draw (or clear) the blocks of `buf`'s cursor row.
function M.block_draw(buf)
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  vim.api.nvim_buf_clear_namespace(buf, block_ns, 0, -1)
  local mode = M.diag_mode()
  local win = vim.fn.bufwinid(buf)
  if mode == "off" or win == -1 then
    return
  end
  local row = vim.api.nvim_win_get_cursor(win)[1] - 1
  local diags = vim.diagnostic.get(buf, { lnum = row })
  if #diags == 0 then
    return
  end
  local info = vim.fn.getwininfo(win)[1]
  local line = vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or ""
  local indent =
    math.min(vim.fn.strdisplaywidth((line:match("^%s*"):gsub("\t", string.rep(" ", vim.bo[buf].tabstop)))), 24)
  local width = info.width - info.textoff - indent - 3
  if width < 12 then
    indent = 0
    width = info.width - info.textoff - 3
  end
  if width < 8 then
    return
  end
  local ux = require("config.ux")
  local virt = {}
  local seen_text = {}
  for _, d in ipairs(diags) do
    local text = ux.base_text(d)
    if text and not seen_text[text] and M.needs_block(d, text) then
      seen_text[text] = true
      local g = glyphs()[d.severity] or "●"
      local hl = SEV_HL[d.severity] or SEV_HL[4]
      local lines = wrap(text, width)
      if #lines > MAX_BLOCK_LINES then
        lines = vim.list_slice(lines, 1, MAX_BLOCK_LINES)
        lines[#lines] = trunc(lines[#lines] .. " …", width)
      end
      for i, l in ipairs(lines) do
        virt[#virt + 1] = { { string.rep(" ", indent), "Normal" }, { (i == 1 and g or " ") .. " ", hl }, { l, hl } }
      end
    end
  end
  if #virt > 0 then
    vim.api.nvim_buf_set_extmark(buf, block_ns, row, 0, { virt_lines = virt, virt_lines_above = false, priority = 200 })
  end
end

local last_row = {}

-- Incremental cursor-mode redraw ---------------------------------------------------------------
-- A cursor move used to call vim.diagnostic.show(nil, buf): every diagnostic of the buffer was
-- formatted again (room() asks for the diagnostics of the line each time: quadratic) and every handler
-- (signs, underline, virtual text) redrew everything. Only the lines whose shape depends on the cursor
-- row change: the row the cursor left and the row it entered (and multi-line diagnostics covering them).
-- The built-in virtual_text handler is wrapped to remember what it was given; the extmarks of those few
-- lines are then rewritten in place (same extmark ids, so Neovim's own restore-after-edit cache stays valid).
local vt_state = {} -- [diagnostic namespace][buf] = { lines = {lnum -> diagnostics}, multi = {...}, opts, row }
local vt_wrapped = false

local function vt_cursor_row(buf)
  local win = vim.fn.bufwinid(buf)
  if win == -1 then
    return nil
  end
  return vim.api.nvim_win_get_cursor(win)[1] - 1
end

local function vt_incremental_ok(opts)
  -- what the wrapper can re-create faithfully: a plain virtual_text table without current_line/source
  return type(opts) == "table" and opts.current_line == nil and not opts.source
end

local function vt_wrap()
  if vt_wrapped then
    return
  end
  vt_wrapped = true
  local orig = vim.diagnostic.handlers.virtual_text
  vim.diagnostic.handlers.virtual_text = {
    show = function(namespace, bufnr, diagnostics, opts)
      orig.show(namespace, bufnr, diagnostics, opts)
      vt_state[namespace] = vt_state[namespace] or {}
      if not vt_incremental_ok(opts and opts.virtual_text) then
        vt_state[namespace][bufnr] = nil
        return
      end
      local lines, multi = {}, {}
      for _, d in ipairs(diagnostics) do
        local l = lines[d.lnum]
        if not l then
          l = {}
          lines[d.lnum] = l
        end
        l[#l + 1] = d
        if (d.end_lnum or d.lnum) > d.lnum then
          multi[#multi + 1] = d
        end
      end
      vt_state[namespace][bufnr] =
        { lines = lines, multi = multi, opts = opts.virtual_text, row = vt_cursor_row(bufnr) }
    end,
    hide = function(namespace, bufnr)
      orig.hide(namespace, bufnr)
      if vt_state[namespace] then
        vt_state[namespace][bufnr] = nil
      end
    end,
  }
end

local VT_HL = {
  [vim.diagnostic.severity.ERROR] = "DiagnosticVirtualTextError",
  [vim.diagnostic.severity.WARN] = "DiagnosticVirtualTextWarn",
  [vim.diagnostic.severity.INFO] = "DiagnosticVirtualTextInfo",
  [vim.diagnostic.severity.HINT] = "DiagnosticVirtualTextHint",
}

--- The chunks of one line's virtual text, as Neovim's own handler draws them. 0.12 exposes that function
--- (vim.diagnostic._get_virt_text_chunks); 0.13 made it local, so it is restated here.
--- tests/diag-cursor-incremental_spec.lua compares the result with a full vim.diagnostic.show.
local function vt_chunks(diags, opts)
  if vim.diagnostic._get_virt_text_chunks then
    return vim.diagnostic._get_virt_text_chunks(diags, opts)
  end
  if #diags == 0 then
    return
  end
  local prefix, suffix = opts.prefix or "■", opts.suffix or ""
  local chunks = { { string.rep(" ", opts.spacing or 4) } }
  for i, d in ipairs(diags) do
    local p = prefix
    if type(prefix) == "function" then
      p = prefix(d, i, #diags) or ""
    end
    chunks[#chunks + 1] = { p, VT_HL[d.severity] }
  end
  local last = diags[#diags]
  if last.message then
    if type(suffix) == "function" then
      suffix = suffix(last) or ""
    end
    chunks[#chunks + 1] =
      { (" %s%s"):format(last.message:gsub("\r", ""):gsub("\n", "  "), suffix), VT_HL[last.severity] }
    return chunks
  end
end

--- Redraw the virtual text of line `l` of one remembered (namespace, buffer) with the current cursor.
local function vt_redraw_line(buf, vns, st, l)
  local diags = st.lines[l] or {}
  local fmt = st.opts.format
  if fmt then
    local out = {}
    for _, d in ipairs(diags) do
      local message = fmt(d)
      if message ~= nil then
        local c = vim.deepcopy(d, true)
        c.message = message
        out[#out + 1] = c
      end
    end
    diags = out
  end
  local chunks = vim.api.nvim_buf_line_count(buf) > l and vt_chunks(diags, st.opts) or nil
  local marks = vim.api.nvim_buf_get_extmarks(buf, vns, { l, 0 }, { l, -1 }, {})
  local id = marks[1] and marks[1][1]
  if not chunks and not id then
    return
  end
  vim.api.nvim_buf_set_extmark(buf, vns, l, 0, {
    id = id,
    hl_mode = st.opts.hl_mode or "combine",
    virt_text = chunks or { { "" } }, -- (an emptied line keeps its mark: the built-in cache would restore a deleted one)
    virt_text_pos = st.opts.virt_text_pos,
    virt_text_hide = st.opts.virt_text_hide,
    virt_text_win_col = st.opts.virt_text_win_col,
  })
end

--- The cursor of `buf` moved: rewrite only the lines whose text depends on it. Returns false when the
--- buffer has to be redrawn the long way (vim.diagnostic.show) instead.
local function vt_refresh(buf)
  local now = vt_cursor_row(buf)
  if now == nil then
    return false
  end
  local touched = false
  for namespace, bufs in pairs(vt_state) do
    local st = bufs[buf]
    if st then
      local ns = vim.diagnostic.get_namespace(namespace)
      local vns = ns and ns.user_data and ns.user_data.virt_text_ns
      if not vns or st.row == nil then
        return false
      end
      local old = st.row
      if old ~= now then
        local set = { [old] = true, [now] = true }
        for _, d in ipairs(st.multi) do
          local e = d.end_lnum or d.lnum
          if (old >= d.lnum and old <= e) or (now >= d.lnum and now <= e) then
            set[d.lnum] = true
          end
        end
        for l in pairs(set) do
          vt_redraw_line(buf, vns, st, l)
        end
        st.row = now
      end
      touched = true
    end
  end
  if not touched then
    return false
  end
  for namespace in pairs(vim.diagnostic.get_namespaces()) do
    if
      not (vt_state[namespace] and vt_state[namespace][buf])
      and next(vim.diagnostic.count(buf, { namespace = namespace }))
    then
      return false -- a namespace the wrapper could not follow: draw the long way
    end
  end
  return true
end
M._vt_refresh = vt_refresh

-- Hints (item 1) ----------------------------------------------------------------------------------

-- rust-analyzer settings behind each kind: { path in `inlayHints`, on value, off value }
M.HINT_KINDS = {
  types = {
    label = "T",
    long = "types",
    { "typeHints", "enable", true, false },
    { "chainingHints", "enable", true, false },
    { "closureReturnTypeHints", "enable", "with_block", "never" },
  },
  params = {
    label = "P",
    long = "params",
    { "parameterHints", "enable", true, false },
  },
  lifetimes = {
    label = "L",
    long = "lifetimes",
    { "lifetimeElisionHints", "enable", "skip_trivial", "never" },
  },
}
M.HINT_ORDER = { "types", "params", "lifetimes" }

--- Hints shown in this buffer by either renderer (inline built-in, or end-of-line, item 16).
function M.hints_enabled(buf)
  buf = (buf == nil or buf == 0) and vim.api.nvim_get_current_buf() or buf
  return vim.lsp.inlay_hint.is_enabled({ bufnr = buf }) or require("config.eolhints").is_active(buf)
end

function M.hint_style()
  return require("config.eolhints").is_active(0) and "eol" or "inline"
end

-- Defaults, calmer than "everything on": types and parameter names are shown; lifetime-elision hints
-- (`'self`, `'_`) are not. rust-analyzer's own default for lifetimeElisionHints is "never"
-- (https://rust-analyzer.github.io/book/configuration.html, read 2026-11-12) and they appear on nearly every
-- `&self` method. `:Hints lifetimes` / vim.g.xynovim_hints = { lifetimes = true } turn them on.
M.HINT_DEFAULTS = { types = true, params = true, lifetimes = false }

function M.hint_state()
  local st = vim.g.xynovim_hints
  local out = {}
  for _, k in ipairs(M.HINT_ORDER) do
    local v
    if type(st) == "table" then
      v = st[k]
    end
    if v == nil then
      v = M.HINT_DEFAULTS[k]
    end
    out[k] = v == true
  end
  return out
end

--- Whether the kinds are the defaults.
function M.hint_state_is_default(st)
  st = st or M.hint_state()
  for _, k in ipairs(M.HINT_ORDER) do
    if st[k] ~= M.HINT_DEFAULTS[k] then
      return false
    end
  end
  return true
end

-- Parameter-name hints: rust-analyzer has a switch for them (parameterHints.enable) but none for "only when the
-- argument does not say it already". An argument that is a plain name or a field path (`user.id`), or a string
-- literal, names its meaning itself; the hint (`id:`) is noise there. Numbers, booleans, closures, calls and
-- other expressions keep theirs (`connect(5000)` -> `timeout_ms:`). `vim.g.xynovim_hints_params = "all"` keeps
-- every parameter hint.
local function argument_text(buf, pos)
  local line = vim.api.nvim_buf_get_lines(buf, pos.line, pos.line + 1, false)[1]
  if not line then
    return nil
  end
  local rest = line:sub(pos.character + 1)
  local depth = 0
  for i = 1, #rest do
    local c = rest:sub(i, i)
    if c == "(" or c == "[" or c == "{" then
      depth = depth + 1
    elseif c == ")" or c == "]" or c == "}" then
      if depth == 0 then
        return vim.trim(rest:sub(1, i - 1))
      end
      depth = depth - 1
    elseif c == "," and depth == 0 then
      return vim.trim(rest:sub(1, i - 1))
    end
  end
  return nil -- the argument continues on the next line: it is an expression, keep the hint
end

--- True when the argument at `pos` explains itself (see above).
function M.self_explanatory_argument(text)
  if not text or text == "" then
    return false
  end
  text = text:gsub("^&%s*mut%s+", ""):gsub("^&%s*", ""):gsub("^%*", "")
  if text == "true" or text == "false" then
    return false -- a bare boolean is the case parameter hints are for
  end
  return text:match("^[%a_][%w_]*$") ~= nil
    or text:match("^[%a_][%w_]*%.[%a_][%w_%.]*$") ~= nil
    or text:match('^"[^"]*"$') ~= nil
end

--- Drop the parameter hints (kind 2) of self-explanatory arguments from an inlayHint answer.
function M.filter_param_hints(buf, hints)
  if vim.g.xynovim_hints_params == "all" or type(hints) ~= "table" then
    return hints
  end
  local out = {}
  for _, h in ipairs(hints) do
    local keep = true
    if h.kind == 2 and h.position then
      keep = not M.self_explanatory_argument(argument_text(buf, h.position))
    end
    if keep then
      out[#out + 1] = h
    end
  end
  return out
end

--- Wrap `client:request` of a rust-analyzer client so textDocument/inlayHint answers are filtered (both
--- renderers, the built-in inline one and the end-of-line one, ask through it). Idempotent.
function M.wrap_hint_requests(client)
  if client._xynovim_hint_filter or type(client.request) ~= "function" then
    return
  end
  client._xynovim_hint_filter = true
  local orig = client.request
  client.request = function(self, method, params, handler, bufnr)
    if method == "textDocument/inlayHint" and type(handler) == "function" then
      local inner = handler
      handler = function(err, res, ctx, ...)
        if not err and type(res) == "table" then
          local b = (ctx and ctx.bufnr) or bufnr
          if b and vim.api.nvim_buf_is_valid(b) then
            local ok, filtered = pcall(M.filter_param_hints, b, res)
            if ok then
              res = filtered
            end
          end
        end
        return inner(err, res, ctx, ...)
      end
    end
    return orig(self, method, params, handler, bufnr)
  end
end

--- The `inlayHints` settings for a kind state (pure; what the server is told).
function M.hint_settings(state)
  local out = {}
  for _, k in ipairs(M.HINT_ORDER) do
    for _, e in ipairs(M.HINT_KINDS[k]) do
      out[e[1]] = out[e[1]] or {}
      out[e[1]][e[2]] = state[k] and e[3] or e[4]
    end
  end
  return out
end

local function apply_client(client)
  if type(client.settings) ~= "table" then
    return false
  end
  local ra = client.settings["rust-analyzer"] or {}
  ra.inlayHints = vim.tbl_deep_extend("force", ra.inlayHints or {}, M.hint_settings(M.hint_state()))
  client.settings["rust-analyzer"] = ra
  client:notify("workspace/didChangeConfiguration", { settings = vim.empty_dict() })
  return true
end

--- Tell every running rust-analyzer the current kinds, then re-request the hints.
function M.apply_hints()
  for _, c in ipairs(vim.lsp.get_clients({ name = "rust-analyzer" })) do
    apply_client(c)
  end
  vim.defer_fn(function()
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
      if
        vim.api.nvim_buf_is_loaded(b)
        and #vim.lsp.get_clients({ bufnr = b, method = "textDocument/inlayHint" }) > 0
      then
        if require("config.eolhints").is_active(b) then
          require("config.eolhints").refresh(b)
        elseif vim.lsp.inlay_hint.is_enabled({ bufnr = b }) then
          pcall(vim.lsp.inlay_hint.enable, false, { bufnr = b })
          pcall(vim.lsp.inlay_hint.enable, true, { bufnr = b })
        end
      end
    end
  end, 150)
end

--- :Hints [types|params|lifetimes|all|on|off|status]
--- @return string  the state line
function M.hints(arg)
  arg = vim.trim(arg or "")
  local st = M.hint_state()
  -- the master switch is per buffer, like LazyVim's <leader>uh; the kinds are the server's
  local buf = { bufnr = 0 }
  local eol = require("config.eolhints")
  local master = M.hints_enabled(0)
  -- the style outlives the switch: after `:Hints eol`, `:Hints off` and `:Hints on` come back as eol
  local function turn_on()
    if vim.g.xynovim_hints_style == "eol" then
      eol.enable(0)
    else
      vim.lsp.inlay_hint.enable(true, buf)
    end
  end
  local function turn_off()
    eol.disable(0)
    vim.lsp.inlay_hint.enable(false, buf)
  end
  if arg == "" or arg == "all" or arg == "toggle" then
    if master then
      turn_off()
    else
      turn_on()
    end
  elseif arg == "eol" then
    vim.g.xynovim_hints_style = "eol"
    eol.enable(0)
  elseif arg == "inline" then
    vim.g.xynovim_hints_style = "inline"
    eol.disable(0)
    vim.lsp.inlay_hint.enable(true, buf)
  elseif arg == "on" then
    turn_on()
    for _, k in ipairs(M.HINT_ORDER) do
      st[k] = true
    end
  elseif arg == "off" then
    turn_off()
  elseif M.HINT_KINDS[arg] then
    st[arg] = not st[arg]
    if not master then
      turn_on()
    end
  elseif arg ~= "status" then
    return "Hints: unknown argument '" .. arg .. "' (types, params, lifetimes, eol, inline, on, off, status)"
  end
  vim.g.xynovim_hints = st
  if arg ~= "status" and arg ~= "" and arg ~= "all" and arg ~= "toggle" and arg ~= "off" then
    M.apply_hints()
  end
  return M.hints_line()
end

function M.hints_line()
  local st = M.hint_state()
  local parts = {}
  for _, k in ipairs(M.HINT_ORDER) do
    parts[#parts + 1] = k .. " " .. (st[k] and "on" or "off")
  end
  return "inlay hints "
    .. (M.hints_enabled(0) and (M.hint_style() == "eol" and "on, end of line" or "on") or "off")
    .. " ("
    .. table.concat(parts, ", ")
    .. ")"
end

--- Statusline text for rust buffers: "" when everything is at its default and the window is
--- narrow, "hints TPL" otherwise; letters of switched-off kinds are replaced by "-".
function M.hints_status(width)
  if vim.bo.filetype ~= "rust" then
    return ""
  end
  width = width or M.width()
  local st = M.hint_state()
  local letters, full = {}, M.hint_state_is_default(st)
  for _, k in ipairs(M.HINT_ORDER) do
    letters[#letters + 1] = st[k] and M.HINT_KINDS[k].label or "-"
  end
  if not M.hints_enabled(0) then
    return "hints off"
  end
  local eolmark = M.hint_style() == "eol" and " eol" or ""
  if full and width < 110 then
    return eolmark ~= "" and "hints eol" or ""
  end
  return "hints " .. table.concat(letters) .. eolmark
end

-- Statusline state: sandbox / guard / history ------------------------------------------------------

--- Sandbox of the 99 agent: shown only once the module is loaded (never loads it).
--- @return string text, string hl
function M.sandbox_status(width)
  local sb = package.loaded["xyno_sandbox"]
  if not sb or type(sb.statusline) ~= "function" then
    return "", "XynoStatusMuted"
  end
  local text = sb.statusline()
  if (width or M.width()) < 80 then
    text = text:gsub("^sandbox: ", "sb ")
  end
  local hl = type(sb.statusline_hl) == "function" and sb.statusline_hl() or "DiagnosticOk"
  local map = {
    DiagnosticOk = "XynoStatusOk",
    DiagnosticWarn = "XynoStatusWarn",
    DiagnosticError = "XynoStatusError",
    DiagnosticHint = "XynoStatusBusy",
  }
  return text, map[hl] or hl
end

--- Disk guard of auto-save: the current buffer changed (or vanished) on disk, so auto-save is
--- paused for it. Empty otherwise.
function M.guard_status(width)
  local b = vim.api.nvim_get_current_buf()
  if vim.b[b].xyno_guard_warned == nil or vim.b[b].xyno_guard_warned == vim.NIL then
    return "", "XynoStatusMuted"
  end
  return (width or M.width()) < 80 and "guard!" or "guard: auto-save paused", "XynoStatusWarn"
end

--- Local history: a snapshot failure of this session's repositories ("history: FAILING"), else
--- empty (a healthy history needs no statusline space; :checkhealth and :LocalHistory say more).
function M.history_status(width)
  local h = package.loaded["xyno_history"]
  if not h or type(h.status) ~= "function" then
    return "", "XynoStatusMuted"
  end
  local ok, st = pcall(h.status)
  if not ok then
    return "", "XynoStatusMuted"
  end
  for _, row in pairs(st) do
    if row.failing then
      return (width or M.width()) < 80 and "hist!" or "history: failing", "XynoStatusError"
    end
  end
  return "", "XynoStatusMuted"
end

-- lualine ------------------------------------------------------------------------------------------

-- Minimum columns for a component to be drawn; below it the component is dropped. The order is
-- the order they disappear in: clock, progress, git diff / noice, branch, root dir, location,
-- filetype icon. The mode (a letter below 70), the filename and the server state never go.
M.PRIORITY = {
  clock = 120,
  progress = 100,
  diff = 100,
  noice = 100,
  lazy = 100,
  branch = 90,
  root = 85,
  diagnostics = 70,
  location = 70,
  ficon = 64,
  hints = 100,
  sandbox = 70,
  guard = 70,
  history = 70,
}

local function wide(name)
  return function()
    return M.width() >= M.PRIORITY[name] and not require("config.statusline_fit").dropped(name)
  end
end

--- Return `component` (a string name or a table) with a width condition added.
local function guard(component, name)
  local w = wide(name)
  if type(component) == "string" then
    return { component, cond = w }
  elseif type(component) == "function" then
    return { component, cond = w }
  end
  local c = vim.deepcopy(component)
  local old = c.cond
  c.cond = function()
    return w() and (old == nil or old())
  end
  return c
end

--- Rewrite lualine opts (LazyVim's layout) into the narrow-window priority collapse and add the
--- state components. Idempotent per opts table.
function M.lualine(opts)
  if opts._xyno_ui then
    return opts
  end
  opts._xyno_ui = true
  local s = opts.sections
  local function each(list, fn)
    for i, c in ipairs(list or {}) do
      list[i] = fn(c, i) or c
    end
  end
  -- mode: one letter when narrow
  s.lualine_a = {
    {
      "mode",
      fmt = function(str)
        return M.width() < 70 and str:sub(1, 1) or str
      end,
    },
  }
  each(s.lualine_b, function(c)
    return c == "branch" and guard(c, "branch") or nil
  end)
  local pretty
  each(s.lualine_c, function(c)
    if type(c) == "table" and c[1] == "diagnostics" then
      return guard(c, "diagnostics")
    elseif type(c) == "table" and c[1] == "filetype" then
      return guard(c, "ficon")
    elseif type(c) == "table" and type(c[1]) == "function" and c.color then
      return guard(c, "root") -- LazyVim.lualine.root_dir() (a function with a colour)
    elseif type(c) == "table" and type(c[1]) == "function" and _G.LazyVim and LazyVim.lualine then
      -- LazyVim.lualine.pretty_path(): the file name never goes, the path in front of it shrinks
      -- (3 parent folders, then 2, then none: pretty_path's own length=1 drops the name)
      pretty = pretty or {}
      local keep = vim.deepcopy(c)
      local function name_only(self)
        local name = vim.fn.expand("%:t")
        if name == "" then
          return ""
        end
        return LazyVim.lualine.format(self, name, vim.bo.modified and "MatchParen" or "Bold")
          .. (vim.bo.readonly and " RO" or "")
      end
      keep[1] = function(self)
        local w = M.width()
        local bare = name_only(self)
        if bare == "" then
          return ""
        end
        local forms = { full = bare, short = bare, none = bare }
        if w >= 80 then
          local len = w >= 100 and 3 or 2
          pretty[len] = pretty[len] or LazyVim.lualine.pretty_path({ length = len })
          forms.full = pretty[len](self)
          forms.short = vim.fn.expand("%:.:h") ~= "." and ("…/" .. bare) or bare
        end
        -- config/statusline_fit.lua puts a shorter form in when the line does not fit; and if anything has to be
        -- cut after that, it is what follows the name
        return require("config.statusline_fit").path(forms) .. "%<"
      end
      return keep
    elseif type(c) == "table" and c[1] == "navic" then
      local crumbs = vim.deepcopy(c)
      crumbs.fmt = function(str)
        return require("config.statusline_fit").crumbs(str)
      end
      return crumbs
    end
  end)
  each(s.lualine_x, function(c)
    if type(c) == "table" and c[1] == "diff" then
      return guard(c, "diff")
    elseif type(c) == "table" and (type(c[1]) == "function" or c[1] == "lazy") then
      return guard(c, "noice") -- profiler, noice command / mode, dap, plugin updates
    end
  end)
  each(s.lualine_y, function(c)
    if type(c) == "table" and c[1] == "progress" then
      return guard(c, "progress")
    elseif type(c) == "table" and c[1] == "location" then
      return guard(c, "location")
    end
  end)
  each(s.lualine_z, function(c)
    return guard(c, "clock")
  end)
  return opts
end

--- Components to append to lualine_x: hints, sandbox, guard, history. Each hides on its own when
--- there is nothing to say or the window is narrow.
function M.lualine_x_components()
  local function item(fn, name)
    local function text()
      local t = fn(M.width())
      return type(t) == "string" and t or ""
    end
    return {
      function()
        return (fn(M.width()))
      end,
      cond = function()
        return M.width() >= M.PRIORITY[name] and text() ~= ""
      end,
      color = function()
        local _, hl = fn(M.width())
        return hl
      end,
    }
  end
  return {
    {
      function()
        return M.hints_status()
      end,
      cond = function()
        if require("config.statusline_fit").dropped("hints") then
          return false
        end
        return M.hints_status() ~= "" and (M.width() >= M.PRIORITY.hints or not M.hints_enabled(0))
      end,
      color = function()
        return M.hints_enabled(0) and "XynoStatusMuted" or "XynoStatusWarn"
      end,
    },
    item(M.guard_status, "guard"),
    item(M.history_status, "history"),
    item(M.sandbox_status, "sandbox"),
  }
end

-- Popup windows ---------------------------------------------------------------------------------------

M.POPUP_FILETYPES = { ["xyno-sandbox"] = true, ["xyno-history"] = true, ["xyno-guard"] = true, ["xyno-macros"] = true }

local WINHL =
  "NormalFloat:XynoPopupNormal,FloatBorder:XynoPopupBorder,FloatTitle:XynoPopupTitle,FloatFooter:XynoPopupFooter"

--- Put a plugin popup window on the Xyno* groups (no-op for any other window).
function M.style_popup(win)
  if not vim.api.nvim_win_is_valid(win) then
    return false
  end
  local buf = vim.api.nvim_win_get_buf(win)
  if not M.POPUP_FILETYPES[vim.bo[buf].filetype] or vim.api.nvim_win_get_config(win).relative == "" then
    return false
  end
  vim.wo[win].winhighlight = WINHL
  -- a long line (a path, a rule) wraps at a word with a small hanging indent instead of at the cell
  -- where it ran out, which cut words in half and put the continuation under the label (seen on the
  -- real sandbox policy window)
  vim.wo[win].linebreak = true
  vim.wo[win].breakindent = true
  vim.wo[win].breakindentopt = "shift:4"
  return true
end

-- Setup ----------------------------------------------------------------------------------------------------

function M.setup()
  vt_wrap()
  local group = vim.api.nvim_create_augroup("xynovim_ui", { clear = true })

  vim.api.nvim_create_user_command("Hints", function(o)
    vim.notify(M.hints(o.args))
  end, {
    nargs = "?",
    desc = "Inlay hints: toggle, or switch one kind (types, params, lifetimes) on/off",
    complete = function()
      return { "types", "params", "lifetimes", "eol", "inline", "on", "off", "status" }
    end,
  })

  vim.api.nvim_create_user_command("DiagnosticsView", function(o)
    local a = vim.trim(o.args)
    if a == "cursor" or a == "all" or a == "off" then
      vim.g.xynovim_diagnostics = a
      vim.diagnostic.show()
    elseif a ~= "" then
      return vim.notify("DiagnosticsView: cursor, all or off", vim.log.levels.WARN)
    end
    vim.notify("inline diagnostics: " .. M.diag_mode())
  end, {
    nargs = "?",
    desc = "Inline diagnostics: cursor (full on the cursor line, compact elsewhere), all, off",
    complete = function()
      return { "cursor", "all", "off" }
    end,
  })

  vim.api.nvim_create_user_command("XynoIcons", function(o)
    local a = vim.trim(o.args)
    if a == "nerd" or a == "ascii" or a == "auto" then
      vim.g.xynovim_icons = a
      M.apply_icons()
      local rebuilt = require("config.ui_chrome").refresh()
      vim.notify(
        "icons: "
          .. M.icon_mode()
          .. (a ~= "auto" and "" or " (auto)")
          .. "; rebuilt now: signs, "
          .. table.concat(rebuilt, ", ")
          .. ". Read at startup only: the tree's expander arrows, git and diagnostic symbols"
      )
    elseif a ~= "" then
      return vim.notify("XynoIcons: nerd, ascii or auto", vim.log.levels.WARN)
    else
      M.fonts_forget() -- asking again is how a font installed meanwhile is noticed
      M.font_hint_async(function(hint)
        vim.notify("icons: " .. M.icon_mode() .. (hint and ("\n" .. hint) or ""))
      end)
    end
  end, {
    nargs = "?",
    desc = "Icon set: nerd, ascii (no Nerd Font needed) or auto",
    complete = function()
      return { "nerd", "ascii", "auto" }
    end,
  })

  vim.api.nvim_create_user_command("IslandContrast", function(o)
    local a = vim.trim(o.args)
    if a == "normal" or a == "high" then
      vim.g.xynovim_contrast = a
      if vim.g.colors_name then
        pcall(vim.cmd.colorscheme, vim.g.colors_name)
      end
    elseif a ~= "" then
      return vim.notify("IslandContrast: normal or high", vim.log.levels.WARN)
    end
    vim.notify("contrast: " .. (vim.g.xynovim_contrast or "normal"))
  end, {
    nargs = "?",
    desc = "Island Dark contrast: normal or high (muted text lifted to 7:1)",
    complete = function()
      return { "normal", "high" }
    end,
  })

  -- hints: kinds survive a rust-analyzer (re)start
  vim.api.nvim_create_autocmd("LspAttach", {
    group = group,
    callback = function(args)
      local c = vim.lsp.get_client_by_id(args.data.client_id)
      if c and c.name == "rust-analyzer" then
        if vim.g.xynovim_hints_style == "eol" then
          -- after LazyVim's own enable on this event: take the buffer over
          vim.defer_fn(function()
            if vim.api.nvim_buf_is_valid(args.buf) then
              require("config.eolhints").enable(args.buf)
            end
          end, 300)
        end
        M.wrap_hint_requests(c)
        if not M.hint_state_is_default() then
          apply_client(c)
        end
      end
    end,
  })

  -- diagnostics: the cursor line changed, so the cursor-line-first text moves with it; a resize
  -- changes the room a line has. Debounced (item 11): holding j does not redraw per line.
  local timer = assert(vim.uv.new_timer())
  local pending = {} -- buf -> "cursor" (only the lines around the cursor changed) | "full" (a resize: every line)
  local function flush()
    for buf, kind in pairs(pending) do
      if vim.api.nvim_buf_is_valid(buf) and vim.api.nvim_buf_is_loaded(buf) then
        local done = false
        if kind == "cursor" then
          local ok, r = pcall(vt_refresh, buf)
          done = ok and r
        end
        if not done then
          pcall(vim.diagnostic.show, nil, buf)
        end
        pcall(M.block_draw, buf)
      end
    end
    pending = {}
  end
  local function later(buf, full)
    pending[buf] = (full or pending[buf] == "full") and "full" or "cursor"
    timer:stop()
    timer:start(vim.fn.mode():find("^[iR]") and 120 or 30, 0, vim.schedule_wrap(flush))
  end
  vim.api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI" }, {
    group = group,
    callback = function(args)
      if M.diag_mode() ~= "cursor" then
        return
      end
      local row = vim.api.nvim_win_get_cursor(0)[1]
      if last_row[args.buf] == row then
        return
      end
      last_row[args.buf] = row
      if next(vim.diagnostic.count(args.buf)) ~= nil then
        later(args.buf)
      end
    end,
  })
  vim.api.nvim_create_autocmd("DiagnosticChanged", {
    group = group,
    callback = function(args)
      if args.buf and vim.api.nvim_buf_is_valid(args.buf) then
        vim.schedule(function()
          pcall(M.block_draw, args.buf)
        end)
      end
    end,
  })
  vim.api.nvim_create_autocmd({ "VimResized", "WinResized" }, {
    group = group,
    callback = function()
      for _, w in ipairs(vim.api.nvim_list_wins()) do
        local b = vim.api.nvim_win_get_buf(w)
        if next(vim.diagnostic.count(b)) ~= nil then
          later(b, true)
        end
      end
    end,
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    group = group,
    callback = function(args)
      last_row[args.buf] = nil
      pending[args.buf] = nil
    end,
  })

  -- popups
  vim.api.nvim_create_autocmd({ "BufWinEnter", "WinNew", "FileType" }, {
    group = group,
    callback = function()
      vim.schedule(function()
        for _, w in ipairs(vim.api.nvim_list_wins()) do
          M.style_popup(w)
        end
      end)
    end,
  })

  vim.api.nvim_create_autocmd("ColorScheme", { group = group, callback = M.apply_signs })
  M.apply_icons()
  require("config.ui_chrome").setup()
end

return M
