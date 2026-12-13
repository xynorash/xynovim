-- What rustaceanvim's neotest adapter reports, completed where it left neotest to guess:
--   * an all-green run returned one result for the file, and neotest gave that status to every test in it:
--     `#[ignore]` tests (which did not run) showed as passed;
--   * after a build failure only the run's own position got a result, so every test kept the marks of the
--     previous run (with nextest even its old junit.xml was read again).
local M = {}

local function read(path)
  local f = path and io.open(path, "rb")
  if not f then
    return ""
  end
  local s = f:read("*a")
  f:close()
  return (s:gsub("\27%[[%d;]*m", ""):gsub("\r\n", "\n"))
end

--- Did the build fail before any test ran?
function M.build_failed(output)
  return output:find("could not compile", 1, true) ~= nil
    and not output:find("running %d+ tests?")
    and not output:find("Starting %d+ tests?")
end

--- Names of the tests cargo test reported as ignored.
function M.ignored(output)
  local names = {}
  for line in output:gmatch("[^\n]+") do
    local name = line:match("^test%s+(.-)%s+%.%.%.%s+ignored")
    if name then
      names[#names + 1] = (name:gsub("%s+%- should panic$", ""))
    end
  end
  return names
end

local function each_test(tree, fn)
  for _, node in tree:iter_nodes() do
    local data = node:data()
    if data.type == "test" then
      fn(data)
    end
  end
end

--- `results(spec, strategy_result)` of the adapter, wrapped.
function M.wrap(orig)
  return function(spec, strategy_result)
    local context = spec.context
    if not (context and context.tree) then
      return orig(spec, strategy_result)
    end
    local output = read(strategy_result.output)
    if strategy_result.code ~= 0 and M.build_failed(output) then
      local results = { [context.pos_id] = { status = "failed", output = strategy_result.output } }
      each_test(context.tree, function(data)
        if data.id ~= context.pos_id then
          results[data.id] = { status = "skipped", short = "not run: the build failed" }
        end
      end)
      return results
    end
    local results = orig(spec, strategy_result)
    local ok, trans = pcall(require, "rustaceanvim.neotest.trans")
    if not ok then
      return results
    end
    -- the tests the run reports as run and passed (nil: the report cannot be read, leave neotest's result)
    local ran
    if strategy_result.code == 0 and context.type ~= "test" then
      if context.is_cargo_test then
        if output:find("running %d+ tests?") then
          ran = {}
          for line in output:gmatch("[^\n]+") do
            local name = line:match("^test%s+(.-)%s+%.%.%.%s+ok$")
            if name then
              ran[trans.get_position_id(context.file, (name:gsub("%s+%- should panic$", "")))] = true
            end
          end
        end
      else
        local junit = read(
          vim.fs.joinpath(context.workspace_root or vim.fn.getcwd(), "target", "nextest", "rustaceanvim", "junit.xml")
        )
        for name in junit:gmatch('<testcase.-name="([^"]+)"') do
          ran = ran or {}
          ran[trans.get_position_id(context.file, name)] = true
        end
      end
    end
    -- what a green file run did not run (an ignored test, a doctest) must not inherit the file's "passed"
    if ran then
      each_test(context.tree, function(data)
        if not ran[data.id] then
          results[data.id] = { status = "skipped", short = "did not run" }
        end
      end)
    end
    if context.is_cargo_test then
      for _, name in ipairs(M.ignored(output)) do
        results[trans.get_position_id(context.file, name)] = { status = "skipped", short = "ignored" }
      end
    end
    return results
  end
end

function M.install()
  local ok, adapter = pcall(require, "rustaceanvim.neotest")
  if ok and adapter.results and not adapter.xynovim_results then
    adapter.xynovim_results = true
    adapter.results = M.wrap(adapter.results)
  end
end

return M
