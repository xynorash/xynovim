# Benchmark: lazyvim

Measured 2026-12-13T08:29:39Z with `scripts/bench/bench.sh` (see `scripts/bench/README.md`). Raw data: `lazyvim.json`.

## Machine and tools

- CPU: AMD Ryzen 7 5800X 8-Core Processor, 16 logical CPUs, 15903 MB RAM, governor `powersave`, load average at start `0.50 0.43 0.41 2/1305 13`
- Kernel: Linux 7.3.8-1-cachyos-bore
- NVIM v0.13.0
- rust-analyzer 1.100.1 (20ddd01 2026-11-25)
- cargo 1.100.1 (3acc79c0c 2026-11-05)
- clippy 0.1.100 (20ddd01716 2026-11-25)
- bacon-ls not found
- Config: `/home/xynorash/projects/xynovim-bench/work/compare/lazyvim/config/lazyvim` at git 803bc18 (dirty), NVIM_APPNAME `lazyvim`
- Project: `/home/xynorash/projects/xynovim-bench/harness/demo/netwatch`
- Isolation: config as given: /home/xynorash/projects/xynovim-bench/work/compare/lazyvim/config/lazyvim; state as given: /home/xynorash/projects/xynovim-bench/work/compare/lazyvim/state; cache as given: /home/xynorash/projects/xynovim-bench/work/compare/lazyvim/cache; data as given: /home/xynorash/projects/xynovim-bench/work/compare/lazyvim/data

## Results

```
Benchmark: lazyvim   config=lazyvim (803bc18 (dirty))   2026-12-13T08:29:39Z
AMD Ryzen 7 5800X 8-Core Processor | 16 CPUs | 15903 MB | NVIM v0.13.0
rust-analyzer: rust-analyzer 1.100.1 (20ddd01 2026-11-25) | bacon-ls: not found

== Startup (ms, real TUI in a tmux pty) ==
  first run, cold cache: NVIM STARTED 34.9, ready 80.2
  no file      NVIM STARTED  21.0 (min 20.7, max 21.8, n=10)
  no file      UIEnter       20.7 (min 19.9, max 21.2, n=10)
  no file      VeryLazy fired  25.6 (min 24.8, max 26.3, n=10)
  no file      ready (VeryLazy plugins loaded) 46.6 (min 46.0, max 49.1, n=10)
  with .rs file NVIM STARTED  135.2 (min 132.0, max 156.4, n=10)
  with .rs file UIEnter       131.1 (min 127.7, max 149.9, n=10)
  with .rs file VeryLazy fired  145.3 (min 142.6, max 167.3, n=10)
  with .rs file ready (VeryLazy plugins loaded) 184.3 (min 180.1, max 204.1, n=10)

== Plugins (lazy.nvim) ==
  plugins 34.0, loaded once the config is up (after VeryLazy) 16.0; after opening a .rs file: 26.0; sum of load times 29.6 ms
  slowest to load (ms, all phases):
    lualine.nvim                           8.5  (lazy)
    lazy.nvim                              6.6  (init.lua)
    bufferline.nvim                        3.2  (lazy)
    LazyVim                                2.2  (start)
    nvim-treesitter                        1.2  (lazy)
    ts-comments.nvim                       1.1  (lazy)
    snacks.nvim                            1.1  (start)
    mini.pairs                             1.0  (lazy)
    nvim-treesitter-textobjects            1.0  (lazy)
    flash.nvim                             0.9  (lazy)
    noice.nvim                             0.9  (lazy)
    trouble.nvim                           0.7  (lazy:lualine.nvim)
  loaded by opening a .rs file (top):
    nvim-lspconfig                        18.0
    mason.nvim                            11.6
    gitsigns.nvim                          2.2
    rustaceanvim                           1.9
    nvim-ts-autotag                        1.8
    todo-comments.nvim                     1.5
    mini.icons                             1.0
    persistence.nvim                       0.6
  clipboard: provider=tmux, vim.o.clipboard="unnamedplus"

== LSP on netwatch ==
  clients attached (ms after :edit): { ["rust-analyzer"] = 143.2 }
  server binaries: { ["rust-analyzer"] = "/usr/lib/rustup/bin/rust-analyzer" } | rust-analyzer version run: rust-analyzer 1.100.1 (20ddd01 2026-11-25)
  settled after (ms, quiet 3 s)    : 2747.4
  idle RSS MB: total 916.8, nvim 42.1; by process: { nvim = 42.1, ["rust-analyzer"] = 813, ["rust-analyzer-p"] = 61.7 }
  idle CPU (% of 1 core, 10.0s window): total 0.2; nvim 0.2; { nvim = 0.2, ["rust-analyzer"] = 0, ["rust-analyzer-p"] = 0 }
  RSS MB after the trials: total 933.7
  edit -> first matching diagnostic (ms; per cell: fastest source overall / per client):
    ra      type   first=22.8      rust-analyzer 22.8 [5/5]
    ra      save   first=32.8      rust-analyzer 32.8 [5/5]
    clippy  type   first=none      no diagnostic within 20000 ms
    clippy  save   first=183.6     rust-analyzer 183.6 [5/5]

== Large file (40013.0 lines, 0.9 MB, outside a crate) ==
  open: 354.8 ms | max main-loop stall while idle 5 s: 275.1 ms | clients: { "rust-analyzer" } | treesitter hl: true | bigfile mode: false | filetype=rust
  ops (ms, each ends with :redraw to a tmux pty): goto_end 6.1 | goto_start 2.5 | jump_20000_lines 4.0 | search 4.4 | page_down_x200 645.2 | edit_middle 205.1 | write 110.2
  RSS MB: before open 25.4, after open 988.4, after ops 1272.5

== Large file (100003.0 lines, 2.1 MB, outside a crate) ==
  open: 40.5 ms | max main-loop stall while idle 5 s: 16.8 ms | clients: {} | treesitter hl: false | bigfile mode: true | filetype=bigfile
  ops (ms, each ends with :redraw to a tmux pty): goto_end 6.7 | goto_start 1.3 | jump_20000_lines 4.7 | search 11.9 | page_down_x200 144.8 | edit_middle 10.9 | write 16.7
  RSS MB: before open 25.6, after open 38.2, after ops 42.7

```

## Limits (not measured, or only partly)

- Linux only (reads `/proc`); one machine, one run of this script; load average at start is above.
- Startup is measured in a tmux pty: it includes exec and the terminal protocol handshake of nvim, but not the terminal emulator's own time to first paint.
- The demo crate has two source files. Memory, indexing time and clippy time on a large workspace are not covered.
- A diagnostic cell reads `none` when no matching diagnostic arrived within 20 s; it does not say the config could not be set up to produce one.
- Large-file numbers are for a file outside a Cargo crate, generated by the harness.
