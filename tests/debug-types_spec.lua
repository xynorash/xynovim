-- xyno-timeout: 300
-- Rust type names in the debugger (config/dap_types.lua + scripts/lldb/xyno_types.py), against a REAL codelldb
-- session: every variables / evaluate reply names the Rust type, not the C type lldb's clang type system calls it
-- (`unsigned short` for u16, `char` for i8, `long` for isize, `T *` for every reference and pointer).
local H = require("xynotest.helpers")
local T = require("config.dap_types")

describe("C type names (pure)", function()
  it("translates what lldb's type system prints into Rust", function()
    H.eq("u16", T.from_c("unsigned short"))
    -- Windows' `long` is 32 bits (an MSVC build has no DWARF, only these words)
    H.eq("i32", T.from_c("long", true))
    H.eq("u32", T.from_c("unsigned long", true))
    H.eq("u64", T.from_c("unsigned long long", true))
    H.eq("Vec<i32>", T.from_c("Vec<long>", true))
    H.eq("i64", T.from_c("long", false))
    H.eq("i8", T.from_c("char"))
    H.eq("isize?", T.from_c("isize?")) -- not a C name: left alone
    H.eq("i64", T.from_c("long", false))
    H.eq("u128", T.from_c("unsigned __int128"))
    H.eq("char", T.from_c("char32_t"))
    H.eq("*const u16", T.from_c("unsigned short *"))
    H.eq("*const *const i32", T.from_c("int **"))
    H.eq("[u16; 3]", T.from_c("unsigned short[3]"))
    H.eq("fn(u32) -> u64", T.from_c("unsigned long (*)(unsigned int)", false))
    H.eq("Vec<u16>", T.from_c("Vec<unsigned short>"))
    H.eq("HashMap<u32, i8>", T.from_c("HashMap<unsigned int, char>"))
    -- already Rust: unchanged (also the MSVC names of Windows, and words that only contain a C name)
    for _, same in ipairs({ "u16", "&[u16]", "(u16, i64)", "Option<&u16>", "Shortcut", "Longest<u8>", "P" }) do
      H.eq(same, T.from_c(same))
    end
  end)
end)

local S

-- The Rust names are in DWARF. Windows' MSVC toolchain writes PDB files, which do not have them (they are
-- covered at the end of this file); the GNU toolchain's target writes DWARF, so on Windows the fixture of the
-- name tests is built for it.
local GNU = "x86_64-pc-windows-gnu"

local function need()
  H.need_rust()
  if not H.mason_bin("codelldb") then
    H.skip_file("Mason's codelldb is not installed")
  end
  H.known_issue_live_debug()
end

local function session_setup()
  need()
  if H.is_win then
    local o = vim.system({ "rustup", "target", "list", "--installed" }, { text = true }):wait(60000)
    if o.code ~= 0 or not o.stdout:find(GNU, 1, true) then
      H.skip_file("needs the " .. GNU .. " target (`rustup target add " .. GNU .. "`): MSVC writes PDB, not DWARF")
    end
  end
  if not S then
    local dir = vim.uv.fs_realpath(H.tmpdir())
    vim.fn.mkdir(dir .. "/src", "p")
    local src = H.fixtures .. "/debug-types/"
    assert(vim.uv.fs_copyfile(src .. "Cargo.toml", dir .. "/Cargo.toml"))
    assert(vim.uv.fs_copyfile(src .. "src/main.rs", dir .. "/src/main.rs"))
    vim.cmd.cd(vim.fn.fnameescape(dir))
    vim.cmd.edit(vim.fn.fnameescape(dir .. "/src/main.rs"))
    H.very_lazy()
    local build = H.is_win and { "cargo", "build", "--target", GNU } or { "cargo", "build" }
    local b = vim.system(build, { cwd = dir, text = true }):wait(180000)
    H.eq(0, b.code, "building the fixture: " .. (b.stderr or ""))
    local lines = {}
    for i, l in ipairs(vim.fn.readfile(dir .. "/src/main.rs")) do
      for _, tag in ipairs({ "STOP", "GENERIC" }) do
        if l:find("// " .. tag, 1, true) then
          lines[tag] = i
        end
      end
    end
    S = {
      dir = dir,
      bin = dir
        .. "/target/"
        .. (H.is_win and (GNU .. "/") or "")
        .. "debug/debug-types"
        .. (H.is_win and ".exe" or ""),
      buf = vim.api.nvim_get_current_buf(),
      lines = lines,
    }
  end
  return S
end

local function launch()
  local s = session_setup()
  require("lazy").load({ plugins = { "nvim-dap", "mason-nvim-dap.nvim" } })
  require("lazy.core.config").plugins["mason-nvim-dap.nvim"].opts.handlers.codelldb({
    name = "codelldb",
    adapters = require("mason-nvim-dap.mappings.adapters").codelldb,
    configurations = require("mason-nvim-dap.mappings.configurations").codelldb,
    filetypes = require("mason-nvim-dap.mappings.filetypes").codelldb,
  })
  local dap = require("dap")
  local cfg = vim.deepcopy(dap.configurations.rust[1])
  cfg.program = s.bin
  dap.run(cfg)
