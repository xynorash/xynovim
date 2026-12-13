-- xyno-timeout: 400
-- Two Cargo workspaces in one Neovim. rustaceanvim adds the second one to the running rust-analyzer
-- as a workspace folder, and that server has ONE set of settings: the first workspace's. So a second
-- workspace inherited the first one's :RustContext features and, worse, its trust: an untrusted
-- workspace opened next to a trusted one ran its build script. A server is shared only between
-- workspaces whose settings are the same (plugins/rustaceanvim.lua, config/ra_workspaces.lua).
-- Live: real rust-analyzer and cargo.
local H = require("xynotest.helpers")

local wt = require("config.workspace_trust")
local trust = wt.store()
if not trust then
  H.skip_file("neither xyno_rust.trust nor the vendored fallback loads")
end
local rc = require("xyno_rust.rust_context")
local base = vim.env.XYNO_TEST_TMP
local state_file = vim.fn.stdpath("state") .. "/rust-context.json"

local function write(path, text)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local f = assert(io.open(path, "wb"))
  f:write(text)
  f:close()
end

--- A crate with the features ssr (default) and csr; with `canary`, a build.rs that writes that file.
local function crate(name, canary)
  local dir = H.tmpdir() .. "/" .. name
  write(
    dir .. "/Cargo.toml",
    ('[package]\nname = "%s"\nversion = "0.1.0"\nedition = "2021"\n'):format(name)
      .. '\n[features]\ndefault = ["ssr"]\nssr = []\ncsr = []\n'
  )
  if canary then
    write(dir .. "/build.rs", ('fn main() { std::fs::write(%q, "ran").unwrap(); }\n'):format(canary))
  end
  write(dir .. "/src/lib.rs", "pub fn f() -> u32 {\n    1\n}\n")
  return dir
end

local function ra_of(buf)
  return H.wait_lsp("rust-analyzer", buf)
end

local function cargo_of(client)
  return client.settings["rust-analyzer"].cargo
end

--- One spelling per directory (Windows: drive letter and slashes differ between nvim, cargo and the spec).
local function canon(dir)
  return vim.fs.normalize(rc.canon(dir))
end

local function folders(client)
  return vim.tbl_map(function(f)
    return canon(vim.uri_to_fname(f.uri))
  end, client.workspace_folders or {})
end

--- Every client, also one still initializing (vim.lsp.get_clients() hides those).
local function all_clients()
  return vim.lsp.get_clients({ _uninitialized = true })
end

