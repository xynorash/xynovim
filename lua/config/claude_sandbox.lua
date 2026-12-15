-- The claude terminal (claudecode.nvim, <leader>a) starts its agent exactly as 99 does: through
-- xyno-sandbox.nvim, after the policy preview, after a checkpoint of the worktree, with auto-save
-- paused while it runs, and not at all where no sandbox exists (the same two opt-outs apply:
-- vim.g.xynovim_99_sandbox = false, vim.g.xynovim_99_allow_unsandboxed = true).
--
-- Every way claudecode has to start claude (:ClaudeCode, --resume, --continue, ClaudeCodeFocus, Open,
-- SelectModel, an @-mention with no agent connected) ends in its terminal provider. The provider here
-- decides what runs and then lets claudecode's own snacks/native terminal show it, so the window
-- behaves as before. Those providers, and the external one, start nothing on their own any more
-- (M.lock_providers): should claudecode ever fall back to one, or one be set in place of this, it
-- refuses instead of starting claude without a sandbox.
--
-- The editor integration (the websocket server in this Neovim) stays reachable: the sandbox gets
-- exactly that one loopback port and that one lock file (xyno-sandbox `bridge`), and what the server
-- answers is held to what the sandbox may read (config/claude_ide.lua).
local agent_guard = require("config.agent_guard")

local M = {}

-- the command string of the one call that starts what was decided here
local MARK = "xynovim-sandboxed-claude"

local pending -- the launch in flight (preview open, checkpoint running)
local session -- { buf, chan } of the running agent

local function notify(msg, level)
  vim.notify("Claude: " .. msg, level or vim.log.levels.INFO)
end

local function refuse(why)
  pending = nil
  notify(
    "not started: "
      .. why
      .. ". The agent only runs sandboxed (Linux with bubblewrap, or WSL2 with bubblewrap). To run it anyway set"
      .. " vim.g.xynovim_99_allow_unsandboxed = true: it then runs with your full privileges.",
    vim.log.levels.ERROR
  )
end

--- claudecode's own window handling: snacks when it is there, else the native split.
local function inner()
  local snacks = require("claudecode.terminal.snacks")
  if snacks.is_available() then
    return snacks
  end
  return require("claudecode.terminal.native")
end

local function active()
  local buf = inner().get_active_bufnr()
  return buf and vim.api.nvim_buf_is_valid(buf) and buf or nil
end

--- The IDE server of this Neovim, as the sandbox's bridge.
local function ide_bridge()
  local cc = package.loaded["claudecode"]
  local port = cc and cc.state and cc.state.server and cc.state.port
  if not port then
    return nil
  end
  return { port = port, lock = require("claudecode.lockfile").lock_dir .. "/" .. port .. ".lock" }
end

--- Queued @-mentions of this launch must outlive the preview and the checkpoint.
local function keep_mentions()
  local cc = package.loaded["claudecode"]
  for _, m in ipairs(cc and cc.state and cc.state.mention_queue or {}) do
    m.timestamp = vim.uv.now()
  end
end

--- An agent in your own tree may rewrite what rust-analyzer runs (Cargo.toml, build.rs, .cargo/config.toml):
--- a trusted workspace is asked about again before it does (config/workspace_trust.lua). While the agent
--- lives this looks every vim.g.xynovim_trust_poll_ms (default 1000), and once more when it ends.
local function recheck_trust()
  local ok, trust = pcall(require, "config.workspace_trust")
  if ok then
    pcall(trust.recheck)
  end
end

