-- Half-installed tree-sitter parsers, for scripts/provision.lua.
--
-- nvim-treesitter copies the parser first and installs its queries afterwards. An install that is cut off in
-- between (`Lazy! install` starts the builds in the background and its nvim exits while they run) leaves a
-- parser without queries. LazyVim and nvim-treesitter both count that as installed, so it is never repaired and
-- the language has no highlighting (Linux CI run 49045031503: python, html and xml).
local M = {}

--- The languages of `langs` that have a parser in `parser_dir` and no queries in `queries_dir`, although
--- nvim-treesitter ships queries for them in `source_dir`.
---@param langs string[]
---@param parser_dir string
---@param queries_dir string
---@param source_dir string
---@return string[]
function M.find(langs, parser_dir, queries_dir, source_dir)
  return vim.tbl_filter(function(lang)
    return vim.uv.fs_stat(parser_dir .. "/" .. lang .. ".so") ~= nil
      and vim.uv.fs_stat(source_dir .. "/" .. lang) ~= nil
      and vim.uv.fs_stat(queries_dir .. "/" .. lang) == nil
  end, langs)
end

return M
