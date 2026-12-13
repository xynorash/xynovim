-- TEMPORARY: the same stop + terminate with nvim --clean and nvim-dap alone (no config, no other plugin)
local function say(s)
  io.stdout:write("DIAG " .. s .. "\n")
  io.stdout:flush()
end
local data = vim.env.LOCALAPPDATA .. "/nvim-data"
vim.opt.rtp:prepend(data .. "/lazy/nvim-dap")
local root = data .. "/mason/packages/codelldb/extension/"
local dap = require("dap")
dap.adapters.codelldb = {
  type = "server",
  port = "${port}",
  executable = { command = root .. "adapter/codelldb.exe", args = { "--port", "${port}" }, detached = false },
}
local dir = vim.fn.tempname()
vim.fn.mkdir(dir .. "/src", "p")
vim.fn.writefile({ "[package]", 'name = "p"', 'version = "0.1.0"', 'edition = "2021"' }, dir .. "/Cargo.toml")
vim.fn.writefile({ "fn main() {", "    let x = 1;", '    println!("{x}");', "}" }, dir .. "/src/main.rs")
assert(vim.system({ "cargo", "build" }, { cwd = dir }):wait().code == 0)
vim.cmd.edit(vim.fn.fnameescape(dir .. "/src/main.rs"))
require("dap.breakpoints").set({}, vim.api.nvim_get_current_buf(), 3)
for i = 1, 3 do
  say("run " .. i)
  dap.run({
    type = "codelldb",
    request = "launch",
    name = "p",
    program = dir .. "/target/debug/p.exe",
    cwd = dir,
    console = vim.env.CONSOLE,
  })
  local ok = vim.wait(60000, function()
    local x = dap.session()
    return x ~= nil and x.stopped_thread_id ~= nil
  end, 50)
  say("stopped " .. i .. " " .. tostring(ok))
  vim.wait(1500)
  say("terminate " .. i)
  dap.terminate()
  vim.wait(20000, function()
    return dap.session() == nil
  end, 50)
  vim.wait(1000)
  say("ended " .. i)
end
vim.cmd("qa!")
