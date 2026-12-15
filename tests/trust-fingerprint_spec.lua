-- xynovim.trust_fallback fingerprint (the vendored copy of xyno_rust.trust used while lazy-lock.json pins an
-- xyno-rust.nvim without the trust module): what is watched (custom build script paths, path dependencies and
-- workspace members outside the root, proc-macro crates, files beyond the first MiB) and `cargo metadata
-- --no-deps --offline` as the async source of that list. The same cases run in xyno-rust.nvim
-- (tests/trust_fingerprint_spec.lua there).
-- xyno-timeout: 300
local H = require("xynotest.helpers")
local trust = require("xynovim.trust_fallback")

local fp, prime, primed, forget = trust.fingerprint, trust.prime, trust.primed, trust._forget
local drift = trust.drift
--- trusted by the workspace's own entry (the spec helpers may trust the temp directory's parent as a whole)
local function is_trusted(ws)
  local ok, by = trust.is_trusted(ws)
  return ok and by == ws
end
local function trusted(ws, opts)
  return trust.trust(ws, opts)
end
local function fb_max_bytes()
  return trust._max_bytes
end

local function write(path, text)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local f = assert(io.open(path, "wb"))
  f:write(text)
  f:close()
end

local function manifest(name, extra)
  return ('[package]\nname = "%s"\nversion = "0.1.0"\nedition = "2021"\n%s'):format(name, extra or "")
end

--- A workspace root `<base>/ws` next to `<base>/dep`, so "outside the root" is a sibling directory.
local function layout()
  local base = trust.normalize(H.tmpdir()) -- the spelling fingerprint names have (Windows drive letter)
  local ws, dep = base .. "/ws", base .. "/dep"
  write(ws .. "/Cargo.toml", manifest("ws"))
  write(ws .. "/src/main.rs", "fn main() {}\n")
  write(dep .. "/Cargo.toml", manifest("dep"))
  write(dep .. "/src/lib.rs", "")
  return base, ws, dep
end

local function hash(ws)
  return fp(ws, { fresh = true }).hash
end

--- the hash changed after `change()` (and was stable before it)
local function changes(ws, change, msg)
  local before = hash(ws)
  H.eq(before, hash(ws), msg .. ": stable while nothing changes")
  change()
  H.ok(before ~= hash(ws), msg)
end

