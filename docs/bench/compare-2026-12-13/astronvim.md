# Benchmark: astronvim

Measured 2026-12-13T08:35:48Z with `scripts/bench/bench.sh` (see `scripts/bench/README.md`). Raw data: `astronvim.json`.

## Machine and tools

- CPU: AMD Ryzen 7 5800X 8-Core Processor, 16 logical CPUs, 15903 MB RAM, governor `powersave`, load average at start `0.46 0.41 0.41 2/1305 13`
- Kernel: Linux 7.3.8-1-cachyos-bore
- NVIM v0.13.0
- rust-analyzer 1.100.1 (20ddd01 2026-11-25)
- cargo 1.100.1 (3acc79c0c 2026-11-05)
- clippy 0.1.100 (20ddd01716 2026-11-25)
- bacon-ls not found
- Config: `/home/xynorash/projects/xynovim-bench/work/compare/astronvim/config/astronvim` at git 84b6c99 (dirty), NVIM_APPNAME `astronvim`
- Project: `/home/xynorash/projects/xynovim-bench/harness/demo/netwatch`
- Isolation: config as given: /home/xynorash/projects/xynovim-bench/work/compare/astronvim/config/astronvim; state as given: /home/xynorash/projects/xynovim-bench/work/compare/astronvim/state; cache as given: /home/xynorash/projects/xynovim-bench/work/compare/astronvim/cache; data as given: /home/xynorash/projects/xynovim-bench/work/compare/astronvim/data

## Results

```
Benchmark: astronvim   config=astronvim (84b6c99 (dirty))   2026-12-13T08:35:48Z
AMD Ryzen 7 5800X 8-Core Processor | 16 CPUs | 15903 MB | NVIM v0.13.0
rust-analyzer: rust-analyzer 1.100.1 (20ddd01 2026-11-25) | bacon-ls: not found

== Startup (ms, real TUI in a tmux pty) ==
  first run, cold cache: NVIM STARTED 56.0, ready 67.7
  no file      NVIM STARTED  36.2 (min 35.4, max 41.1, n=10)
  no file      UIEnter       36.2 (min 35.3, max 40.5, n=10)
  no file      VeryLazy fired  46.6 (min 45.2, max 49.1, n=10)
  no file      ready (VeryLazy plugins loaded) 49.5 (min 47.8, max 52.0, n=10)
  with .rs file NVIM STARTED  147.5 (min 146.0, max 160.8, n=10)
  with .rs file UIEnter       138.3 (min 136.7, max 151.4, n=10)
  with .rs file VeryLazy fired  169.1 (min 167.6, max 186.2, n=10)
  with .rs file ready (VeryLazy plugins loaded) 191.3 (min 189.7, max 221.1, n=10)

== Plugins (lazy.nvim) ==
  plugins 46.0, loaded once the config is up (after VeryLazy) 11.0; after opening a .rs file: 35.0; sum of load times 31.3 ms
  slowest to load (ms, all phases):
    astrocore                             12.4  (/home/xynorash/projects/xynovim-bench/work/compare/astronvim/data/astronvim/lazy/AstroNvim/lua/astronvim/plugins/mason-tool-installer.lua)
    lazy.nvim                              8.3  (init.lua)
    astroui                                5.4  (lazy:astrocore)
    heirline.nvim                          2.6  (lazy)
    nvim-treesitter                        0.7  (lazy)
    snacks.nvim                            0.5  (start)
    which-key.nvim                         0.5  (lazy)
    astrotheme                             0.5  (lazy:astrocore)
    better-escape.nvim                     0.3  (lazy)
    AstroNvim                              0.1  (start)
    astrocommunity                         0.0  (start)
  loaded by opening a .rs file (top):
    nvim-dap                              12.6
    rustaceanvim                          10.2
    mason-lspconfig.nvim                   5.5
    nvim-dap-ui                            5.3
    none-ls.nvim                           5.2
    mason-null-ls.nvim                     5.1
    cmp-dap                                4.8
    astrolsp                               4.4
  clipboard: provider=tmux, vim.o.clipboard="unnamedplus"

== LSP on netwatch ==
  clients attached (ms after :edit): { ["rust-analyzer"] = 150.5 }
  server binaries: { ["rust-analyzer"] = "/usr/lib/rustup/bin/rust-analyzer" } | rust-analyzer version run: rust-analyzer 1.100.1 (20ddd01 2026-11-25)
  settled after (ms, quiet 3 s)    : 3700.4
  idle RSS MB: total 981.3, nvim 48.1; by process: { nvim = 48.1, ["rust-analyzer"] = 871.5, ["rust-analyzer-p"] = 61.7 }
  idle CPU (% of 1 core, 10.0s window): total 0.0; nvim 0.0; { nvim = 0, ["rust-analyzer"] = 0, ["rust-analyzer-p"] = 0 }
  RSS MB after the trials: total 988.7
  edit -> first matching diagnostic (ms; per cell: fastest source overall / per client):
    ra      type   first=24.3      rust-analyzer 24.3 [5/5]
    ra      save   first=32.1      rust-analyzer 32.1 [5/5]
    clippy  type   first=none      no diagnostic within 20000 ms
    clippy  save   first=none      no diagnostic within 20000 ms

== Large file (40013.0 lines, 0.9 MB, outside a crate) ==
  open: 522.3 ms | max main-loop stall while idle 5 s: 542.2 ms | clients: { "rust-analyzer" } | treesitter hl: true | bigfile mode: false | filetype=rust
  ops (ms, each ends with :redraw to a tmux pty): goto_end 11.5 | goto_start 4.2 | jump_20000_lines 6.0 | search 8.4 | page_down_x200 1115.0 | edit_middle 186.4 | write 117.5
  RSS MB: before open 22.0, after open 1058.7, after ops 1289.7

== Large file (100003.0 lines, 2.1 MB, outside a crate) ==
  open: 1022.5 ms | max main-loop stall while idle 5 s: 24.3 ms | clients: { "rust-analyzer" } | treesitter hl: false | bigfile mode: false | filetype=rust
  ops (ms, each ends with :redraw to a tmux pty): goto_end 10.7 | goto_start 3.1 | jump_20000_lines 7.5 | search 13.1 | page_down_x200 436.8 | edit_middle 28.0 | write 17.1
  RSS MB: before open 22.1, after open 1042.5, after ops 1243.4

```

## Limits (not measured, or only partly)

- Linux only (reads `/proc`); one machine, one run of this script; load average at start is above.
- Startup is measured in a tmux pty: it includes exec and the terminal protocol handshake of nvim, but not the terminal emulator's own time to first paint.
- The demo crate has two source files. Memory, indexing time and clippy time on a large workspace are not covered.
- A diagnostic cell reads `none` when no matching diagnostic arrived within 20 s; it does not say the config could not be set up to produce one.
- Large-file numbers are for a file outside a Cargo crate, generated by the harness.
