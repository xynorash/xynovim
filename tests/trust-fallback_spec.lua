-- xyno-timeout: 120
-- The pinned xyno-rust.nvim (lazy-lock.json) has no trust module: config/workspace_trust.lua then uses the
-- vendored lua/xynovim/trust_fallback.lua (same API, same file). Runs in BOTH modes (default and dev plugins):
-- the plugin's module is hidden for the cases that need "the pin has no trust module". Also the "run this once"
-- answer, which has to end when the content it was given for changes.
local H = require("xynotest.helpers")
local wt = require("config.workspace_trust")

local undo = {}
local function on_undo(fn)
  undo[#undo + 1] = fn
end

--- Make `require("xyno_rust.trust")` fail like the pinned plugin's missing module, and start the gate afresh.
local function hide_plugin_trust()
  local saved = package.loaded["xyno_rust.trust"]
  package.loaded["xyno_rust.trust"] = nil
  local preload = package.preload["xyno_rust.trust"]
  package.preload["xyno_rust.trust"] = function()
    error("module 'xyno_rust.trust' not found")
  end
  on_undo(function()
    package.loaded["xyno_rust.trust"], package.preload["xyno_rust.trust"] = saved, preload
    wt._reset()
  end)
  wt._reset()
end

local function write(path, text)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local f = assert(io.open(path, "wb"))
  f:write(text)
  f:close()
end

describe("vendored trust fallback", function()
  before_each(function()
    vim.g.xynovim_workspace_trust = nil
    hide_plugin_trust()
  end)
  after_each(function()
    for i = #undo, 1, -1 do
      pcall(undo[i])
    end
    undo = {}
    pcall(vim.api.nvim_del_user_command, "RustTrustFallbackProbe")
    vim.g.xynovim_workspace_trust = nil
  end)

  it("without xyno_rust.trust the gate has a store (not fail-closed for ever) and it is the fallback", function()
    H.ok(wt.store(), "a store")
    H.ok(wt.using_fallback())
    H.ok(wt.enabled())
    local fb = require("xynovim.trust_fallback")
    for _, fn in ipairs({
      "is_trusted",
      "trust",
      "revoke",
      "revoke_all",
      "list",
      "drift",
      "rehash",
      "fingerprint",
      "ra_overrides",
      "ask",
      "require",
      "normalize",
      "file",
      "command",
    }) do
      H.eq("function", type(fb[fn]), fn)
    end
    H.eq(vim.fn.stdpath("state") .. "/xyno-rust-trust.json", fb.file())
  end)

  it("a Cargo workspace can be trusted: full settings, run commands go through, :RustTrust exists", function()
    local ws = H.fixture("basic")
    local fb = wt.store()
    fb.revoke_all()
    H.eq(false, wt.allowed(ws))
    local ra = wt.settings_for(ws, { ["rust-analyzer"] = {} })["rust-analyzer"]
    H.eq(false, ra.procMacro.enable, "restricted until trusted")
    fb.trust(ws)
    wt._reset()
    wt.store() -- (decided again after the reset)
    H.ok(wt.allowed(ws), "trusted")
    H.is_nil(wt.settings_for(ws, { ["rust-analyzer"] = {} })["rust-analyzer"].procMacro)
    local ran
    wt.require(ws, "cargo test", function(ok)
      ran = ok
    end)
    H.eq(true, ran, "no 'update the pin' refusal")
    H.eq(2, vim.fn.exists(":RustTrust"), ":RustTrust is defined")
    fb.revoke_all()
  end)

  it("keeps the storage format of xyno_rust.trust: an entry written by one is read by the other", function()
    local okp, plugin = pcall(function()
      package.preload["xyno_rust.trust"] = nil
      package.loaded["xyno_rust.trust"] = nil
      return require("xyno_rust.trust")
    end)
    if not okp then
      -- the pinned plugin has no module: the format is checked against the documented JSON instead
      local fb = require("xynovim.trust_fallback")
      local ws = H.fixture("basic")
      fb.trust(ws)
      local raw = vim.json.decode(table.concat(vim.fn.readfile(fb.file()), "\n"))
      local e = raw[fb.normalize(ws)]
      H.ok(e and e.hash and e.files and e.at and e.recursive == false, vim.inspect(e))
      fb.revoke_all()
      return
    end
    local fb = require("xynovim.trust_fallback")
    local ws = H.fixture("basic")
    fb.trust(ws)
    H.ok(plugin.is_trusted(ws), "the plugin reads the fallback's entry (same fingerprint)")
    H.eq(fb.fingerprint(ws).hash, plugin.fingerprint(ws).hash)
    fb.revoke_all()
    plugin.trust(ws)
    H.ok(fb.is_trusted(ws), "the fallback reads the plugin's entry")
    plugin.revoke_all()
  end)

  it("the fingerprint walk is capped and memoised (no uncached directory walk on every call)", function()
    local fb = require("xynovim.trust_fallback")
    H.ok(fb._max_dirs and fb._max_dirs >= 1000)
    local ws = H.fixture("basic")
    local a = fb.fingerprint(ws)
    H.ok(rawequal(a, fb.fingerprint(ws)), "unchanged tree: the memo answers")
    write(ws .. "/sub/build.rs", "fn main() {}\n")
    if vim.fn.has("win32") == 1 then
      -- NTFS may publish a directory's new mtime a moment after the file is created (one hosted-runner run
      -- saw the old stamp, the run before passed): poll up to 5 s there; Linux and macOS stay immediate
      H.wait_for(function()
        return not rawequal(a, fb.fingerprint(ws))
      end, 5000, "a new file is seen (Windows: within 5 s)")
    else
      H.not_ok(rawequal(a, fb.fingerprint(ws)), "a new file is seen at once")
    end
  end)
end)