end

local function stopped()
  local dap = require("dap")
  return H.wait_for(function()
    local x = dap.session()
    return x and x.stopped_thread_id and x.current_frame and x
  end, 90000, "the debugger to stop")
end

local function request(s, cmd, args)
  local res
  s:request(cmd, args, function(err, body)
    res = { err = err, body = body }
  end)
  H.wait_for(function()
    return res
  end, 20000, "dap " .. cmd)
  H.is_nil(res.err and res.err.message, "dap " .. cmd)
  return res.body
end

--- { name = variable } of one variables reply.
local function vars(s, ref)
  local out = {}
  for _, v in ipairs(request(s, "variables", { variablesReference = ref }).variables) do
    out[v.name] = v
  end
  return out
end

local function locals(s)
  for _, sc in ipairs(request(s, "scopes", { frameId = s.current_frame.id }).scopes) do
    if sc.name:find("Local") then
      return vars(s, sc.variablesReference)
    end
  end
end

--- "name: type" of the variable at `path` (child names), from the top `tree`.
local function type_at(s, tree, path)
  local v
  for i, name in ipairs(path) do
    v = tree[name]
    H.ok(v, "no variable " .. table.concat(path, " / ", 1, i) .. " in " .. vim.inspect(vim.tbl_keys(tree)))
    if i < #path then
      tree = vars(s, v.variablesReference)
    end
  end
  return v
end

