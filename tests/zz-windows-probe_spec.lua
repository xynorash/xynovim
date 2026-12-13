-- xyno-timeout: 900
-- TEMPORARY probe (branch probe/windows-codelldb): what codelldb does on windows-latest.
local H = require("xynotest.helpers")
local function OUT(...)
  io.stdout:write("PROBE " .. table.concat(vim.tbl_map(tostring, { ... }), " ") .. "\n")
  io.stdout:flush()
end

local function copy(from, to)
  for name, t in vim.fs.dir(from, { depth = 8 }) do
    if t ~= "directory" then
      vim.fn.mkdir(vim.fs.dirname(to .. "/" .. name), "p")
      assert(vim.uv.fs_copyfile(from .. "/" .. name, to .. "/" .. name))
    end
  end
end

local function setup_dap()
  H.very_lazy()
  require("lazy").load({ plugins = { "nvim-dap", "mason-nvim-dap.nvim" } })
  require("lazy.core.config").plugins["mason-nvim-dap.nvim"].opts.handlers.codelldb({
    name = "codelldb",
    adapters = require("mason-nvim-dap.mappings.adapters").codelldb,
    configurations = require("mason-nvim-dap.mappings.configurations").codelldb,
    filetypes = require("mason-nvim-dap.mappings.filetypes").codelldb,
  })
  return require("dap")
end

local function run(dap, bin, main, tag)
  vim.cmd.edit(vim.fn.fnameescape(main))
  require("dap.breakpoints").clear()
  local line
  for i, l in ipairs(vim.fn.readfile(main)) do
    if l:find("// " .. tag, 1, true) then
      line = i
    end
  end
  require("dap.breakpoints").set({}, vim.api.nvim_get_current_buf(), line)
  local cfg = vim.deepcopy(dap.configurations.rust[1])
  cfg.program = bin
  dap.listeners.after.event_output["probe"] = function(_, b)
    OUT("output", b.category or "", (b.output or ""):gsub("%s+$", ""))
  end
  local t0 = vim.uv.hrtime()
  dap.run(cfg)
  local ok = vim.wait(90000, function()
    local x = dap.session()
    return x ~= nil and x.stopped_thread_id ~= nil and x.current_frame ~= nil
  end, 50)
  OUT("stopped", ok, ((vim.uv.hrtime() - t0) / 1e9))
  return ok and dap.session()
end

local function req(s, cmd, args, timeout)
  local res
  local t0 = vim.uv.hrtime()
  s:request(cmd, args, function(err, body)
    res = { err = err, body = body }
  end)
  local ok = vim.wait(timeout or 30000, function()
    return res ~= nil
  end, 20)
  OUT("request", cmd, ok and "answered" or "NO ANSWER", ("%.2fs"):format((vim.uv.hrtime() - t0) / 1e9), res and res.err and res.err.message or "")
  return res and res.body
end

local function dump(s, depth)
  local scopes = req(s, "scopes", { frameId = s.current_frame.id }).scopes
  local function walk(ref, d, pre)
    local body = req(s, "variables", { variablesReference = ref })
    for _, v in ipairs(body and body.variables or {}) do
      OUT(pre .. v.name, "type=" .. tostring(v.type), "value=" .. tostring(v.value):sub(1, 120), "eval=" .. tostring(v.evaluateName))
      if d > 0 and (v.variablesReference or 0) > 0 and v.name ~= "[raw]" then
        walk(v.variablesReference, d - 1, pre .. "  ")
      end
    end
  end
  walk(scopes[1].variablesReference, depth, "  ")
end

local function finish(dap)
  local t0 = vim.uv.hrtime()
  dap.terminate()
  local ok = vim.wait(20000, function()
    return dap.session() == nil
  end, 50)
  OUT("terminated", ok, ("%.2fs"):format((vim.uv.hrtime() - t0) / 1e9))
  vim.wait(1000)
  OUT("alive after terminate")
end

