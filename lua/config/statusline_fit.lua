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

--- What the components read while a line is built.
M.state = {
  level = 0, -- 0..#DROP stages, see `drops`
  budget = nil, -- cells the breadcrumb may take (nil: no limit)
  crumbs = nil, -- width the breadcrumb had in this build
  inner = nil, -- width of its shortest form that still names the innermost symbol
}

-- component name (config/ui.lua PRIORITY) -> the level from which it is left out
local DROP = {
  diff = 2,
  noice = 2,
  lazy = 2,
  progress = 2,
  location = 2,
  clock = 2,
  branch = 4,
  root = 4,
  ficon = 5,
  diagnostics = 5,
  hints = 5,
}

--- Is the component `name` left out of the line being built?
function M.dropped(name)
  local at = DROP[name]
  return at ~= nil and M.state.level >= at
end

--- How much of the path in front of the file name is shown: nil (as the width says), "short" ("…/") or "none".
function M.path_form()
  local level = M.state.level
  return level >= 3 and "none" or level >= 1 and "short" or nil
end

--- Display cells of a piece of statusline (highlight items and click regions take none).
function M.width(s)
  s = s:gsub("%%=", ""):gsub("%%<", "")
  local ok, r = pcall(vim.api.nvim_eval_statusline, s, { maxwidth = 10000 })
  return ok and r.width or vim.fn.strdisplaywidth(s)
end

local ELLIPSIS = "…"

--- The breadcrumb, fitted to `M.state.budget`. `full` is what nvim-navic rendered.
function M.crumbs(full)
  local ok, navic = pcall(require, "nvim-navic")
  local data = ok and navic.get_data()
  if not (data and #data > 0) or full == "" then
    return full
  end
  local function indicator(rest)
    return "%#NavicText#" .. ELLIPSIS .. "%*%#NavicSeparator# %*" .. rest
  end
  local function from(first)
    local part = navic.format_data(vim.list_slice(data, first), {})
    return first > 1 and indicator(part) or part
  end
  M.state.crumbs = M.width(full)
  local last = from(#data)
  M.state.inner = math.min(M.width(last), M.state.crumbs)
  local budget = M.state.budget
  if not budget or M.state.crumbs <= budget then
    return full
  end
  for first = 2, #data do
    local s = from(first)
    if M.width(s) <= budget then
      return s
    end
  end
  -- the innermost symbol alone is too long: cut its name
  local d = vim.deepcopy(data[#data])
  local chars = vim.fn.strchars(d.name)
  local room = budget - (M.width(last) - vim.fn.strdisplaywidth(d.name)) - 1
  if room < 4 or room >= chars then
    return ""
  end
  d.name = vim.fn.strcharpart(d.name, 0, room) .. ELLIPSIS
  local s = navic.format_data({ d }, {})
  s = #data > 1 and indicator(s) or s
  return M.width(s) <= budget and s or ""
end

-- the stages, in order: what goes, and whether the breadcrumb must still name the innermost symbol
local STAGES = {
  { level = 0, keep = true },
  { level = 1, keep = true },
  { level = 2, keep = true },
  { level = 2, keep = false },
  { level = 3, keep = false },
  { level = 4, keep = false },
  { level = 5, keep = false },
}

--- Build a line with `render` that fits `columns`.
---@param render fun(): string?
---@param columns integer
function M.fit(render, columns)
  local state = M.state
  local function build(level, budget)
    state.level, state.budget, state.crumbs, state.inner = level, budget, nil, nil
    return render()
  end
  local function done(line)
    state.level, state.budget = 0, nil
    return line
  end
  local line
  for _, stage in ipairs(STAGES) do
    line = build(stage.level, nil)
    if not line then
      return done(nil)
    end
    local over = M.width(line) - columns
    if over <= 0 then
      return done(line)
    end
    if state.crumbs then
      local budget = state.crumbs - over
      if stage.keep then
        budget = math.max(budget, state.inner)
      end
      line = build(stage.level, math.max(budget, 0))
      if line and M.width(line) <= columns then
        return done(line)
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
