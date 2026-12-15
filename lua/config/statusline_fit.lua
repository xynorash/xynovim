-- The statusline never cuts the file name.
--
-- Neovim shortens a line that is too long at its first `%<`, which lualine puts before the path: at 93 columns
-- (a default Ghostty window) a cursor inside a nested symbol made the breadcrumb long enough to eat the file
-- name. So lualine's finished line is measured, and when it does not fit it is built again with less in it:
--   1. the breadcrumb drops its outer symbols ("… › fn name"), keeping the innermost one
--   2. the directories in front of the file name collapse to "…/"
--   3. git diff, messages, progress, location and clock go
--   4. the innermost symbol is shortened, then dropped
--   5. no directory at all, then no branch / project root, then no file icon, diagnostics or hints
-- The mode, the file name and the server state always stay. As a last resort (a name longer than the line
-- itself can hold) the truncation point is moved behind the file name, so what is cut is what follows it.
local M = {}

--- What the components read and leave while a line is built.
M.state = {
  level = 0, -- 0..#DROP stages, see `drops`
  path = nil, -- { full, short, none }: the forms of the path component of this build
  crumbs = nil, -- nvim-navic's symbols of this build
}

-- The path and the breadcrumb are written between these, so that a shorter form can be put in the finished line
-- without building it again (control characters: no statusline has them).
local PATH = { "\1", "\2" }
local CRUMBS = { "\3", "\4" }

-- component name (config/ui.lua PRIORITY) -> the level from which it is left out
local DROP = {
  diff = 1,
  noice = 1,
  lazy = 1,
  progress = 1,
  location = 1,
  clock = 1,
  branch = 2,
  root = 2,
  ficon = 3,
  diagnostics = 3,
  hints = 3,
}

--- Is the component `name` left out of the line being built?
function M.dropped(name)
  local at = DROP[name]
  return at ~= nil and M.state.level >= at
end

--- The path component's text: `full`, and what it may become when the line does not fit ("…/name", "name").
---@param forms { full: string, short: string, none: string }
function M.path(forms)
  M.state.path = forms
  return PATH[1] .. forms.full .. PATH[2]
end

--- The breadcrumb component's text (lualine `fmt`).
function M.crumbs(full)
  local ok, navic = pcall(require, "nvim-navic")
  local data = ok and navic.get_data()
  if not (data and #data > 0) or full == "" then
    return full
  end
  M.state.crumbs = data
  return CRUMBS[1] .. full .. CRUMBS[2]
end

--- Display cells of a piece of statusline (highlight items and click regions take none).
function M.width(s)
  s = s:gsub("%%=", ""):gsub("%%<", ""):gsub("[\1-\4]", "")
  local ok, r = pcall(vim.api.nvim_eval_statusline, s, { maxwidth = 10000 })
  if ok then
    return r.width
  end
  -- not valid statusline syntax (some component's stray `%`): count the text without the items
  local text = s:gsub("%%#.-#", ""):gsub("%%%d*@.-@", ""):gsub("%%[%*TX]", ""):gsub("%%%%", "%%")
  return vim.fn.strdisplaywidth(text)
end

--- `line` with `text` in place of what stands between the two `marks` (the marks stay).
local function substitute(line, marks, text)
  local from = line:find(marks[1], 1, true)
  local to = from and line:find(marks[2], from + 1, true)
  if not to then
    return line
  end
  return line:sub(1, from) .. text .. line:sub(to)
end

local ELLIPSIS = "…"

--- The symbols `data` in at most `budget` cells, naming the innermost one: outer symbols go first, then its
--- name is cut. "" when not even that fits; with `keep` the shortest form is returned instead.
function M.shrink(data, budget, keep)
  local navic = require("nvim-navic")
  local function indicator(rest)
    return "%#NavicText#" .. ELLIPSIS .. "%*%#NavicSeparator# %*" .. rest
  end
  local function from(first)
    local part = navic.format_data(vim.list_slice(data, first))
    return first > 1 and indicator(part) or part
  end
  for first = 2, #data do
    local s = from(first)
    if M.width(s) <= budget then
      return s
    end
  end
  local last = from(#data)
  if keep or M.width(last) <= budget then
    return last
  end
  -- the innermost symbol alone is too long: cut its name
  local d = vim.deepcopy(data[#data])
  local room = budget - (M.width(last) - vim.fn.strdisplaywidth(d.name)) - 1
  if room < 4 or room >= vim.fn.strchars(d.name) then
    return ""
  end
  d.name = vim.fn.strcharpart(d.name, 0, room) .. ELLIPSIS
  local s = navic.format_data({ d })
  s = #data > 1 and indicator(s) or s
  return M.width(s) <= budget and s or ""
end

-- the steps, in order: the level of components left out, the form of the path, and whether the breadcrumb must
-- still name the innermost symbol
local STEPS = {
  { level = 0, path = "full", keep = true },
  { level = 0, path = "short", keep = true },
  { level = 1, path = "short", keep = true },
  { level = 1, path = "short", keep = false },
  { level = 1, path = "none", keep = false },
  { level = 2, path = "none", keep = false },
  { level = 3, path = "none", keep = false },
}

--- Build a line with `render` that fits `columns`. It is built once, and again only for a step that leaves out
--- more components; the path and the breadcrumb are shortened in the finished line.
---@param render fun(): string?
---@param columns integer
function M.fit(render, columns)
  local state = M.state
  local builds = {}
  local function build(level)
    if builds[level] == nil then
      state.level, state.path, state.crumbs = level, nil, nil
      builds[level] = { line = render() or false, path = state.path, crumbs = state.crumbs }
      state.level = 0
    end
    return builds[level]
  end
  local function done(line)
    return line and (line:gsub("[\1-\4]", ""))
  end
  local line
  for _, step in ipairs(STEPS) do
    local b = build(step.level)
    if not b.line then
      return nil
    end
    line = b.line
    if b.path then
      line = substitute(line, PATH, b.path[step.path])
    end
    local over = M.width(line) - columns
    if over <= 0 then
      return done(line)
    end
    if b.crumbs then
      -- what the breadcrumb may take: what it takes now, less what is too much
      local from, to = line:find(CRUMBS[1], 1, true), line:find(CRUMBS[2], 1, true)
      if from and to then
        local budget = M.width(line:sub(from + 1, to - 1)) - over
        line = substitute(line, CRUMBS, M.shrink(b.crumbs, budget, step.keep))
        if M.width(line) <= columns then
          return done(line)
        end
      end
    end
  end
  -- it cannot fit: cut behind the file name (its component ends in `%<`), not in front of it
  if line and select(2, line:gsub("%%<", "")) > 1 then
    line = line:gsub("%%<", "", 1)
  end
  return done(line)
end

--- Columns of the statusline being built (the current window is the one lualine draws for).
local function columns()
  return require("config.ui").width()
end

--- Wrap lualine's line builder (lua/plugins/lualine.lua). Idempotent.
function M.install()
  local lualine = require("lualine")
  if lualine._xynovim_fit then
    return
  end
  lualine._xynovim_fit = true
  local build = lualine.statusline
  lualine.statusline = function(focused)
    return M.fit(function()
      return build(focused)
    end, columns())
  end
end

return M
