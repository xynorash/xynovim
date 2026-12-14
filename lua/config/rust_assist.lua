-- Replacements for rustaceanvim commands whose own keymap flow is broken or
-- unhelpful on nvim 0.12 / this setup (keys in keymaps.lua, group <leader>r).
local M = {}

--- Prompt, then hand the answer to `cb` (vim.ui.input is async with Snacks).
local function ask(prompt, cb)
  vim.ui.input({ prompt = prompt }, function(q)
    if q and q ~= "" then
      cb(q)
    end
  end)
end

--- <leader>rs: rustaceanvim reads the query right after vim.ui.input returns,
--- which is before Snacks' async input has an answer. Prompt here instead.
--- Visual: leave visual mode first so '< and '> hold the selection.
function M.ssr(visual)
  local l1, l2
  if visual then
    vim.cmd("normal! \27")
    l1, l2 = vim.fn.line("'<"), vim.fn.line("'>")
  end
  ask("SSR query (pattern ==>> replacement): ", function(q)
    -- rustaceanvim raises a raw traceback (ssr.lua:16) for a query without the arrow
    if not q:find("==>>", 1, true) then
      return vim.notify("SSR query needs `pattern ==>> replacement`", vim.log.levels.WARN)
    end
    local cmd = { cmd = "RustLsp", args = { "ssr", q } }
    if visual then
      cmd.range = { l1, l2 }
    end
    -- rust-analyzer's parse error (`nonsense ==>>`) reaches rustaceanvim's handler, which
    -- error()s inside a scheduled callback (traceback): intercept the reply for this request
    local ok, ra = pcall(require, "rustaceanvim.rust_analyzer")
    local orig = ok and ra.buf_request
    if orig then
      ra.buf_request = function(bufnr, method, params, handler, ...)
        return orig(bufnr, method, params, function(err, res, ctx, ...)
          if err then
            return vim.notify("SSR: " .. tostring(err.message or err), vim.log.levels.WARN)
          end
          -- a query that matches nothing answers an empty edit: say so
          if not res or (vim.tbl_isempty(res.changes or {}) and vim.tbl_isempty(res.documentChanges or {})) then
            return vim.notify("SSR: no matches", vim.log.levels.INFO)
          end
          return handler(err, res, ctx, ...)
        end, ...)
      end
    end
    local ran, e = pcall(vim.api.nvim_cmd, cmd, {})
    if orig then
      ra.buf_request = orig
    end
    if not ran then
      error(e, 0)
    end
  end)
end

--- <leader>rw / rW: rustaceanvim's own prompt asks twice when no query is
--- given, so ask once here. Results land in the quickfix list.
function M.workspace_symbol(deps)
  -- RustLsp only exists in a Rust buffer: from the quickfix list, a picker or
  -- a terminal run it in a Rust window of this tab.
  local win = vim.api.nvim_get_current_win()
  if vim.bo.filetype ~= "rust" then
    win = nil
    for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if vim.bo[vim.api.nvim_win_get_buf(w)].filetype == "rust" then
        win = w
        break
      end
    end
    if not win then
      return vim.notify("workspace symbol: no Rust window in this tab", vim.log.levels.WARN)
    end
  end
  ask("Symbol query: ", function(q)
    -- RustLsp splits its arguments on whitespace: the first word is the query ("Square area" became
    -- "Squarearea" when the blanks were stripped, and found nothing)
    local word = q:match("%S+")
    if not word then
      return
    end
    if word ~= vim.trim(q) then
      vim.notify("workspace symbol: only one word is searched (" .. word .. ")", vim.log.levels.INFO)
    end
    vim.api.nvim_win_call(win, function()
      vim.api.nvim_cmd({ cmd = "RustLsp", args = { "workspaceSymbol", word }, bang = deps }, {})
    end)
  end)
end

