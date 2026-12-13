-- xyno-timeout: 600
local H = require("xynotest.helpers")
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
  it("neotest internals on windows", function()
    vim.env.RUST_TEST_THREADS = "1"
    local dir = vim.uv.fs_realpath(H.tmpdir())
    vim.fn.system({ "cp", "-r", H.fixtures .. "/failing-tests/.", dir })
    local file = vim.fs.joinpath(vim.fs.normalize(dir), "src", "lib.rs")
    vim.cmd.cd(vim.fn.fnameescape(dir))
    vim.cmd.edit(vim.fn.fnameescape(file))
    H.very_lazy()
    local buf = vim.api.nvim_get_current_buf()
    H.wait_lsp("rust-analyzer", buf, 120000)
    local status = require("xyno_rust.lsp_status")
    vim.wait(180000, function()
      return status.component():match("^RA ready") ~= nil
    end, 200)
    say("ready", status.component(), "bufname", vim.api.nvim_buf_get_name(buf))
    require("neotest")
    require("neotest.logging"):set_level(vim.log.levels.DEBUG)
    local nio = require("nio")
    local function await(fn)
      local done, out = false, nil
      nio.run(function()
        out = fn()
        done = true
      end, function(ok, err)
        if not ok then
          say("error", tostring(err))
          done = true
        end
      end)
      vim.wait(120000, function()
        return done
      end, 50)
      return out, done
    end
    local A = require("rustaceanvim.neotest")
    say("root", await(function()
      return A.root(file)
    end))
    say("root(dir)", await(function()
      return A.root(vim.fs.normalize(dir))
    end))
    local ra = require("rustaceanvim.rust_analyzer")
    say("client", await(function()
      local c = ra.get_client_for_file(file, "experimental/runnables")
      return c and { c.id, c.root_dir } or "none"
    end))
    say("discover", await(function()
      local tree = A.discover_positions(file)
      local ids = {}
      if tree then
        for _, n in tree:iter_nodes() do
          ids[#ids + 1] = n:data().id
        end
      end
      return ids
    end))
    local nt = require("neotest")
    say("run", await(function()
      nt.run.run(file)
      return "started"
    end))
    vim.wait(60000, function()
      return require("config.test_ui").state.run ~= nil
    end, 200)
    say("state.run", require("config.test_ui").state.run and require("config.test_ui").state.run.parsed.summary or "nil")
    say("adapters", nt.state.adapter_ids())
    for _, a in ipairs(nt.state.adapter_ids()) do
      local tree = nt.state.positions(a)
      for _, n in tree:iter_nodes() do
        say("pos", n:data().id, n:data().type)
      end
    end
    say("messages", vim.api.nvim_exec2("messages", { output = true }).output)
    local log = require("neotest.logging"):get_filename()
    say("log file", log, vim.uv.fs_stat(log) ~= nil)
    if vim.uv.fs_stat(log) then
      local lines = vim.fn.readfile(log)
      for i = math.max(1, #lines - 120), #lines do
        say("log", lines[i]:sub(1, 500))
      end
    end
  end)
end)
