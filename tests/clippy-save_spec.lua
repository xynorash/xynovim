-- The clippy tier with the real bacon-ls: a save shows the lint at once (the quiet period is for typing
-- only, xyno_rust.live_check), and clippy's machine-applicable fixes reach :RustFixAll and code actions.
-- Needs xyno-rust.nvim with live_check, rust-analyzer, cargo and Mason's bacon-ls.
local H = require("xynotest.helpers")

local mason_bin = vim.fn.stdpath("data") .. "/mason/bin"
local LINT = { "", "pub fn empty(v: &[i32]) -> bool {", '    let _s = "\240\159\152\128"; v.len() == 0', "}" }
local FIXED = '    let _s = "\240\159\152\128"; v.is_empty()'

local function open()
  local dir, buf = H.open_fixture("basic", "src/lib.rs")
  local c = H.wait_lsp("bacon_ls", buf, 60000)
  H.wait_for(function()
    return H.diagnostics("bacon", buf)[1]
  end, 120000, "the initial clippy run")
  return dir, buf, c
end

local function lint_of(buf)
  for _, d in ipairs(H.diagnostics("bacon", buf)) do
    if d.message:find("length comparison to zero", 1, true) then
      return d
    end
  end
end

local function add_lint(buf)
  local n = vim.api.nvim_buf_line_count(buf)
  vim.api.nvim_buf_set_lines(buf, n, n, false, LINT)
end

local function line_with(buf, text)
  return vim.tbl_contains(vim.api.nvim_buf_get_lines(buf, 0, -1, false), text)
end

describe("clippy on save, and its fixes", function()
  before_each(function()
    H.need_rust()
    if vim.fn.executable(mason_bin .. "/bacon-ls") ~= 1 then
      skip("Mason's bacon-ls is not installed")
    end
    -- far longer than the test waits: only the save can have sent the text
    vim.g.xynovim_clippy_debounce_ms = 30000
    vim.o.autowrite = false
  end)
  after_each(function()
    vim.g.xynovim_clippy_debounce_ms = nil
    H.cleanup()
  end)

  it(":write shows the lint at once; the lint carries the fix and no help of its own clutters the list", function()
    local _, buf, c = open()
    H.eq(0, c.settings.bacon_ls.cargo.updateOnInsertDebounceMillis)
    add_lint(buf)
    local t0 = vim.uv.hrtime()
    vim.cmd("silent write")
    H.wait_for(function()
      return lint_of(buf)
    end, 10000, "the lint after :write")
    io.stdout:write(("info: save-to-clippy-diagnostic %.0f ms\n"):format((vim.uv.hrtime() - t0) / 1e6))
    local d = lint_of(buf)
    H.eq("v.is_empty()", d.user_data.lsp.data.corrections[1].edits[1].new_text)
    H.ok(#d.user_data.lsp.relatedInformation >= 1)
    for _, other in ipairs(H.diagnostics("bacon", buf)) do
      H.no_match(other.message, "^using `is_empty`")
    end
  end)

  it(":RustFixAll applies clippy's fix, on a line with an emoji", function()
    local _, buf = open()
    H.wait_lsp("rust-analyzer", buf)
    add_lint(buf)
    vim.cmd("silent write")
    H.wait_for(function()
      return lint_of(buf)
    end, 20000, "the lint")
    local done
    require("xyno_rust.action_menu").fix_all(buf, {}, function(r)
      done = r
    end)
    H.wait_for(function()
      return done
    end, 90000, "fix all")
    H.is_nil(done.err)
    H.is_nil(done.clippy)
    H.ok(line_with(buf, FIXED), table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n"))
  end)

  it("the code action of the lint offers the same fix, at the right columns", function()
    local _, buf, c = open()
    add_lint(buf)
    vim.cmd("silent write")
    H.wait_for(function()
      return lint_of(buf)
    end, 20000, "the lint")
    local d = lint_of(buf).user_data.lsp
    local res = c:request_sync("textDocument/codeAction", {
      textDocument = { uri = (vim.uri and vim.uri.from_buf or vim.uri_from_bufnr)(buf) },
      range = d.range,
      context = { diagnostics = { d } },
    }, 10000, buf)
    H.eq(1, #res.result)
    vim.lsp.util.apply_workspace_edit(res.result[1].edit, c.offset_encoding)
    H.ok(line_with(buf, FIXED), table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n"))
  end)
end)
