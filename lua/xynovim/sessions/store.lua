-- The records of the agent sessions: one JSON file each in stdpath("state")/xynovim-sessions, written
-- atomically, so several Neovims can keep their own sessions without overwriting each other's. The
-- directory is outside every project, and the sandbox does not show it to the agent.
local M = {}

local uv = vim.uv

function M.dir()
  return vim.fn.stdpath("state") .. "/xynovim-sessions"
end

local function path(id)
  return M.dir() .. "/" .. id .. ".json"
end

local function valid_id(id)
  return type(id) == "string" and id:match("^%d%d%d%d%d%d%d%d%-%d%d%d%d%d%d%-%x+$") ~= nil
end

function M.new_id()
  local bytes = assert(uv.random(3))
  return os.date("%Y%m%d-%H%M%S-") .. (bytes:gsub(".", function(c)
    return ("%02x"):format(c:byte())
  end))
end

--- A random UUID (version 4), the id claude keeps the conversation under.
function M.uuid()
  local b = { assert(uv.random(16)):byte(1, 16) }
  b[7] = bit.bor(bit.band(b[7], 0x0f), 0x40)
  b[9] = bit.bor(bit.band(b[9], 0x3f), 0x80)
  return ("%02x%02x%02x%02x-%02x%02x-%02x%02x-%02x%02x-%02x%02x%02x%02x%02x%02x"):format(unpack(b))
end

function M.save(rec)
  assert(valid_id(rec.id))
  vim.fn.mkdir(M.dir(), "p")
  local tmp = ("%s.%d.tmp"):format(path(rec.id), uv.os_getpid())
  local f = assert(io.open(tmp, "wb"))
  f:write(vim.json.encode(rec))
  f:close()
  assert(uv.fs_rename(tmp, path(rec.id)))
end

function M.load(id)
  if not valid_id(id) then
    return nil
  end
  local f = io.open(path(id), "rb")
  if not f then
    return nil
  end
  local text = f:read("*a")
  f:close()
  local ok, rec = pcall(vim.json.decode, text, { luanil = { object = true, array = true } })
  if not ok or type(rec) ~= "table" or rec.id ~= id or type(rec.dir) ~= "string" or type(rec.root) ~= "string" then
    return nil
  end
  rec.comments = type(rec.comments) == "table" and rec.comments or {}
  return rec
end

--- All records, newest first; `root`: only those of that repository.
function M.list(root)
  local out = {}
  if not uv.fs_stat(M.dir()) then
    return out
  end
  for name in vim.fs.dir(M.dir()) do
    local id = name:match("^(.*)%.json$")
    local rec = id and M.load(id)
    if rec and (not root or rec.root == root) then
      out[#out + 1] = rec
    end
  end
  table.sort(out, function(a, b)
    if a.created ~= b.created then
      return a.created > b.created
    end
    return a.id > b.id
  end)
  return out
end

function M.remove(id)
  if valid_id(id) then
    uv.fs_unlink(path(id))
  end
end

return M
