-- xyno-timeout: 600
local H = require("xynotest.helpers")
local T = require("config.test_ui")

local function say(...)
  local t = {}
  for i = 1, select("#", ...) do
    local v = select(i, ...)
    t[#t + 1] = type(v) == "string" and v or vim.inspect(v)
  end
  io.stdout:write("PROBE " .. table.concat(t, " ") .. "\n")
  io.stdout:flush()
end

describe("probe", function()
  it("neotest on windows", function()
    vim.env.RUST_TEST_THREADS = "1"
    local dir = vim.uv.fs_realpath(H.tmpdir())
    local out = vim.fn.system({ "cp", "-r", H.fixtures .. "/failing-tests/.", dir })
    say("cp", vim.v.shell_error, out, dir, vim.fn.glob(dir .. "/**/*", false, true))
    vim.cmd.cd(vim.fn.fnameescape(dir))
    vim.cmd.edit(vim.fn.fnameescape(dir .. "/src/lib.rs"))
    say("opened", vim.api.nvim_buf_get_name(0))
    H.very_lazy()
    local buf = vim.api.nvim_get_current_buf()
    H.wait_lsp("rust-analyzer", buf, 120000)
    say("ra attached")
    local status = require("xyno_rust.lsp_status")
    local ok = vim.wait(180000, function()
      return status.component():match("^RA ready") ~= nil
    end, 200)
    say("ready", ok, status.component())
    local nio = require("nio")
    local done = false
    nio.run(function()
      local nt = require("neotest")
      say("adapter ids", nt.state.adapter_ids())
      for _, a in ipairs(nt.state.adapter_ids()) do
        local tree = nt.state.positions(a)
        if tree then
          for _, node in tree:iter_nodes() do
            say("pos", node:data().id, node:data().type)
          end
        else
          say("no tree for", a)
        end
      end
      done = true
    end, function(okk, err)
      say("nio", okk, tostring(err))
      done = true
    end)
    vim.wait(120000, function()
      return done
    end, 100)
    for _, id in ipairs({ dir .. "/src/lib.rs", vim.api.nvim_buf_get_name(buf) }) do
      T.state.run = nil
      say("run", id)
      nio.run(function()
        require("neotest").run.run(id)
      end, function(okk, err)
        say("run returned", okk, tostring(err))
      end)
      vim.wait(150000, function()
        return T.state.run ~= nil
      end, 200)
      say("T.state.run", T.state.run and T.state.run.parsed and T.state.run.parsed.summary or "nil")
      if T.state.run then
        break
      end
    end
    say("messages", vim.api.nvim_exec2("messages", { output = true }).output)
    local log = vim.fn.stdpath("log") .. "/neotest.log"
    if vim.uv.fs_stat(log) then
      local lines = vim.fn.readfile(log)
      for i = math.max(1, #lines - 80), #lines do
        say("log", lines[i]:sub(1, 600))
      end
    end
    local nl = {}
    for _, f in ipairs(vim.api.nvim_get_proc_children(vim.uv.os_getpid())) do
      local p = vim.api.nvim_get_proc(f)
      nl[#nl + 1] = p and p.name or tostring(f)
    end
    say("children", nl)
  end)

  it("doctests on windows", function()
    T.close()
    T.state.run = nil
    T.run_doctests()
    local ok = vim.wait(180000, function()
      local w = T.state.win
      return w ~= nil and vim.api.nvim_win_is_valid(w)
        and table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), 0, -1, false), "\n"):find("Doc-tests", 1, true) ~= nil
    end, 200)
    say("panel", ok)
    if T.state.win and vim.api.nvim_win_is_valid(T.state.win) then
      say(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(T.state.win), 0, -1, false))
    end
    say("messages", vim.api.nvim_exec2("messages", { output = true }).output)
  end)

  it("bacon_ls in a trusted workspace", function()
    for _, c in ipairs(vim.lsp.get_clients()) do
      c:stop(true)
    end
    vim.wait(5000, function()
      return #vim.lsp.get_clients() == 0
    end)
    vim.cmd("silent! %bwipeout!")
    local dir = vim.uv.fs_realpath(H.tmpdir()) .. "/bac"
    vim.fn.mkdir(dir .. "/src", "p")
    vim.fn.writefile({ "[package]", 'name = "bac"', 'version = "0.1.0"', 'edition = "2021"' }, dir .. "/Cargo.toml")
    vim.fn.writefile({ "pub fn f() { let x = 1; }" }, dir .. "/src/lib.rs")
    local trust = require("xyno_rust.trust")
    local wt = require("config.workspace_trust")
    say("trust", trust.trust(dir))
    say("allow", wt.allow_bacon(dir), "trusted", wt.trusted(dir))
    local buf = H.open(dir .. "/src/lib.rs")
    local rc = require("xyno_rust.rust_context")
    say("root", rc.root(vim.api.nvim_buf_get_name(buf)), vim.api.nvim_buf_get_name(buf))
    say("bacon-ls exe", vim.fn.exepath("bacon-ls"), vim.lsp.is_enabled and vim.lsp.is_enabled("bacon_ls"))
    say("cfg", vim.lsp.config.bacon_ls and vim.lsp.config.bacon_ls.cmd or "none")
    local ok = vim.wait(60000, function()
      return #vim.lsp.get_clients({ bufnr = buf, name = "bacon_ls" }) > 0
    end, 200)
    say("bacon attached", ok)
    for _, c in ipairs(vim.lsp.get_clients()) do
      say("client", c.name, c.root_dir)
    end
    say("messages", vim.api.nvim_exec2("messages", { output = true }).output)
  end)
end)
