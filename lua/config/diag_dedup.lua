-- De-duplication of diagnostics a language server publishes more than once. bacon-ls (cargo backend)
-- publishes one identical diagnostic per span of a lint: a single `unused imports` warning arrives three
-- times, which drew three glyphs on the line and inflated the statusline count. Two diagnostics are the same
-- when range, severity, code, source and message are equal; the first is kept (order preserved). Anything that
-- differs in one of those stays (two lints of one line, one lint with two ranges).
local M = {}

local function key(d)
  local r = d.range or {}
  local s, e = r.start or {}, r["end"] or {}
  local code = d.code
  if type(code) == "table" then
    code = vim.inspect(code)
  end
  return table.concat({
    s.line or "",
    s.character or "",
    e.line or "",
    e.character or "",
    d.severity or "",
    code ~= nil and tostring(code) or "",
    d.source or "",
    d.message or "",
  }, "\0")
end

--- A copy of the LSP diagnostics list without exact duplicates, and how many were dropped.
---@param diagnostics lsp.Diagnostic[]
---@return lsp.Diagnostic[] kept, integer dropped
function M.dedupe(diagnostics)
  local seen, out = {}, {}
  for _, d in ipairs(diagnostics or {}) do
    local k = key(d)
    if not seen[k] then
      seen[k] = true
      out[#out + 1] = d
    end
  end
  return out, #(diagnostics or {}) - #out
end

--- A rendered compiler message (the lint itself) points at its source; a help / note of one does not.
local function rendered(d)
  return (d.message or ""):find("\n%s*%-%->") ~= nil
end

--- bacon-ls with `separateChildDiagnostics` sends every help / note of a lint as a diagnostic of its own,
--- after the lint: the only shape in which its machine-applicable fixes (`data.corrections`) survive.
--- They are put back where a client with relatedInformation gets them, into the lint whose rendered
--- message quotes them, so the list shows what it did before and the lint carries the fixes. One that
--- no lint of the same file quotes stays as it is.
---@param diagnostics lsp.Diagnostic[]
---@param uri string
---@return lsp.Diagnostic[]
function M.fold(diagnostics, uri)
  local out, lints = {}, {}
  for _, d in ipairs(diagnostics or {}) do
    local child = d.source == "bacon-ls" and (d.severity or 1) >= 3 and not rendered(d)
    local parent
    if child then
      local first = vim.split(d.message or "", "\n", { plain = true })[1]
      for i = #lints, 1, -1 do
        if first ~= "" and lints[i].message:find(first, 1, true) then
          parent = lints[i]
          break
        end
      end
    end
    if not parent then
      d = vim.deepcopy(d)
      out[#out + 1] = d
      if d.source == "bacon-ls" and rendered(d) then
        lints[#lints + 1] = d
      end
    else
      local corrections = type(d.data) == "table" and d.data.corrections or {}
      local ranges = {}
      for _, c in ipairs(corrections) do
        for _, e in ipairs(c.edits or {}) do
          ranges[#ranges + 1] = e.range
        end
      end
      if #ranges == 0 then
        ranges = { d.range }
      end
      -- one lint with several spans was sent once per span: each of them gets the help
      for _, lint in ipairs(lints) do
        if lint.message == parent.message then
          lint.relatedInformation = lint.relatedInformation or {}
          for _, r in ipairs(ranges) do
            table.insert(lint.relatedInformation, { location = { uri = uri, range = r }, message = d.message })
          end
          if #corrections > 0 then
            lint.data = type(lint.data) == "table" and lint.data or { corrections = {} }
            vim.list_extend(lint.data.corrections, vim.deepcopy(corrections))
          end
        end
      end
    end
  end
  return out
end

--- bacon-ls counts the columns of a range in characters (rustc's), the client reads LSP columns as UTF-16
--- code units: after a character above U+FFFF (an emoji) every range on the line was one column too far left,
--- two after two of them. The ranges of the diagnostics and of the places their helps point to
--- (`relatedInformation`) are moved to UTF-16 columns. A copy; only lines that hold such a character change.
--- The edits of `data.corrections` stay in characters: a code action is made from them and
--- xyno_rust.edit_guard converts the finished edit (converting both would move it twice).
---@param diagnostics lsp.Diagnostic[]
---@param line_of fun(lnum: integer): string? the text of a 0-based line
function M.to_utf16(diagnostics, line_of)
  local function fix(range)
    if type(range) ~= "table" then
      return
    end
    for _, pos in ipairs({ range.start or {}, range["end"] or {} }) do
      local text = pos.line and pos.character and line_of(pos.line)
      if text and text:find("[\240-\244]") then
        local ok, byte = pcall(vim.str_byteindex, text, "utf-32", pos.character, false)
        if ok then
          pos.character = vim.str_utfindex(text, "utf-16", byte, false)
        end
      end
    end
  end
  local out = vim.deepcopy(diagnostics)
  for _, d in ipairs(out) do
    fix(d.range)
    for _, info in ipairs(d.relatedInformation or {}) do
      fix(info.location and info.location.range)
    end
  end
  return out
end

--- textDocument/publishDiagnostics handler: the built-in one, fed the de-duplicated, folded list.
function M.publish_handler(err, result, ctx)
  if type(result) == "table" and type(result.diagnostics) == "table" then
    local kept = M.dedupe(result.diagnostics)
    local folded = M.fold(kept, result.uri)
    local lines
    local function line_of(lnum)
      if not lines then
        local ok, buf = pcall(vim.uri and vim.uri.to_buf or vim.uri_to_bufnr, result.uri) -- vim.uri.* from 0.13
        if ok and vim.api.nvim_buf_is_loaded(buf) then
          lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
        else
          local file = (vim.uri and vim.uri.to_fname or vim.uri_to_fname)(result.uri)
          local read, got = pcall(vim.fn.readfile, file)
          lines = read and got or {}
        end
      end
      return lines[lnum + 1]
    end
    result = vim.tbl_extend("force", result, { diagnostics = M.to_utf16(folded, line_of) })
  end
  return vim.lsp.diagnostic.on_publish_diagnostics(err, result, ctx)
end

return M
