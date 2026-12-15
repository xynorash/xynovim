-- xyno-timeout: 600
-- Regression specs for the entries of docs/KNOWN_ISSUES.md that config fixed:
--   * a multi-file LSP edit is undone as a whole (config/rename_undo.lua), a module rename with its
--     file move included (xyno_rust.rename_txn)
--   * the naming lints of the two diagnostic tiers show once (config/ux.lua)
--   * a quote typed after a backslash does not leave a stray quote (plugins/mini-pairs.lua)
--   * crates.nvim's diagnostics are not published twice (plugins/crates.lua)
--   * the frame chosen after a panic stop (config/dap_panic.lua; the live stop is in dap-neotest-coverage_spec)
local H = require("xynotest.helpers")

local function write(path, s)
  local f = assert(io.open(path, "wb"))
  f:write(s)
  f:close()
end

local function lines(buf)
  return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
end

--- Two files on disk, both open, and a workspace edit renaming `old` to `new` in both.
local function rename_fixture()
  local dir = H.tmpdir()
  local a, b = dir .. "/a.txt", dir .. "/b.txt"
  write(a, "let old = 1\nold + 1\n")
  write(b, "use old\n")
  vim.cmd("edit " .. vim.fn.fnameescape(b))
  local bufb = vim.api.nvim_get_current_buf()
  vim.cmd("edit " .. vim.fn.fnameescape(a))
  local bufa = vim.api.nvim_get_current_buf()
  local function te(l, s, e)
    return { range = { start = { line = l, character = s }, ["end"] = { line = l, character = e } }, newText = "new" }
  end
  local edit = {
    changes = {
      [vim.uri_from_fname(a)] = { te(0, 4, 7), te(1, 0, 3) },
      [vim.uri_from_fname(b)] = { te(0, 4, 7) },
    },
  }
  return { a = a, b = b, bufa = bufa, bufb = bufb, edit = edit }
end

describe("a multi-file LSP edit (rename) and undo", function()
  it("u in one file undoes the edit in every file, <C-r> redoes it", function()
    H.very_lazy()
    local ru = require("config.rename_undo")
    ru.setup()
    local f = rename_fixture()
    vim.lsp.util.apply_workspace_edit(f.edit, "utf-16")
    H.eq({ "let new = 1", "new + 1" }, lines(f.bufa))
    H.eq({ "use new" }, lines(f.bufb))
    vim.api.nvim_set_current_buf(f.bufa)
    H.feed("u")
    H.eq({ "let old = 1", "old + 1" }, lines(f.bufa), "current file")
    H.eq({ "use old" }, lines(f.bufb), "the other file is back as well")
    H.feed("<C-r>")
    H.eq({ "let new = 1", "new + 1" }, lines(f.bufa))
    H.eq({ "use new" }, lines(f.bufb), "redo reaches the other file too")
  end)

  it("a single-file edit and an edit made since keep the stock undo", function()
    H.very_lazy()
    local ru = require("config.rename_undo")
    ru.setup()
    local f = rename_fixture()
    vim.lsp.util.apply_workspace_edit(f.edit, "utf-16")
    -- typed since in this buffer: u is the plain undo of that change only
    vim.api.nvim_set_current_buf(f.bufa)
    vim.cmd("let &undolevels = &undolevels") -- the rename is its own undo block
    vim.api.nvim_buf_set_lines(f.bufa, 0, 1, false, { "let typed = 1" })
    H.feed("u")
    H.eq({ "let new = 1", "new + 1" }, lines(f.bufa), "only the typed change is undone")
    H.eq({ "use new" }, lines(f.bufb), "the other file keeps the rename")
    -- a one-buffer edit never forms a group
    ru.last = nil
    vim.api.nvim_set_current_buf(f.bufb)
    local one = { changes = { [vim.uri_from_fname(f.b)] = f.edit.changes[vim.uri_from_fname(f.b)] } }
    vim.api.nvim_buf_set_lines(f.bufb, 0, -1, false, { "use old" })
    vim.lsp.util.apply_workspace_edit(one, "utf-16")
    H.is_nil(ru.last, "no group for one buffer")
  end)

  it("the files are not left in the half state that auto-save would write", function()
    H.very_lazy()
    local ru = require("config.rename_undo")
    ru.setup()
    local f = rename_fixture()
    vim.lsp.util.apply_workspace_edit(f.edit, "utf-16")
    vim.cmd("silent wall")
    vim.api.nvim_set_current_buf(f.bufa)
    H.feed("u")
    vim.cmd("silent wall") -- what auto-save does a second later
    H.eq({ "let old = 1", "old + 1" }, vim.fn.readfile(f.a), "a.txt on disk")
    H.eq({ "use old" }, vim.fn.readfile(f.b), "b.txt on disk is not left renamed")
  end)
end)

describe("a module rename (file move and text edits) and undo", function()
  it("u undoes the text edits and moves the file back; <C-r> redoes both", function()
    H.very_lazy()
    require("config.rename_undo").setup()
    local dir = H.tmpdir()
    write(dir .. "/lib.txt", "mod util\nutil::f\n")
    write(dir .. "/util.txt", "f\n")
    vim.cmd("edit " .. vim.fn.fnameescape(dir .. "/util.txt"))
    vim.cmd("edit " .. vim.fn.fnameescape(dir .. "/lib.txt"))
    local lib = vim.api.nvim_get_current_buf()
    local function te(l, s, e)
      return {
        range = { start = { line = l, character = s }, ["end"] = { line = l, character = e } },
        newText = "tools",
      }
    end
    local uri = function(n)
      return vim.uri_from_fname(dir .. "/" .. n)
    end
    -- what inc-rename applies for a module: the server's documentChanges, unchanged
    vim.lsp.util.apply_workspace_edit({
      documentChanges = {
        { textDocument = { uri = uri("lib.txt"), version = vim.NIL }, edits = { te(0, 4, 8), te(1, 0, 4) } },
        { kind = "rename", oldUri = uri("util.txt"), newUri = uri("tools.txt") },
      },
    }, "utf-16")
    H.eq({ "mod tools", "tools::f" }, lines(lib))
    H.ok(vim.uv.fs_stat(dir .. "/tools.txt"))
    vim.cmd("silent wall") -- auto-save writes it
    H.feed("u")
    vim.cmd("silent wall")
    H.eq({ "mod util", "util::f" }, vim.fn.readfile(dir .. "/lib.txt"))
    H.ok(vim.uv.fs_stat(dir .. "/util.txt"), "the module file is back")
    H.is_nil(vim.uv.fs_stat(dir .. "/tools.txt"))
    H.feed("<C-r>")
    H.eq({ "mod tools", "tools::f" }, lines(lib))
    H.ok(vim.uv.fs_stat(dir .. "/tools.txt"))
    H.is_nil(vim.uv.fs_stat(dir .. "/util.txt"))
  end)
end)

-- ------------------------------------------------------------ naming lints

