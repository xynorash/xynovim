-- TEMPORARY: why bacon-ls never answers initialize on Windows. Prints only.
vim.api.nvim_exec_autocmds("User", { pattern = "VeryLazy" })
pcall(require, "mason")
require("lazy").load({ plugins = { "mason.nvim" } })
local dir = vim.fs.normalize(vim.uv.fs_realpath(vim.uv.os_tmpdir())) .. "/bls-diag-" .. vim.uv.os_getpid()
vim.fn.mkdir(dir .. "/src", "p")
vim.fn.writefile({ "[package]", 'name = "diag"', 'version = "0.1.0"', 'edition = "2021"' }, dir .. "/Cargo.toml")
vim.fn.writefile({ "fn main() {}" }, dir .. "/src/main.rs")
local data = vim.fs.normalize(vim.fn.stdpath("data"))
local shim = vim.fn.exepath("bacon-ls")
print("exepath: " .. shim)
for _, f in ipairs(vim.fn.glob(data .. "/mason/packages/bacon-ls/**/*", true, true)) do
  print("  " .. f)
end
if vim.uv.fs_stat(shim) then
  print("--- shim\n" .. table.concat(vim.fn.readfile(shim), "\n"))
end
local exe = vim.fn.glob(data .. "/mason/packages/bacon-ls/**/bacon-ls.exe", true, true)[1]
local function frame(msg)
  local body = vim.json.encode(msg)
  return ("Content-Length: %d\r\n\r\n%s"):format(#body, body)
end
local uri = vim.uri_from_fname(dir)
local init = {
  jsonrpc = "2.0",
  id = 1,
  method = "initialize",
  params = {
    processId = vim.uv.os_getpid(),
    rootUri = uri,
    rootPath = dir,
    workspaceFolders = { { uri = uri, name = dir } },
    capabilities = { textDocument = { publishDiagnostics = { dataSupport = true } } },
    initializationOptions = { backend = "cargo", cargo = { command = "clippy", updateOnInsert = true } },
  },
}
local function try(label, cmd, nudge)
  print("=== " .. label .. ": " .. vim.inspect(cmd))
  local out, err = {}, {}
  local ok, proc = pcall(vim.system, cmd, {
    cwd = dir,
    stdin = true,
    stdout = function(_, d)
      out[#out + 1] = d
    end,
    stderr = function(_, d)
      err[#err + 1] = d
    end,
  })
  if not ok then
    print("spawn failed: " .. tostring(proc))
    return
  end
  proc:write(frame(init))
  local function answered()
    return table.concat(out):find("capabilities") ~= nil
  end
  print("answered in 15 s: " .. tostring(vim.wait(15000, answered, 100)))
  if nudge and not answered() then
    -- one more message: completes the server's pending read of stdin
    proc:write(frame({ jsonrpc = "2.0", method = "$/cancelRequest", params = { id = 99 } }))
    print("answered after one more message: " .. tostring(vim.wait(10000, answered, 100)))
  end
  print("stderr: " .. table.concat(err):sub(1, 500))
  pcall(proc.kill, proc, 9)
end
if exe then
  try("0.31.0", { exe }, true)
end
local root = dir .. "/bls032"
local b = vim.system({
  "cargo", "install", "--git", "https://github.com/crisidev/bacon-ls", "--rev", vim.env.BLS_REV, "--locked", "--root", root,
}, { text = true }):wait(900000)
print("cargo install 0.32.0: " .. b.code .. " " .. (b.stderr or ""):sub(-600))
try("0.32.0", { root .. "/bin/bacon-ls.exe" }, true)
vim.cmd("qa!")
do
  return
end
print("git: " .. vim.fn.exepath("git"))
-- local history: does a forced snapshot finish?
local repo = dir .. "/repo"
vim.fn.mkdir(repo, "p")
vim.fn.writefile({ "one" }, repo .. "/a.txt")
for _, a in ipairs({ { "init", "-q" }, { "add", "-A" }, { "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "-m", "i" } }) do
  local r = vim.system(vim.list_extend({ "git" }, a), { cwd = repo, text = true }):wait(30000)
  print("git " .. a[#a] .. ": " .. r.code .. " " .. (r.stderr or ""))
end
vim.fn.writefile({ "two" }, repo .. "/a.txt")
local notes = {}
vim.notify = function(m)
  notes[#notes + 1] = tostring(m)
end
vim.cmd.edit(repo .. "/a.txt")
require("lazy").load({ plugins = { "xyno-history.nvim" } })
local t0, done, result = vim.uv.now(), false, nil
local ok, err = pcall(require("xyno_history").snapshot, {
  path = repo .. "/a.txt",
  force = true,
  label = "diag",
  done = function(...)
    done, result = true, { ... }
  end,
})
print("snapshot call: " .. tostring(ok) .. " " .. tostring(err))
vim.wait(30000, function()
  return done
end, 100)
print(("snapshot done=%s after %d ms result=%s"):format(tostring(done), vim.uv.now() - t0, vim.inspect(result)))
print("notes: " .. vim.inspect(notes))
print("messages: " .. vim.api.nvim_exec2("messages", { output = true }).output)
local refs = vim.system({ "git", "for-each-ref" }, { cwd = repo, text = true }):wait(10000)
print("refs: " .. (refs.stdout or ""))
vim.cmd("qa!")