--- Release everything when the agent's process has ended, however its terminal went away.
local function watch(buf, handle, release_autosave, unregister)
  local chan = vim.bo[buf].channel
  local timer = assert(vim.uv.new_timer())
  local over = false
  local function finish(code)
    if over then
      return
    end
    over = true
    timer:stop()
    timer:close()
    if unregister then
      unregister()
    end
    if handle then
      pcall(handle.release) -- quarantines what the run planted and reports it
    end
    release_autosave()
    if session and session.chan == chan then
      session = nil
    end
    if code and code ~= 0 and code ~= 129 and code ~= 143 then
      notify("the agent exited with code " .. code .. " (:XynoSandboxStatus, :XynoSandboxPolicy)", vim.log.levels.WARN)
    end
    pcall(vim.cmd, "silent! checktime") -- show what the agent wrote
    recheck_trust()
  end
  vim.api.nvim_create_autocmd("TermClose", {
    buffer = buf,
    once = true,
    callback = function()
      local code = vim.v.event.status
      vim.schedule(function()
        finish(code)
      end)
    end,
  })
  local last_look = vim.uv.now()
  timer:start(
    250,
    250,
    vim.schedule_wrap(function()
      if not over then
        if vim.uv.now() - last_look >= (tonumber(vim.g.xynovim_trust_poll_ms) or 1000) then
          last_look = vim.uv.now()
          recheck_trust()
        end
        local r = vim.fn.jobwait({ chan }, 0)[1]
        if r ~= -1 then
          finish(r >= 0 and r or nil)
        end
      end
    end)
  )
  session = { buf = buf, chan = chan }
end

--- A terminal buffer is named after its whole command line, here the environment and every mount.
local function short_name(buf)
  local old = vim.api.nvim_buf_get_name(buf)
  local name = ("term://claude-sandbox//%d/claude"):format(vim.bo[buf].channel)
  if pcall(vim.api.nvim_buf_set_name, buf, name) then
    -- the window bar shows the title, which began as the old name (claude sets its own later)
    vim.b[buf].term_title = "claude (sandboxed)"
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
      if b ~= buf and vim.api.nvim_buf_get_name(b) == old then
        pcall(vim.api.nvim_buf_delete, b, { force = true })
      end
    end
  end
end

--- Put `argv` into claudecode's terminal (which takes a command string: the one call that splits it
--- is answered with the list itself, so nothing is quoted or split again). Returns the buffer.
local function show(argv, env, config, focus)
  local utils = require("claudecode.utils")
  local parse = utils.parse_command
  utils.parse_command = function(s)
    if s == MARK then
      return argv
    end
    return parse(s)
  end
  local ok, err = pcall(inner().open, MARK, env, config, focus)
  utils.parse_command = parse
  if not ok then
    return nil, tostring(err)
  end
  return active()
end

local function launch(cmd_string, env, config, focus)
  if pending then
    return notify("already starting (answer the sandbox preview, or wait for the checkpoint)")
  end
  local ok, sandbox = pcall(require, "xyno_sandbox")
  if not ok then
    return refuse("xyno-sandbox.nvim could not be loaded")
  end
  local st = sandbox.status()
  if st.mode == "refused" then
    return refuse(st.reason .. (st.hint and (" (" .. st.hint .. ")") or ""))
  end
  local boxed = st.mode == "bwrap"
  if boxed and type(sandbox.sees) ~= "function" then
    return refuse("the installed xyno-sandbox.nvim is too old for the claude terminal (:Lazy restore)")
  end

  local cwd = config.cwd or vim.fn.getcwd()
  local project = vim.fs.root(cwd, ".git") or cwd
  local argv = require("claudecode.utils").parse_command(cmd_string)
  local bridge = ide_bridge()
  local tmp_dir = vim.fn.stdpath("cache") .. "/claude-sandbox"
  vim.fn.mkdir(tmp_dir, "p")
  local launching = {}
  pending = launching

  local function start(plan)
    if pending ~= launching then
      return
    end
    pending = nil
    local wrapped, handle = argv, nil
    if boxed then
      local err
      wrapped, err, handle =
        sandbox.wrap(argv, project, tmp_dir, { plan = plan, env = env, cwd = cwd, bridge = bridge })
      if not wrapped then
        return refuse(tostring(err))
      end
    end
    local release_autosave = agent_guard.hold()
    local unregister
    if handle and bridge then
      unregister = require("config.claude_ide").register(handle)
    end
    keep_mentions()
    local buf, err = show(wrapped, env, vim.tbl_extend("force", config, { cwd = cwd }), focus)
    if not buf then
      if unregister then
        unregister()
      end
      if handle then
        handle.release()
      end
      release_autosave()
      return notify("the terminal could not be opened: " .. tostring(err or "see :messages"), vim.log.levels.ERROR)
    end
    watch(buf, handle, release_autosave, unregister)
    if boxed then
      short_name(buf)
    end
  end

  local function checkpoint(plan)
    keep_mentions()
    agent_guard.checkpoint(project, "before claude session", vim.g.xynovim_99_checkpoint_timeout_ms, function()
      start(plan)
    end, function()
      if pending == launching then
        pending = nil
        notify(
          "not started: the checkpoint of the worktree did not finish (:checkhealth xyno_history)",
          vim.log.levels.ERROR
        )
      end
    end)
  end

  if not boxed then
    notify(
      "running WITHOUT a sandbox ("
        .. st.reason
        .. "): the whole filesystem, your credentials and the network are reachable.",
      vim.log.levels.WARN
    )
    return checkpoint(nil)
  end
  sandbox.confirm(argv, project, tmp_dir, function(go, plan)
    if pending ~= launching then
      return
    end
    if not go then
      pending = nil
      if plan == "cancelled" then
        return notify("cancelled, nothing was started")
      end
      return refuse(tostring(plan))
    end
    checkpoint(plan)
  end, { env = env, cwd = cwd, bridge = bridge })
