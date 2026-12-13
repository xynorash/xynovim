-- bacon-ls on Windows. 0.31.0, the newest release on crates.io (what the Mason registry names), never
-- answers `initialize` there: the client stays "starting" for ever and there is no clippy tier at all
-- (seen on windows-latest: no reply to a hand-written request either). 0.32.0 is upstream's "Windows
-- support" release (crisidev/bacon-ls#144) and answers at once; it is not on crates.io, so Mason builds it
-- from the commit of its tag. Delete this override when the registry pin names 0.32.0 or later.
return {
  name = "bacon-ls",
  description = "Rust diagnostic provider based on Bacon (0.32.0, Windows support, built from source)",
  homepage = "https://github.com/crisidev/bacon-ls",
  licenses = { "MIT" },
  languages = { "Rust" },
  categories = { "LSP" },
  source = {
    -- the commit of tag 0.32.0
    id = "pkg:cargo/bacon-ls@8b059385fde28b358c66c958784108aee99fe210"
      .. "?repository_url=https://github.com/crisidev/bacon-ls&rev=true",
  },
  bin = { ["bacon-ls"] = "cargo:bacon-ls" },
  neovim = { lspconfig = "bacon_ls" },
}