describe("'run this once' honours drift", function()
  local fb
  local ws
  before_each(function()
    vim.g.xynovim_workspace_trust = nil
    wt._reset()
    fb = wt.store()
    ws = H.fixture("basic")
    H.tmpdir()
    fb.revoke(vim.env.XYNO_TEST_TMP)
    fb.revoke(ws)
    wt._reset()
  end)
  after_each(function()
    wt._reset()
    fb.trust(vim.env.XYNO_TEST_TMP, { recursive = true })
  end)

  it("an answer of 'once' ends when a manifest changes behind the editor; a saved manifest keeps it", function()
    local orig_select, orig_uis, orig_float = vim.ui.select, vim.api.nvim_list_uis, fb.float_prompt
    fb.float_prompt = false
    vim.api.nvim_list_uis = function()
      return { {} }
    end
    vim.ui.select = function(items, _, cb)
      cb(vim.tbl_filter(function(i)
        return i[2] == "once"
      end, items)[1])
    end
    local o =
      require("lazy.core.plugin").values(require("lazy.core.config").plugins["rustaceanvim"], "opts", false).server
    o.settings(ws, vim.deepcopy(o.default_settings))
    vim.wait(200)
    vim.ui.select, vim.api.nvim_list_uis, fb.float_prompt = orig_select, orig_uis, orig_float
    H.eq(true, wt.trusted(ws), "run once: trusted for the session")
    H.eq(false, fb.is_trusted(ws), "and remembered nowhere")

    -- the editor's own save of the manifest is not a surprise
    local manifest = ws .. "/Cargo.toml"
    local text = table.concat(vim.fn.readfile(manifest), "\n")
    write(manifest, text .. "\n# edited in nvim\n")
    wt.note_saved(ws, manifest, fb)
    vim.wait(1100)
    H.eq(true, wt.allowed(ws), "a manifest saved in the editor keeps the once-answer")

    -- a pulled build.rs (a file changed behind the editor's back) ends it
    write(ws .. "/build.rs", 'fn main() { println!("cargo:rerun-if-changed=build.rs"); }\n')
    vim.wait(1100) -- the check is rate limited to once a second
    H.eq(false, wt.allowed(ws), "the once-answer does not cover content that changed since")
  end)
end)

describe("the editor's own cargo add (pinned xyno-crates.nvim has no trust call of its own)", function()
  it("wrap_crates re-records the trust after a successful add, and a pulled build.rs still asks", function()
    vim.g.xynovim_workspace_trust = nil
    wt._reset()
    local store = wt.store()
    local ok, ca = pcall(require, "xyno_crates.crate_add")
    if not ok then
      return H.skip_file("xyno_crates is not installed")
    end
    local ws = H.fixture("basic")
    H.tmpdir()
    store.revoke(vim.env.XYNO_TEST_TMP) -- the run's temp dir is trusted recursively: that would hide the check
    store.trust(ws)
    local orig = ca.run_add
    local wrapped_before = ca._xynovim_trust_wrapped
    ca.run_add = function(_, _, cb) -- stands for cargo add: it edits the manifest, then reports success
      write(ws .. "/Cargo.toml", table.concat(vim.fn.readfile(ws .. "/Cargo.toml"), "\n") .. "\n# cargo add\n")
      cb(true, "added")
    end
    ca._xynovim_trust_wrapped = nil
    local has_own = pcall(require, "xyno_crates.trust_rehash") -- a newer plugin does it itself
    local did = wt.wrap_crates()
    local done
    ca.run_add(ws, { name = "x", manifest = ws .. "/Cargo.toml" }, function(v)
      done = v
    end)
    if not has_own then
      H.ok(did)
      H.eq(true, done)
      H.ok(store.is_trusted(ws), "the manifest cargo add wrote is the editor's own edit")
    end
    write(ws .. "/build.rs", "fn main() {}\n")
    H.not_ok(store.is_trusted(ws), "a pulled build.rs next to it is not")
    ca.run_add, ca._xynovim_trust_wrapped = orig, wrapped_before
    store.revoke(ws)
    store.trust(vim.env.XYNO_TEST_TMP, { recursive = true })
  end)
end)

-- xynovim.pathid (a copy of xyno_rust.pathid) with simulated Windows paths (the same cases as
-- xyno-rust.nvim tests/pathid_spec.lua).
do
  local P = require("xynovim.pathid")

  local real_win, real_realpath = P.win, P.realpath

  --- A fake Windows file system: `files` in their on-disk spelling; a directory listed in `sensitive` compares
  --- names exactly, everywhere else case does not matter (as NTFS does, per directory).
  local function fs(files, sensitive)
    P.win = true
    P.realpath = function(p)
      local want = P.spell(p)
      for _, f in ipairs(files) do
        local dir = vim.fs.dirname(f)
        local exact = vim.tbl_contains(sensitive or {}, dir)
        if exact and f == want or not exact and f:lower() == want:lower() then
          return (f:gsub("/", "\\"):gsub("^%a", string.upper)) -- libuv answers in backslashes
        end
      end
    end
  end

  local function restore()
    P.win, P.realpath = real_win, real_realpath
  end

  describe("pathid on Windows paths", function()
    before_each(function()
      P.win = true
    end)
    after_each(restore)

    it("one spelling for separators, drive letter, verbatim prefixes, dots and trailing slashes", function()
      for _, p in ipairs({
        "C:\\ws\\Cargo.toml",
        "c:/ws/Cargo.toml",
        "c:\\ws\\\\Cargo.toml",
        "\\\\?\\C:\\ws\\Cargo.toml",
        "C:\\ws\\.\\src\\..\\Cargo.toml",
      }) do
        H.ok(P.spell(p) == "c:/ws/Cargo.toml", p .. " -> " .. P.spell(p))
      end
      H.ok(P.spell("C:\\ws\\") == "c:/ws")
      H.ok(P.spell("C:\\") == "c:/")
      H.ok(P.spell("c:\\..\\x") == "c:/x")
    end)

    it("UNC paths: server and share are case-insensitive, the verbatim UNC form is the same share", function()
      for _, p in ipairs({
        "\\\\Server\\Share\\ws\\Cargo.toml",
        "//SERVER/share/ws/Cargo.toml",
        "\\\\?\\UNC\\server\\share\\ws\\Cargo.toml",
        "\\\\server\\share\\ws\\x\\..\\Cargo.toml",
      }) do
        H.ok(P.spell(p) == "//server/share/ws/Cargo.toml", p .. " -> " .. P.spell(p))
      end
      H.ok(P.spell("\\\\server\\share\\..\\..\\x") == "//server/share/x", "nothing above the share")
    end)

    it("the case of file and directory names is never folded without the file system", function()
      H.ok(P.spell("C:\\WS\\Cargo.toml") == "c:/WS/Cargo.toml")
      H.ok(P.spell("c:/ws/cargo.toml") ~= P.spell("c:/ws/Cargo.toml"))
    end)

    it("absolute names and joins: drive, rooted, drive-relative, UNC", function()
      for _, p in ipairs({ "C:\\x", "c:/x", "\\x", "/x", "\\\\s\\h\\x" }) do
        H.ok(P.is_abs(p), p)
      end
      H.not_ok(P.is_abs("x\\y"))
      H.not_ok(P.is_abs("C:x"))
      local d = "c:/ws/app"
      H.eq("d:/dep/Cargo.toml", P.join(d, "D:\\dep\\Cargo.toml"))
      H.eq("c:/dep", P.join(d, "..\\..\\dep"))
      H.eq("c:/dep", P.join(d, "\\dep"))
      H.eq("c:/ws/app/x", P.join(d, "C:x"))
      H.eq("e:/x", P.join(d, "E:x"))
      H.eq("//srv/share/dep", P.join(d, "\\\\SRV\\share\\dep"))
      H.eq("//srv/share/dep", P.join("//srv/share/ws", "\\dep"))
    end)

    it("parents stop at the drive and at the share", function()
      H.eq("c:/ws", P.parent("c:/ws/app"))
      H.eq("c:/", P.parent("c:/ws"))
      H.is_nil(P.parent("c:/"))
      H.eq("//s/h", P.parent("//s/h/ws"))
      H.is_nil(P.parent("//s/h"))
    end)

    it("a name below the root is relative whatever spelling it came in", function()
      for _, p in ipairs({ "c:\\ws\\Cargo.toml", "C:\\ws\\Cargo.toml", "\\\\?\\C:\\ws\\Cargo.toml" }) do
        H.ok(P.name("c:/ws", p) == "Cargo.toml", p .. " -> " .. P.name("c:/ws", p))
      end
      H.ok(P.name("//s/h/ws", "\\\\S\\H\\ws\\a\\build.rs") == "a/build.rs")
      H.ok(P.name("c:/ws", "c:\\wsx\\Cargo.toml") == "c:/wsx/Cargo.toml", "a sibling is not inside")
    end)

    it("stored alias names of older versions collapse to one; disagreeing contents collapse into neither", function()
      local files, changed = P.canon_files("c:/ws", { ["Cargo.toml"] = "aaa", ["c:\\ws\\Cargo.toml"] = "aaa" })
      H.ok(changed)
      H.eq({ ["Cargo.toml"] = "aaa" }, files)
      files = P.canon_files("c:/ws", { ["Cargo.toml"] = "aaa", ["C:\\ws\\Cargo.toml"] = "bbb" })
      H.ok(files["Cargo.toml"] ~= "aaa" and files["Cargo.toml"] ~= "bbb", files["Cargo.toml"])
      local same, c = P.canon_files("c:/ws", { ["Cargo.toml"] = "aaa" })
      H.not_ok(c)
      H.eq({ ["Cargo.toml"] = "aaa" }, same)
    end)

    it("saved files: every spelling of the saved manifest excuses its names, and only its names", function()
      fs({ "c:/ws/Cargo.toml", "c:/ws/build.rs", "c:/dep/Cargo.toml" })
      local changed = { "Cargo.toml", "c:\\ws\\Cargo.toml" }
      for _, saved in ipairs({ "C:\\ws\\Cargo.toml", "c:/WS/CARGO.TOML", "\\\\?\\C:\\ws\\Cargo.toml" }) do
        H.ok(P.only_saved("c:/ws", changed, saved), saved)
      end
      H.not_ok(P.only_saved("c:/ws", { "Cargo.toml", "build.rs" }, "c:/ws/Cargo.toml"))
      H.not_ok(P.only_saved("c:/ws", { "c:/dep/Cargo.toml" }, "c:/ws/Cargo.toml"))
      H.ok(P.only_saved("c:/ws", { "c:/dep/Cargo.toml" }, { "c:/ws/Cargo.toml", "D:/x", "C:\\dep\\cargo.toml" }))
    end)

    it("two files of a case-sensitive directory are two files", function()
      fs({ "c:/ws/cs/Cargo.toml", "c:/ws/cs/cargo.toml" }, { "c:/ws/cs" })
      H.not_ok(P.only_saved("c:/ws", { "cs/Cargo.toml" }, "c:\\ws\\cs\\cargo.toml"))
      H.ok(P.only_saved("c:/ws", { "cs/Cargo.toml" }, "C:\\ws\\cs\\Cargo.toml"))
    end)

    it("a moved link is never excused by a save", function()
      fs({ "c:/ws/Cargo.toml" })
      H.not_ok(P.only_saved("c:/ws", { "Cargo.toml" .. P.LINK }, "c:/ws/Cargo.toml"))
    end)
  end)

  describe("pathid elsewhere", function()
    before_each(function()
      P.win = false
    end)
    after_each(restore)

    it("leaves names alone: backslash, colon and '$' are characters of a name", function()
      for _, p in ipairs({ "/a/ws\\", "/a/b\\c", "/a/C:/x", "/a/$HOME/x" }) do
        H.ok(P.spell(p) == p, p)
      end
      H.not_ok(P.is_abs("c:/x"))
      H.eq("/a/$HOME/b", P.join("/a/w", "../$HOME/b"))
      H.eq("/a/w/~x", P.join("/a/w", "~x"))
      H.ok(select(2, P.canon_files("/a", { ["/a/x"] = "1", ["x"] = "2" })) == false)
    end)
  end)

  describe("the vendored copy", function()
    it("is the code of the pinned xyno-rust.nvim's pathid", function()
      local theirs = vim.api.nvim_get_runtime_file("lua/xyno_rust/pathid.lua", false)[1]
        or vim.fn.stdpath("data") .. "/lazy/xyno-rust.nvim/lua/xyno_rust/pathid.lua"
      local ours = debug.getinfo(require("xynovim.pathid").spell, "S").source:sub(2)
      local function code(path)
        local lines = vim.fn.readfile(path)
        while lines[1] and lines[1]:sub(1, 2) == "--" do
          table.remove(lines, 1) -- the header comment says where the file lives
        end
        return lines
      end
      H.eq(code(theirs), code(ours))
    end)
  end)
end