--- <leader>re: rustaceanvim only explains rustc (flycheck) diagnostics, which
--- are off here. Take the E-code from any diagnostic on the line (the
--- rust-analyzer ones carry `code`, clippy/bacon ones only have it in the
--- message) and show `rustc --explain` in a float.
function M.explain_error()
  local lnum = vim.api.nvim_win_get_cursor(0)[1] - 1
  local code
  for _, d in ipairs(vim.diagnostic.get(0, { lnum = lnum })) do
    code = code or tostring(d.code or ""):match("^E%d%d%d%d$") or d.message:match("E%d%d%d%d")
  end
  if not code then
    return vim.notify("no E0000 error code in the diagnostics on this line", vim.log.levels.INFO)
  end
  -- trust: read-only prints the built-in text of an error code, reads no project
  vim.system({ "rustc", "--explain", code }, { text = true }, function(o)
    vim.schedule(function()
      if o.code ~= 0 then
        return vim.notify("rustc --explain " .. code .. " failed:\n" .. (o.stderr or ""), vim.log.levels.ERROR)
      end
      Snacks.win({
        text = vim.split(o.stdout, "\n"),
        ft = "markdown",
        title = " " .. code .. " ",
        width = 0.7,
        height = 0.8,
        border = "rounded",
        wo = { wrap = true, conceallevel = 2 },
      })
    end)
  end)
end

--- <leader>rd / rE: rustaceanvim's handler treats the `vim.NIL` that
--- rust-analyzer answers for an undocumented item as a URL and throws.
function M.open_docs()
  local ra = require("rustaceanvim.rust_analyzer")
  local client = ra.get_active_rustaceanvim_clients(0)[1]
  if not client then
    return
  end
  ra.buf_request(
    0,
    "experimental/externalDocs",
    vim.lsp.util.make_position_params(0, client.offset_encoding or "utf-8"),
    function(_, res)
      if type(res) ~= "table" then
        return vim.notify("no documentation for the item under the cursor", vim.log.levels.INFO)
      end
      local loc = res["local"] ~= nil and res["local"] ~= vim.NIL and tostring(res["local"]) or nil
      local to_fname = vim.uri and vim.uri.to_fname or vim.uri_to_fname -- vim.uri.* from 0.13
      local url = (loc and vim.uv.fs_stat(to_fname(loc))) and loc
        or (res.web ~= vim.NIL and res.web and tostring(res.web))
      if url then
        require("rustaceanvim.config.internal").tools.open_url(url)
      else
        vim.notify("no documentation for the item under the cursor", vim.log.levels.INFO)
      end
    end
  )
end