describe("naming lints reported by both tiers (field test: shown twice)", function()
  local ux = require("config.ux")

  local function two_tiers(ra, clippy)
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "x", "y" })
    -- the clippy tier gets the LOWER namespace id: before, its uncoded twin won
    local a = vim.api.nvim_create_namespace("ki-clippy-" .. vim.uv.hrtime())
    local b = vim.api.nvim_create_namespace("ki-ra-" .. vim.uv.hrtime())
    vim.diagnostic.set(
      a,
      buf,
      { vim.tbl_extend("force", { lnum = 0, col = 0, severity = 2, source = "bacon-ls" }, clippy) }
    )
    vim.diagnostic.set(
      b,
      buf,
      { vim.tbl_extend("force", { lnum = 0, col = 0, severity = 3, source = "rust-analyzer" }, ra) }
    )
    return ux.diagnostic_text(vim.diagnostic.get(buf, { namespace = a })[1]),
      ux.diagnostic_text(vim.diagnostic.get(buf, { namespace = b })[1])
  end

  -- the wording is what rust-analyzer and rustc/clippy printed for the same code in a probe crate
  local cases = {
    {
      "non_camel_case_types",
      "Structure `bad_type` should have UpperCamelCase name, e.g. `BadType`",
      "warning: type `bad_type` should have an upper camel case name\n --> src/main.rs:2:8",
    },
    {
      "non_snake_case",
      "Function `BadName` should have snake_case name, e.g. `bad_name`",
      "warning: function `BadName` should have a snake case name\n --> src/main.rs:1:4",
    },
    {
      "non_snake_case",
      "Variable `Mixed` should have snake_case name, e.g. `mixed`",
      "warning: variable `Mixed` should have a snake case name",
    },
    {
      "non_upper_case_globals",
      "Constant `lower` should have UPPER_SNAKE_CASE name, e.g. `LOWER`",
      "warning: constant `lower` should have an upper case name",
    },
  }
  for _, c in ipairs(cases) do
    it(c[1] .. ": one line of virtual text, rust-analyzer's", function()
      local clippy_text, ra_text = two_tiers({ code = c[1], message = c[2] }, { message = c[3] })
      H.is_nil(clippy_text, "the clippy twin is hidden")
      H.eq(c[2] .. " [rust-analyzer]", ra_text)
    end)
  end

  it("the same lint on two different identifiers on one line stays two problems", function()
    local clippy_text, ra_text = two_tiers(
      { code = "non_snake_case", message = "Variable `Mixed` should have snake_case name, e.g. `mixed`" },
      { message = "warning: variable `Other` should have a snake case name" }
    )
    H.ok(clippy_text, "a different identifier is not hidden")
    H.ok(ra_text)
  end)

  it("a different naming lint for the same identifier stays too", function()
    local clippy_text = two_tiers(
      { code = "non_snake_case", message = "Function `Foo` should have snake_case name, e.g. `foo`" },
      { message = "warning: type `Foo` should have an upper camel case name" }
    )
    H.ok(clippy_text)
  end)
end)

-- ---------------------------------------------------------- panic frame

describe("config/dap_panic: the frame shown after a panic stop", function()
  local dp = require("config.dap_panic")
  local function f(name, path)
    return { id = 1, name = name, source = path and { path = path } or nil }
  end

  it("skips the runtime frames above the first workspace frame", function()
    local frames = {
      f("__rustc::rust_panic", "/rustc/abc/library/std/src/panicking.rs"),
      f("std::panicking::panic_with_hook", "/rustc/abc/library/std/src/panicking.rs"),
      f(
        "core::panicking::panic_fmt",
        "/home/u/.rustup/toolchains/x/lib/rustlib/src/rust/library/core/src/panicking.rs"
      ),
      f("rust_begin_unwind"),
      f("panicker::check", "/home/u/proj/src/main.rs"),
      f("panicker::main", "/home/u/proj/src/main.rs"),
    }
    H.eq("panicker::check", dp.target(frames).name)
  end)

  it("does nothing for a stop that is not in rust_panic, or when no user frame exists", function()
    H.is_nil(dp.target({ f("panicker::check", "/p/src/main.rs"), f("panicker::main", "/p/src/main.rs") }))
    H.is_nil(dp.target({ f("__rustc::rust_panic", "/rustc/a/x.rs"), f("core::panicking::panic", "/rustc/a/y.rs") }))
    H.is_nil(dp.target({}))
  end)
end)

-- ---------------------------------------------------------------- mini.pairs

describe("mini.pairs and an escaped quote (field test: a stray quote at the end)", function()
  --- type `keys` in insert mode in a fresh buffer of filetype `ft`; returns the line
  local function typed(ft, keys)
    vim.cmd("enew!")
    vim.bo.filetype = ft
    vim.api.nvim_feedkeys(vim.keycode("A" .. keys .. "<Esc>"), "tx", false)
    return vim.api.nvim_get_current_line()
  end

  for _, ft in ipairs({ "text", "lua", "rust" }) do
    it(ft .. ': "a\\"b" is typed as it reads, with no stray quote', function()
      H.very_lazy()
      H.eq('"a\\"b"', typed(ft, '"a\\"b"'))
    end)
  end

  it("an even number of backslashes still lets the quote close the string", function()
    H.very_lazy()
    H.eq('"a\\\\"', typed("text", '"a\\\\"'))
    H.eq("'a\\'b'", typed("text", "'a\\'b'"))
  end)

  it("the usual pairing is untouched", function()
    H.very_lazy()
    H.eq('"ab"', typed("text", '"ab"'))
    H.eq("(x)", typed("text", "(x)"))
  end)
end)

-- ---------------------------------------------------------------- crates.nvim