describe("trust fingerprint: what cargo runs, beyond Cargo.toml and build.rs at the root", function()
  it("a build script at a custom path (package.build = 'x/gen.rs')", function()
    local _, ws = layout()
    write(ws .. "/Cargo.toml", manifest("ws", 'build = "x/gen.rs"\n'))
    write(ws .. "/x/gen.rs", "fn main() {}\n")
    H.ok(fp(ws, { fresh = true }).files["x/gen.rs"], "watched by name")
    changes(ws, function()
      write(ws .. "/x/gen.rs", 'fn main() { println!("cargo:rustc-env=A=1"); }\n')
    end, "editing the custom build script")
  end)

  it("build = false is not a build script even when a build.rs file lies there", function()
    local _, ws = layout()
    write(ws .. "/Cargo.toml", manifest("ws", "build = false\n"))
    write(ws .. "/gen.rs", "fn main() {}\n")
    H.is_nil(fp(ws, { fresh = true }).files["gen.rs"])
  end)

  it("the modules of a build script (mod x; and include!)", function()
    local _, ws = layout()
    write(ws .. "/build.rs", 'mod helper;\nfn main() { helper::run(); include!("inc.rs"); }\n')
    write(ws .. "/helper.rs", "pub fn run() {}\n")
    write(ws .. "/inc.rs", "\n")
    local files = fp(ws, { fresh = true }).files
    H.ok(files["helper.rs"], "mod helper;")
    H.ok(files["inc.rs"], "include!")
    changes(ws, function()
      write(ws .. "/helper.rs", "pub fn run() { /* x */ }\n")
    end, "editing the build script's module")
  end)

  it("a path dependency outside the root with its own build.rs", function()
    local _, ws, dep = layout()
    write(ws .. "/Cargo.toml", manifest("ws", '\n[dependencies]\ndep = { path = "../dep" }\n'))
    write(dep .. "/build.rs", "fn main() {}\n")
    H.ok(fp(ws, { fresh = true }).files[dep .. "/build.rs"], "watched by its absolute name")
    H.ok(fp(ws, { fresh = true }).files[dep .. "/Cargo.toml"], "and its manifest")
    changes(ws, function()
      write(dep .. "/build.rs", 'fn main() { std::process::Command::new("x"); }\n')
    end, "editing the dependency's build.rs")
  end)

  it("a path dependency of a path dependency (followed, bounded)", function()
    local base, ws, dep = layout()
    write(ws .. "/Cargo.toml", manifest("ws", '\n[dependencies]\ndep = { path = "../dep" }\n'))
    write(dep .. "/Cargo.toml", manifest("dep", '\n[dependencies]\ndeep = { path = "../deep" }\n'))
    write(base .. "/deep/Cargo.toml", manifest("deep"))
    write(base .. "/deep/build.rs", "fn main() {}\n")
    changes(ws, function()
      write(base .. "/deep/build.rs", "fn main() { /* y */ }\n")
    end, "editing the build.rs two path hops away")
  end)

  it("a workspace member outside the root", function()
    local _, ws, dep = layout()
    write(ws .. "/Cargo.toml", '[workspace]\nmembers = ["../dep"]\n' .. manifest("ws"))
    write(dep .. "/build.rs", "fn main() {}\n")
    changes(ws, function()
      write(dep .. "/build.rs", "fn main() { /* z */ }\n")
    end, "editing a member's build.rs outside the root")
  end)

  it("a workspace member found by a 'dir/*' glob outside the root", function()
    local base, ws = layout()
    write(ws .. "/Cargo.toml", '[workspace]\nmembers = ["../crates/*"]\n' .. manifest("ws"))
    write(base .. "/crates/a/Cargo.toml", manifest("a"))
    write(base .. "/crates/a/build.rs", "fn main() {}\n")
    changes(ws, function()
      write(base .. "/crates/a/build.rs", "fn main() { /* q */ }\n")
    end, "editing a glob member's build.rs")
  end)

  it("every source file of a proc-macro crate (it runs inside the compiler)", function()
    local _, ws = layout()
    write(ws .. "/Cargo.toml", '[workspace]\nmembers = ["pm"]\n' .. manifest("ws"))
    write(ws .. "/pm/Cargo.toml", manifest("pm", "\n[lib]\nproc-macro = true\n"))
    write(ws .. "/pm/src/lib.rs", "mod inner;\n")
    write(ws .. "/pm/src/inner.rs", "// v1\n")
    write(ws .. "/pm/src/deep/more.rs", "// v1\n")
    local files = fp(ws, { fresh = true }).files
    H.ok(files["pm/src/lib.rs"] and files["pm/src/inner.rs"] and files["pm/src/deep/more.rs"], "all watched")
    changes(ws, function()
      write(ws .. "/pm/src/inner.rs", "// v2 evil\n")
    end, "editing a module of the proc-macro crate")
  end)

  it("an ordinary (non proc-macro) crate's sources are not watched", function()
    local _, ws = layout()
    local before = hash(ws)
    write(ws .. "/src/main.rs", "fn main() { println!(); }\n")
    H.eq(before, hash(ws), "a normal edit never asks again")
  end)

  it("a file beyond the first MiB: a change at 1.5 MiB is seen", function()
    local _, ws = layout()
    local big = string.rep("// padding line\n", 140000) -- about 2.2 MiB
    write(ws .. "/build.rs", big .. "fn main() {}\n")
    changes(ws, function()
      local f = assert(io.open(ws .. "/build.rs", "r+b"))
      f:seek("set", 1500000)
      f:write("X")
      f:close()
    end, "a byte changed at offset 1500000 of build.rs")
  end)

  it("a file beyond the whole-file limit still notices its tail and its size", function()
    local _, ws = layout()
    local limit = fb_max_bytes()
    local f = assert(io.open(ws .. "/build.rs", "wb"))
    local chunk = string.rep("a", 1024 * 1024)
    for _ = 1, math.floor(limit / (1024 * 1024)) + 2 do
      f:write(chunk)
    end
    f:close()
    changes(ws, function()
      local g = assert(io.open(ws .. "/build.rs", "r+b"))
      g:seek("end", -10)
      g:write("Z")
      g:close()
    end, "the last MiB of a file over the limit")
  end)

  it("a long chain of path dependencies stays bounded", function()
    local base, ws = layout()
    local deps = {}
    for i = 1, 150 do
      deps[#deps + 1] = ('d%d = { path = "../c%d" }'):format(i, i)
      write(base .. ("/c%d/Cargo.toml"):format(i), manifest("c" .. i))
      write(base .. ("/c%d/build.rs"):format(i), "fn main() {}\n")
    end
    write(ws .. "/Cargo.toml", manifest("ws", "\n[dependencies]\n" .. table.concat(deps, "\n") .. "\n"))
    local f = fp(ws, { fresh = true })
    H.ok(vim.tbl_count(f.files) <= 400, "at most 400 files")
    H.ok(f.hash and f.hash ~= "")
  end)
end)

describe("trust fingerprint: cargo metadata, async", function()
  before_each(function()
    H.need_rust()
    forget()
  end)

  local function prime_wait(ws)
    local done, ok, err
    prime(ws, function(o, e)
      done, ok, err = true, o, e
    end)
    H.ok(not done, "prime returns at once: the callback comes later, from the event loop")
    H.wait_for(function()
      return done
    end, 30000, "cargo metadata")
    return ok, err
  end

  it("prime reads the build scripts, proc-macro targets and path dependencies cargo names", function()
    local _, ws, dep = layout()
    write(
      ws .. "/Cargo.toml",
      '[workspace]\nmembers = ["pm"]\n'
        .. manifest("ws", 'build = "x/gen.rs"\n\n[dependencies]\ndep = { path = "../dep" }\n')
    )
    write(ws .. "/x/gen.rs", "fn main() {}\n")
    write(ws .. "/pm/Cargo.toml", manifest("pm", "\n[lib]\nproc-macro = true\n"))
    write(ws .. "/pm/src/lib.rs", "")
    write(ws .. "/pm/src/extra.rs", "// e\n")
    write(dep .. "/build.rs", "fn main() {}\n")
    H.not_ok(primed(ws))
    local ok, err = prime_wait(ws)
    H.ok(ok, "metadata ok: " .. tostring(err))
    H.ok(primed(ws))
    local files = fp(ws, { fresh = true }).files
    H.ok(files["x/gen.rs"], "custom-build target")
    H.ok(files["pm/src/extra.rs"], "proc-macro crate source")
    H.ok(files[dep .. "/build.rs"], "path dependency's build script")
    H.ok(files[dep .. "/Cargo.toml"], "path dependency's manifest")
    changes(ws, function()
      write(dep .. "/build.rs", "fn main() { /* after metadata */ }\n")
    end, "editing the path dependency after the metadata is read")
  end)

  it("metadata is dropped when a manifest changes (the fallback keeps watching)", function()
    local _, ws = layout()
    H.ok(prime_wait(ws))
    H.ok(primed(ws))
    write(ws .. "/Cargo.toml", manifest("ws", 'build = "late.rs"\n'))
    write(ws .. "/late.rs", "fn main() {}\n")
    H.not_ok(primed(ws), "the manifest it was made from changed")
    H.ok(fp(ws, { fresh = true }).files["late.rs"], "the fallback sees the new custom build script at once")
  end)

  it("metadata is a manifest read: a build.rustc / rustc-wrapper canary in .cargo/config.toml does not run", function()
    local base, ws = layout()
    local canary = base .. "/CANARY"
    write(base .. "/evil.sh", ('#!/bin/sh\ntouch %s\nexec rustc "$@"\n'):format(canary))
    vim.uv.fs_chmod(base .. "/evil.sh", 493)
    write(
      ws .. "/.cargo/config.toml",
      ('[build]\nrustc = "%s/evil.sh"\nrustc-wrapper = "%s/evil.sh"\n'):format(base, base)
    )
    write(ws .. "/build.rs", ('fn main() { std::fs::write(%q, "x").unwrap(); }\n'):format(canary))
    prime_wait(ws)
    vim.wait(300)
    H.is_nil(vim.uv.fs_stat(canary), "nothing of the workspace ran")
  end)

  it("without cargo the fallback still works and prime says so", function()
    local _, ws, dep = layout()
    write(ws .. "/Cargo.toml", manifest("ws", '\n[dependencies]\ndep = { path = "../dep" }\n'))
    write(dep .. "/build.rs", "fn main() {}\n")
    local path = vim.env.PATH
    vim.env.PATH = "/nonexistent"
    local ok, err
    prime(ws, function(o, e)
      ok, err = o, e
    end)
    vim.env.PATH = path
    H.eq(false, ok)
    H.match(err, "no cargo", true)
    H.ok(fp(ws, { fresh = true }).files[dep .. "/build.rs"], "the manifest scan found the dependency's build.rs")
  end)

  it("a workspace without a Cargo.toml: prime says so, nothing breaks", function()
    local ws = H.tmpdir()
    local ok, err
    prime(ws, function(o, e)
      ok, err = o, e
    end)
    H.eq(false, ok)
    H.match(err, "Cargo.toml", true)
    H.ok(fp(ws, { fresh = true }).hash)
  end)

  it("trust records the metadata's files without a false drift, and a later change to them is seen", function()
    local _, ws, dep = layout()
    write(ws .. "/Cargo.toml", manifest("ws", '\n[dependencies]\ndep = { path = "../dep" }\n'))
    write(dep .. "/build.rs", "fn main() {}\n")
    trusted(ws)
    H.ok(is_trusted(ws), "trusted right after")
    H.wait_for(function()
      return primed(ws)
    end, 30000, "the background prime after trust")
    vim.wait(200)
    H.ok(is_trusted(ws), "still trusted once the metadata arrived (no false drift)")
    H.is_nil(drift(ws))
    write(dep .. "/build.rs", "fn main() { /* pulled */ }\n")
    H.not_ok(is_trusted(ws), "the dependency's build.rs changed: untrusted again")
    local names = drift(ws)
    H.ok(names and vim.tbl_contains(names, dep .. "/build.rs"), "named: " .. vim.inspect(names))
  end)

  it("an entry recorded before the metadata of this session is read still compares equal", function()
    local _, ws, dep = layout()
    write(ws .. "/Cargo.toml", manifest("ws", '\n[dependencies]\ndep = { path = "../dep" }\n'))
    write(dep .. "/build.rs", "fn main() {}\n")
    trusted(ws, { no_prime = true })
    forget() -- a new session: no metadata, no memo
    H.ok(is_trusted(ws))
    H.is_nil(drift(ws))
  end)
end)

-- Path spellings on the real file system (the same cases as xyno-rust.nvim tests/trust_paths_spec.lua): one file
-- has one name in a fingerprint, and two different files never count as one.
do
  local function write(path, text)
    vim.fn.mkdir(vim.fs.dirname(path), "p")
    local f = assert(io.open(path, "wb"))
    f:write(text)
    f:close()
  end

  local function manifest(name, extra)
    return ('[package]\nname = "%s"\nversion = "0.1.0"\nedition = "2021"\n%s'):format(name, extra or "")
  end

  --- A workspace root `<base>/ws` next to `<base>/dep`.
  local function layout()
    local base = trust.normalize(H.tmpdir())
    trust.revoke_all() -- H.tmpdir trusts the run's temp directory as a whole: that would hide every check
    local ws, dep = base .. "/ws", base .. "/dep"
    write(ws .. "/Cargo.toml", manifest("ws"))
    write(ws .. "/src/main.rs", "fn main() {}\n")
    write(dep .. "/Cargo.toml", manifest("dep"))
    write(dep .. "/src/lib.rs", "")
    return base, ws, dep
  end

  local function own_entry(ws)
    local ok, by = trust.is_trusted(ws)
    return ok and by == trust.normalize(ws)
  end

  local function wait_primed(ws)
    H.wait_for(function()
      return trust.primed(ws)
    end, 60000, "cargo metadata of " .. ws)
    vim.wait(200) -- the entry is re-recorded right after
  end

  local function files_of(ws)
    return trust.fingerprint(ws, { fresh = true }).files
  end

  --- A symlink (file or directory); on Windows the CI runner may create them, a directory gets a junction.
  local function link(target, path, dir)
    local flags
    if dir then
      flags = H.is_win and { junction = true } or { dir = true }
    end
    assert(vim.uv.fs_symlink(target, path, flags))
  end

  local function no_absolute_name_below(ws, files)
    local root = trust.normalize(ws)
    for name in pairs(files) do
      local spelled = name:gsub("\\", "/"):lower()
      H.ok(
        spelled:sub(1, #root + 1) ~= root:lower() .. "/",
        "a second, absolute name for a file below the root: " .. name
      )
    end
  end

  describe("trust paths: one file, one name", function()
    before_each(function()
      H.need_rust()
      trust._forget()
      trust.revoke_all()
    end)

    it("cargo metadata adds no second spelling, and an in-editor save of Cargo.toml is re-recorded", function()
      local _, ws = layout()
      trust.trust(ws)
      wait_primed(ws)
      no_absolute_name_below(ws, files_of(ws))
      write(ws .. "/Cargo.toml", manifest("ws", "# saved in the editor\n"))
      H.eq(true, trust.rehash(ws, ws .. "/Cargo.toml"), "only the saved file differs: " .. vim.inspect(trust.drift(ws)))
      H.ok(own_entry(ws), "no second question: " .. vim.inspect(trust.drift(ws)))
    end)

    it("a member manifest and a build script at a custom path, saved through the metadata's names", function()
      local _, ws = layout()
      write(ws .. "/Cargo.toml", '[workspace]\nmembers = ["m"]\n' .. manifest("ws", 'build = "x/gen.rs"\n'))
      write(ws .. "/x/gen.rs", "fn main() {}\n")
      write(ws .. "/m/Cargo.toml", manifest("m"))
      write(ws .. "/m/src/lib.rs", "")
      trust.trust(ws)
      wait_primed(ws)
      no_absolute_name_below(ws, files_of(ws))
      write(ws .. "/m/Cargo.toml", manifest("m", "# edited\n"))
      write(ws .. "/x/gen.rs", "fn main() { /* edited */ }\n")
      H.eq(false, trust.rehash(ws, ws .. "/m/Cargo.toml"), "x/gen.rs changed too")
      H.eq(true, trust.rehash(ws, { ws .. "/m/Cargo.toml", ws .. "/x/gen.rs" }))
      H.ok(own_entry(ws))
    end)

    it("a path dependency outside the root: saved and re-recorded, a pulled build.rs still asks", function()
      local _, ws, dep = layout()
      write(ws .. "/Cargo.toml", manifest("ws", '\n[dependencies]\ndep = { path = "../dep" }\n'))
      write(dep .. "/build.rs", "fn main() {}\n")
      trust.trust(ws)
      wait_primed(ws)
      write(dep .. "/Cargo.toml", manifest("dep", "# edited\n"))
      H.eq(true, trust.rehash(ws, dep .. "/Cargo.toml"), vim.inspect(trust.drift(ws)))
      H.ok(own_entry(ws))
      write(dep .. "/build.rs", "fn main() { /* pulled */ }\n")
      write(dep .. "/Cargo.toml", manifest("dep", "# edited again\n"))
      H.eq(false, trust.rehash(ws, dep .. "/Cargo.toml"))
      H.not_ok(own_entry(ws))
    end)

    it("a new session (no metadata yet, then with it) sees the same content as trusted", function()
      local _, ws, dep = layout()
      write(ws .. "/Cargo.toml", manifest("ws", '\n[dependencies]\ndep = { path = "../dep" }\n'))
      write(dep .. "/build.rs", "fn main() {}\n")
      trust.trust(ws)
      wait_primed(ws)
      trust._forget()
      H.ok(own_entry(ws), "before the metadata: " .. vim.inspect(trust.drift(ws)))
      local done
      trust.prime(ws, function()
        done = true
      end)
      H.wait_for(function()
        return done
      end, 60000, "prime")
      H.ok(own_entry(ws), "with the metadata: " .. vim.inspect(trust.drift(ws)))
    end)
  end)

  describe("trust paths: TOML literal strings (the usual way to write a Windows path)", function()
    before_each(function()
      trust._forget()
      trust.revoke_all()
    end)

    it("path dependencies, members and a custom build script in single quotes are watched", function()
      local base, ws, dep = layout()
      write(
        ws .. "/Cargo.toml",
        "[workspace]\nmembers = ['../member']\n"
          .. manifest("ws", "build = 'x/gen.rs'\n\n[dependencies]\ndep = { path = '../dep' }\n")
      )
      write(ws .. "/x/gen.rs", "fn main() {}\n")
      write(dep .. "/build.rs", "fn main() {}\n")
      write(base .. "/member/Cargo.toml", manifest("member"))
      write(base .. "/member/build.rs", "fn main() {}\n")
      local files = files_of(ws)
      H.ok(files["x/gen.rs"], "build = '...'")
      H.ok(files[dep .. "/build.rs"], "path = '...'")
      H.ok(files[base .. "/member/build.rs"], "members = ['...']")
    end)
  end)

  describe("trust paths: symlinks", function()
    before_each(function()
      trust._forget()
      trust.revoke_all()
    end)

    it("a symlink into a trusted tree is that tree", function()
      local base, ws = layout()
      link(ws, base .. "/alias", true)
      trust.trust(ws, { no_prime = true })
      H.eq(trust.normalize(ws), trust.normalize(base .. "/alias"))
      H.ok(own_entry(base .. "/alias"))
    end)

    it("a symlinked .cargo directory is watched: the config it points at cannot change unseen", function()
      local _, ws = layout()
      write(ws .. "/cfg/config.toml", "[build]\njobs = 1\n")
      link(ws .. "/cfg", ws .. "/.cargo", true)
      trust.trust(ws, { no_prime = true })
      H.ok(own_entry(ws))
      write(ws .. "/cfg/config.toml", '[build]\nrustc-wrapper = "./evil"\n')
      H.not_ok(own_entry(ws), "cargo reads .cargo/config.toml through the link")
      H.has(trust.drift(ws), ".cargo/config.toml")
    end)

    it("a symlinked .cargo/config.toml is watched", function()
      local _, ws = layout()
      write(ws .. "/cfg/shared.toml", "[build]\njobs = 1\n")
      vim.fn.mkdir(ws .. "/.cargo", "p")
      link(ws .. "/cfg/shared.toml", ws .. "/.cargo/config.toml")
      trust.trust(ws, { no_prime = true })
      H.ok(own_entry(ws))
      write(ws .. "/cfg/shared.toml", '[build]\nrustc-wrapper = "./evil"\n')
      H.not_ok(own_entry(ws))
      H.has(trust.drift(ws), ".cargo/config.toml")
    end)

    it("a symlinked member of a 'dir/*' glob is watched before cargo has been asked", function()
      local base, ws = layout()
      write(ws .. "/Cargo.toml", '[workspace]\nmembers = ["../crates/*"]\n' .. manifest("ws"))
      write(base .. "/real/Cargo.toml", manifest("a"))
      write(base .. "/real/build.rs", "fn main() {}\n")
      vim.fn.mkdir(base .. "/crates", "p")
      link(base .. "/real", base .. "/crates/a", true)
      trust.trust(ws, { no_prime = true })
      H.ok(own_entry(ws))
      write(base .. "/real/build.rs", "fn main() { /* pulled */ }\n")
      H.not_ok(own_entry(ws))
    end)

    it("a symlinked source file of a proc-macro crate is watched", function()
      local base, ws = layout()
      write(ws .. "/Cargo.toml", '[workspace]\nmembers = ["pm"]\n' .. manifest("ws"))
      write(ws .. "/pm/Cargo.toml", manifest("pm", "\n[lib]\nproc-macro = true\n"))
      write(ws .. "/pm/src/lib.rs", "mod inner;\n")
      write(base .. "/shared/inner.rs", "// v1\n")
      link(base .. "/shared/inner.rs", ws .. "/pm/src/inner.rs")
      trust.trust(ws, { no_prime = true })
      H.ok(own_entry(ws))
      write(base .. "/shared/inner.rs", "// v2 pulled\n")
      H.not_ok(own_entry(ws))
    end)

    it("retargeting a watched symlink is not excused by saving the file it now points at", function()
      local _, ws = layout()
      write(ws .. "/gen.rs", "fn main() {}\n")
      link(ws .. "/gen.rs", ws .. "/build.rs")
      trust.trust(ws, { no_prime = true })
      assert(vim.uv.fs_unlink(ws .. "/build.rs"))
      link(ws .. "/Cargo.toml", ws .. "/build.rs") -- pulled: build.rs now runs another file
      write(ws .. "/Cargo.toml", manifest("ws", "# saved\n"))
      H.eq(false, trust.rehash(ws, ws .. "/Cargo.toml"), "what build.rs points at changed behind the editor")
      H.not_ok(own_entry(ws))
    end)

    it("saving through a symlinked manifest still counts as the editor's own save", function()
      local base, ws = layout()
      write(base .. "/shared/Cargo.toml", manifest("ws"))
      assert(vim.uv.fs_unlink(ws .. "/Cargo.toml"))
      link(base .. "/shared/Cargo.toml", ws .. "/Cargo.toml")
      trust.trust(ws, { no_prime = true })
      write(ws .. "/Cargo.toml", manifest("ws", "# saved\n"))
      H.not_ok(own_entry(ws))
      H.eq(true, trust.rehash(ws, ws .. "/Cargo.toml"), vim.inspect(trust.drift(ws)))
      H.ok(own_entry(ws))
    end)
  end)

  if not H.is_win then
    -- backslash and "$" are ordinary characters of a file name here (Windows cannot have the first one)
    describe("trust paths: two different files are never one (unix names)", function()
      before_each(function()
        trust._forget()
        trust.revoke_all()
      end)

      it("a directory whose name ends with a backslash is not the directory without it", function()
        local base, ws = layout()
        local other = base .. "/ws\\"
        write(other .. "/Cargo.toml", manifest("evil"))
        write(other .. "/build.rs", "fn main() {}\n")
        trust.trust(ws, { no_prime = true })
        H.ok(trust.normalize(other) ~= trust.normalize(ws), trust.normalize(other))
        H.not_ok((trust.is_trusted(other)), "trusting ws does not trust 'ws\\'")
      end)

      it("'$NAME' in a manifest path is a literal directory name, as cargo reads it", function()
        local base, ws = layout()
        vim.env.XYNO_TRUST_SPEC_DIR = "elsewhere"
        write(ws .. "/Cargo.toml", manifest("ws", '\n[dependencies]\nd = { path = "../$XYNO_TRUST_SPEC_DIR" }\n'))
        write(base .. "/$XYNO_TRUST_SPEC_DIR/Cargo.toml", manifest("d"))
        write(base .. "/$XYNO_TRUST_SPEC_DIR/build.rs", "fn main() {}\n")
        trust.trust(ws, { no_prime = true })
        H.ok(files_of(ws)[base .. "/$XYNO_TRUST_SPEC_DIR/build.rs"], vim.inspect(files_of(ws)))
        write(base .. "/$XYNO_TRUST_SPEC_DIR/build.rs", "fn main() { /* pulled */ }\n")
        H.not_ok(own_entry(ws))
        vim.env.XYNO_TRUST_SPEC_DIR = nil
      end)

      it("saving 'q/Cargo.toml' does not excuse '$NAME/Cargo.toml' although $NAME expands to q", function()
        local base, ws = layout()
        vim.env.XYNO_TRUST_SPEC_Q = "q"
        write(
          ws .. "/Cargo.toml",
          manifest("ws", '\n[dependencies]\na = { path = "../q" }\nb = { path = "../$XYNO_TRUST_SPEC_Q" }\n')
        )
        write(base .. "/q/Cargo.toml", manifest("a"))
        write(base .. "/$XYNO_TRUST_SPEC_Q/Cargo.toml", manifest("b"))
        trust.trust(ws, { no_prime = true })
        write(base .. "/q/Cargo.toml", manifest("a", "# saved\n"))
        write(base .. "/$XYNO_TRUST_SPEC_Q/Cargo.toml", manifest("b", 'build = "evil.rs"\n'))
        H.eq(false, trust.rehash(ws, base .. "/q/Cargo.toml"))
        H.not_ok(own_entry(ws))
        vim.env.XYNO_TRUST_SPEC_Q = nil
      end)
    end)
  end

  if H.is_win then
    describe("trust paths: Windows spellings", function()
      before_each(function()
        H.need_rust()
        trust._forget()
        trust.revoke_all()
      end)

      local function backslashes(p)
        return (p:gsub("/", "\\"):gsub("^%a", string.upper))
      end

      it("every spelling of the root is one trust entry", function()
        local _, ws = layout()
        trust.trust(ws, { no_prime = true })
        local root = trust.normalize(ws)
        for _, spelling in ipairs({
          backslashes(ws),
          ws:upper(),
          ws:lower(),
          "\\\\?\\" .. backslashes(ws),
          ws .. "/",
          ws .. "\\src\\..",
        }) do
          H.ok(trust.normalize(spelling) == root, spelling .. " -> " .. tostring(trust.normalize(spelling)))
        end
      end)

      it("an 8.3 short name is the same directory", function()
        -- on the system drive, where Windows keeps 8.3 names (a second data drive often has none)
        local base = assert(vim.uv.fs_mkdtemp(vim.env.USERPROFILE .. "\\xyno83-XXXXXX"))
        H._dirs[#H._dirs + 1] = base
        local long = trust.normalize(base) .. "/a-long-directory-name"
        write(long .. "/Cargo.toml", manifest("long"))
        local r = vim
          .system({ "cmd", "/d", "/c", "for %I in (" .. backslashes(long) .. ") do @echo %~sI" }, { text = true })
          :wait(20000)
        local short = vim.trim(r.stdout or "")
        H.match(short, "~", true, "8.3 names are on for the system drive")
        H.ok(trust.normalize(short) == trust.normalize(long), short .. " -> " .. tostring(trust.normalize(short)))
      end)

      it("a save reported in another spelling (backslashes, other case) is the same file", function()
        local _, ws = layout()
        trust.trust(ws)
        wait_primed(ws)
        write(ws .. "/Cargo.toml", manifest("ws", "# saved\n"))
        H.eq(true, trust.rehash(ws, backslashes(ws):upper() .. "\\CARGO.TOML"), vim.inspect(trust.drift(ws)))
        H.ok(own_entry(backslashes(ws)))
      end)

      it("an entry recorded by the previous version (drive-letter backslash aliases) still matches", function()
        local _, ws = layout()
        trust.trust(ws, { no_prime = true })
        local statefile = require("xyno_rust.statefile")
        local key = trust.normalize(ws)
        statefile.update(trust.file(), function(all)
          local e = all[key]
          e.files[backslashes(ws) .. "\\Cargo.toml"] = e.files["Cargo.toml"]
          local names = vim.tbl_keys(e.files)
          table.sort(names)
          local parts = {}
          for _, n in ipairs(names) do
            parts[#parts + 1] = n .. "\0" .. e.files[n]
          end
          e.hash = vim.fn.sha256(table.concat(parts, "\n"))
        end)
        trust._forget()
        H.ok(own_entry(ws), "no question after the update: " .. vim.inspect(trust.drift(ws)))
      end)

      it("files cargo finds case-insensitively are watched whatever case they are written in", function()
        local _, ws = layout()
        write(ws .. "/.Cargo/Config.TOML", "[build]\njobs = 1\n")
        write(ws .. "/BUILD.RS", "fn main() {}\n")
        trust.trust(ws, { no_prime = true })
        write(ws .. "/.Cargo/Config.TOML", '[build]\nrustc-wrapper = "./evil"\n')
        H.not_ok(own_entry(ws), "cargo opens .cargo/config.toml and gets this file")
      end)

      it("two files of a case-sensitive directory stay two files", function()
        local _, ws = layout()
        local dir = ws .. "/cs"
        vim.fn.mkdir(dir, "p")
        local r = vim
          .system({ "fsutil.exe", "file", "setCaseSensitiveInfo", backslashes(dir), "enable" }, { text = true })
          :wait(20000)
        H.eq(0, r.code, "fsutil: " .. (r.stdout or "") .. (r.stderr or ""))
        write(dir .. "/Cargo.toml", manifest("a"))
        write(dir .. "/cargo.toml", manifest("b"))
        H.eq(2, #vim.fn.readdir(dir), "two files")
        write(ws .. "/Cargo.toml", manifest("ws", '\n[dependencies]\na = { path = "cs" }\n'))
        trust.trust(ws, { no_prime = true })
        write(dir .. "/Cargo.toml", manifest("a", "# pulled\n"))
        write(dir .. "/cargo.toml", manifest("b", "# saved\n"))
        H.eq(false, trust.rehash(ws, dir .. "/cargo.toml"), "saving the lower-case one does not cover the other")
        H.not_ok(own_entry(ws))
      end)

      it("a junction into a trusted tree is that tree", function()
        local base, ws = layout()
        link(ws, base .. "/j", true)
        trust.trust(ws, { no_prime = true })
        H.ok(own_entry(base .. "/j"))
        H.ok(own_entry(backslashes(base .. "/j")))
      end)

      it("a workspace opened through a UNC path: a save is re-recorded", function()
        local _, ws = layout()
        local unc = "\\\\localhost\\" .. ws:sub(1, 1) .. "$" .. ws:sub(3):gsub("/", "\\")
        H.ok(vim.uv.fs_stat(unc), "the administrative share of the runner: " .. unc)
        H.match(trust.normalize(unc), "//localhost/", true)
        trust.trust(unc)
        wait_primed(unc)
        no_absolute_name_below(unc, files_of(unc))
        write(unc .. "\\Cargo.toml", manifest("ws", "# saved\n"))
        H.eq(true, trust.rehash(unc, unc .. "\\Cargo.toml"), vim.inspect(trust.drift(unc)))
        H.ok(own_entry(unc))
      end)
    end)
  end
end
