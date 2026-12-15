-- Rust type names in every variables and evaluate reply of a Rust codelldb session (variables pane, watches,
-- hover, the value float, dap-ui's eval). lldb names types in C (`unsigned short`, `T *`), so before a reply
-- reaches nvim-dap the names are read from the program's DWARF (scripts/lldb/xyno_types.py) and put into it.
--
-- The reply is held (and whatever arrives after it, so nothing overtakes it) until the names are there; a
-- debugger that does not answer in time gets its reply back unchanged. `vim.g.xynovim_dap_full_types = true`
-- leaves the adapter's names alone.
local M = {}

local root = vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, "S").source:sub(2))))
local TIMEOUT_MS = 5000

function M.script()
  local p = root .. "/scripts/lldb/xyno_types.py"
  return vim.uv.fs_stat(p) and p or nil
end

-- ------------------------------------------------------------------ C names (where the DWARF has no answer)

local C_WORDS = {
  { "unsigned __int128", "u128" },
  { "__int128", "i128" },
  { "unsigned long long", "u64" },
  { "unsigned long", "u64" },
  { "unsigned int", "u32" },
  { "unsigned short", "u16" },
  { "unsigned char", "u8" },
  { "signed char", "i8" },
  { "long long", "i64" },
  { "long double", "f64" },
  { "long", "i64" },
  { "short", "i16" },
  { "int", "i32" },
  { "char32_t", "\1" }, -- kept apart from C's `char`, which is i8
  { "char", "i8" },
  { "float", "f32" },
  { "double", "f64" },
}

-- Windows' C is LLP64: `long` is 32 bits there (CodeLLDB reads an MSVC build's i32 as `long`, its u64 as
-- `unsigned long long`). MSVC builds carry no DWARF, so these words are all there is for them.
local LLP64 = { ["unsigned long"] = "u32", ["long"] = "i32" }

local function words(t, llp64)
  for _, w in ipairs(C_WORDS) do
    t = t:gsub("%f[%w_]" .. w[1] .. "%f[^%w_]", llp64 and LLP64[w[1]] or w[2])
  end
  return (t:gsub("\1", "char"))
end