describe("crates.nvim diagnostics (field test: 'upgrade available' twice)", function()
  it("an exact repeat in crates.nvim's namespaces is published once, other namespaces are untouched", function()
    require("lazy").load({ plugins = { "crates.nvim" } })
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { 'serde = "0.9"', 'log = "0.3"' })
    local function d(lnum, msg)
      return {
        bufnr = buf,
        lnum = lnum,
        col = 0,
        end_lnum = lnum,
        end_col = 5,
        severity = 2,
        source = "crates",
        message = msg,
      }
    end
    local custom = vim.api.nvim_create_namespace("crates.nvim")
    vim.diagnostic.set(
      custom,
      buf,
      { d(0, "There is an upgrade available"), d(0, "There is an upgrade available"), d(1, "x") }
    )
    H.eq(2, #vim.diagnostic.get(buf, { namespace = custom }), "line 1 once, line 2 once")
    local diag_ns = vim.api.nvim_create_namespace("crates.nvim.diagnostic")
    vim.diagnostic.set(diag_ns, buf, { d(0, "a"), d(0, "a") })
    H.eq(1, #vim.diagnostic.get(buf, { namespace = diag_ns }))
    -- two different messages on one line stay two
    vim.diagnostic.set(custom, buf, { d(0, "a"), d(0, "b") })
    H.eq(2, #vim.diagnostic.get(buf, { namespace = custom }))
    -- any other namespace keeps its repeats
    local other = vim.api.nvim_create_namespace("ki-other")
    vim.diagnostic.set(other, buf, { d(0, "a"), d(0, "a") })
    H.eq(2, #vim.diagnostic.get(buf, { namespace = other }))
  end)
end)

local function rust_buffer(src)
  local path = H.tmpdir() .. "/x.rs"
  write(path, src)
  vim.cmd("edit " .. vim.fn.fnameescape(path))
  local buf = vim.api.nvim_get_current_buf()
  vim.treesitter.start(buf, "rust")
  vim.treesitter.get_parser(buf, "rust"):parse(true)
  return buf
end

describe("an unwritable XDG_STATE_HOME (was: E739 and no configuration)", function()
  it("starts with the configuration, a temporary directory and a message naming the fix", function()
    H.need_os({ "linux" }, "/proc as a directory nobody can write")
    local script = H.tmpdir() .. "/probe.lua"
    write(
      script,
      [[
      vim.cmd("doautocmd User VeryLazy")
      vim.wait(1500)
      io.write("CMD=" .. vim.fn.exists(":XynoRainbow") .. "\n")
      io.write("STATE=" .. vim.fn.stdpath("state") .. "\n")
      io.write("SHADA=" .. vim.o.shadafile .. "\n")
      io.write(vim.api.nvim_exec2("messages", { output = true }).output .. "\n")
      local h = Snacks.notifier.get_history()
      for _, n in ipairs(h) do io.write(n.msg .. "\n") end
    ]]
    )
    local env = vim.fn.environ()
    env.XDG_STATE_HOME = "/proc/xyno-unwritable-state"
    env.XDG_CACHE_HOME = "/proc/xyno-unwritable-cache"
    local r = vim
      .system({ vim.v.progpath, "--headless", "-c", "luafile " .. script, "-c", "qa!" }, {
        env = env,
        clear_env = true,
        cwd = H.tmpdir(),
        text = true,
      })
      :wait(60000)
    local out = (r.stdout or "") .. (r.stderr or "")
    H.no_match(out, "E739", true)
    H.match(out, "CMD=2", true, "the config's own command exists")
    H.no_match(out, "STATE=/proc", true)
    H.no_match(out, "SHADA=/proc", true)
    H.match(out, "cannot be written", true)
  end)
end)

describe("treesj on a match body (was: nothing happened)", function()
  local function toggle(src, line, col)
    local buf = rust_buffer(src)
    vim.api.nvim_win_set_cursor(0, { line, col })
    require("lazy").load({ plugins = { "treesj" } })
    require("treesj").toggle()
    return lines(buf)
  end

  it("splits the arms one per line and joins them back", function()
    H.very_lazy()
    local split = toggle("fn f(x: u8) -> u8 {\n    match x { 0 => 1, 1 => { 2 } _ => 3 }\n}\n", 2, 13)
    H.eq({
      "fn f(x: u8) -> u8 {",
      "    match x {",
      "        0 => 1,",
      "        1 => { 2 }",
      "        _ => 3",
      "    }",
      "}",
    }, split)
    vim.api.nvim_win_set_cursor(0, { 2, 13 })
    require("treesj").toggle()
    H.eq("    match x { 0 => 1, 1 => { 2 } _ => 3 }", lines(0)[2])
  end)

  it("never leaves invalid Rust when an arm is a multi-line block", function()
    H.very_lazy()
    toggle(
      "fn f(x: u8) -> u8 {\n    match x {\n        0 => {\n            1\n        }\n        _ => 3,\n    }\n}\n",
      2,
      6
    )
    local tree = vim.treesitter.get_parser(0, "rust"):parse(true)[1]
    H.not_ok(tree:root():has_error(), table.concat(lines(0), "\n"))
  end)
end)

describe("rust injections: plain-string regex and doc comments (were: plain string colour)", function()
  local function langs_at(buf, line, col)
    local found = {}
    local parser = vim.treesitter.get_parser(buf, "rust")
    parser:parse(true)
    parser:for_each_tree(function(tree, lt)
      local sr, sc, er, ec = tree:root():range()
      if (line > sr or (line == sr and col >= sc)) and (line < er or (line == er and col < ec)) then
        found[lt:lang()] = true
      end
    end)
    return found
  end

  it("Regex::new with a plain string is a regex; one with escapes is left alone", function()
    local buf = rust_buffer('fn f() {\n    let a = Regex::new("a+b*");\n    let b = regex::Regex::new("\\\\d+");\n}\n')
    H.ok(langs_at(buf, 1, 24).regex, "plain string")
    H.not_ok(langs_at(buf, 2, 32).regex, "escaped string")
  end)

  it("a doc comment is markdown, an ordinary comment is not", function()
    local buf = rust_buffer("/// Uses `Vec` and *emphasis*.\n// not `markdown`\nfn f() {}\n")
    H.ok(langs_at(buf, 0, 12).markdown_inline, "doc comment")
    H.not_ok(langs_at(buf, 1, 10).markdown_inline, "line comment")
  end)
end)

describe("snippets guard and a tree that is not parsed yet (was: allowed inside a new comment)", function()
  it("sees a comment typed a moment ago", function()
    local buf = rust_buffer("fn f() {\n    \n}\n")
    vim.api.nvim_buf_set_lines(buf, 1, 2, false, { "    // fo" })
    H.eq(false, require("config.ux").snippets_allowed({ bufnr = buf, cursor = { 2, 9 }, line = "    // fo" }))
  end)
end)

describe("99.log survives a restart (99 truncates it on open)", function()
  it("shifts the old logs aside and keeps three", function()
    local p = H.tmpdir() .. "/99.log"
    local rot = require("config.log_rotate")
    for i = 1, 5 do
      rot.rotate(p, 3)
      write(p, "session " .. i)
    end
    local function read(path)
      local f = io.open(path, "rb")
      if not f then
        return nil
      end
      local s = f:read("*a")
      f:close()
      return s
    end
    H.eq("session 5", read(p))
    H.eq("session 4", read(p .. ".1"))
    H.eq("session 2", read(p .. ".3"))
    H.is_nil(read(p .. ".4"))
    write(p, "")
    rot.rotate(p, 3)
    H.eq("session 4", read(p .. ".1"), "an empty log does not push the real ones out")
  end)
end)

describe("rust-analyzer keys that said nothing", function()
  --- Run fn with rustaceanvim's request layer replaced; returns the notifications.
  local function with_ra(answer, fn)
    local ra = require("rustaceanvim.rust_analyzer")
    local saved = { ra.get_active_rustaceanvim_clients, ra.buf_request }
    local client = {
      offset_encoding = "utf-16",
      request = function(_, method, _, handler)
        handler(answer[method] and answer[method].err, answer[method] and answer[method].result)
      end,
    }
    ra.get_active_rustaceanvim_clients = function()
      return answer.no_client and {} or { client }
    end
    ra.buf_request = function(buf, method, _, handler)
      local a = answer[method] or {}
      handler(a.err, a.result, { bufnr = buf == 0 and vim.api.nvim_get_current_buf() or buf })
    end
    H.settle_notify()
    local cap = H.capture_notify()
    local ok, e = pcall(fn)
    cap.restore()
    ra.get_active_rustaceanvim_clients, ra.buf_request = saved[1], saved[2]
    assert(ok, e)
    local msgs = {}
    for _, n in ipairs(cap.list) do
      msgs[#msgs + 1] = n.msg
    end
    return table.concat(msgs, "\n")
  end

  it("<A-j> with nothing to move says so", function()
    rust_buffer("fn f() {}\n")
    local out = with_ra({}, function()
      require("config.rust_assist").move_item("Down")
    end)
    H.match(out, "Nothing to move down", true)
  end)

  it("<leader>rP says it started, and still asks rust-analyzer", function()
    rust_buffer("fn f() {}\n")
    local asked
    vim.api.nvim_create_user_command("RustLsp", function(a)
      asked = a.args
    end, { force = true, nargs = "*" })
    local out = with_ra({}, function()
      require("config.rust_assist").rebuild_proc_macros()
    end)
    vim.api.nvim_del_user_command("RustLsp")
    H.eq("rebuildProcMacros", asked)
    H.match(out, "Rebuilding proc macros", true)
  end)

  it("<leader>dr before the project is loaded says why there is nothing", function()
    rust_buffer("fn f() {}\n")
    local out = with_ra({ ["experimental/runnables"] = { result = {} } }, function()
      require("config.rust_assist").debuggables()
    end)
    H.match(out, "none yet", true)
  end)
end)

describe("gr is not held back by the longer gr* maps (field test: 300 ms wait)", function()
  it("fires at once in a Rust buffer with rust-analyzer attached", function()
    H.need_rust()
    local root = H.fixture("basic")
    local job = vim.fn.jobstart({ vim.v.progpath, "--embed", "--headless" }, { rpc = true, cwd = root })
    local function lua(code)
      return vim.rpcrequest(job, "nvim_exec_lua", code, {})
    end
    local ok, e = pcall(function()
      lua([[vim.cmd("edit src/lib.rs"); vim.cmd("doautocmd User VeryLazy")
        vim.wait(30000, function() return #vim.lsp.get_clients({ bufnr = 0, name = "rust-analyzer" }) > 0 end)
        vim.wait(2000)
        -- in a Rust buffer gr is the grouped usages view (config/rust_assist.lua)
        require("xyno_rust.rust_nav").all_usages = function() _G.fired = vim.uv.hrtime() end]])
      lua([[_G.t0 = vim.uv.hrtime()]])
      vim.rpcrequest(job, "nvim_input", "gr")
      H.wait_for(function()
        return lua([[return _G.fired ~= nil]])
      end, 5000, "gr to fire")
      local ms = lua([[return (_G.fired - _G.t0) / 1e6]])
      H.ok(ms < 150, ("gr took %.0f ms (timeoutlen is 300)"):format(ms))
    end)
    vim.fn.jobstop(job)
    assert(ok, e)
  end)
end)

describe(":RustContext: a stored feature that no longer exists, and the statusline", function()
  local function crate()
    local dir = H.tmpdir()
    vim.fn.mkdir(dir .. "/src", "p")
    write(
      dir .. "/Cargo.toml",
      '[package]\nname = "ctxc"\nversion = "0.1.0"\nedition = "2021"\n[features]\nssr = []\n[workspace]\n'
    )
    write(dir .. "/src/lib.rs", "pub fn f() {}\n")
    return require("xyno_rust.rust_context").root(dir .. "/src/lib.rs"), dir
  end

  local function stored(root, ctx)
    local rc = require("xyno_rust.rust_context")
    local get = rc.get
    rc.get = function(r)
      return r == root and vim.deepcopy(ctx) or nil
    end
    return function()
      rc.get = get
    end
  end

  it("drops only what the workspace does not declare, so cargo still runs", function()
    H.need_rust()
    require("lazy").load({ plugins = { "xyno-rust.nvim" } })
    local root = crate()
    local restore = stored(root, { all = false, features = { "ssr", "gone", "serde/derive", "ctxc/old" } })
    local ctx = require("config.rust_context_guard").get(root)
    restore()
    H.eq({ "ssr", "serde/derive" }, ctx.features)
    local flags = require("xyno_rust.rust_context").cargo_flags({ all = false, features = { "ssr" } })
    local o = vim.system(vim.list_extend({ "cargo", "check", "--offline" }, flags), { cwd = root }):wait(60000)
    H.eq(0, o.code, o.stderr)
  end)

  it("shows the stored choice in the statusline and nothing for the defaults", function()
    local guard = require("config.rust_context_guard")
    H.eq("", guard.format(nil))
    H.eq("", guard.format({ all = true }))
    H.eq(
      "ctx ssr · wasm32-unknown-unknown",
      guard.format({ all = false, features = { "ssr" }, target = "wasm32-unknown-unknown" })
    )
    H.eq("ctx default features", guard.format({ all = false, features = {} }))
    H.need_rust()
    require("lazy").load({ plugins = { "xyno-rust.nvim" } })
    local root, dir = crate()
    local restore = stored(root, { all = false, features = { "ssr" } })
    vim.cmd("edit " .. vim.fn.fnameescape(dir .. "/src/lib.rs"))
    guard.refresh()
    local text = guard.status()
    restore()
    H.eq("ctx ssr", text)
    H.very_lazy()
    require("lazy").load({ plugins = { "lualine.nvim" } })
    local found = false
    for _, c in ipairs(require("lualine").get_config().sections.lualine_x) do
      found = found or c[1] == guard.status
    end
    H.ok(found, "the component is in lualine_x")
  end)
end)

describe("bacon-ls (re)started on an unsaved buffer (:RustRestart left clippy blind)", function()
  it("sends the text of a modified buffer as a change, and nothing for a saved one", function()
    local resync = require("config.clippy_resync")
    local sent = {}
    local client = {
      notify = function(_, method, params)
        sent[#sent + 1] = { method, params.contentChanges[1].text }
        return true
      end,
    }
    local path = H.tmpdir() .. "/a.rs"
    write(path, "fn a() {}\n")
    vim.cmd("edit " .. vim.fn.fnameescape(path))
    local buf = vim.api.nvim_get_current_buf()
    H.not_ok(resync.resync(client, buf))
    vim.api.nvim_buf_set_lines(buf, -1, -1, false, { "fn b() {}" })
    H.ok(resync.resync(client, buf))
    H.eq({ { "textDocument/didChange", "fn a() {}\nfn b() {}\n" } }, sent)
    H.ok(#vim.api.nvim_get_autocmds({ group = "xynovim_clippy_resync", event = "LspAttach" }) == 1)
    vim.bo[buf].modified = false
  end)
end)

describe("<CR> and a completion you did not choose (was: a fuzzy preselect was inserted)", function()
  --- Type into a text buffer of a real (child) nvim and return its lines after <CR>.
  local function typed(keys, explicit)
    local path = H.tmpdir() .. "/words.txt"
    write(path, "alphabet_soup\n")
    local job = vim.fn.jobstart({ vim.v.progpath, "--embed", "--headless" }, { rpc = true })
    local function lua(code, ...)
      return vim.rpcrequest(job, "nvim_exec_lua", code, { ... })
    end
    local ok, res = pcall(function()
      lua(
        [[vim.o.columns = 100 vim.o.lines = 30
        vim.cmd("edit " .. vim.fn.fnameescape(...)) vim.cmd("doautocmd User VeryLazy")
        vim.wait(1000)
        pcall(function() require("auto-save").off() end)
        require("lazy").load({ plugins = { "blink.cmp" } })]],
        path
      )
      vim.rpcrequest(job, "nvim_input", "Go")
      vim.wait(300)
      vim.rpcrequest(job, "nvim_input", keys)
      -- the menu of the whole word: on a slow runner one for its first letters is open while the rest of the
      -- keys are still on their way, and a choice made there is gone when they arrive
      H.wait_for(function()
        return lua(
          [[local word = ...
          local blink, list = require("blink.cmp"), require("blink.cmp.completion.list")
          return vim.api.nvim_get_current_line() == word and blink.is_menu_visible()
            and blink.get_selected_item() ~= nil and list.context ~= nil and list.context.bounds.length == #word]],
          keys
        )
      end, 5000, "the completion menu for " .. keys)
      if explicit then
        if explicit == "as the menu redraws" then
          -- a redraw of the menu (no cursor movement) and the choice within 10 ms of it, the timer of the
          -- first firing before Neovim looks for CursorMovedI: the menu closed and Enter was a new line
          lua([[require("blink.cmp.completion.trigger").suppress_events_for_callback(function() end)
            require("blink.cmp.completion.list").select(1)
            vim.wait(50)]])
        else
          lua([[require("blink.cmp.completion.list").select(1)]])
        end
        -- the menu is redrawn around the inserted preview (slower on the macOS runner): Enter goes to the
        -- menu only while it is open with the chosen item
        vim.wait(600)
        local ok, err = pcall(H.wait_for, function()
          return lua([[return require("blink.cmp").is_menu_visible()
            and require("blink.cmp.completion.list").is_explicitly_selected
            and require("blink.cmp").get_selected_item() ~= nil]])
        end, 5000, "the open menu with the chosen item")
        if not ok then
          error(tostring(err) .. "\nstate: " .. lua([[local list = require("blink.cmp.completion.list")
            local item = require("blink.cmp").get_selected_item()
            return vim.inspect({
              menu = require("blink.cmp").is_menu_visible(),
              explicit = list.is_explicitly_selected,
              selected = item and item.label,
              items = vim.tbl_map(function(i) return i.label end, list.items or {}),
              line = vim.api.nvim_get_current_line(),
              bounds = list.context and list.context.bounds,
              context = list.context and list.context.id,
              mode = vim.api.nvim_get_mode().mode,
            }):gsub("%s+", " ")]]), 0)
        end
      end
      vim.rpcrequest(job, "nvim_input", "<CR>")
      vim.wait(600)
      return lua([[return vim.api.nvim_buf_get_lines(0, 0, -1, false)]])
    end)
    vim.fn.jobstop(job)
    assert(ok, res)
    return res
  end

  it("a fuzzy match is left alone: Enter is a new line", function()
    H.eq({ "alphabet_soup", "abt", "" }, typed("abt", false))
  end)

  it("a prefix of the item is completed", function()
    H.eq({ "alphabet_soup", "alphabet_soup" }, typed("alph", false))
  end)

  it("an item you moved to is taken whatever you typed", function()
    H.eq({ "alphabet_soup", "alphabet_soup" }, typed("abt", true))
  end)

  it("an item chosen right as the menu redraws is taken too", function()
    H.eq({ "alphabet_soup", "alphabet_soup" }, typed("abt", "as the menu redraws"))
  end)

  it("in a comment or a string only an explicit choice is taken", function()
    local ux = require("config.ux")
    local item = { label = "alphabet_soup" }
    H.eq(false, ux.enter_accepts(false, item, "alph", true))
    H.eq(true, ux.enter_accepts(true, item, "alph", true))
    H.eq(true, ux.enter_accepts(false, item, "", false))
    local buf = rust_buffer('fn f() {\n    // alph\n    let s = "alph";\n    alph\n}\n')
    H.ok(ux.in_literal({ bufnr = buf, cursor = { 2, 11 } }), "comment")
    H.ok(ux.in_literal({ bufnr = buf, cursor = { 3, 17 } }), "string")
    H.not_ok(ux.in_literal({ bufnr = buf, cursor = { 4, 8 } }), "code")
  end)
end)

--- A real nvim with a real screen (tmux). Returns start(cwd, args), keys(...), and screen(pred) which waits
--- until pred(text) holds and returns the text.
local function terminal(name, width)
  H.need_tmux()
  local t = {}
  function t.start(cwd, args)
    local cmd = { "new-session", "-d", "-s", "k", "-x", tostring(width or 110), "-y", "34", "-c", cwd, vim.v.progpath }
    vim.list_extend(cmd, args)
    H.tmux(cmd, name)
  end
  function t.keys(...)
    H.tmux({ "send-keys", "-t", "k", ... }, name)
  end
  function t.screen(pred, msg)
    local last = ""
    local ok = vim.wait(20000, function()
      local r = H.tmux({ "capture-pane", "-p", "-t", "k" }, name)
      last = r.stdout or ""
      return pred(last)
    end, 200)
    H.ok(ok, (msg or "screen") .. ":\n" .. last)
    return last
  end
  function t.stop()
    H.tmux({ "kill-server" }, name)
  end
  return t
end

describe("floats and notifications on a real screen", function()
  it("the coverage summary has one frame; a toggle notification has no markdown asterisks", function()
    H.need_posix("tmux")
    local dir = H.tmpdir()
    vim.fn.mkdir(dir .. "/src", "p")
    vim.fn.mkdir(dir .. "/target", "p")
    write(dir .. "/Cargo.toml", '[package]\nname = "cov"\nversion = "0.1.0"\n[workspace]\n')
    write(dir .. "/src/lib.rs", "pub fn hello() {}\n")
    write(dir .. "/target/lcov.info", "SF:" .. dir .. "/src/lib.rs\nDA:1,1\nLF:1\nLH:1\nend_of_record\n")
    local t = terminal("float")
    t.start(dir, { "--cmd", "lua vim.g.xynovim_workspace_trust=false", "src/lib.rs" })
    t.screen(function(s)
      return s:find("NORMAL") and s:find("hello")
    end, "start")
    vim.wait(1500)
    t.keys("Space", "u", "s")
    local shot = t.screen(function(s)
      return s:find("Enabled Spelling", 1, true) or s:find("Disabled Spelling", 1, true)
    end, "toggle notification")
    H.no_match(shot, "**Spelling**", true)
    t.keys(":lua require('lazy').load({plugins={'nvim-coverage'}})", "Enter")
    vim.wait(500)
    t.keys(":CoverageLoad", "Enter")
    vim.wait(500)
    t.keys(":CoverageSummary", "Enter")
    shot = t.screen(function(s)
      return s:find("press ? for help", 1, true)
    end, "coverage summary")
    local corners = select(2, shot:gsub("╭", ""))
    local help = shot:match("[^\n]*press %? for help[^\n]*")
    t.stop()
    H.eq(1, select(2, help:gsub("│", "")) - 1, "one frame left and right of the text: " .. help)
    H.ok(corners >= 1)
  end)
end)

describe("Problems panel: a multi-line clippy message is one line", function()
  it("formats only the first line", function()
    H.very_lazy()
    require("lazy").load({ plugins = { "trouble.nvim" } })
    local cfg = require("trouble.config").get("diagnostics")
    H.match(cfg.format, "{xyno_message}", true)
    local f = require("trouble.config").get().formatters.xyno_message
    H.eq("warning: x", f({ item = { message = "warning: x\n  --> src/lib.rs:1:1\n   |\n" } }).text)
  end)
end)

--- A second nvim with the full config and trust switched off (this spec's own temp crates), run in `cwd`
--- with `lua`; returns its output.
local function sub_nvim(cwd, code, timeout)
  local script = H.tmpdir() .. "/probe.lua"
  write(script, code)
  local r = vim
    .system({
      vim.v.progpath,
      "--headless",
      "--cmd",
      "lua vim.g.xynovim_workspace_trust = false",
      "-c",
      "luafile " .. script,
      "-c",
      "qa!",
    }, { cwd = cwd, text = true })
    :wait(timeout or 100000)
  return (r.stdout or "") .. (r.stderr or "")
end

describe("a .rs file outside any crate, opened after a crate file (was: no diagnostics)", function()
  it("gets its own standalone server with diagnostics; so does a path with spaces for clippy", function()
    H.need_rust()
    local root = H.tmpdir() .. "/with space/pro j"
    vim.fn.mkdir(vim.fs.dirname(root), "p")
    H.ok(vim.uv.fs_rename(H.fixture("basic"), root), "move the fixture under a path with spaces")
    local solo = H.tmpdir() .. "/solo.rs"
    write(solo, 'fn lonely() -> i32 { "no" }\n')
    local out = sub_nvim(
      root,
      ([[
      vim.cmd("edit src/lib.rs") vim.cmd("doautocmd User VeryLazy")
      vim.wait(60000, function()
        for _, d in ipairs(vim.diagnostic.get(0)) do
          if d.source == "bacon-ls" then return true end
        end
      end, 200)
      for _, d in ipairs(vim.diagnostic.get(0)) do io.write("\nCRATE=" .. tostring(d.source) .. "\n") end
      vim.cmd("edit " .. vim.fn.fnameescape(%q))
      vim.wait(40000, function() return #vim.diagnostic.get(0) > 0 end, 200)
      io.write("\nSOLO=" .. #vim.diagnostic.get(0) .. "\n")
      io.write("CLIENTS=" .. #vim.lsp.get_clients({ name = "rust-analyzer" }) .. "\n")
      -- more standalone files share ONE standalone server, and each still gets diagnostics
      local bufs = { vim.api.nvim_get_current_buf() }
      for i = 1, 6 do
        local f = vim.fn.tempname() .. ".rs"
        vim.fn.writefile({ "fn lonely" .. i .. "() -> i32 { \"no\" }" }, f)
        vim.cmd("edit " .. vim.fn.fnameescape(f))
        bufs[#bufs + 1] = vim.api.nvim_get_current_buf()
      end
      local function servers() return #vim.lsp.get_clients({ name = "rust-analyzer" }) end
      vim.wait(90000, function()
        return servers() == 2 and vim.iter(bufs):all(function(b) return #vim.diagnostic.get(b) > 0 end)
      end, 300)
      for n, b in ipairs(bufs) do io.write("BUF" .. n .. "=" .. #vim.diagnostic.get(b) .. "\n") end
      io.write("AFTER=" .. servers() .. "\n")
      local procs = 0
      for _, pid in ipairs(vim.api.nvim_get_proc_children(vim.uv.os_getpid())) do
        local p = vim.api.nvim_get_proc(pid)
        if p and p.name == "rust-analyzer" then procs = procs + 1 end
      end
      io.write("PROCS=" .. procs .. "\n")
      vim.wait(2000)
      for _, note in ipairs(Snacks.notifier.get_history()) do io.write("NOTE " .. tostring(note.msg) .. "\n") end
    ]]):format(solo),
      200000
    )
    H.match(out, "CRATE=bacon-ls", true, "clippy on a path with spaces")
    H.match(out, "SOLO=%d*[1-9]", false, out)
    H.match(out, "CLIENTS=2", true)
    H.match(out, "AFTER=2", true, out)
    for n = 1, 7 do
      H.match(out, "BUF" .. n .. "=%d*[1-9]", false, out)
    end
    local procs = tonumber(out:match("PROCS=(%d+)"))
    H.ok(procs and procs <= 2, "rust-analyzer processes: " .. tostring(procs))
    -- replacing the standalone server is silent: no crash notice, no restart
    H.no_match(out, "quit with exit code", true)
    H.no_match(out, "restarting", true)
  end)
end)

describe("a pinned toolchain without rust-analyzer (was: three restarts and 'quit with exit code 1')", function()
  it("reads rustup's complaint and names the toolchain and the command", function()
    local t = require("config.ra_toolchain")
    local name =
      t.missing_in("error: Unknown binary 'rust-analyzer' in official toolchain '1.99.0-x86_64-unknown-linux-gnu'.\n")
    H.eq("1.99.0-x86_64-unknown-linux-gnu", name)
    H.is_nil(t.missing_in("rust-analyzer 1.100.1 (20ddd01 2026-11-25)"))
    H.match(t.message(name, "/w"), "rustup component add rust-analyzer --toolchain 1.99.0", true)
  end)

  it("does not start the server there, says why once, and starts it where the component exists", function()
    H.need_rust()
    local o = vim.system({ "rustup", "toolchain", "list" }, { text = true }):wait(20000)
    local without
    for line in (o.stdout or ""):gmatch("[^\n]+") do
      local tc = line:match("^(%S+)")
      local r = vim.system({ "rustup", "which", "--toolchain", tc, "rust-analyzer" }):wait(20000)
      without = without or (r.code ~= 0 and tc or nil)
    end
    if not without then
      skip("every installed rustup toolchain has rust-analyzer")
    end
    local root = H.fixture("basic")
    write(root .. "/rust-toolchain.toml", ('[toolchain]\nchannel = "%s"\n'):format(without))
    local out = sub_nvim(
      root,
      [[
      vim.cmd("edit src/lib.rs") vim.cmd("doautocmd User VeryLazy")
      vim.wait(8000)
      for _, n in ipairs(Snacks.notifier.get_history()) do io.write("\nNOTE " .. n.msg .. "\n") end
      io.write("CLIENTS=" .. #vim.lsp.get_clients({ name = "rust-analyzer" }) .. "\n")
    ]]
    )
    H.match(out, "rustup component add rust-analyzer --toolchain " .. without, true)
    H.no_match(out, "exit code 1", true)
    H.match(out, "CLIENTS=0", true)
  end)
end)

describe(":RustNew in a directory whose name has # and % (field test list)", function()
  it("creates the project, cds into it and opens main.rs", function()
    H.need_rust()
    local parent = H.tmpdir() .. "/h#sh %p"
    vim.fn.mkdir(parent, "p")
    local out = sub_nvim(
      H.tmpdir(),
      ([[
      vim.cmd("doautocmd User VeryLazy") vim.wait(500)
      require("lazy").load({ plugins = { "xyno-new.nvim" } })
      local answers = { "demo", %q }
      vim.ui.input = function(_, cb) cb(table.remove(answers, 1)) end
      vim.cmd("RustNewBin")
      vim.wait(30000, function() return vim.api.nvim_buf_get_name(0):match("main%%.rs$") end)
      io.write("\nBUF=" .. vim.api.nvim_buf_get_name(0) .. "\n")
      io.write("LINE=" .. vim.api.nvim_buf_get_lines(0, 0, 1, false)[1] .. "\n")
    ]]):format(parent)
    )
    local opened = vim.fs.normalize(out:match("BUF=([^\r\n]*)") or "")
    H.eq(vim.fs.normalize(vim.uv.fs_realpath(parent) .. "/demo/src/main.rs"), opened:gsub("//+", "/"), out)
    H.match(out, "LINE=fn main()", true)
  end)
end)

describe(":checkhealth xynovim gives the exact command for what only the machine's owner can fix", function()
  it("every tool it can find missing has a command", function()
    local hints = require("xynovim.install_hints")
    local pacman = function(bin)
      return bin == "pacman"
    end
    H.eq("sudo pacman -S lazygit", hints.command("lazygit", pacman))
    H.eq("cargo install cargo-nextest --locked", hints.command("cargo-nextest", pacman))
    H.eq(":MasonInstall bacon-ls", hints.command("bacon-ls", pacman))
    local src = io.open(H.repo .. "/lua/xynovim/health.lua"):read("*a")
    local tools = src:match("local TOOLS = (%b{})")
    for name in tools:gmatch('\n  {%s*"([%w%-_]+)",') do
      H.ok(hints.command(name, pacman), "no command for " .. name)
    end
  end)

  it("tmux lines, unused plugin directories and the blink backoff name what to type", function()
    local hints = require("xynovim.install_hints")
    local missing = hints.tmux_missing(function(option)
      return ({ ["set-clipboard"] = "external\n", ["focus-events"] = "on\n", ["allow-passthrough"] = "off\n" })[option]
        or "xterm*:clipboard\n"
    end)
    local lines = vim.tbl_map(function(m)
      return m[1]
    end, missing)
    H.has(lines, "set -g set-clipboard on")
    H.has(lines, "set -g allow-passthrough on")
    H.has(lines, "set -as terminal-features ',*:RGB'")
    H.not_ok(vim.tbl_contains(lines, "set -g focus-events on"))
    H.very_lazy()
    local root = require("lazy.core.config").options.root
    local fake = root .. "/xyno-test-orphan-plugin"
    if root:find(vim.env.XDG_DATA_HOME or "\0", 1, true) then
      H.eq("table", type(hints.orphans()))
    end
    H.not_ok(vim.uv.fs_stat(fake), "nothing is created in the real data directory")
    local plan = require("config.blink_binary").plan({ now = 100000, pid = 1, last_attempt = 99999 })
    H.eq("backoff", plan.state)
    H.match(plan.why, "rm ", true)
  end)
end)

describe("<leader>rm on a built-in derive (was: 'No macro under cursor!')", function()
  it("goes to :MacroExpand on a built-in derive, to rustaceanvim everywhere else", function()
    local ran = {}
    vim.api.nvim_create_user_command("MacroExpand", function()
      ran[#ran + 1] = "MacroExpand"
    end, { force = true })
    vim.api.nvim_create_user_command("RustLsp", function(a)
      ran[#ran + 1] = "RustLsp " .. a.args
    end, { force = true, nargs = "*" })
    local ok, e = pcall(function()
      rust_buffer('#[derive(Debug, Serialize)]\nstruct P;\nfn f() { println!("x") }\n')
      local run = require("config.rust_assist").expand_macro
      for _, at in ipairs({ { 1, 10 }, { 1, 17 }, { 3, 10 } }) do
        vim.api.nvim_win_set_cursor(0, at)
        run()
      end
    end)
    vim.api.nvim_del_user_command("RustLsp")
    vim.api.nvim_del_user_command("MacroExpand")
    assert(ok, e)
    H.eq({ "MacroExpand", "RustLsp expandMacro", "RustLsp expandMacro" }, ran)
  end)
end)

describe("Overseer cargo tasks and :RustContext (were: plain cargo, whatever was chosen)", function()
  it("adds the stored features and target before any --, only for a non-default context", function()
    require("lazy").load({ plugins = { "xyno-rust.nvim" } })
    local rc = require("xyno_rust.rust_context")
    local guard = require("config.rust_context_guard")
    local saved = { rc.root, guard.get }
    local ctx
    rc.root = function()
      return "/w"
    end
    guard.get = function()
      return ctx
    end
    local apply = require("config.overseer_context").apply
    local ok, e = pcall(function()
      ctx = { all = false, features = { "ssr" }, target = "wasm32-unknown-unknown" }
      H.eq(
        { "cargo", "test", "--features", "ssr", "--target", "wasm32-unknown-unknown", "--", "x" },
        apply({ cmd = { "cargo", "test", "--", "x" }, cwd = "/w" }).cmd
      )
      H.eq({ "cargo", "clean" }, apply({ cmd = { "cargo", "clean" }, cwd = "/w" }).cmd)
      ctx = nil
      H.eq({ "cargo", "build" }, apply({ cmd = { "cargo", "build" }, cwd = "/w" }).cmd)
    end)
    rc.root, guard.get = saved[1], saved[2]
    assert(ok, e)
  end)

  it("the hook is on the real templates once overseer is loaded", function()
    H.very_lazy()
    local overseer = require("overseer")
    local added = {}
    local orig = overseer.add_template_hook
    overseer.add_template_hook = function(opts, hook)
      added[#added + 1] = opts.module
      return orig(opts, hook)
    end
    require("config.overseer_context").setup()
    overseer.add_template_hook = orig
    H.eq({ "^cargo$" }, added)
    H.ok(#vim.api.nvim_get_autocmds({ event = "User", pattern = "LazyLoad" }) > 0)
  end)
end)

describe("a line with many diagnostics (was: a run of bullets without a count)", function()
  local function drawn(n)
    local buf = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_set_current_buf(buf)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "x" })
    local ns = vim.api.nvim_create_namespace("xyno_count_" .. n)
    local list = {}
    for i = 1, n do
      list[i] = { lnum = 0, col = 0, severity = vim.diagnostic.severity.WARN, message = "w" .. i }
    end
    vim.diagnostic.set(ns, buf, list)
    local text = ""
    H.wait_for(function()
      for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, -1, 0, -1, { details = true })) do
        if m[4].virt_text then
          text = table.concat(vim.tbl_map(function(c)
            return c[1]
          end, m[4].virt_text))
        end
      end
      return text:find(" w%d")
    end, 3000, "virtual text")
    vim.diagnostic.reset(ns, buf)
    return text
  end

  it("starts with the number above four, and shows plain glyphs up to four", function()
    H.very_lazy()
    require("lazy").load({ plugins = { "nvim-lspconfig" } }) -- LazyVim sets the diagnostic display there
    H.wait_for(function()
      return vim.diagnostic.config().virtual_text
    end, 3000, "virtual text configured")
    local many = drawn(9)
    H.match(many, "9 ", true)
    local glyph = require("config.ui").prefix({ severity = vim.diagnostic.severity.WARN })
    H.eq(3, select(2, many:gsub(vim.pesc(glyph), "")), many)
    local few = drawn(3)
    H.eq(3, select(2, few:gsub(vim.pesc(glyph), "")), few)
    H.not_ok(few:find("3 ", 1, true), few)
  end)
end)

describe("<Space>r, a pause, then a key outside Rust (was: Vim replaced a character and auto-save wrote it)", function()
  it("changes nothing and says where the map lives; Rust buffers keep their popup", function()
    H.need_posix("tmux")
    local dir = H.tmpdir()
    write(dir .. "/a.txt", "hello world\n")
    write(dir .. "/m.rs", "fn main() {}\n")
    local t = terminal("leader-r")
    t.start(dir, { "--cmd", "lua vim.g.xynovim_workspace_trust=false", "a.txt" })
    t.screen(function(s)
      return s:find("NORMAL") and s:find("hello world")
    end, "start")
    vim.wait(1500)
    t.keys("Space")
    vim.wait(100)
    t.keys("r")
    vim.wait(1200)
    t.keys("v")
    local shot = t.screen(function(s)
      return s:find("Rust maps work in Rust buffers", 1, true) or not s:find("hello world", 1, true)
    end, "the message")
    H.match(shot, "hello world", true)
    vim.wait(1500) -- auto-save's delay
    H.eq("hello world\n", io.open(dir .. "/a.txt"):read("*a"))
    t.keys(":edit m.rs", "Enter")
    t.screen(function(s)
      return s:find("fn main", 1, true)
    end, "rust file")
    vim.wait(1500)
    t.keys("Space", "r")
    t.screen(function(s)
      return s:find("Cargo features", 1, true) or s:find("+rust", 1, true) or s:find("Reload workspace", 1, true)
    end, "which-key popup of the Rust group")
    t.stop()
  end)
end)

describe("entries of the known-issues list that a later change had already fixed", function()
  it("<leader>rR says that it reloads (rustaceanvim's own notices)", function()
    local ra = require("rustaceanvim.rust_analyzer")
    local saved = ra.any_buf_request
    ra.any_buf_request = function(_, _, handler)
      handler(nil)
    end
    H.settle_notify()
    local cap = H.capture_notify()
    local ok, e = pcall(function()
      package.loaded["rustaceanvim.commands.workspace_refresh"] = nil
      require("rustaceanvim.commands.workspace_refresh")()
    end)
    cap.restore()
    ra.any_buf_request = saved
    assert(ok, e)
    local text = table.concat(
      vim.tbl_map(function(n)
        return n.msg
      end, cap.list),
      "\n"
    )
    H.match(text, "Reloading Cargo Workspace", true)
    H.match(text, "Cargo workspace reloaded", true)
  end)

  it("rust-analyzer and bacon-ls agree on the position encoding (no mixed-encoding warning)", function()
    H.need_rust()
    local root = H.fixture("basic")
    local out = sub_nvim(
      root,
      [[
      vim.cmd("edit src/lib.rs") vim.cmd("doautocmd User VeryLazy")
      vim.wait(60000, function()
        return #vim.lsp.get_clients({ bufnr = 0, name = "rust-analyzer" }) > 0 and #vim.lsp.get_clients({ bufnr = 0, name = "bacon_ls" }) > 0
      end, 200)
      for _, c in ipairs(vim.lsp.get_clients({ bufnr = 0 })) do io.write("\nENC " .. c.name .. " " .. c.offset_encoding .. "\n") end
    ]]
    )
    -- every client of the buffer speaks utf-16; bacon-ls is one of them wherever it is installed
    local seen = {}
    for name, enc in out:gmatch("ENC (%S+) (%S+)") do
      H.eq("utf-16", enc, name)
      seen[name] = true
    end
    H.ok(seen["rust-analyzer"], out)
    if H.os == "linux" then
      H.ok(seen.bacon_ls, out)
    end
  end)

  it("the statusline keeps the file name at 80 columns", function()
    H.need_posix("tmux")
    local dir = H.tmpdir()
    vim.fn.mkdir(dir .. "/a_rather_long_directory_name/another_long_one", "p")
    write(dir .. "/a_rather_long_directory_name/another_long_one/the_file_name.txt", "x\n")
    local t = terminal("narrow", 80)
    t.start(dir, { "a_rather_long_directory_name/another_long_one/the_file_name.txt" })
    t.screen(function(s)
      local last = s:match("([^\n]*NORMAL[^\n]*)") or s:match("([^\n]* N [^\n]*)") or ""
      return last:find("the_file_name.txt", 1, true) ~= nil
    end, "file name in the statusline")
    t.stop()
  end)
end)

describe("a save inside a git submodule and local history", function()
  it("is recorded in the submodule's own repository", function()
    H.need_posix("git submodule")
    local base = H.tmpdir()
    local function git(cwd, ...)
      local o = vim
        .system(
          { "git", "-c", "user.name=a", "-c", "user.email=a@a", "-c", "protocol.file.allow=always", ... },
          { cwd = cwd, text = true }
        )
        :wait(30000)
      H.eq(0, o.code, o.stderr)
      return vim.trim(o.stdout)
    end
    vim.fn.mkdir(base .. "/lib", "p")
    git(base .. "/lib", "init", "-q", "-b", "main")
    write(base .. "/lib/l.txt", "one\n")
    git(base .. "/lib", "add", "-A")
    git(base .. "/lib", "commit", "-qm", "i")
    vim.fn.mkdir(base .. "/app", "p")
    git(base .. "/app", "init", "-q", "-b", "main")
    git(base .. "/app", "submodule", "add", "-q", base .. "/lib", "lib")
    git(base .. "/app", "commit", "-qm", "i")
    require("lazy").load({ plugins = { "xyno-history.nvim" } })
    write(base .. "/app/lib/l.txt", "changed in the submodule\n")
    local done = false
    require("xyno_history").snapshot({
      path = base .. "/app/lib/l.txt",
      force = true,
      done = function()
        done = true
      end,
    })
    H.wait_for(function()
      return done
    end, 30000, "snapshot")
    H.eq("changed in the submodule", git(base .. "/app/lib", "show", "refs/lochist/main:l.txt"))
  end)
end)

describe("codelldb's console (was: commands mode, `sum + 100` was an unknown command)", function()
  it("a Rust launch asks for evaluate mode, and a live session evaluates a plain expression", function()
    H.need_rust()
    if not vim.uv.fs_stat(vim.fn.stdpath("data") .. "/mason/bin/codelldb") then
      skip("codelldb is not installed (:MasonInstall codelldb)")
    end
    local dir = H.tmpdir()
    vim.fn.mkdir(dir .. "/src", "p")
    write(dir .. "/Cargo.toml", '[package]\nname = "repl"\nversion = "0.1.0"\nedition = "2021"\n[workspace]\n')
    write(dir .. "/src/main.rs", 'fn main() {\n    let sum = 41;\n    println!("{sum}");\n}\n')
    local build = vim
      .system({ "cargo", "build", "-q", "--offline" }, { cwd = dir, env = { CARGO_PROFILE_DEV_DEBUG = "2" }, text = true })
      :wait(90000)
    H.eq(0, build.code, build.stderr)
    local out = sub_nvim(
      dir,
      [[
      vim.cmd("edit src/main.rs") vim.cmd("doautocmd User VeryLazy") vim.wait(1000)
      require("lazy").load({ plugins = { "nvim-dap", "mason-nvim-dap.nvim" } })
      vim.wait(1500)
      local dap, stop = require("dap"), nil
      dap.listeners.after.event_stopped["probe"] = function(_, body) stop = body end
      vim.api.nvim_win_set_cursor(0, { 3, 0 })
      dap.toggle_breakpoint()
      dap.run({ type = "codelldb", request = "launch", name = "p", sourceLanguages = { "rust" },
        program = vim.fn.getcwd() .. "/target/debug/repl", cwd = vim.fn.getcwd() })
      vim.wait(40000, function() return stop ~= nil end)
      local function ask(cmd, args)
        local res, err, got
        dap.session():request(cmd, args, function(e, r) err, res, got = e, r, true end)
        vim.wait(10000, function() return got end)
        return res, err
      end
      local frames = ask("stackTrace", { threadId = stop.threadId })
      local res, err = ask("evaluate", { expression = "sum + 100", context = "repl", frameId = frames.stackFrames[1].id })
      io.write("\nEVAL=" .. tostring(res and res.result or err and err.message) .. "\n")
      dap.terminate()
      vim.wait(3000, function() return dap.session() == nil end)
    ]]
    )
    H.match(out, "EVAL=141", true)
  end)
end)

describe("neotest results from rustaceanvim (were: ignored tests passed, stale marks after a build error)", function()
  local function crate(body)
    local dir = H.tmpdir()
    vim.fn.mkdir(dir .. "/src", "p")
    write(dir .. "/Cargo.toml", '[package]\nname = "nt"\nversion = "0.1.0"\nedition = "2021"\n[workspace]\n')
    write(dir .. "/src/lib.rs", body)
    local o = vim.system({ "cargo", "test", "--offline", "--no-fail-fast" }, { cwd = dir, text = true }):wait(90000)
    local out = dir .. "/output"
    write(out, (o.stderr or "") .. (o.stdout or ""))
    return dir .. "/src/lib.rs", out, o.code
  end

  local function run(file, out, code)
    local trans = require("rustaceanvim.neotest.trans")
    local nodes = { { id = file, type = "file" } }
    for _, n in ipairs({ "tests::good", "tests::off", "documented" }) do
      nodes[#nodes + 1] = { id = trans.get_position_id(file, n), type = "test" }
    end
    local tree = {
      iter_nodes = function()
        return ipairs(vim.tbl_map(function(d)
          return {
            data = function()
              return d
            end,
          }
        end, nodes))
      end,
    }
    local results = require("config.neotest_results").wrap(require("rustaceanvim.neotest").results)({
      context = { pos_id = file, file = file, type = "file", tree = tree, is_cargo_test = true },
    }, { code = code, output = out })
    return function(i)
      return results[nodes[i].id] and results[nodes[i].id].status
    end
  end

  local SRC =
    "#[cfg(test)]\nmod tests {\n    #[test]\n    fn good() {}\n    #[test]\n    #[ignore]\n    fn off() {}\n}\n"

  it("an ignored test is skipped, not passed, after an all-green run", function()
    H.need_rust()
    require("lazy").load({ plugins = { "rustaceanvim" } })
    local file, out, code = crate(SRC)
    H.eq(0, code)
    local status = run(file, out, code)
    H.eq("passed", status(1))
    H.is_nil(status(2) == "skipped" or nil, "the test that ran keeps the file's result")
    H.eq("skipped", status(3))
    H.eq("skipped", status(4), "a doctest position: `cargo test` of a module does not run it")
  end)

  it("a build error replaces every test's mark", function()
    H.need_rust()
    local file, out, code = crate(SRC .. 'fn broken() -> u8 { "no" }\n')
    H.ok(code ~= 0)
    local status = run(file, out, code)
    H.eq("failed", status(1))
    H.eq("skipped", status(2))
    H.eq("skipped", status(3))
  end)

  it("is installed on the adapter when neotest is set up", function()
    local out = sub_nvim(
      H.tmpdir(),
      [[
      vim.cmd("doautocmd User VeryLazy") vim.wait(500)
      require("lazy").load({ plugins = { "neotest" } })
      vim.wait(2000, function() return (package.loaded["rustaceanvim.neotest"] or {}).xynovim_results end)
      io.write("\nWRAPPED=" .. tostring((package.loaded["rustaceanvim.neotest"] or {}).xynovim_results) .. "\n")
    ]]
    )
    H.match(out, "WRAPPED=true", true)
  end)
end)

describe("a crate file opened after a standalone file", function()
  it("gets the crate's own server, not the standalone one, also while that one is being replaced", function()
    H.need_rust()
    local root = H.fixture("basic")
    local solo, other = H.tmpdir() .. "/first.rs", H.tmpdir() .. "/second.rs"
    write(solo, "fn a() {}\n")
    write(other, "fn b() {}\n")
    local out = sub_nvim(
      H.tmpdir(),
      ([[
      local function ra(b) return vim.lsp.get_clients({ bufnr = b, name = "rust-analyzer" })[1] end
      vim.cmd("edit " .. vim.fn.fnameescape(%q)) vim.cmd("doautocmd User VeryLazy")
      vim.wait(60000, function() return ra(0) end, 100)
      vim.cmd("edit " .. vim.fn.fnameescape(%q))
      vim.wait(1500) -- the standalone server is replaced now
      vim.cmd("edit " .. vim.fn.fnameescape(%q))
      vim.wait(60000, function() return ra(0) and ra(0).initialized end, 100)
      local c = ra(0)
      io.write("\nROOT=" .. vim.fs.normalize(c and c.root_dir or "none") .. "\n")
      io.write("DETACHED=" .. tostring(c and vim.tbl_get(c.config, "init_options", "detachedFiles") ~= nil) .. "\n")
    ]]):format(solo, other, root .. "/src/lib.rs"),
      180000
    )
    H.has(out, "ROOT=" .. vim.fs.normalize(vim.uv.fs_realpath(root)))
    H.has(out, "DETACHED=false")
  end)
end)