--- "name: type" of every type in the first two levels of `top` that is still spelled as C.
local function c_spellings(s, top)
  local c = {}
  for name, v in pairs(top) do
    local list = { { name, v } }
    if v.variablesReference > 0 then
      for cn, cv in pairs(vars(s, v.variablesReference)) do
        list[#list + 1] = { name .. "." .. cn, cv }
      end
    end
    for _, item in ipairs(list) do
      local t = item[2].type or ""
      if t:find("unsigned") or t:find("__int") or t:find("%*$") or t:find("char32_t") or t:find("%f[%w]long%f[%W]") then
        c[#c + 1] = item[1] .. ": " .. t
      end
    end
  end
  return c
end

after_each(function()
  local ok, dap = pcall(require, "dap")
  if ok then
    pcall(function()
      dap.terminate()
      require("dap.breakpoints").clear()
      H.wait_for(function()
        return dap.session() == nil
      end, 15000, "the session to end")
    end)
  end
end)

describe("Rust type names (real codelldb)", function()
  it("names every local, child and evaluate result in Rust", function()
    local s0 = session_setup()
    require("dap.breakpoints").set({}, s0.buf, s0.lines.STOP)
    launch()
    local s = stopped()
    local top = locals(s)
    local expect = {
      { { "x" }, "&u16" },
      { { "x", "*x" }, "u16" },
      { { "rm" }, "&mut u32" },
      { { "n" }, "usize" },
      { { "p" }, "P" },
      { { "p", "a" }, "u8" },
      { { "p", "g" }, "i8" },
      { { "p", "f" }, "usize" },
      { { "p", "l" }, "isize" },
      { { "p", "p" }, "char" },
      { { "port" }, "u16" },
      { { "v" }, "Vec<u16>" },
      { { "v", "[0]" }, "u16" },
      { { "w", "r" }, "&u16" },
      { { "w", "rm" }, "&mut u32" },
      { { "w", "s" }, "&str" },
      { { "w", "arr" }, "[u8; 4]" },
      { { "w", "arr", "[0]" }, "u8" },
      { { "w", "f" }, "fn(u32) -> u64" },
      { { "w", "b" }, "Box<u16>" },
      { { "w", "raw" }, "*const P" },
      { { "w", "raw", "f" }, "usize" },
      { { "w", "nest" }, "Vec<Vec<i8>>" },
      { { "w", "nest", "[0]" }, "Vec<i8>" },
      { { "w", "nest", "[0]", "[0]" }, "i8" },
      { { "e" }, "E" },
      { { "e", "0" }, "u16" },
      { { "e2", "x" }, "*const u8" },
      { { "e2", "y" }, "*mut i64" },
      { { "m" }, "HashMap<usize, i8>" },
      { { "m", "[0]" }, "(usize, i8)" },
      { { "m", "[0]", "0" }, "usize" },
      { { "m", "[0]", "1" }, "i8" },
      { { "set" }, "HashSet<u64>" },
      { { "set", "[0]" }, "u64" },
      { { "tree" }, "BTreeMap<u32, isize>" },
      { { "dq" }, "VecDeque<i16>" },
      { { "dq", "[0]" }, "i16" },
      { { "o" }, "Option<u64>" },
      { { "o", "0" }, "u64" },
      { { "res" }, "Result<usize, i16>" },
      { { "res", "0" }, "i16" },
      { { "rc" }, "Rc<u32>" },
      { { "rc", "value" }, "u32" },
      { { "arc" }, "Arc<Vec<usize>>" },
      { { "ptr" }, "*const u16" },
      { { "ptr", "*ptr" }, "u16" },
      { { "pp" }, "&&u16" },
      { { "pp", "*pp" }, "&u16" },
      { { "pair", "1" }, "i128" },
      { { "big" }, "[u16; 3]" },
      { { "big", "[0]" }, "u16" },
      -- the innermost `shadow` is the u64, the outer one a u8
      { { "shadow" }, "u64" },
    }
    local wrong = {}
    for _, e in ipairs(expect) do
      local got = type_at(s, top, e[1]).type
      if got ~= e[2] then
        wrong[#wrong + 1] = ("%s: want %s, got %s"):format(table.concat(e[1], "."), e[2], tostring(got))
      end
    end
    H.eq({}, wrong)
    H.eq({}, c_spellings(s, top))
    -- values that lldb printed as C strings / code points
    H.eq("[1, 2, 3, 4]", type_at(s, top, { "w", "arr" }).value)
    H.eq("'é'", type_at(s, top, { "p", "p" }).value)
    H.match(type_at(s, top, { "e2", "x" }).value, "^0x%x+$")
    H.eq("-1", type_at(s, top, { "p", "g" }).value)

    -- hover / watch evaluations
    local frame = s.current_frame.id
    local evals = {
      port = "u16",
      ["p.f"] = "usize",
      ["&port"] = "&u16",
      ["*ptr"] = "u16",
      v = "Vec<u16>",
      ["v[1]"] = "u16",
      ["w.r"] = "&u16",
      ["w.nest[0]"] = "Vec<i8>",
      pp = "&&u16",
      shadow = "u64",
    }
    local got = {}
    for expr, _ in pairs(evals) do
      for _, context in ipairs({ "hover", "watch" }) do
        local body = request(s, "evaluate", { expression = expr, context = context, frameId = frame })
        got[expr] = require("config.dap_values").type_short(body.type)
        H.eq(evals[expr], got[expr], context .. " " .. expr)
      end
    end
  end)

  it("names the type of each instantiation of a generic function", function()
    local s0 = session_setup()
    require("dap.breakpoints").set({}, s0.buf, s0.lines.GENERIC)
    launch()
    local s = stopped()
    local first = locals(s)
    H.eq("usize", first.value.type)
    H.eq("usize", first.copy.type)
    s.stopped_thread_id = s.stopped_thread_id
    local before = s.current_frame
    require("dap").continue()
    H.wait_for(function()
      return s.current_frame and s.current_frame ~= before and s.stopped_thread_id
    end, 30000, "the second stop")
    local second = locals(s)
    H.eq("i8", second.value.type)
    H.eq("-1", second.value.value)
  end)
end)

describe("types without debug names to read (an MSVC build)", function()
  it("`&x` stays a reference, other C pointers stay raw", function()
    T.setup()
    local before = require("dap").listeners.before
    local session = { config = { type = "codelldb", sourceLanguages = { "rust" } } }
    session.xyno_types = { refs = {}, ips = {}, own = {}, names = {}, queue = {}, wanted_refs = { [7] = true } }
    local body = { type = "alloc::string::String *" }
    before.evaluate.xynovim_types(session, nil, body, {}, 7)
    H.eq("&String", body.type)
    local raw = { type = "unsigned short *" }
    before.evaluate.xynovim_types(session, nil, raw, {}, 8)
    H.eq("*const u16", raw.type)
  end)
end)

-- What a PDB build cannot say: `usize` is stored as the same type as `u64`, a reference as the same pointer as
-- `*const T`. The names are still Rust's.
if H.is_win then
  describe("an MSVC build (real codelldb)", function()
    it("names every local and child in Rust words, no C spelling", function()
      local dwarf = session_setup()
      local b = vim.system({ "cargo", "build" }, { cwd = dwarf.dir, text = true }):wait(180000)
      H.eq(0, b.code, "building the fixture: " .. (b.stderr or ""))
      vim.cmd.cd(vim.fn.fnameescape(dwarf.dir))
      vim.cmd.edit(vim.fn.fnameescape(dwarf.dir .. "/src/main.rs"))
      require("dap.breakpoints").set({}, vim.api.nvim_get_current_buf(), dwarf.lines.STOP)
      local bin = dwarf.bin
      dwarf.bin = dwarf.dir .. "/target/debug/debug-types.exe"
      local ok, err = pcall(launch)
      dwarf.bin = bin
      assert(ok, err)
      local s = stopped()
      local top = locals(s)
      H.ok(next(top), "no locals")
      H.eq({}, c_spellings(s, top))
      H.eq("u16", top.port.type)
      H.eq("u64", top.n.type) -- `usize`
    end)
  end)
end
