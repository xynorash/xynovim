-- The disassembly view (`:Disassembly`, <leader>dA) over DAP disassemble: the instructions around the current
-- frame with their source lines, the current one marked. With the cursor in it F10 / F11 step one
-- instruction, `b` puts a breakpoint on one, <CR> goes to its source line and `m` shows the memory at the
-- address it names.
local V = require("config.dap_view")

local M = {}

local ns = vim.api.nvim_create_namespace("xyno_disasm")
local view = { name = "xyno://disassembly", filetype = "xynodisasm" }

local CHUNK = 60
local BEFORE = 16

local state = { ref = nil, before = BEFORE, count = CHUNK, rows = {}, breakpoints = {}, ip = nil, session = nil }
M.view = view

local function short_path(p)
  return vim.fn.fnamemodify((p or ""):gsub("\\", "/"), ":t")
end

--- Lines, marks and per-line rows ({ address, path, line }) for the instructions of a disassemble response.
--- `ip` is the current instruction, `breaks` the instruction breakpoints (set of addresses), `bytes` whether
--- there is room for the encoding.
function M.render(instructions, ip, breaks, bytes)
  local lines, marks, rows = {}, {}, {}
  local path, last_line, symbol
  local function add(text, row, mark)
    lines[#lines + 1] = text
    rows[#lines] = row
    if mark then
      mark.line = #lines - 1
      marks[#marks + 1] = mark
    end
  end
  local current
  for _, ins in ipairs(instructions or {}) do
    if ins.location and ins.location.path then
      path = ins.location.path
    end
    if ins.symbol and ins.symbol ~= symbol then
      symbol = ins.symbol
      add(symbol .. ":", nil, { col = 0, end_col = #symbol + 1, group = "Function" })
    end
    local line = ins.line and ins.line > 0 and ins.line or nil
    if line and path and line ~= last_line then
      last_line = line
      local text = ("; %s:%d"):format(short_path(path), line)
      local ok, src = pcall(vim.fn.readfile, path, "", line)
      if ok and src[line] then
        text = text .. "  " .. vim.trim(src[line])
      end
      add(text, { path = path, line = line }, { col = 0, end_col = #text, group = "Comment" })
    end
    local here = ins.address and ip and ins.address:lower() == ip:lower()
    local mark = breaks and breaks[ins.address] and "●" or " "
    local head = (here and "▶" or " ") .. mark .. " " .. ins.address .. "  "
    local code = bytes and ins.instructionBytes and (("%-22s "):format(vim.trim(ins.instructionBytes):sub(1, 22))) or ""
    local text = head .. code .. (ins.instruction or "??")
    add(text, {
      address = ins.address,
      path = path,
      line = line or last_line,
      instruction = ins.instruction,
    }, here and { col = 0, end_col = #text, line_group = "XynoDisasmCurrent" } or nil)
    if here then
      current = #lines
    end
    if mark == "●" then
      marks[#marks + 1] = {
        line = #lines - 1,
        col = head:find("●", 1, true) - 1,
        end_col = head:find("●", 1, true) + 2,
        group = "DapBreakpoint",
      }
    end
  end
  return lines, marks, rows, current
end

local function highlights()
  vim.api.nvim_set_hl(0, "XynoDisasmCurrent", { default = true, link = "DapStoppedLine" })
end

local function message(text)
  state.rows = {}
  V.paint(view, ns, { text }, { { line = 0, col = 0, end_col = #text, group = "Comment" } })
end

--- Ask for the instructions around state.ref and draw them, keeping the cursor on `keep` (an address) or on
--- the current instruction.
function M.read(keep, cb)
  local session = V.session("supportsDisassembleRequest", "disassemble")
  if not session or not state.ref then
    return
  end
  session:request("disassemble", {
    memoryReference = state.ref,
    offset = 0,
    instructionOffset = -state.before,
    instructionCount = state.count,
    resolveSymbols = true,
  }, function(err, body)
    vim.schedule(function()
      if err or not body then
        message("cannot disassemble " .. state.ref .. ": " .. (err and err.message or "no answer"))
      else
        local win = V.win(view)
        local width = win and vim.api.nvim_win_get_width(win) or 100
        local lines, marks, rows, current = M.render(body.instructions, state.ip, state.breakpoints, width >= 90)
        state.rows = rows
        V.paint(view, ns, lines, marks)
        if win then
          local at = current
          if keep then
            for i, row in pairs(rows) do
              if row.address == keep then
                at = i
              end
            end
          end
          if at then
            pcall(vim.api.nvim_win_set_cursor, win, { at, 0 })
            vim.api.nvim_win_call(win, function()
              vim.cmd("normal! zz")
            end)
          end
        end
      end
      if cb then
        cb()
      end
    end)
  end)
end

local function follow_frame(cb)
  local session = require("dap").session()
  local frame = session and session.current_frame
  if not frame or not frame.instructionPointerReference then
    return message("The current frame has no instruction address.")
  end
  if session ~= state.session then
    state.session, state.breakpoints = session, {}
  end
  state.ref, state.ip = frame.instructionPointerReference, frame.instructionPointerReference
  state.before, state.count = BEFORE, CHUNK
  M.read(nil, function()
    -- a step taken in the view keeps the cursor there (nvim-dap moved it to the source line of the stop).
    -- A read of the frame being left can finish first: the wish is kept for the stop the step ends at
    local win = V.win(view)
    if state.refocus and frame ~= state.refocus then
      if win then
        vim.api.nvim_set_current_win(win)
      end
      state.refocus = nil
    end
    if cb then
      cb()
    end
  end)
end

M.follow_frame = follow_frame

local function row_at_cursor()
  local win = vim.api.nvim_get_current_win()
  return state.rows[vim.api.nvim_win_get_cursor(win)[1]]
end

--- Step one instruction ("over" or "into").
function M.step(kind)
  local dap = require("dap")
  if not dap.session() then
    return V.notify("no debug session", vim.log.levels.WARN)
  end
  local opts = { granularity = "instruction", steppingGranularity = "instruction" }
  if kind == "into" then
    dap.step_into(opts)
  elseif kind == "out" then
    dap.step_out()
  else
    dap.step_over(opts)
  end
end

--- Toggle an instruction breakpoint on the cursor line.
function M.toggle_breakpoint()
  local session = V.session("supportsInstructionBreakpoints", "break on an instruction")
  local row = row_at_cursor()
  if not session or not (row and row.address) then
    return
  end
  state.breakpoints[row.address] = not state.breakpoints[row.address] or nil
  local list = {}
  for address in pairs(state.breakpoints) do
    list[#list + 1] = { instructionReference = address }
  end
  session:request("setInstructionBreakpoints", { breakpoints = list }, function(err)
    vim.schedule(function()
      if err then
        state.breakpoints[row.address] = nil
        V.notify("breakpoint refused: " .. (err.message or "?"), vim.log.levels.WARN)
      end
      M.read(row.address)
    end)
  end)
end

local function jump()
  local row = row_at_cursor()
  if not row or not row.path or not vim.uv.fs_stat(row.path) then
    return V.notify("no source for this instruction", vim.log.levels.WARN)
  end
  local panel = vim.api.nvim_get_current_win()
  local code
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    local b = vim.api.nvim_win_get_buf(w)
    if w ~= panel and vim.bo[b].buftype == "" and vim.api.nvim_win_get_config(w).relative == "" then
      code = w
      break
    end
  end
  if code then
    vim.api.nvim_set_current_win(code)
  else
    vim.cmd("aboveleft split")
  end
  vim.cmd.edit(vim.fn.fnameescape(row.path))
  vim.api.nvim_win_set_cursor(0, { math.min(row.line or 1, vim.api.nvim_buf_line_count(0)), 0 })
  vim.cmd("normal! zz^")
end

--- The memory at the address the instruction on the cursor line names, else at its own address.
local function memory()
  local row = row_at_cursor()
  if not row or not row.address then
    return
  end
  local named = row.instruction and row.instruction:match("<?(0x%x%x%x%x%x%x+)")
  require("config.dap_memory").open(named or row.address)
end

local function more(direction)
  local row = row_at_cursor()
  if direction < 0 then
    state.before, state.count = state.before + CHUNK, state.count + CHUNK
  else
    state.count = state.count + CHUNK
  end
  M.read(row and row.address)
end

--- Open (or refresh) the view; the cursor goes into it, so F10 / F11 step by instruction.
function M.open(cb)
  local session = V.session("supportsDisassembleRequest", "disassemble")
  if not session then
    return
  end
  if not session.stopped_thread_id then
    return V.notify("the program is running: pause it first (F6)", vim.log.levels.WARN)
  end
  highlights()
  local function step(kind)
    return function()
      M.step(kind)
    end
  end
  V.open(view, {
    q = {
      function()
        V.close(view)
      end,
      "Close the disassembly",
    },
    r = {
      function()
        follow_frame()
      end,
      "Read again",
    },
    ["<F10>"] = { step("over"), "Step one instruction, over calls" },
    ["<F8>"] = { step("over"), "Step one instruction, over calls" },
    ["<F11>"] = { step("into"), "Step one instruction, into calls" },
    ["<F7>"] = { step("into"), "Step one instruction, into calls" },
    b = {
      function()
        M.toggle_breakpoint()
      end,
      "Breakpoint on this instruction",
    },
    ["<CR>"] = { jump, "Go to the source line" },
    ["<2-LeftMouse>"] = { jump, "Go to the source line" },
    m = { memory, "Memory at this instruction's address" },
    ["]]"] = {
      function()
        more(1)
      end,
      "More instructions below",
    },
    ["[["] = {
      function()
        more(-1)
      end,
      "More instructions above",
    },
  }, 90)
  V.follow(view, "xyno_disasm", follow_frame, function()
    message("The debug session ended.")
  end)
  -- resumed with the cursor in the view (F5, F10, F11 ...): the next stop keeps it there
  local listeners = require("dap").listeners.before
  for _, command in ipairs({ "continue", "next", "stepIn", "stepOut" }) do
    listeners[command].xyno_disasm = function(session)
      -- the frame the program is leaving: still the session's when the request is answered
      state.refocus = vim.api.nvim_get_current_buf() == view.buf and session.current_frame or nil
    end
  end
  follow_frame(cb)
end

return M