end

-- ------------------------------------------------------------ the provider

local locked = false

--- claudecode's own providers may show the terminal that is already running and start what the
--- provider below hands them, nothing else (unless the sandbox was switched off on purpose).
function M.lock_providers()
  if locked then
    return
  end
  locked = true
  for _, name in ipairs({ "native", "snacks", "external" }) do
    local provider = require("claudecode.terminal." .. name)
    for _, fn in ipairs({ "open", "simple_toggle", "focus_toggle" }) do
      local start = provider[fn]
      provider[fn] = function(cmd_string, ...)
        local reuses = name ~= "external" and provider.get_active_bufnr() ~= nil
        if cmd_string == MARK or reuses or vim.g.xynovim_99_sandbox == false then
          return start(cmd_string, ...)
        end
        notify(
          "not started: claudecode's "
            .. name
            .. " terminal would run it outside the sandbox (lua/config/claude_sandbox.lua)",
          vim.log.levels.ERROR
        )
      end
    end
  end
end

--- claudecode's custom terminal provider (terminal.provider).
M.provider = {
  setup = function(config)
    require("claudecode.terminal.native").setup(config)
    require("claudecode.terminal.snacks").setup(config)
  end,
  -- Never "unavailable": claudecode would fall back to a provider of its own.
  is_available = function()
    return true
  end,
  open = function(cmd_string, env, config, focus)
    if active() then
      return inner().open(cmd_string, env, config, focus)
    end
    return launch(cmd_string, env, config, focus ~= false)
  end,
  close = function()
    pending = nil
    return inner().close()
  end,
  simple_toggle = function(cmd_string, env, config)
    if active() then
      return inner().simple_toggle(cmd_string, env, config)
    end
    return launch(cmd_string, env, config, true)
  end,
  focus_toggle = function(cmd_string, env, config)
    if active() then
      return inner().focus_toggle(cmd_string, env, config)
    end
    return launch(cmd_string, env, config, true)
  end,
  get_active_bufnr = function()
    return active()
  end,
  _get_terminal_for_test = function()
    return session
  end,
}

--- The claudecode options of this config (plugins/claudecode.lua).
function M.opts(opts)
  opts = opts or {}
  opts.terminal = vim.tbl_extend("force", opts.terminal or {}, { provider = M.provider })
  -- an @-mention that starts the agent waits for the preview, the checkpoint and the start-up
  opts.connection_timeout = math.max(opts.connection_timeout or 0, 600000)
  opts.queue_timeout = math.max(opts.queue_timeout or 0, 600000)
  return opts
end

return M