--- A type as lldb's C view prints it -> Rust spelling. Names that are not C's are left as they are.
---@param t string?
---@param llp64 boolean? Windows' `long` (32 bits); default: whether this is Windows
function M.from_c(t, llp64)
  if llp64 == nil then
    llp64 = vim.fn.has("win32") == 1
  end
  if not t or t == "" then
    return t
  end
  -- function pointer: `ret (*)(a, b)`
  local ret, args = t:match("^(.-) %(%*%)%((.*)%)$")
  if ret then
    local list = {}
    for _, a in ipairs(vim.split(args, ",%s*", { trimempty = true })) do
      list[#list + 1] = M.from_c(a, llp64)
    end
    local r = ret == "void" and "" or (" -> " .. M.from_c(ret, llp64))
    return ("fn(%s)%s"):format(table.concat(list, ", "), r)
  end
  -- array: `elem[n]`
  local elem, n = t:match("^(.-)%s*%[(%d+)%]$")
  if elem and elem ~= "" then
    return ("[%s; %s]"):format(M.from_c(elem, llp64), n)
  end
  -- pointer: whether it was a reference or a box is not in C's type: a raw pointer says only the address
  local base, stars = t:match("^(.-) (%*+)$")
  if base then
    return string.rep("*const ", #stars) .. M.from_c(base, llp64)
  end
  return words(t, llp64)
end

-- ------------------------------------------------------------------ expressions

--- `&p.a[0]` -> { path = { "p", "a", "[0]" }, ref = 1, deref = 0 }, nil for anything computed.
function M.parse_expression(expr)
  local s = vim.trim(expr or "")
  local refs, derefs = 0, 0
  while true do
    local head = s:sub(1, 1)
    if head == "&" then
      refs, s = refs + 1, vim.trim(s:sub(2))
    elseif head == "*" then
      derefs, s = derefs + 1, vim.trim(s:sub(2))
    else
      break
    end
  end
  local name, rest = s:match("^([%a_][%w_]*)(.*)$")
  if not name then
    return nil
  end
  local path = { name }
  while rest ~= "" do
    local field, after = rest:match("^%.([%w_]+)(.*)$")
    if not field then
      field, after = rest:match("^(%[%d+%])(.*)$")
    end
    if not field then
      return nil
    end
    path[#path + 1], rest = field, after
  end
  return { path = path, ref = refs, deref = derefs }
end

-- ------------------------------------------------------------------ the session

local function rust_session(session)
  local c = session and session.config
  return c and c.type == "codelldb" and vim.tbl_contains(c.sourceLanguages or {}, "rust")
end

--- The lldb command line of a repl evaluate: codelldb takes it as is, or behind a backtick when the console
--- is an expression console (plugins/dap.lua sets that).
local function command_line(session, command)
  local settings = session.config._adapterSettings or {}
  local mode = settings.consoleMode or session.config.consoleMode
  return (mode == "evaluate" and "`" or "") .. command
end

local function state(session)
  local s = session.xyno_types
  if not s then
    s = { refs = {}, ips = {}, own = {}, names = {}, queue = {}, wanted_refs = {} }
    session.xyno_types = s
  end
  return s
end

local function forward(p)
  return (p:gsub("\\", "/")) -- the command line is split like a shell's: a backslash would be eaten
end

--- A repl request of our own: its reply is never held.
local function own_request(session, command, cb)
  local s = state(session)
  s.own[session.seq] = true
  session:request("evaluate", { expression = command_line(session, command), context = "repl" }, cb)
end

--- Rust names for `items` of the frame at `ip`: done(list) (a list with holes, or nil).
local function lookup(session, ip, items, done)
  local script = M.script()
  local s = state(session)
  if not script or s.broken then
    return done(nil)
  end
  local function query()
    local input, output = vim.fn.tempname(), vim.fn.tempname()
    local fd = io.open(input, "wb")
    if not fd then
      return done(nil)
    end
    fd:write(vim.json.encode({ ip = ip, items = items }))
    fd:close()
    own_request(session, ('xyno-types --in "%s" --out "%s"'):format(forward(input), forward(output)), function()
      local out = io.open(output, "rb")
      local text = out and out:read("*a")
      if out then
        out:close()
      end
      os.remove(input)
      os.remove(output)
      local ok, names = pcall(vim.json.decode, text or "", { luanil = { array = true } })
      done(ok and type(names) == "table" and names or nil)
    end)
  end
  if s.loaded then
    return query()
  end
  own_request(session, ('command script import "%s"'):format(forward(script)), function(err)
    if err then
      s.broken = true
      return done(nil)
    end
    s.loaded = true
    query()
  end)
end

--- Where the bytes of `expression` (in the current frame) are, for the memory view: cb({ address, size, type }),
--- or cb(nil) when the debug info cannot say.
function M.address(session, expression, cb)
  local item = M.parse_expression(expression)
  local frame = session.current_frame
  if not item or not frame or item.ref > 0 then
    return cb(nil)
  end
  item.address = true
  lookup(session, frame.instructionPointerReference, { item }, function(names)
    local where = names and names[1]
    if type(where) ~= "table" then
      return cb(nil)
    end
    if where.c then -- an MSVC build: the name is in C's words
      where.type = M.from_c(where.type)
    end
    cb(where)
  end)
end

--- What to ask about a reply, and how to note where its children come from.
---@return { ip: string?, items: table[] }|nil
local function plan(session, decoded)
  local s = state(session)
  local args = session.message_requests[decoded.request_seq] or {}
  local body = decoded.body
  if not decoded.success or type(body) ~= "table" then
    return nil
  end
  if decoded.command == "stackTrace" then
    for _, f in ipairs(body.stackFrames or {}) do
      s.ips[f.id] = f.instructionPointerReference
    end
  elseif decoded.command == "scopes" then
    for _, sc in ipairs(body.scopes or {}) do
      s.refs[sc.variablesReference] = { ip = s.ips[args.frameId], path = {} }
    end
  elseif decoded.command == "variables" then
    local from = s.refs[args.variablesReference]
    local items = {}
    for i, v in ipairs(body.variables or {}) do
      local path
      if from then
        path = vim.list_slice(from.path)
        if v.name ~= "[raw]" then
          path[#path + 1] = v.name
        end
        if (v.variablesReference or 0) > 0 then
          s.refs[v.variablesReference] = { ip = from.ip, path = path, ref = from.ref, deref = from.deref }
        end
      end
      items[i] = { path = path, ref = from and from.ref, deref = from and from.deref }
    end
    if from and #items > 0 then
      return { ip = from.ip, items = items }
    end
  elseif decoded.command == "evaluate" then
    local parsed = M.parse_expression(args.expression)
    if not parsed then
      return nil
    end
    s.wanted_refs[decoded.request_seq] = parsed.ref > 0 or nil
    local ip = args.frameId and s.ips[args.frameId]
    if (body.variablesReference or 0) > 0 then
      s.refs[body.variablesReference] = { ip = ip, path = parsed.path, deref = parsed.deref }
    end
    return { ip = ip, items = { parsed } }
  end
  return nil
end

--- Put the names into a decoded reply (the listeners nvim-dap runs before its own callback).
local function apply(session, body, request_seq)
  if not body or vim.g.xynovim_dap_full_types or not rust_session(session) then
    return
  end
  local s = state(session)
  local names, refs = s.names[request_seq] or {}, s.wanted_refs[request_seq]
  s.names[request_seq], s.wanted_refs[request_seq] = nil, nil
  local short = require("config.dap_values").type_short
  local function set(holder, i)
    local name = names[i]
    if type(name) == "string" then
      holder.type = short(name)
    elseif holder.type then
      local t = short(holder.type)
      -- `&x` is a reference even where only C's `T *` says so (an MSVC build has no DWARF)
      local target = refs and i == 1 and t:match("^(.-) %*$")
      holder.type = short(target and ("&" .. M.from_c(target)) or M.from_c(t))
    end
  end
  if body.variables then
    for i, v in ipairs(body.variables) do
      set(v, i)
    end
  elseif body.type then
    set(body, 1)
  end
end

local function install_handle_body()
  local Session = require("dap.session")
  if Session.xyno_types_wrapped then
    return
  end
  Session.xyno_types_wrapped = true
  local orig = Session.handle_body

  local function handle(session, body)
    if not rust_session(session) then
      return orig(session, body)
    end
    local s = state(session)
    local ok, decoded = pcall(vim.json.decode, body, { luanil = { object = true, array = true } })
    if not ok or type(decoded) ~= "table" then
      return orig(session, body)
    end
    if decoded.request_seq and s.own[decoded.request_seq] then
      s.own[decoded.request_seq] = nil
      return orig(session, body)
    end
    if s.holding then
      s.queue[#s.queue + 1] = body
      return
    end
    if not decoded.request_seq or vim.g.xynovim_dap_full_types then
      return orig(session, body)
    end
    local planned, what = pcall(plan, session, decoded)
    if not planned or not what then
      return orig(session, body)
    end
    s.holding = true
    local released = false
    local function release(names)
      if released then
        return
      end
      released = true
      s.holding = false
      s.names[decoded.request_seq] = names
      orig(session, body)
      while not s.holding and #s.queue > 0 do
        handle(session, table.remove(s.queue, 1))
      end
    end
    vim.defer_fn(function()
      release(nil)
    end, TIMEOUT_MS)
    if not pcall(lookup, session, what.ip, what.items, release) then
      release(nil)
    end
  end

  Session.handle_body = handle
end

--- Idempotent.
function M.setup()
  local dap = require("dap")
  install_handle_body()
  for _, command in ipairs({ "variables", "evaluate" }) do
    dap.listeners.before[command]["xynovim_types"] = function(session, err, body, _, request_seq)
      if not err then
        apply(session, body, request_seq)
      end
    end
  end
end

return M
