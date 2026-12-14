-- The agents a session can run. "claude" is built in; vim.g.xynovim_agents adds or replaces entries:
--   vim.g.xynovim_agents = {
--     codex = { cmd = { "codex" }, resume = { "resume", "--last" } },
--   }
-- cmd: the command; new / resume: arguments added for a new conversation and for taking one up again
-- ("{id}" is the session's UUID); hooks = true: the agent takes claude's --settings hooks, which tell
-- the editor when it works, waits for an answer or is done. vim.g.xynovim_session_agent names the
-- default one.
local M = {}

local BUILTIN = {
  claude = {
    cmd = { "claude" },
    new = { "--session-id", "{id}" },
    resume = { "--resume", "{id}" },
    hooks = true,
  },
}

function M.get(name)
  local user = vim.g.xynovim_agents
  local a = type(user) == "table" and user[name] or nil
  if not a then
    a = BUILTIN[name]
    if name == "claude" then
      -- the command claudecode.nvim is configured with, when there is one
      local cc = package.loaded["claudecode"]
      local cmd = cc and cc.state and cc.state.config and cc.state.config.terminal_cmd
      if type(cmd) == "string" and cmd ~= "" then
        a = vim.tbl_extend("force", a, { cmd = require("claudecode.utils").parse_command(cmd) })
      end
    end
  end
  return a
end

function M.default()
  return vim.g.xynovim_session_agent or "claude"
end

function M.names()
  local names = vim.tbl_keys(vim.tbl_extend("force", BUILTIN, vim.g.xynovim_agents or {}))
  table.sort(names)
  return names
end

local function quote(s)
  return "'" .. s:gsub("'", "'\\''") .. "'"
end

--- claude's hooks, each appending one word to `file` (the status the editor reads). PermissionRequest
--- and the permission prompt mean it waits for an answer; Stop that the turn is over.
function M.hook_settings(file)
  local function say(word, matcher)
    return {
      matcher = matcher,
      hooks = { { type = "command", command = "printf '%s\\n' " .. word .. " >> " .. quote(file) } },
    }
  end
  return vim.json.encode({
    hooks = {
      SessionStart = { say("idle") },
      UserPromptSubmit = { say("working") },
      PreToolUse = { say("waiting", "AskUserQuestion|ExitPlanMode") },
      PermissionRequest = { say("waiting") },
      PostToolUse = { say("working", "*") },
      Notification = { say("waiting", "permission_prompt|elicitation_dialog"), say("idle", "idle_prompt") },
      Stop = { say("idle") },
    },
  })
end

--- The command of a launch: the agent's, its new / resume arguments, the status hooks and the prompt.
function M.argv(agent, rec, opts)
  local argv = vim.deepcopy(agent.cmd)
  for _, a in ipairs((opts.resume and agent.resume or agent.new) or {}) do
    argv[#argv + 1] = (a:gsub("{id}", rec.claude_id or rec.id))
  end
  if agent.hooks and opts.status_file then
    vim.list_extend(argv, { "--settings", M.hook_settings(opts.status_file) })
  end
  local prompt = opts.prompt
  if prompt and prompt ~= "" then
    if prompt:sub(1, 1) == "-" then
      argv[#argv + 1] = "--"
    end
    argv[#argv + 1] = prompt
  end
  return argv
end

return M
