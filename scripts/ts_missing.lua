-- Which treesitter languages are not completely installed (used by provision.lua).
--
-- nvim-treesitter writes the parser first and links its queries afterwards. An nvim that quits in between
-- (bootstrap.sh's `Lazy! install` / `Lazy! restore` do, while LazyVim installs parsers in the background)
-- leaves a parser without queries: it counts as installed for ever and the language is never highlighted.
local M = {}

--- `want`: languages; `parsers` / `queries`: sets of what is installed; `requires(lang)`: the query-only
--- languages a language builds on (ecma, jsx, ...); `ships(lang)`: whether nvim-treesitter has queries for it.
--- Returns `absent` (install) and `partial` (install again, forced).
function M.split(want, parsers, queries, requires, ships)
  local absent, partial = {}, {}
  for _, lang in ipairs(want) do
    local whole = true
    local need = { lang }
    vim.list_extend(need, requires(lang) or {})
    for i, l in ipairs(need) do
      if ships(l) and not queries[l] then
        whole = false
      end
      if i == 1 and not parsers[l] then
        whole = false
      end
    end
    if not whole then
      local list = (parsers[lang] or queries[lang]) and partial or absent
      list[#list + 1] = lang
    end
  end
  return absent, partial
end

return M
