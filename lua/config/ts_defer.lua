-- Treesitter highlighting, indents and folds start after the first paint.
--
-- LazyVim's FileType handler (lazyvim_treesitter) calls vim.treesitter.start() while the file is being
-- opened. Compiling the Rust queries (highlights, injections, indents, folds) takes 60 to 80 ms, and
-- all of it sits in front of the first screen: `nvim main.rs` shows nothing until it is done. The
-- handler is the same one. In a terminal UI it is held back while the files named on the command line
-- are opened and runs right after UIEnter (the file is on screen with the regex syntax Neovim already
-- loaded, the treesitter colours replace it as soon as the queries are compiled). A headless run, and
-- every file opened after startup, run it synchronously as before. Nothing is turned off. Opt out with
-- vim.g.xynovim_ts_defer = false.
--
-- A buffer that is wiped, or whose filetype changed again, before the deferred run is skipped; the
-- handler is found by its augroup, and if LazyVim ever renames it nothing is changed (it then runs
-- synchronously as before).
local M = {}

local GROUP = "lazyvim_treesitter"

local pending = {} ---@type function[]
local armed = false

--- Run what was held back. Called once the UI is attached and has had its first paint.
function M.flush()
  local items = pending
  pending = {}
  for _, fn in ipairs(items) do
    pcall(fn)
  end
end

--- Startup in a terminal UI: the UI is attached before init (nvim_list_uis() is 1), UIEnter comes right
--- after VimEnter. Headless runs, and every file opened later, run the handler where it always did.
local function holding()
  return vim.v.vim_did_enter == 0 and #vim.api.nvim_list_uis() > 0 and vim.g.xynovim_ts_defer ~= false
end

local function arm()
  if armed then
    return
  end
  armed = true
  -- a UI is attached at init in a terminal; without one (headless, tests) VimEnter is the equivalent point
  vim.api.nvim_create_autocmd(#vim.api.nvim_list_uis() > 0 and "UIEnter" or "VimEnter", {
    group = vim.api.nvim_create_augroup("xynovim_ts_defer_flush", { clear = true }),
    once = true,
    callback = function()
      vim.schedule(M.flush)
    end,
  })
end

