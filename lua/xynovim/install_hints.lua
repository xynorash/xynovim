-- The exact command for every tool :checkhealth xynovim finds missing (nothing is installed by the config).
local M = {}

-- system package name per manager; `false`: that manager has no package
local PACKAGES = {
  git = { pacman = "git", apt = "git", dnf = "git", brew = "git", winget = "Git.Git" },
  curl = { pacman = "curl", apt = "curl", dnf = "curl", brew = "curl", winget = "cURL.cURL" },
  tar = { pacman = "tar", apt = "tar", dnf = "tar", brew = "gnu-tar" },
  unzip = { pacman = "unzip", apt = "unzip", dnf = "unzip", brew = "unzip" },
  gzip = { pacman = "gzip", apt = "gzip", dnf = "gzip", brew = "gzip" },
  gcc = { pacman = "gcc", apt = "gcc", dnf = "gcc", brew = "gcc" },
  node = { pacman = "nodejs", apt = "nodejs", dnf = "nodejs", brew = "node", winget = "OpenJS.NodeJS" },
  npm = { pacman = "npm", apt = "npm", dnf = "npm", brew = "node", winget = "OpenJS.NodeJS" },
  lazygit = { pacman = "lazygit", apt = "lazygit", dnf = "lazygit", brew = "lazygit", winget = "JesseDuffield.lazygit" },
  mold = { pacman = "mold", apt = "mold", dnf = "mold" },
  clang = { pacman = "clang", apt = "clang", dnf = "clang", brew = "llvm", winget = "LLVM.LLVM" },
  bwrap = { pacman = "bubblewrap", apt = "bubblewrap", dnf = "bubblewrap" },
  gs = { pacman = "ghostscript", apt = "ghostscript", dnf = "ghostscript", brew = "ghostscript" },
  mmdc = false,
  tectonic = { pacman = "tectonic", dnf = "tectonic", brew = "tectonic" },
  fish_indent = { pacman = "fish", apt = "fish", dnf = "fish", brew = "fish" },
  hg = { pacman = "mercurial", apt = "mercurial", dnf = "mercurial", brew = "mercurial" },
  shellcheck = { pacman = "shellcheck", apt = "shellcheck", dnf = "ShellCheck", brew = "shellcheck" },
  lldb = { pacman = "lldb", apt = "lldb", dnf = "lldb", brew = "llvm" },
  wget = { pacman = "wget", apt = "wget", dnf = "wget", brew = "wget" },
  tmux = { pacman = "tmux", apt = "tmux", dnf = "tmux", brew = "tmux" },
}

-- the same command on every system
local COMMANDS = {
  cargo = "curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh",
  ["rust-analyzer"] = "rustup component add rust-analyzer",
  ["cargo-nextest"] = "cargo install cargo-nextest --locked",
  ["cargo-deny"] = "cargo install cargo-deny --locked",
  ["cargo-expand"] = "cargo install cargo-expand --locked",
  ["cargo-machete"] = "cargo install cargo-machete --locked",
  delta = "cargo install git-delta --locked",
  ["bacon-ls"] = ":MasonInstall bacon-ls",
  codelldb = ":MasonInstall codelldb",
  taplo = ":MasonInstall taplo",
  ["wgsl-analyzer"] = ":MasonInstall wgsl-analyzer",
  ["tree-sitter"] = ":MasonInstall tree-sitter-cli",
  mmdc = "npm install -g @mermaid-js/mermaid-cli",
  prettier = "npm install -g prettier",
  ["ast-grep"] = "cargo install ast-grep --locked",
  websocat = "cargo install websocat --locked",
  just = "cargo install just --locked",
}

local MANAGERS = {
  { "pacman", "sudo pacman -S " },
  { "apt", "sudo apt install " },
  { "dnf", "sudo dnf install " },
  { "brew", "brew install " },
  { "winget", "winget install " },
}

--- The command that installs `tool` on this machine, or nil when there is no single one.
---@param tool string
---@param have? fun(bin: string): boolean
function M.command(tool, have)
  if COMMANDS[tool] then
    return COMMANDS[tool]
  end
  have = have or function(bin)
    return vim.fn.executable(bin) == 1
  end
  local packages = PACKAGES[tool]
  for _, m in ipairs(packages and MANAGERS or {}) do
    if packages[m[1]] and have(m[1]) then
      return m[2] .. packages[m[1]]
    end
  end
end

-- Tools other plugins' health checks ask for: { binary, what it is for, install key }
M.OPTIONAL = {
  { "gs", "snacks: PDF images", "gs" },
  { "mmdc", "snacks: mermaid diagrams", "mmdc" },
  { "tectonic", "snacks: LaTeX images", "tectonic" },
  { "websocat", "kulala: WebSocket requests", "websocat" },
  { "prettier", "conform / kulala formatting", "prettier" },
  { "fish_indent", "conform: fish files", "fish_indent" },
  { "hg", "diffview: Mercurial", "hg" },
  { "ast-grep", "grug-far: ast-grep engine", "ast-grep" },
  { "shellcheck", "the script-lint spec", "shellcheck" },
  { "lldb-dap", "a second debug adapter (one spec)", "lldb" },
}

--- tmux settings the terminal features need, as { option the server must report, line for tmux.conf }.
M.TMUX = {
  { "set-clipboard", "on", "set -g set-clipboard on", "copies from programs reach the terminal" },
  { "focus-events", "on", "set -g focus-events on", "nvim notices files changed while you were elsewhere" },
  { "allow-passthrough", "on", "set -g allow-passthrough on", "images and OSC sequences" },
  { "terminal-features", "RGB", "set -as terminal-features ',*:RGB'", "truecolor" },
  { "terminal-overrides", "Smulx", [[set -as terminal-overrides ',*:Smulx=\E[4::%p1%dm']], "curly underlines" },
}

--- The tmux.conf lines that are missing, asking `show(option)` for the server's value.
function M.tmux_missing(show)
  local out = {}
  for _, t in ipairs(M.TMUX) do
    local value = show(t[1])
    if value and not value:find(t[2], 1, true) then
      out[#out + 1] = { t[3], t[4] }
    end
  end
  return out
end

--- Installed plugin directories the config no longer asks for.
function M.orphans()
  local ok, config = pcall(require, "lazy.core.config")
  if not ok then
    return {}
  end
  local out = {}
  for name, kind in vim.fs.dir(config.options.root) do
    if kind == "directory" and name ~= "lazy.nvim" and name ~= "readme" and not config.plugins[name] then
      out[#out + 1] = name
    end
  end
  table.sort(out)
  return out
end

return M
