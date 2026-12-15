-- xyno-timeout: 400
-- <leader>r. runs the current file's cargo target and repeats it; the run terminal reruns, stops and sends the
-- errors to the quickfix list (xyno-rust.nvim :RustRunCurrent, run_term.lua). The real config, real cargo, a
-- real Snacks terminal; needs an xyno-rust.nvim with :RustRunCurrent.
local H = require("xynotest.helpers")

local function crate()
  local dir = vim.fs.normalize(vim.uv.fs_realpath(H.tmpdir()))
  vim.fn.mkdir(dir .. "/src/bin", "p")
  local function write(rel, lines)
    vim.fn.writefile(lines, dir .. "/" .. rel)
  end
  write("Cargo.toml", { "[package]", 'name = "runcur"', 'version = "0.1.0"', 'edition = "2021"', "[workspace]" })
  write("src/main.rs", { "fn main() {", '    println!("main ran");', "}" })
  write("src/bin/other.rs", { "fn main() {", '    println!("other ran");', '    panic!("kaput");', "}" })
  return dir
end

local function run_buffer()
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(b) and vim.bo[b].buftype == "terminal" then
      local r = vim.api.nvim_buf_call(b, function()
        return vim.fn.maparg("r", "n", false, true)
      end)
      if r.desc == "Run: again" then
        return b
      end
    end
  end
end

local function output(b)
  return table.concat(vim.api.nvim_buf_get_lines(b, 0, -1, false), "\n")
end

local function wait_output(text)
  local last
  local ok, b = pcall(H.wait_for, function()
    local b = run_buffer()
    last = b and output(b)
    return last and last:find(text, 1, true) and b
  end, 120000, "run output: " .. text)
  H.ok(ok, tostring(b) .. "\n the run terminal showed: [" .. tostring(last) .. "]")
  return b
end

describe("run current (<leader>r.)", function()
  it("runs the current file's target, repeats it from the run terminal, and e lists the panic", function()
    H.need_rust()
    H.console_for_ptys() -- (headless Windows: the run terminal stayed empty without it)
    H.very_lazy()
    local trust = require("xyno_rust.trust")
    local orig = trust.require
    trust.require = function(_, _, cb)
      cb(true)
    end
    local dir = crate()
    vim.cmd.cd(vim.fn.fnameescape(dir))
    H.open(dir .. "/src/bin/other.rs")
    H.eq(2, vim.fn.exists(":RustRunCurrent"), "needs xyno-rust.nvim with :RustRunCurrent")
    local map = vim.fn.maparg("<leader>r.", "n", false, true)
    H.eq("Run current target (elsewhere: repeat)", map.desc)
    H.feed(" r.")
    local term = wait_output("panicked at " .. H.native("src/bin/other.rs") .. ":3:5") -- as cargo spells it
    H.match(output(term), "other ran", true)
    H.no_match(output(term), "main ran", true)
    local function press(key)
      local m = vim.api.nvim_buf_call(term, function()
        return vim.fn.maparg(key, "n", false, true)
      end)
      m.callback()
    end
    vim.fn.setqflist({}, "r")
    press("e")
    local qf = vim.fn.getqflist()
    H.eq(1, #qf, vim.inspect(qf))
    H.eq(3, qf[1].lnum)
    H.eq("panicked: kaput", qf[1].text)
    vim.cmd("cclose")
    -- from the terminal itself: the same run again
    local win = vim.fn.bufwinid(term)
    vim.api.nvim_set_current_win(win)
    vim.cmd("stopinsert")
    local first = term
    H.feed(" r.")
    term = H.wait_for(function()
      local b = run_buffer()
      return b and b ~= first and output(b):find("other ran", 1, true) and b
    end, 120000, "the run repeated")
    H.not_ok(vim.api.nvim_buf_is_valid(first), "one run terminal at a time")
    -- and from another target's file: that one
    vim.cmd("stopinsert")
    vim.cmd("wincmd k")
    vim.cmd.edit(vim.fn.fnameescape(dir .. "/src/main.rs"))
    H.feed(" r.")
    wait_output("main ran")
    trust.require = orig
    vim.cmd("silent! %bwipeout!")
  end)
end)

-- In an embedded child, where terminal mode really starts and ends: the program finishes while the terminal is
-- in terminal mode, where the next key would have wiped the buffer with its output.
describe("a finished run terminal", function()
  it("is in normal mode: keys do not throw the output away, e lists the errors", function()
    H.need_rust()
    local dir = crate()
    vim.fn.writefile(
      { "fn main() {", "    std::thread::sleep(std::time::Duration::from_secs(1));", '    panic!("late");', "}" },
      dir .. "/src/main.rs"
    )
    local chan = vim.fn.jobstart({ vim.v.progpath, "--embed", "--headless" }, { rpc = true, cwd = dir })
    local function lua(code)
      return vim.rpcrequest(chan, "nvim_exec_lua", code, {})
    end
    local function mode()
      return vim.rpcrequest(chan, "nvim_get_mode").mode
    end
    local ok, err = pcall(function()
      lua([[
        vim.o.swapfile = false
        require("xyno_rust.trust").require = function(_, _, cb) cb(true) end
        vim.api.nvim_exec_autocmds("User", { pattern = "VeryLazy", modeline = false })
        vim.wait(3000, function() return package.loaded["which-key"] ~= nil end, 20)
        vim.cmd.edit("src/main.rs")
      ]])
      vim.rpcrequest(chan, "nvim_input", " r.")
      H.wait_for(function()
        return mode() == "t"
      end, 20000, "terminal mode while it runs")
      H.wait_for(function()
        return lua("return vim.fn.jobwait({ vim.b.terminal_job_id }, 0)[1] ~= -1")
      end, 120000, "the program finished")
      H.wait_for(function()
        return mode() == "nt"
      end, 5000, "normal mode after the exit")
      vim.rpcrequest(chan, "nvim_input", "e")
      H.wait_for(function()
        return lua("return #vim.fn.getqflist()") == 1
      end, 5000, "the panic in the quickfix list")
      H.eq(3, lua("return vim.fn.getqflist()[1].lnum"))
      -- the terminal is still there with its output, and entering it again does not go back to terminal mode
      lua([[vim.cmd("cclose")
        for _, w in ipairs(vim.api.nvim_list_wins()) do
          if vim.bo[vim.api.nvim_win_get_buf(w)].buftype == "terminal" then vim.api.nvim_set_current_win(w) end
        end]])
      vim.wait(500)
      H.eq("nt", mode())
      H.eq("terminal", lua("return vim.bo.buftype"))
    end)
    vim.fn.jobstop(chan)
    assert(ok, err)
  end)
end)
