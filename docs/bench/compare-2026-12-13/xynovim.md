# Benchmark: xynovim

Measured 2026-12-13T08:26:14Z with `scripts/bench/bench.sh` (see `scripts/bench/README.md`). Raw data: `xynovim.json`.

## Machine and tools

- CPU: AMD Ryzen 7 5800X 8-Core Processor, 16 logical CPUs, 15903 MB RAM, governor `powersave`, load average at start `0.40 0.32 0.37 2/1308 13`
- Kernel: Linux 7.3.8-1-cachyos-bore
- NVIM v0.13.0
- rust-analyzer 1.100.1 (20ddd01 2026-11-25)
- cargo 1.100.1 (3acc79c0c 2026-11-05)
- clippy 0.1.100 (20ddd01716 2026-11-25)
- bacon-ls 0.31.0
- Config: `/home/xynorash/projects/xynovim-bench/mine/config/nvim` at git not a git checkout, NVIM_APPNAME `nvim`
- Project: `/home/xynorash/projects/xynovim-bench/harness/demo/netwatch`
- Isolation: config as given: /home/xynorash/projects/xynovim-bench/mine/config/nvim; state as given: /home/xynorash/projects/xynovim-bench/mine/state; cache as given: /home/xynorash/projects/xynovim-bench/mine/cache; data as given: /home/xynorash/projects/xynovim-bench/mine/data

## Results

```
Benchmark: xynovim   config=nvim (not a git checkout)   2026-12-13T08:26:14Z
AMD Ryzen 7 5800X 8-Core Processor | 16 CPUs | 15903 MB | NVIM v0.13.0
rust-analyzer: rust-analyzer 1.100.1 (20ddd01 2026-11-25) | bacon-ls: 0.31.0

== Startup (ms, real TUI in a tmux pty) ==
  first run, cold cache: NVIM STARTED 40.9, ready 99.0
  no file      NVIM STARTED  38.3 (min 37.1, max 40.2, n=10)
  no file      UIEnter       35.8 (min 35.3, max 37.5, n=10)
  no file      VeryLazy fired  45.3 (min 44.4, max 47.2, n=10)
  no file      ready (VeryLazy plugins loaded) 71.4 (min 69.9, max 73.3, n=10)
  with .rs file NVIM STARTED  117.9 (min 113.6, max 138.0, n=10)
  with .rs file UIEnter       119.4 (min 115.0, max 139.1, n=10)
  with .rs file VeryLazy fired  139.9 (min 134.9, max 162.3, n=10)
  with .rs file ready (VeryLazy plugins loaded) 197.6 (min 191.3, max 220.5, n=10)

== Plugins (lazy.nvim) ==
  plugins 70.0, loaded once the config is up (after VeryLazy) 26.0; after opening a .rs file: 43.0; sum of load times 48.6 ms
  slowest to load (ms, all phases):
    lazy.nvim                             14.9  (init.lua)
    lualine.nvim                           5.8  (lazy)
    xyno-rust.nvim                         3.3  (/home/xynorash/projects/xynovim-bench/mine/config/nvim/lua/plugins/rustaceanvim.lua)
    LazyVim                                2.6  (start)
    snacks.nvim                            2.3  (lazy:xyno-rust.nvim)
    satellite.nvim                         1.9  (lazy)
    bufferline.nvim                        1.9  (lazy)
    xyno-crates.nvim                       1.6  (lazy)
    xyno-macros.nvim                       1.6  (lazy)
    noice.nvim                             1.5  (lazy)
    nvim-treesitter                        1.4  (lazy)
    flash.nvim                             1.0  (lazy)
  loaded by opening a .rs file (top):
    nvim-lspconfig                        29.2
    mason.nvim                            19.3
    nvim-dap                               8.0
    nvim-dap-ui                            3.3
    rustaceanvim                           2.4
    gitsigns.nvim                          2.0
    mini.icons                             1.2
    nvim-ts-autotag                        1.0
  clipboard: provider=XynoClipboard, vim.o.clipboard="unnamedplus"

== LSP on netwatch ==
  clients attached (ms after :edit): { bacon_ls = 146.2, ["rust-analyzer"] = 153.1, ["xyno-crates"] = 142.7, ["xyno-features"] = 75.6 }
  server binaries: { bacon_ls = "/home/xynorash/projects/xynovim-bench/mine/data/nvim/mason/bin/bacon-ls", ["rust-analyzer"] = "/usr/lib/rustup/bin/rust-analyzer" } | rust-analyzer version run: rust-analyzer 1.100.1 (20ddd01 2026-11-25)
  settled after (ms, quiet 3 s)    : 2901.6
  idle RSS MB: total 824.0, nvim 51.9; by process: { ["bacon-ls"] = 7.3, nvim = 51.9, ["rust-analyzer"] = 703, ["rust-analyzer-p"] = 61.7 }
  idle CPU (% of 1 core, 10.0s window): total 0.4; nvim 0.4; { ["bacon-ls"] = 0, nvim = 0.4, ["rust-analyzer"] = 0, ["rust-analyzer-p"] = 0 }
  RSS MB after the trials: total 845.9
  edit -> first matching diagnostic (ms; per cell: fastest source overall / per client):
    ra      type   first=28.6      bacon_ls 564.0 [5/5]; rust-analyzer 28.6 [5/5]
    ra      save   first=30.3      bacon_ls 563.7 [5/5]; rust-analyzer 30.3 [5/5]
    clippy  type   first=562.7     bacon_ls 562.7 [5/5]
    clippy  save   first=563.8     bacon_ls 563.8 [5/5]

== Large file (40013.0 lines, 0.9 MB, outside a crate) ==
  open: 95.6 ms | max main-loop stall while idle 5 s: 106.6 ms | clients: { "xyno-features", "rust-analyzer" } | treesitter hl: false | bigfile mode: false | filetype=rust
  ops (ms, each ends with :redraw to a tmux pty): goto_end 6.6 | goto_start 2.6 | jump_20000_lines 6.2 | search 7.3 | page_down_x200 352.1 | edit_middle 20.9 | write 9.0
  RSS MB: before open 28.5, after open 749.9, after ops 875.3

== Large file (100003.0 lines, 2.1 MB, outside a crate) ==
  open: 49.0 ms | max main-loop stall while idle 5 s: 12.1 ms | clients: {} | treesitter hl: false | bigfile mode: true | filetype=bigfile
  ops (ms, each ends with :redraw to a tmux pty): goto_end 6.9 | goto_start 2.5 | jump_20000_lines 5.9 | search 12.3 | page_down_x200 339.8 | edit_middle 13.0 | write 16.5
  RSS MB: before open 29.9, after open 47.5, after ops 71.4

```

## Limits (not measured, or only partly)

- Linux only (reads `/proc`); one machine, one run of this script; load average at start is above.
- Startup is measured in a tmux pty: it includes exec and the terminal protocol handshake of nvim, but not the terminal emulator's own time to first paint.
- The demo crate has two source files. Memory, indexing time and clippy time on a large workspace are not covered.
- A diagnostic cell reads `none` when no matching diagnostic arrived within 20 s; it does not say the config could not be set up to produce one.
- Large-file numbers are for a file outside a Cargo crate, generated by the harness.
