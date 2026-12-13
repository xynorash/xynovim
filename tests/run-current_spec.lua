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
  return H.wait_for(function()
    local b = run_buffer()
    return b and output(b):find(text, 1, true) and b
  end, 120000, "run output: " .. text)
end

describe("run current (<leader>r.)", function()
  it("runs the current file's target, repeats it from the run terminal, and e lists the panic", function()
    H.need_rust()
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
    local term = wait_output("panicked at src/bin/other.rs:3:5")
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
