-- The memory view (`:Memory [expr|0xADDR]`, <leader>dm on the value under the cursor) over DAP readMemory:
-- address, hex and ASCII, the value's own bytes highlighted and what changed since the last stop marked. A
-- reference, box, Vec, String or slice shows the data it points at (config/dap_types.lua reads where that is
-- from the program's DWARF); a computed expression whose value is an address shows that address.
local V = require("config.dap_view")

local M = {}

local ns = vim.api.nvim_create_namespace("xyno_memory")
local view = { name = "xyno://memory", filetype = "xynomemory" }

local PAGE_ROWS = 24

local state = { address = nil, offset = 0, size = 0, label = "", per_row = 16, previous = {}, data = nil }

-- ------------------------------------------------------------------ pure

--- Addresses are 64-bit: Lua numbers are not, so they travel as hex strings and are added digit-wise.
---@param hex string "0x..."
---@param delta integer
function M.add(hex, delta)
  local high, low = 0, 0
  local digits = hex:gsub("^0[xX]", "")
  digits = string.rep("0", 16 - #digits) .. digits
  high, low = tonumber(digits:sub(1, 8), 16), tonumber(digits:sub(9, 16), 16)
  low = low + delta
  high = (high + math.floor(low / 0x100000000)) % 0x100000000
  low = low % 0x100000000
  return ("0x%08x%08x"):format(high, low)
end

--- The rows for `bytes` (a string) starting at `address`. `mark` = { from, to } (0-based byte indexes of the
--- value), `changed` = set of byte indexes that differ from the last read, `missing` = unreadable bytes at the
--- end.
---@return string[] lines, table[] marks
function M.render(address, bytes, per_row, mark, changed, missing)
  local lines, marks = {}, {}
  local total = #bytes + (missing or 0)
  for row = 0, math.ceil(total / per_row) - 1 do
    local at = M.add(address, row * per_row)
    local text = at .. "  "
    local ascii = {}
    local hex_cols, ascii_cols = {}, {}
    for i = 0, per_row - 1 do
      local n = row * per_row + i
      if i == per_row / 2 then
        text = text .. " "
      end
      if n < #bytes then
        local b = bytes:byte(n + 1)
        hex_cols[n] = #text
        text = text .. ("%02x "):format(b)
        ascii[#ascii + 1] = (b >= 32 and b < 127) and string.char(b) or "."
      elseif n < total then
        text = text .. "?? "
        ascii[#ascii + 1] = "?"
      else
        text = text .. "   "
        ascii[#ascii + 1] = " "
      end
    end
    local start = #text + 1
    text = text .. " " .. table.concat(ascii)
    lines[#lines + 1] = text
    marks[#marks + 1] = { line = row, col = 0, end_col = #at, group = "Comment" }
    for i = 0, per_row - 1 do
      local n = row * per_row + i
      if n < #bytes then
        ascii_cols[n] = start + i
        local group
        if changed and changed[n] then
          group = "XynoMemoryChanged"
        elseif mark and n >= mark[1] and n < mark[2] then
          group = "XynoMemoryValue"
        end
        if group then
          marks[#marks + 1] = { line = row, col = hex_cols[n], end_col = hex_cols[n] + 2, group = group }
          marks[#marks + 1] = { line = row, col = ascii_cols[n], end_col = ascii_cols[n] + 1, group = group }
        end
      end
    end
  end
  return lines, marks
end

--- The address inside what an evaluation answered (`0x000055..`, `0x55.. "text"`, `{...} @ 0x..`), or nil.
function M.address_in(result)
  return result and result:match("^%s*(0x%x+)") or nil
end

-- ------------------------------------------------------------------ view

local function header()
  local size = state.size > 0 and (", " .. state.size .. " bytes") or ""
  return ("%s  %s%s"):format(state.label, state.address or "", size)
end

local function highlights()
  vim.api.nvim_set_hl(0, "XynoMemoryValue", { default = true, link = "Visual" })
  vim.api.nvim_set_hl(0, "XynoMemoryChanged", { default = true, link = "DiffText" })
end

local function draw()
  local d = state.data
  if not d then
    return
  end
  local per_row = state.per_row
  local mark
  if state.size > 0 then
    mark = { -state.offset, -state.offset + state.size }
  end
  local lines, marks = M.render(d.address, d.bytes, per_row, mark, d.changed, d.missing)
  table.insert(lines, 1, header())
  table.insert(lines, 2, "]] [[ page   g go to   r refresh   q close")
  for _, m in ipairs(marks) do
    m.line = m.line + 2
  end
  marks[#marks + 1] = { line = 0, col = 0, end_col = #lines[1], group = "Title" }
  marks[#marks + 1] = { line = 1, col = 0, end_col = #lines[2], group = "Comment" }
  V.paint(view, ns, lines, marks)
end

local function message(text)
  state.data = nil
  V.paint(view, ns, { text }, { { line = 0, col = 0, end_col = #text, group = "Comment" } })
end

--- Read the page at state.address + state.offset and draw it.
function M.read(cb)
  local session = V.session("supportsReadMemoryRequest", "read memory")
  if not session or not state.address then
    return
  end
  local start = M.add(state.address, state.offset)
  local count = PAGE_ROWS * state.per_row
  session:request("readMemory", { memoryReference = start, offset = 0, count = count }, function(err, body)
    vim.schedule(function()
      if err or not body then
        message(("cannot read %s: %s"):format(start, err and err.message or "no answer"))
      else
        local bytes = body.data and vim.base64.decode(body.data) or ""
        local changed = {}
        local before = state.previous[start]
        if before then
          for i = 1, #bytes do
            if before:byte(i) ~= bytes:byte(i) then
              changed[i - 1] = true
            end
          end
        end
        state.previous[start] = bytes
        state.data = { address = start, bytes = bytes, changed = changed, missing = count - #bytes }
        draw()
      end
      if cb then
        cb()
      end
    end)
  end)
end

local function show(address, size, label, cb)
  if address ~= state.address then
    state.previous = {}
  end
  -- a row starts at a multiple of 16, so the same memory reads the same from any value
  local low = tonumber(address:sub(-1), 16)
  state.address, state.size, state.label = address, size or 0, label
  state.offset = -low
  M.read(cb)
end

--- Open the view at `expr`: a hex address, or an expression of the current frame.
---@param expr string
function M.open(expr, cb)
  local session = V.session("supportsReadMemoryRequest", "read memory")
  if not session then
    return
  end
  if not expr or expr == "" then
    return V.notify("no expression or address", vim.log.levels.WARN)
  end
  highlights()
  local function go(address, size, label)
    local back = vim.api.nvim_get_current_win()
    local _, win = V.open(view, {
      q = {
        function()
          V.close(view)
        end,
        "Close the memory view",
      },
      r = {
        function()
          M.read()
        end,
        "Read again",
      },
      ["]]"] = {
        function()
          state.offset = state.offset + PAGE_ROWS * state.per_row
          M.read()
        end,
        "Next page",
      },
      ["[["] = {
        function()
          state.offset = state.offset - PAGE_ROWS * state.per_row
          M.read()
        end,
        "Previous page",
      },
      g = {
        function()
          vim.ui.input({ prompt = "Address or expression: " }, function(to)
            if to and to ~= "" then
              M.open(to)
            end
          end)
        end,
        "Go to an address or expression",
      },
    }, 76)
    state.per_row = vim.api.nvim_win_get_width(win) >= 78 and 16 or 8
    if vim.api.nvim_win_is_valid(back) and back ~= win then
      vim.api.nvim_set_current_win(back)
    end
    V.follow(view, "xyno_memory", function()
      M.read()
    end, function()
      message("The debug session ended.")
    end)
    show(address, size, label, cb)
  end
  if expr:match("^0[xX]%x+$") then
    return go(expr:lower(), 0, "memory")
  end
  require("config.dap_types").address(session, expr, function(where)
    vim.schedule(function()
      if where then
        return go(
          where.address,
          where.size,
          expr .. " : " .. require("config.dap_values").type_short(where.type or "?")
        )
      end
      -- not a path the debug info names: the adapter evaluates it, and an address is an address
      local frame = session.current_frame
      session:request(
        "evaluate",
        { expression = expr, context = "watch", frameId = frame and frame.id },
        function(err, r)
          vim.schedule(function()
            local address = not err and r and (r.memoryReference or M.address_in(r.result))
            if not address then
              return V.notify(
                ("%s has no address to show%s"):format(expr, err and (": " .. (err.message or "")) or ""),
                vim.log.levels.WARN
              )
            end
            go(address, 0, expr)
          end)
        end
      )
    end)
  end)
end

--- The value under the cursor (or the visual selection).
function M.open_at_cursor()
  local mode = vim.fn.mode()
  local expr
  if mode == "v" or mode == "V" then
    expr = table.concat(vim.fn.getregion(vim.fn.getpos("v"), vim.fn.getpos("."), { type = mode }), " ")
    vim.cmd("normal! \27")
  else
    local word = vim.fn.expand("<cexpr>")
    expr = word ~= "" and word or vim.fn.expand("<cword>")
  end
  M.open(expr)
end

M.view = view

return M
