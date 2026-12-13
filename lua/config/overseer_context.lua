-- Overseer's cargo templates ran plain `cargo build` / `test` / ..., whatever :RustContext had chosen, so a task
-- built something else than what rust-analyzer and clippy were checking. With a stored (non-default) context
-- the same feature and target flags are added.
local M = {}

local WITH_FLAGS = { build = true, run = true, test = true, check = true, doc = true, bench = true, clippy = true }

--- Add the flags of the stored context of `cwd`'s workspace to a cargo task definition (in place).
function M.apply(task)
  local cmd = task.cmd
  if type(cmd) ~= "table" or cmd[1] ~= "cargo" or not WITH_FLAGS[cmd[2]] then
    return task
  end
  local rc = require("xyno_rust.rust_context")
  local root = rc.root((task.cwd or vim.uv.cwd()) .. "/x")
  local ctx = root and require("config.rust_context_guard").get(root)
  if not ctx or (ctx.all and not ctx.target) then
    return task
  end
  -- the flags belong to cargo: after the subcommand, so in front of any `--`
  local flags = rc.cargo_flags(ctx)
  for i = #flags, 1, -1 do
    table.insert(cmd, 3, flags[i])
  end
  return task
end

function M.setup()
  require("overseer").add_template_hook({ module = "^cargo$" }, function(task_defn)
    M.apply(task_defn)
  end)
end

return M
