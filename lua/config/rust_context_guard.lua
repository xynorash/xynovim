-- Around the stored per-project Cargo context (:RustContext, xyno_rust.rust_context):
--   * get(root): the context without features the workspace no longer declares. A stored feature that had been
--     renamed or removed made `cargo clippy --features old` fail, so the whole clippy tier reported nothing but
--     that error until `:RustContext reset`.
--   * status(): a short statusline text while a non-default context is stored (nothing showed that rust-analyzer,
--     clippy and coverage were looking at another feature set or target).
local M = {}

local warned = {}

--- { [feature] = true, ["member/feature"] = true }, { [member] = true } of the workspace at root, or nil.
local function declared(root)
  local o = vim
    -- trust: read-only no-deps metadata reads manifests, runs no project code
    .system({ "cargo", "metadata", "--format-version", "1", "--no-deps", "--offline" }, { cwd = root, text = true })
    :wait(10000)
  if o.code ~= 0 then
    return nil
  end
  local ok, meta = pcall(vim.json.decode, o.stdout)
  if not ok then
    return nil
  end
  local features, members = {}, {}
  for _, p in ipairs(meta.packages) do
    members[p.name] = true
    for f in pairs(p.features) do
      features[f] = true
      features[p.name .. "/" .. f] = true
    end
  end
  return features, members
end

--- rust_context.get(root), minus features that do not exist. "dependency/feature" forms are cargo's to judge
--- and are kept; so is everything when cargo cannot say what exists.
function M.get(root)
  local ctx = require("xyno_rust.rust_context").get(root)
  if not ctx or ctx.all or not ctx.features or #ctx.features == 0 then
    return ctx
  end
  local features, members = declared(root)
  if not features then
    return ctx
  end
  local keep, gone = {}, {}
  for _, f in ipairs(ctx.features) do
    local pkg = f:match("^([^/?]+)%??/")
    if features[f] or f:find("^dep:") or (pkg and not members[pkg]) then
      keep[#keep + 1] = f
    else
      gone[#gone + 1] = f
    end
  end
  if #gone == 0 then
    return ctx
  end
  local key = root .. "\0" .. table.concat(gone, ",")
  if not warned[key] then
    warned[key] = true
    vim.schedule(function()
      vim.notify(
        ("Rust context: the stored feature%s %s no longer exist%s here and %s ignored (:RustContext to choose again)"):format(
          #gone > 1 and "s" or "",
          table.concat(gone, ", "),
          #gone > 1 and "" or "s",
          #gone > 1 and "are" or "is"
        ),
        vim.log.levels.WARN
      )
    end)
  end
  return vim.tbl_extend("force", ctx, { features = keep })
end

--- "ctx ssr,csr · wasm32-unknown-unknown", "" for the defaults (all features, host target).
function M.format(ctx)
  if not ctx or (ctx.all and not ctx.target) then
    return ""
  end
  local parts = {}
  if not ctx.all then
    local f = table.concat(ctx.features or {}, ",")
    if #f > 24 then
      f = f:sub(1, 23) .. "…"
    end
    parts[#parts + 1] = f ~= "" and f or (ctx.no_default and "no features" or "default features")
  end
  parts[#parts + 1] = ctx.target
  return "ctx " .. table.concat(parts, " · ")
end

local cache = {}

--- The statusline component's text for the current buffer; looks the stored choice up once a second.
function M.status()
  local ft = vim.bo.filetype
  local name = vim.api.nvim_buf_get_name(0)
  if
    not (ft == "rust" or (ft == "toml" and name:match("Cargo%.toml$"))) or not package.loaded["xyno_rust.rust_context"]
  then
    return ""
  end
  local now = vim.uv.now()
  local c = cache[name]
  if not c or now - c.at > 1000 then
    local rc = require("xyno_rust.rust_context")
    local ok, root = pcall(rc.root, name, { nowait = true })
    c = { at = now, text = M.format(ok and root and rc.get(root) or nil) }
    cache[name] = c
  end
  return c.text
end

--- Forget the one-second cache (a choice was just made).
function M.refresh()
  cache = {}
end

return M