--- Run `fn` after the first paint of a terminal UI (UIEnter, one event-loop turn later); right away when
--- startup is over, or when it is not a terminal UI startup (headless, tests).
---@param fn function
function M.later(fn)
  if vim.v.vim_did_enter == 1 or vim.g.xynovim_ts_defer == false then
    return fn()
  end
  arm()
  pending[#pending + 1] = fn
end

--- Wrap the callbacks of the FileType autocmds in group `group` so they run after the first paint.
---@param group string
---@return integer wrapped
function M.defer_group(group)
  local ok, cmds = pcall(vim.api.nvim_get_autocmds, { group = group, event = "FileType" })
  if not ok then
    return 0
  end
  local n = 0
  for _, cmd in ipairs(cmds) do
    local cb = cmd.callback
    if type(cb) == "function" and not cmd.once then
      vim.api.nvim_del_autocmd(cmd.id)
      vim.api.nvim_create_autocmd("FileType", {
        group = group,
        pattern = cmd.pattern,
        desc = "deferred: " .. (cmd.desc or "treesitter start"),
        callback = function(ev)
          if holding() then
            local buf, ft = ev.buf, vim.bo[ev.buf].filetype
            M.later(function()
              if not vim.api.nvim_buf_is_valid(buf) or vim.bo[buf].filetype ~= ft then
                return
              end
              -- LazyVim.set_default and the window options act on the current window: use the one showing buf
              vim.api.nvim_buf_call(buf, function()
                pcall(cb, ev)
              end)
              pcall(function()
                require("config.largefile").reshed(buf)
              end)
            end)
          else
            cb(ev)
          end
        end,
      })
      n = n + 1
    end
  end
  return n
end

-- Plugins that lazy.nvim loads for the file named on the command line (event = LazyFile / BufReadPre /
-- BufReadPost: lspconfig + mason, gitsigns, autotag, treesitter-context, lint, todo-comments) loaded
-- before UIEnter, 35 ms of the start. The events that would load them are recorded instead and replayed
-- after the first paint: lazy's own handlers are put back, fired for the recorded buffers, and the plugins
-- they loaded get the FileType / BufEnter / BufWinEnter that already happened (lazy re-fires only the
-- Buf* chain). An LspAttach before that (the server answers within 50 ms at the earliest) replays at once.
local HELD = { "BufReadPre", "BufReadPost", "BufNewFile", "BufWritePre" }
local CATCH_UP = { "FileType", "BufEnter", "BufWinEnter" }

local function lazy_events()
  local ok, ev = pcall(require, "lazy.core.handler.event")
  return ok and ev or nil
end

--- Take lazy.nvim's buffer event handlers out until the first paint. Call right after lazy.setup().
---@return boolean held
function M.hold_buffer_events()
  local Event = lazy_events()
  if not Event or vim.fn.argc(-1) == 0 or not holding() then
    return false
  end
  local lazy_group = "lazy_handler_event"
  local saved = {}
  for _, ac in ipairs(vim.api.nvim_get_autocmds({ group = lazy_group })) do
    if vim.tbl_contains(HELD, ac.event) and type(ac.callback) == "function" then
      saved[#saved + 1] = { event = ac.event, pattern = ac.pattern, callback = ac.callback }
      vim.api.nvim_del_autocmd(ac.id)
    end
  end
  if #saved == 0 then
    return false
  end
  local seen = {} ---@type { event: string, buf: integer }[]
  local rec = vim.api.nvim_create_augroup("xynovim_lazy_hold", { clear = true })
  vim.api.nvim_create_autocmd(HELD, {
    group = rec,
    callback = function(ev)
      seen[#seen + 1] = { event = ev.event, buf = ev.buf }
    end,
  })
  local done = false
  local function replay()
    if done then
      return
    end
    done = true
    pcall(vim.api.nvim_del_augroup_by_name, "xynovim_lazy_hold")
    local before = {}
    for _, e in ipairs(CATCH_UP) do
      before[e] = Event.get_augroups(e)
    end
    for _, h in ipairs(saved) do
      vim.api.nvim_create_autocmd(h.event, {
        group = lazy_group,
        once = true,
        pattern = h.pattern ~= "*" and h.pattern or nil,
        callback = h.callback,
      })
    end
    local bufs, done_buf = {}, {}
    for _, r in ipairs(seen) do
      if vim.api.nvim_buf_is_valid(r.buf) then
        pcall(vim.api.nvim_exec_autocmds, r.event, { buffer = r.buf, group = lazy_group, modeline = false })
        if not done_buf[r.buf] then
          done_buf[r.buf] = true
          bufs[#bufs + 1] = r.buf
        end
      end
    end
    for _, buf in ipairs(bufs) do
      for _, e in ipairs(CATCH_UP) do
        if e == "FileType" or buf == vim.api.nvim_get_current_buf() then
          pcall(Event.trigger, { event = e, buffer = buf, exclude = before[e] })
        end
      end
    end
  end
  vim.api.nvim_create_autocmd("LspAttach", { group = rec, once = true, callback = replay })
  M.later(replay)
  return true
end

-- Compiling the Rust queries is 60 ms of CPU inside tree-sitter (highlights 35, injections 21, indents 5,
-- folds 4, plus the textobjects and context queries of two plugins) and is memoized: the first .rs file
-- of a session pays it, later ones do not. `nvim` without a file waits for the first one with the editor
-- idle, so the first `:edit main.rs` / picker choice does not. One query per event-loop turn, so a key
-- pressed meanwhile waits for 35 ms at most.
local WARM = {
  { "rust", "highlights" },
  { "rust", "injections" },
  { "rust", "indents" },
  { "rust", "folds" },
  { "rust", "textobjects" },
  { "rust", "context" },
}

--- Compile the Rust queries in the background. Called at VeryLazy when no file was named on the command line.
---@param delay? integer ms before the first query
function M.prewarm(delay)
  if vim.g.xynovim_ts_prewarm == false or vim.fn.argc(-1) > 0 then
    return
  end
  local i = 0
  local function step()
    i = i + 1
    local item = WARM[i]
    if not item then
      -- lspconfig + mason (22 ms) load on the first file's BufReadPre; do it now, in the same idle time
      if package.loaded["lazy"] then
        pcall(require("lazy").load, { plugins = { "nvim-lspconfig" } })
      end
      return
    end
    if i == 1 and not pcall(vim.treesitter.language.add, item[1]) then
      return -- no Rust parser installed
    end
    pcall(vim.treesitter.query.get, item[1], item[2])
    vim.defer_fn(step, 20)
  end
  vim.defer_fn(step, delay or 400)
end

--- The nvim-treesitter `config` of the LazyVim spec, then the deferral of its FileType handler.
---@param plugin LazyPlugin
---@param opts table
function M.config(plugin, opts)
  local ok, specs = pcall(require, "lazyvim.plugins.treesitter")
  local orig
  for _, spec in ipairs(ok and specs or {}) do
    if spec[1] == "nvim-treesitter/nvim-treesitter" and type(spec.config) == "function" then
      orig = spec.config
    end
  end
  if not orig then
    vim.notify(
      "xynovim: LazyVim's nvim-treesitter config was not found; treesitter is not set up",
      vim.log.levels.ERROR
    )
    return
  end
  orig(plugin, opts)
  M.defer_group(GROUP)
end

return M
