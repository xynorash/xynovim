-- xyno-timeout: 300
-- The memory view (config/dap_memory.lua) and the disassembly view (config/dap_disasm.lua) against a REAL
-- codelldb session: the bytes of values and what they point at, changes between stops, instructions around the
-- frame, instruction steps and instruction breakpoints.
local H = require("xynotest.helpers")
local Mem = require("config.dap_memory")
local Dis = require("config.dap_disasm")

describe("memory and disassembly (pure)", function()
  it("adds to 64-bit addresses without losing digits", function()
    H.eq("0x00007ffffffffff0", Mem.add("0x7fffffffffe0", 16))
    H.eq("0x00000001ffffffff", Mem.add("0x200000000", -1))
    H.eq("0x0000000200000000", Mem.add("0x1ffffffff", 1))
  end)

  it("draws hex and ASCII, marks the value and what changed, and unreadable bytes", function()
    local lines, marks = Mem.render("0x1000", "hello\0\1", 8, { 0, 5 }, { [6] = true }, 1)
    H.eq(1, #lines)
    H.eq("0x0000000000001000  68 65 6c 6c  6f 00 01 ??  hello..?", lines[1])
    local groups = {}
    for _, m in ipairs(marks) do
      groups[m.group] = (groups[m.group] or 0) + 1
    end
    H.eq(10, groups.XynoMemoryValue)
    H.eq(2, groups.XynoMemoryChanged)
    H.eq("0x55aa", Mem.address_in('0x55aa "text"'))
    H.is_nil(Mem.address_in("42"))
  end)
end)

local S

local function need()
  H.need_rust()
  if not H.mason_bin("codelldb") then
    H.skip_file("Mason's codelldb is not installed")
  end
end

local MAIN = table.concat({
  "#[inline(never)]",
  "fn touch(buf: &mut [u8; 4]) {",
  "    buf[1] = 0xbb;", -- 3
  "}",
  "",
  "fn main() {",
  "    let mut bytes: [u8; 4] = [0xaa, 0x11, 0x22, 0x33];",
  '    let text = String::from("memory view");',
  "    let v: Vec<u32> = vec![0x01020304, 0x05060708];",
  "    let r = &bytes;",
  "    std::hint::black_box((&r, &text, &v));", -- 11 FIRST
  "    touch(&mut bytes);",
  "    std::hint::black_box((&bytes, &text, &v));", -- 13
  "}",
  "",
}, "\n")

local function session_setup()
  need()
  if not S then
    local dir = vim.uv.fs_realpath(H.tmpdir())
    vim.fn.mkdir(dir .. "/src", "p")
    vim.fn.writefile({ "[package]", 'name = "mem"', 'version = "0.1.0"', 'edition = "2021"' }, dir .. "/Cargo.toml")
    vim.fn.writefile(vim.split(MAIN, "\n"), dir .. "/src/main.rs")
    local b = vim.system({ "cargo", "build" }, { cwd = dir, text = true }):wait(180000)
    H.eq(0, b.code, "building: " .. (b.stderr or ""))
    S = { dir = dir, main = dir .. "/src/main.rs", bin = dir .. "/target/debug/mem" .. (H.is_win and ".exe" or "") }
  end
  vim.cmd("silent! only")
  vim.o.columns, vim.o.lines = 200, 50
  vim.cmd.cd(vim.fn.fnameescape(S.dir))
  vim.cmd.edit(vim.fn.fnameescape(S.main))
  H.very_lazy()
  return S
end

local function stopped_at(line)
  local dap = require("dap")
  return H.wait_for(function()
    local x = dap.session()
    return x and x.stopped_thread_id and x.current_frame and x.current_frame.line == line and x
  end, 90000, "a stop on line " .. line)
end

local function launch()
  local s0 = session_setup()
  require("lazy").load({ plugins = { "nvim-dap", "mason-nvim-dap.nvim" } })
  require("lazy.core.config").plugins["mason-nvim-dap.nvim"].opts.handlers.codelldb({
    name = "codelldb",
    adapters = require("mason-nvim-dap.mappings.adapters").codelldb,
    configurations = require("mason-nvim-dap.mappings.configurations").codelldb,
    filetypes = require("mason-nvim-dap.mappings.filetypes").codelldb,
  })
  local dap = require("dap")
  require("dap.breakpoints").set({}, vim.api.nvim_get_current_buf(), 11)
  local cfg = vim.deepcopy(dap.configurations.rust[1])
  cfg.program = s0.bin
  dap.run(cfg)
  return stopped_at(11)
end

local function memory_lines()
  return vim.api.nvim_buf_get_lines(Mem.view.buf, 0, -1, false)
end

--- Open the view on `expr` and wait for it; returns its text.
local function show(expr)
  local done
  Mem.open(expr, function()
    done = true
  end)
  H.wait_for(function()
    return done
  end, 20000, "the memory of " .. expr)
  return table.concat(memory_lines(), "\n")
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

describe("memory view (real codelldb)", function()
  it("shows a value's bytes, what a pointer, String or Vec points at, and what a step changed", function()
    launch()
    local text = show("bytes")
    H.match(text, "bytes : [u8; 4]", true)
    H.match(text, "4 bytes", true)
    H.match(text, "aa 11 22 33", true)
    -- the String's buffer, not the String struct
    text = show("text")
    H.match(text, "11 bytes", true)
    H.match(text, "6d 65 6d 6f 72 79 20", true) -- "memory "
    H.match(text, "memory view", true)
    text = show("v")
    H.match(text, "8 bytes", true)
    H.match(text, "04 03 02 01 08 07 06 05", true)
    text = show("v[1]")
    H.match(text, "4 bytes", true)
    H.match(text, "08 07 06 05", true)
    -- a reference shows its target
    text = show("r")
    H.match(text, "aa 11 22 33", true)
    -- a step that writes the bytes: they are marked as changed
    require("dap.breakpoints").set({}, vim.fn.bufnr(S.main), 13)
    local set
    require("dap").session():set_breakpoints(require("dap.breakpoints").get(), function()
      set = true
    end)
    H.wait_for(function()
      return set
    end, 10000, "the breakpoint on line 13")
    require("dap").continue()
    stopped_at(13)
    H.wait_for(function()
      return table.concat(memory_lines(), "\n"):find("aa bb 22 33", 1, true)
    end, 20000, "the view did not follow the stop: " .. table.concat(memory_lines(), "\n"))
    local ns = vim.api.nvim_get_namespaces().xyno_memory
    local changed = vim.tbl_filter(function(m)
      return m[4].hl_group == "XynoMemoryChanged"
    end, vim.api.nvim_buf_get_extmarks(Mem.view.buf, ns, 0, -1, { details = true }))
    H.ok(#changed >= 2, "the changed byte is not marked")
    -- paging and a plain address
    local address = memory_lines()[3]:match("^(0x%x+)")
    text = show(address)
    H.match(text, address, true)
  end)
end)

describe("disassembly view (real codelldb)", function()
  local function dis_lines()
    return vim.api.nvim_buf_get_lines(Dis.view.buf, 0, -1, false)
  end
  local function current()
    for i, l in ipairs(dis_lines()) do
      if l:find("▶", 1, true) == 1 then
        return i, l:match("(0x%x+)")
      end
    end
  end

  it("marks the current instruction with its source line, steps by instruction, breaks on one", function()
    local s = launch()
    local done
    Dis.open(function()
      done = true
    end)
    H.wait_for(function()
      return done
    end, 20000, "disassembly")
    H.eq(Dis.view.buf, vim.api.nvim_get_current_buf())
    local text = table.concat(dis_lines(), "\n")
    H.match(text, "; main.rs:11  std::hint::black_box((&r, &text, &v));", true)
    H.match(text, "mem::main:", true)
    local row, ip = current()
    H.eq(s.current_frame.instructionPointerReference:lower(), ip:lower())
    H.eq(row, vim.api.nvim_win_get_cursor(0)[1])
    -- F10 in the view: one instruction, not one line
    H.feed("<F10>")
    -- an answer about the stop being left can still arrive (seen on macOS): it must not use up "stay here"
    Dis.follow_frame()
    H.wait_for(function()
      local _, now = current()
      return now and now ~= ip
    end, 20000, "no instruction step")
    H.eq(11, s.current_frame.line, "stepped a whole line")
    H.wait_for(function()
      return vim.api.nvim_get_current_buf() == Dis.view.buf
    end, 5000, "the cursor left the view after the step")
    -- a breakpoint two instructions further on is hit
    local at = current()
    local target, targets = nil, 0
    for i = at + 1, #dis_lines() do
      local a = dis_lines()[i]:match("^%s+(0x%x+)")
      if a then
        targets = targets + 1
        target = { i, a }
        if targets == 2 then
          break
        end
      end
    end
    vim.api.nvim_win_set_cursor(0, { target[1], 0 })
    H.feed("b")
    H.wait_for(function()
      return table.concat(dis_lines(), "\n"):find("● " .. target[2], 1, true)
    end, 20000, "no breakpoint mark")
    H.eq(Dis.view.buf, vim.api.nvim_get_current_buf())
    H.feed("<F5>")
    H.wait_for(function()
      local _, now = current()
      return s.stopped_thread_id and now == target[2]
    end, 20000, "the instruction breakpoint was not hit")
    -- F5 pressed in the view: the stop keeps the cursor in it
    H.wait_for(function()
      return vim.api.nvim_get_current_buf() == Dis.view.buf
    end, 5000, "the cursor left the view")
    -- the memory at an instruction
    H.feed("m")
    H.wait_for(function()
      return Mem.view.buf and vim.api.nvim_buf_is_valid(Mem.view.buf) and #memory_lines() > 3
    end, 20000, "no memory view")
  end)
end)

describe("views in a narrow window", function()
  it("are a float over the code, not a sliver under the debugger's panes", function()
    local V = require("config.dap_view")
    vim.cmd("silent! only | enew!")
    local old = { vim.o.columns, vim.o.lines }
    vim.o.columns, vim.o.lines = 93, 24
    require("lazy").load({ plugins = { "nvim-dap", "nvim-dap-ui" } })
    require("config.narrow").follow_dapui()
    require("dapui").open({})
    local view = { name = "xyno://test-view", filetype = "xynotest" }
    local _, win = V.open(view, {}, 76)
    local config = vim.api.nvim_win_get_config(win)
    H.eq("editor", config.relative)
    H.ok(config.height >= 8, "only " .. config.height .. " rows")
    for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if vim.bo[vim.api.nvim_win_get_buf(w)].filetype == "dapui_scopes" then
        local top = vim.api.nvim_win_get_position(w)[1]
        H.ok(config.height + 3 <= top, "the float covers the variables")
      end
    end
    V.close(view)
    H.eq(nil, V.win(view))
    require("dapui").close({})
    vim.o.columns, vim.o.lines = old[1], old[2]
  end)
end)