local TAIL = function()
  local p = vim.fn.stdpath("log") .. "/dap.log"
  if vim.uv.fs_stat(p) then
    local l = vim.fn.readfile(p)
    for i = math.max(1, #l - 60), #l do
      OUT("log", l[i]:sub(1, 400))
    end
  else
    OUT("no dap log", p)
  end
  for _, n in ipairs({ "dap-codelldb-stderr.log" }) do
    local q = vim.fn.stdpath("log") .. "/" .. n
    if vim.uv.fs_stat(q) then
      for _, l in ipairs(vim.fn.readfile(q)) do
        OUT("stderr", l:sub(1, 400))
      end
    end
  end
end

it("adapter and MSVC session", function()
  local dap = setup_dap()
  dap.set_log_level("DEBUG")
  OUT("mason_bin", H.mason_bin("codelldb"))
  local a = dap.adapters.codelldb
  OUT("adapter", type(a))
  local got
  if type(a) == "function" then
    a(function(x)
      got = x
    end, {})
  end
  OUT("adapter def", vim.inspect(got or a):gsub("\n", " "))
  local dir = vim.uv.fs_realpath(H.tmpdir())
  copy(H.fixtures .. "/debug-values", dir)
  vim.fn.writefile({
    "fn main() {",
    "    let long = 7u64;",
    "    let int = 3u8;",
    "    let class = 4i8;",
    "    let u = 5usize;",
    "    let c = 'z';",
    "    let f = 1.5f32;",
    "    let r = &long;",
    "    let p = &long as *const u64;",
    "    let arr = [1u8, 2, 3];",
    "    let opt: Option<Box<u16>> = Some(Box::new(4));",
    "    std::hint::black_box((&long, &int, &class, &u, &c, &f, &r, &p, &arr, &opt)); // KW",
    "}",
  }, dir .. "/src/main.rs.kw")
  local b = vim.system({ "cargo", "build" }, { cwd = dir, text = true }):wait(400000)
  OUT("build", b.code, b.stderr)
  vim.cmd.cd(vim.fn.fnameescape(dir))
  local s = run(dap, dir .. "/target/debug/debug-values.exe", dir .. "/src/main.rs", "STOP")
  if not s then
    TAIL()
    return
  end
  dump(s, 1)
  for _, e in ipairs({ "owned", "&owned", "v[0]", "nosuchname", "no_such.field", "m" }) do
    local body = req(s, "evaluate", { expression = e, context = "hover", frameId = s.current_frame.id }, 90000)
    OUT("eval", e, body and body.type or "", body and body.result or "")
  end
  finish(dap)
  -- keyword-named variables
  vim.fn.writefile(vim.fn.readfile(dir .. "/src/main.rs.kw"), dir .. "/src/main.rs")
  b = vim.system({ "cargo", "build" }, { cwd = dir, text = true }):wait(400000)
  OUT("build kw", b.code)
  vim.cmd("edit!")
  s = run(dap, dir .. "/target/debug/debug-values.exe", dir .. "/src/main.rs", "KW")
  if s then
    dump(s, 1)
    local ip = s.current_frame.instructionPointerReference
    local d = req(s, "disassemble", { memoryReference = ip, instructionOffset = -4, instructionCount = 10, resolveSymbols = true })
    OUT("dis", vim.inspect(d and d.instructions and d.instructions[5]):gsub("\n", " "))
    local m = req(s, "readMemory", { memoryReference = ip, offset = 0, count = 32 })
    OUT("mem", vim.inspect(m):gsub("\n", " "))
    finish(dap)
  end
  for i = 1, 5 do
    s = run(dap, dir .. "/target/debug/debug-values.exe", dir .. "/src/main.rs", "KW")
    OUT("cycle", i)
    if s then
      finish(dap)
    end
  end
  TAIL()
end)

it("GNU toolchain: DWARF, async view", function()
  local dap = setup_dap()
  local dir = vim.uv.fs_realpath(H.tmpdir())
  copy(H.fixtures .. "/async-tasks", dir)
  local b = vim.system({ "cargo", "build", "--target", "x86_64-pc-windows-gnu" }, { cwd = dir, text = true }):wait(600000)
  OUT("build", b.code, b.stderr)
  if b.code ~= 0 then
    return
  end
  vim.cmd.cd(vim.fn.fnameescape(dir))
  local main = dir .. "/src/main.rs"
  local tags = {}
  for _, l in ipairs(vim.fn.readfile(main)) do
    local n = l:match("// ([A-Z_]+)$")
    if n then
      tags[#tags + 1] = n
    end
  end
  OUT("tags", table.concat(tags, ","))
  local s = run(dap, dir .. "/target/x86_64-pc-windows-gnu/debug/async-tasks.exe", main, tags[1])
  if not s then
    TAIL()
    return
  end
  dump(s, 0)
  local data
  require("config.dap_async").fetch(function(d)
    data = d
  end)
  vim.wait(60000, function()
    return data ~= nil
  end, 50)
  if data then
    local lines = require("config.dap_async").render(data)
    for _, l in ipairs(lines) do
      OUT("async", l)
    end
    OUT("async err", data.error, vim.inspect(data.warnings))
  else
    OUT("async NO ANSWER")
  end
  finish(dap)
end)