describe("rust-analyzer with two workspaces", function()
  before_each(function()
    H.need_rust()
    wt._reset()
    vim.fn.delete(state_file)
    H.tmpdir() -- trusts the temp base (helpers), which this spec takes back: it says what is trusted
    trust.revoke(base)
    vim.g.xynovim_workspace_trust = nil
  end)
  after_each(function()
    for _, c in ipairs(all_clients()) do
      c:stop(true)
    end
    vim.wait(5000, function()
      return #all_clients() == 0
    end, 20)
    vim.cmd("silent! %bwipeout!")
    vim.fn.delete(state_file)
    wt._reset()
    trust.trust(base, { recursive = true })
  end)

  --- Open `dir`'s lib.rs; returns the buffer and its rust-analyzer client.
  local function open(dir)
    vim.cmd.cd(vim.fn.fnameescape(dir))
    local buf = H.open(dir .. "/src/lib.rs")
    return buf, ra_of(buf)
  end

  it("two workspaces with the same settings share one server", function()
    local a, b = crate("a"), crate("b")
    trust.trust(a)
    trust.trust(b)
    local _, first = open(a)
    local _, second = open(b)
    H.eq(first.id, second.id)
    H.has(folders(second), canon(b))
  end)

  it("an untrusted workspace never joins a trusted one's server: its build script does not run", function()
    local canary = H.tmpdir() .. "/canary"
    local a, b = crate("a"), crate("b", canary)
    trust.trust(a)
    H.not_ok(trust.is_trusted(b))
    local _, first = open(a)
    local bbuf, second = open(b)
    H.ok(first.id ~= second.id, "the untrusted workspace was added to the trusted server")
    H.not_ok(vim.tbl_contains(folders(first), canon(b)), "the trusted server got the untrusted folder")
    H.eq(false, second.settings["rust-analyzer"].procMacro.enable)
    H.eq(false, cargo_of(second).buildScripts.enable)
    H.eq(1, #H.clients(bbuf, "rust-analyzer"))
    vim.wait(20000, function()
      return vim.uv.fs_stat(canary) ~= nil
    end, 100)
    H.not_ok(vim.uv.fs_stat(canary), "build.rs of the untrusted workspace ran")
  end)

  it("a second workspace does not inherit the first one's :RustContext", function()
    local a, b = crate("a"), crate("b")
    trust.trust(a)
    trust.trust(b)
    rc.apply(a, { all = false, no_default = true, features = { "csr" } })
    local _, first = open(a)
    local _, second = open(b)
    H.eq({ "csr" }, cargo_of(first).features)
    H.ok(first.id ~= second.id, "the second workspace joined a server with another context")
    H.eq(true, cargo_of(second).allFeatures)
    H.ok(not cargo_of(second).noDefaultFeatures)
  end)

  it("a file of a workspace that has a server joins that server, not another one", function()
    local a, b = crate("a"), crate("b")
    write(b .. "/src/other.rs", "pub fn g() {}\n")
    trust.trust(a)
    trust.trust(b)
    rc.apply(a, { all = false, no_default = true, features = { "csr" } })
    local _, first = open(a)
    local _, second = open(b)
    local other = H.open(b .. "/src/other.rs")
    H.eq(second.id, ra_of(other).id)
    H.not_ok(vim.tbl_contains(folders(first), canon(b)))
  end)

  it("revoking the trust of one of two workspaces that share a server takes it off that server", function()
    local a, b = crate("a"), crate("b")
    trust.trust(a)
    trust.trust(b)
    local abuf, first = open(a)
    local bbuf, second = open(b)
    H.eq(first.id, second.id, "precondition: shared")
    trust.revoke(b)
    wt.refresh()
    H.wait_for(function()
      local ca, cb = H.clients(abuf, "rust-analyzer")[1], H.clients(bbuf, "rust-analyzer")[1]
      return ca and cb and ca.id ~= first.id and cb.id ~= first.id and ca.id ~= cb.id
    end, 30000, "one server per trust state")
    local ca, cb = H.clients(abuf, "rust-analyzer")[1], H.clients(bbuf, "rust-analyzer")[1]
    H.eq(false, cb.settings["rust-analyzer"].procMacro.enable)
    H.eq(false, cargo_of(cb).buildScripts.enable)
    H.ok(
      cargo_of(ca).buildScripts.enable ~= false,
      "the trusted workspace keeps its build scripts; trusted="
        .. tostring(trust.is_trusted(a))
        .. " changed since="
        .. vim.inspect(trust.drift and trust.drift(a))
    )
    H.not_ok(vim.tbl_contains(folders(ca), canon(b)))
  end)

  it(":RustContext keeps the server when its other workspaces have no open file", function()
    local a, b = crate("a"), crate("b")
    trust.trust(a)
    trust.trust(b)
    local abuf, first = open(a)
    local bbuf, second = open(b)
    H.eq(first.id, second.id, "precondition: shared")
    vim.api.nvim_buf_delete(bbuf, { force = true })
    rc.apply(a, { all = false, no_default = true, features = { "csr" } })
    H.eq(first.id, H.clients(abuf, "rust-analyzer")[1].id, "no restart needed")
    H.eq({ "csr" }, cargo_of(first).features)
    H.not_ok(vim.tbl_contains(folders(first), canon(b)), "the closed workspace is no longer in it")
    -- opened again it has the default settings, on a server of its own
    local _, again = open(b)
    H.ok(again.id ~= first.id)
    H.eq(true, cargo_of(again).allFeatures)
  end)

  it(":RustContext on one of two workspaces that share a server leaves the other's settings alone", function()
    local a, b = crate("a"), crate("b")
    trust.trust(a)
    trust.trust(b)
    local abuf, first = open(a)
    local bbuf, second = open(b)
    H.eq(first.id, second.id, "precondition: shared")
    rc.apply(b, { all = false, no_default = true, features = { "csr" } })
    -- the two part ways: a server with b's features for b, the old settings for a
    H.wait_for(function()
      local ca, cb = H.clients(abuf, "rust-analyzer")[1], H.clients(bbuf, "rust-analyzer")[1]
      return ca and cb and ca.id ~= cb.id and cargo_of(cb).features[1] == "csr" and cargo_of(ca).allFeatures == true
    end, 30000, "one server per context")
    H.eq(first.id, H.clients(abuf, "rust-analyzer")[1].id, "the other workspace's server was not restarted")
    H.not_ok(vim.tbl_contains(folders(first), canon(b)))
    H.eq(1, #H.clients(abuf, "rust-analyzer"))
    H.eq(1, #H.clients(bbuf, "rust-analyzer"))
  end)
end)