--- Indented JSON (vim.json.encode has no indent option).
local function pretty(v, ind, out)
  ind = ind or ""
  local t = type(v)
  if t ~= "table" then
    out[#out + 1] = vim.json.encode(v)
  elseif vim.islist(v) then
    if #v == 0 or type(v[1]) ~= "table" then -- scalars (positions): one line
      out[#out + 1] = vim.json.encode(v)
    else
      out[#out + 1] = "[\n"
      for i, x in ipairs(v) do
        out[#out + 1] = ind .. "  "
        pretty(x, ind .. "  ", out)
        out[#out + 1] = i < #v and ",\n" or "\n"
      end
      out[#out + 1] = ind .. "]"
    end
  else
    local keys = vim.tbl_keys(v)
    table.sort(keys)
    if #keys == 0 then
      out[#out + 1] = "{}"
    else
      out[#out + 1] = "{\n"
      for i, k in ipairs(keys) do
        out[#out + 1] = ("%s  %s: "):format(ind, vim.json.encode(k))
        pretty(v[k], ind .. "  ", out)
        out[#out + 1] = i < #keys and ",\n" or "\n"
      end
      out[#out + 1] = ind .. "}"
    end
  end
  return out
end

--- <leader>rS: newer rust-analyzer answers viewSyntaxTree with one long JSON
--- line; pretty-print it into a json scratch split.
function M.syntax_tree()
  local ra = require("rustaceanvim.rust_analyzer")
  local client = ra.get_active_rustaceanvim_clients(0)[1]
  if not client then
    return
  end
  local params = vim.lsp.util.make_range_params(0, client.offset_encoding or "utf-8")
  ra.buf_request(0, "rust-analyzer/viewSyntaxTree", params, function(err, result)
    if err or result == nil then
      return vim.notify("rust-analyzer: " .. ((err and err.message) or "viewSyntaxTree failed"), vim.log.levels.ERROR)
    end
    local ok, tree = pcall(vim.json.decode, result)
    local text = ok and table.concat(pretty(tree, "", {})) or result -- older servers: plain text
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(text, "\n"))
    vim.bo[buf].filetype = ok and "json" or "rust"
    vim.bo[buf].modifiable = false
    vim.cmd("vsplit")
    vim.api.nvim_win_set_buf(0, buf)
    vim.keymap.set("n", "q", "<cmd>close<cr>", { buffer = buf })
  end)
end

--- <leader>cR: Snacks' rename (fs rename) overwrote an existing destination: ask for the
--- name here (same prompt and default), refuse when it exists, then let Snacks do the rest.
function M.rename_file()
  local from = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(0), ":p")
  local root = vim.fs.normalize(vim.fn.getcwd(0))
  if from:find(root, 1, true) ~= 1 then
    root = vim.fs.dirname(from)
  end
  local extra = from:sub(#root + 2)
  vim.ui.input({ prompt = "New File Name: ", default = extra, completion = "file" }, function(value)
    if not value or value == "" or value == extra then
      return
    end
    local to = vim.fs.normalize(root .. "/" .. value)
    if vim.uv.fs_stat(to) then
      return vim.notify("Rename: " .. to .. " already exists", vim.log.levels.ERROR)
    end
    Snacks.rename.rename_file({ from = from, to = to })
  end)
end

--- <A-j>/<A-k>: `experimental/moveItem` answers snippet edits whose text is NOT
--- escaped (only the `$0` cursor marker is meant), and rustaceanvim expanded them as
--- snippets: `$e` in a macro_rules item became empty and auto-save wrote it. The edits
--- are applied as plain text here, only the first `$0` marker is dropped (it places
--- the cursor, same arithmetic as rustaceanvim's move_item.lua).
--- @param direction "Up"|"Down"
function M.move_item(direction)
  local ok, ra = pcall(require, "rustaceanvim.rust_analyzer")
  if not ok or #ra.get_active_rustaceanvim_clients(0) == 0 then
    return
  end
  local client = ra.get_active_rustaceanvim_clients(0)[1]
  local params = vim.lsp.util.make_range_params(0, client.offset_encoding or "utf-8")
  params.direction = direction
  local asked_buf = vim.api.nvim_get_current_buf()
  local asked = vim.api.nvim_buf_get_lines(asked_buf, 0, -1, false)
  ra.buf_request(0, "experimental/moveItem", params, function(err, edits, ctx)
    if err then
      return vim.notify("move item: " .. tostring(err.message or err), vim.log.levels.WARN)
    end
    -- the edits are positions in the text the server was asked about, and carry no version
    if
      not vim.api.nvim_buf_is_valid(ctx.bufnr)
      or (ctx.bufnr == asked_buf and not vim.deep_equal(asked, vim.api.nvim_buf_get_lines(asked_buf, 0, -1, false)))
    then
      return vim.notify("move item: the text changed while the server worked; press the key again", vim.log.levels.WARN)
    end
    if not edits or #edits == 0 then
      -- the key did something: say why nothing moved
      return vim.notify("Nothing to move " .. direction:lower() .. " here", vim.log.levels.INFO)
    end
    local cursor = { edits[1].range.start.line }
    local prev
    for _, e in ipairs(edits) do
      if e.insertTextFormat == 2 and e.newText then
        local at = e.newText:find("$0", 1, true)
        if not cursor[2] then
          if prev then
            cursor[1] = cursor[1]
              + math.max(0, e.range.start.line - prev.range["end"].line - 1)
              - (prev.range.start.line == e.range.start.line and 1 or 0)
          end
          local lines = vim.split(e.newText:sub(1, at or #e.newText), "\n")
          cursor[1] = cursor[1] + #lines
          if at then
            cursor[2] = (#lines == 1 and e.range.start.character or 0) + #lines[#lines] - 1
          end
        end
        if at then
          e.newText = e.newText:sub(1, at - 1) .. e.newText:sub(at + 2)
        end
      end
      e.insertTextFormat = nil
      prev = e
    end
    vim.lsp.util.apply_text_edits(edits, ctx.bufnr, client.offset_encoding or "utf-8")
    pcall(vim.api.nvim_win_set_cursor, 0, { math.max(1, cursor[1]), cursor[2] or 0 })
  end)
end

--- <leader>rP: rustaceanvim sends the request and says nothing, ever.
function M.rebuild_proc_macros()
  vim.notify(
    "Rebuilding proc macros ... (the statusline shows rust-analyzer busy until it is done)",
    vim.log.levels.INFO
  )
  vim.cmd.RustLsp("rebuildProcMacros")
end

--- Derives rust-analyzer has no expansion for: they are compiler built-ins, not proc macros.
local BUILTIN_DERIVES = {
  Clone = true,
  Copy = true,
  Debug = true,
  Default = true,
  Eq = true,
  Hash = true,
  Ord = true,
  PartialEq = true,
  PartialOrd = true,
}

--- Whether the cursor is on a built-in derive name inside `#[derive(..)]`.
function M.on_builtin_derive()
  local line = vim.api.nvim_get_current_line()
  local col = vim.api.nvim_win_get_cursor(0)[2] + 1
  local from, to = line:find("#%[derive%b()%]")
  if not from or col < from or col > to then
    return false
  end
  local s, e = col, col
  while s > 1 and line:sub(s - 1, s - 1):match("[%w_]") do
    s = s - 1
  end
  while e <= #line and line:sub(e, e):match("[%w_]") do
    e = e + 1
  end
  return BUILTIN_DERIVES[line:sub(s, e - 1)] == true
end

--- <leader>rm: rust-analyzer answers nothing for built-in derives and the like, and rustaceanvim then says
--- "No macro under cursor!". :MacroExpand (xyno-macros.nvim) expands those through `cargo expand`.
function M.expand_macro()
  if vim.fn.exists(":MacroExpand") == 2 and M.on_builtin_derive() then
    return vim.cmd("MacroExpand")
  end
  vim.cmd.RustLsp("expandMacro")
end

--- <leader>dr: before rust-analyzer has loaded the project its list of runnables is empty and rustaceanvim
--- then does nothing at all.
function M.debuggables()
  local ra = require("rustaceanvim.rust_analyzer")
  if not ra.get_active_rustaceanvim_clients(0)[1] then
    return vim.cmd.RustLsp("debuggables") -- no client to ask first: rustaceanvim's own handling
  end
  local params = { textDocument = vim.lsp.util.make_text_document_params(), position = nil }
  ra.buf_request(0, "experimental/runnables", params, function(err, result)
    for _, r in ipairs(not err and result or {}) do
      local args = r.args and r.args.cargoArgs
      if args and args[1] ~= "check" then
        return vim.cmd.RustLsp("debuggables")
      end
    end
    vim.notify(
      "Rust debuggables: none yet"
        .. (err and (": " .. tostring(err.message or err)) or " (rust-analyzer may still be loading the project)")
        .. ". Try again when the statusline says rust-analyzer is ready.",
      vim.log.levels.WARN
    )
  end)
end

--- Organize imports after `:w` (opt-in: `vim.g.xynovim_organize_on_save = true`, or `vim.b.xynovim_organize_on_save`
--- for one buffer). rust-analyzer has no `source.organizeImports`, so this is xyno-imports' organize (merge,
--- normalise, remove unused) run when the write has finished; if it changed anything the buffer is written
--- again, unless you are typing (insert mode). Autosaves
--- (auto-save.nvim writes with `noautocmd`) never trigger it.
function M.organize_on_save(buf)
  local flag = vim.b[buf].xynovim_organize_on_save
  if flag == nil then
    flag = vim.g.xynovim_organize_on_save
  end
  if flag ~= true or vim.b[buf].xynovim_organizing then
    return
  end
  local ok, engine = pcall(require, "xyno_imports.engine")
  if not ok then
    return
  end
  vim.b[buf].xynovim_organizing = true
  -- The flag must come off however organize ends: its callback, an error raised by it, a request the server
  -- never answers (timeout), or a buffer that goes away. Before, only the callback cleared it, and then
  -- organize-on-save was off for that buffer for the rest of the session.
  local cleared = false
  -- one BufUnload autocmd per buffer, in a group that is replaced on the next save and removed when this run
  -- ends (an ungrouped one was added by EVERY save and stayed until the buffer was unloaded)
  local group = vim.api.nvim_create_augroup("xynovim_organize_" .. buf, { clear = true })
  local function clear()
    if cleared then
      return false
    end
    cleared = true
    pcall(vim.api.nvim_del_augroup_by_id, group)
    if vim.api.nvim_buf_is_valid(buf) then
      vim.b[buf].xynovim_organizing = nil
    end
    return true
  end
  local timer = vim.defer_fn(clear, M.organize_timeout_ms)
  vim.api.nvim_create_autocmd("BufUnload", { group = group, buffer = buf, once = true, callback = clear })
  local started, err = pcall(engine.organize, buf, function(applied)
    pcall(function()
      timer:stop()
      timer:close()
    end)
    if not clear() then
      return -- it timed out earlier: do not write the buffer behind the user's back now
    end
    if not vim.api.nvim_buf_is_valid(buf) or applied == 0 then
      return
    end
    local typing = vim.fn.mode():sub(1, 1) == "i" and vim.api.nvim_get_current_buf() == buf
    if typing or not vim.bo[buf].modified then
      return
    end
    vim.api.nvim_buf_call(buf, function()
      vim.cmd("silent! noautocmd update")
    end)
  end)
  if not started then
    clear()
    vim.notify("organize imports on save failed: " .. tostring(err), vim.log.levels.WARN)
  end
end

--- How long organize_on_save waits for xyno-imports before it gives the buffer back.
M.organize_timeout_ms = 20000

--- The grouped usages view of the pinned xyno-rust.nvim, when it can count hidden groups (nil for an older one).
local function usages_view()
  local ok, nav = pcall(require, "xyno_rust.rust_nav")
  return ok and nav.toggle_group and nav or nil
end

--- `gr` and the right-click "Find Usages": in a Rust buffer with rust-analyzer the grouped view (declaration,
--- code, imports, tests, docs; a single usage is jumped to), elsewhere LazyVim's references picker.
function M.references()
  local nav = vim.bo.filetype == "rust"
    and #vim.lsp.get_clients({ bufnr = 0, name = "rust-analyzer" }) > 0
    and usages_view()
  if nav then
    return nav.all_usages({ jump_single = true, declaration = true })
  end
  Snacks.picker.lsp_references()
end

--- <leader>rT: hide / show the usages in tests. rust-analyzer always returns them; the view counts them either
--- way. (An older xyno-rust.nvim cannot hide them itself: then rust-analyzer is told to leave them out.)
function M.toggle_test_usages()
  local nav = usages_view()
  if nav then
    local hidden = nav.toggle_group("tests")
    vim.notify("find usages: usages in tests are " .. (hidden and "hidden (still counted)" or "shown"))
    return
  end
  local c = vim.lsp.get_clients({ bufnr = 0, name = "rust-analyzer" })[1]
  if not c then
    return
  end
  local refs = c.settings["rust-analyzer"].references
  refs.excludeTests = not refs.excludeTests
  c:notify("workspace/didChangeConfiguration", { settings = c.settings })
  vim.notify("find usages: tests " .. (refs.excludeTests and "excluded" or "included"))
end

return M
