# Benchmark: nvchad

Measured 2026-12-13T08:38:33Z with `scripts/bench/bench.sh` (see `scripts/bench/README.md`). Raw data: `nvchad.json`.

## Machine and tools

- CPU: AMD Ryzen 7 5800X 8-Core Processor, 16 logical CPUs, 15903 MB RAM, governor `powersave`, load average at start `0.51 0.53 0.46 1/1292 13`
- Kernel: Linux 7.3.8-1-cachyos-bore
- NVIM v0.13.0
- rust-analyzer 1.100.1 (20ddd01 2026-11-25)
- cargo 1.100.1 (3acc79c0c 2026-11-05)
- clippy 0.1.100 (20ddd01716 2026-11-25)
- bacon-ls not found
- Config: `/home/xynorash/projects/xynovim-bench/work/compare/nvchad/config/nvchad` at git e3572e1 (dirty), NVIM_APPNAME `nvchad`
- Project: `/home/xynorash/projects/xynovim-bench/harness/demo/netwatch`
- Isolation: config as given: /home/xynorash/projects/xynovim-bench/work/compare/nvchad/config/nvchad; state as given: /home/xynorash/projects/xynovim-bench/work/compare/nvchad/state; cache as given: /home/xynorash/projects/xynovim-bench/work/compare/nvchad/cache; data as given: /home/xynorash/projects/xynovim-bench/work/compare/nvchad/data

## Results

```
Benchmark: nvchad   config=nvchad (e3572e1 (dirty))   2026-12-13T08:38:33Z
AMD Ryzen 7 5800X 8-Core Processor | 16 CPUs | 15903 MB | NVIM v0.13.0
rust-analyzer: rust-analyzer 1.100.1 (20ddd01 2026-11-25) | bacon-ls: not found

== Startup (ms, real TUI in a tmux pty) ==
  first run, cold cache: NVIM STARTED 20.8, ready 31.5
  no file      NVIM STARTED  11.4 (min 11.1, max 11.6, n=10)
  no file      UIEnter       14.0 (min 13.3, max 14.2, n=10)
  no file      VeryLazy fired  18.3 (min 18.0, max 18.6, n=10)
  no file      ready (VeryLazy plugins loaded) 19.0 (min 18.6, max 19.3, n=10)
  with .rs file NVIM STARTED  44.5 (min 43.4, max 55.5, n=10)
  with .rs file UIEnter       20.0 (min 19.1, max 23.8, n=10)
  with .rs file VeryLazy fired  50.2 (min 48.7, max 60.6, n=10)
  with .rs file ready (VeryLazy plugins loaded) 57.4 (min 55.5, max 69.4, n=10)

== Plugins (lazy.nvim) ==
  plugins 27.0, loaded once the config is up (after VeryLazy) 3.0; after opening a .rs file: 8.0; sum of load times 3.3 ms
  slowest to load (ms, all phases):
    lazy.nvim                              2.6  (init.lua)
    ui                                     0.7  (start)
    NvChad                                 0.0  (start)
  loaded by opening a .rs file (top):
    nvim-lspconfig                        13.5
    nvim-web-devicons                      3.9
    indent-blankline.nvim                  3.4
    gitsigns.nvim                          2.8
    nvim-treesitter                        1.9
  clipboard: provider=tmux, vim.o.clipboard="unnamedplus"

== LSP on netwatch ==
  clients attached (ms after :edit): { rust_analyzer = 43.4 }
  server binaries: { rust_analyzer = "/usr/lib/rustup/bin/rust-analyzer" } | rust-analyzer version run: rust-analyzer 1.100.1 (20ddd01 2026-11-25)
  settled after (ms, quiet 3 s)    : 2603.8
  idle RSS MB: total 918.0, nvim 23.2; by process: { nvim = 23.2, ["rust-analyzer"] = 833, ["rust-analyzer-p"] = 61.8 }
  idle CPU (% of 1 core, 10.0s window): total 0.0; nvim 0.0; { nvim = 0, ["rust-analyzer"] = 0, ["rust-analyzer-p"] = 0 }
  RSS MB after the trials: total 928.9
  edit -> first matching diagnostic (ms; per cell: fastest source overall / per client):
    ra      type   first=19.6      rust_analyzer 19.6 [5/5]
    ra      save   first=22.1      rust_analyzer 22.1 [5/5]
    clippy  type   first=none      no diagnostic within 20000 ms
    clippy  save   first=none      no diagnostic within 20000 ms

== Large file (40013.0 lines, 0.9 MB, outside a crate) ==
  open: 29.5 ms | max main-loop stall while idle 5 s: 5.0 ms | clients: { "rust_analyzer" } | treesitter hl: false | bigfile mode: false | filetype=rust
  ops (ms, each ends with :redraw to a tmux pty): goto_end 4.4 | goto_start 1.1 | jump_20000_lines 4.2 | search 5.9 | page_down_x200 119.5 | edit_middle 44.7 | write 7.3
  RSS MB: before open 16.2, after open 889.7, after ops 894.0

== Large file (100003.0 lines, 2.1 MB, outside a crate) ==
  open: 34.4 ms | max main-loop stall while idle 5 s: 20.8 ms | clients: { "rust_analyzer" } | treesitter hl: false | bigfile mode: false | filetype=rust
  ops (ms, each ends with :redraw to a tmux pty): goto_end 4.8 | goto_start 1.1 | jump_20000_lines 4.3 | search 10.8 | page_down_x200 123.2 | edit_middle 34.2 | write 13.5
  RSS MB: before open 17.2, after open 912.5, after ops 919.3

```

## Limits (not measured, or only partly)

- Linux only (reads `/proc`); one machine, one run of this script; load average at start is above.
- Startup is measured in a tmux pty: it includes exec and the terminal protocol handshake of nvim, but not the terminal emulator's own time to first paint.
- The demo crate has two source files. Memory, indexing time and clippy time on a large workspace are not covered.
- A diagnostic cell reads `none` when no matching diagnostic arrived within 20 s; it does not say the config could not be set up to produce one.
- Large-file numbers are for a file outside a Cargo crate, generated by the harness.
