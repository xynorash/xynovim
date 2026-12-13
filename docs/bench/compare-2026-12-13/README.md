# xynovim against four Neovim starters, 2026-12-13

One machine (Ryzen 7 5800X, 16 threads, 16 GB, governor `powersave`, Linux 7.3.8, Neovim 0.13.0), one harness (`scripts/bench/bench.sh`, see [its README](../../../scripts/bench/README.md)), the same demo crate (two source files), each configuration with its own config, data, state and cache directories. The five runs were made one after another (start times 08:26 to 08:39 UTC), each started once the load average was below 0.6. The load each script recorded at its own start was 0.40 (xynovim), 0.50 (LazyVim), 0.64 (kickstart, above the 0.6 gate by then), 0.46 (AstroNvim) and 0.51 (NvChad).

**Measured revision:** xynovim is the branch `next` at `1ef98e8f` (line numbers and the Neovim 0.13 fixes on top of `main`), taken before PRs #12 to #17 and the plugin `next` branches were merged. These figures are not a measurement of the merged tree.

**Rust support in the other four** was added the way each project documents it: LazyVim's `lang.rust` extra, kickstart.nvim's `rust_analyzer` server entry, astrocommunity's `pack.rust`, and NvChad's `servers` list plus the Rust parser. kickstart ran the `rust-analyzer` that Mason installed (0.3.3146-standalone); the other four ran the rustup one (1.100.1).

Times are milliseconds, medians (startup: 10 runs, diagnostics: 5 trials); memory is MB of RSS. Lower is better. **Bold** is the best of the row.

| Measure | xynovim | LazyVim | kickstart | AstroNvim | NvChad | Where xynovim stands |
|---|---|---|---|---|---|---|
| Startup, no file (`NVIM STARTED`) | 38.3 | 21.0 | 44.6 | 36.2 | **11.4** | behind NvChad, LazyVim, AstroNvim |
| Startup, no file, plugins loaded | 71.4 | 46.6 | n/a | 49.5 | **19.0** | behind all three that report it |
| Startup, `.rs` file (`NVIM STARTED`) | 117.9 | 135.2 | 121.9 | 147.5 | **44.5** | behind NvChad |
| Startup, `.rs` file, plugins loaded | 197.6 | 184.3 | n/a | 191.3 | **57.4** | behind all three that report it |
| First run, cold cache, `NVIM STARTED` | 40.9 | 34.9 | 72.8 | 56.0 | **20.8** | behind NvChad, LazyVim |
| `rust-analyzer` attached after `:edit` | 153.1 | 143.2 | 77 | 150.5 | **43.4** | behind all four |
| Idle memory, all processes | **824.0** | 916.8 | 920.2 | 981.3 | 918.0 | **ahead of all four** |
| Idle memory, Neovim alone | 51.9 | 42.1 | 38.5 | 48.1 | **23.2** | behind all four |
| Memory after the diagnostic trials | 845.9 | 933.7 | **798.7** | 988.7 | 928.9 | behind kickstart |
| Idle CPU, % of one core | 0.4 | 0.2 | 0.1 | **0.0** | **0.0** | behind all four |
| Type error shown, while typing | 28.6 | 22.8 | **14.8** | 24.3 | 19.6 | behind all four |
| Type error shown, after `:write` | 30.3 | 32.8 | **17.8** | 32.1 | 22.1 | behind kickstart, NvChad |
| Clippy lint shown, while typing | **562.7** | none | none | none | none | **the only one that shows it** |
| Clippy lint shown, after `:write` | 563.8 | **183.6** | none | none | none | behind LazyVim |
| 40k-line file: open | 95.6 | 354.8 | 74.3 | 522.3 | **29.5** | behind NvChad, kickstart |
| 40k-line file: longest stall in 5 s idle | 106.6 | 275.1 | 127.3 | 542.2 | **5.0** | behind NvChad |
| 40k-line file: 200 page-downs | 352.1 | 645.2 | 403.0 | 1115.0 | **119.5** | behind NvChad |
| 40k-line file: edit in the middle | **20.9** | 205.1 | 166.9 | 186.4 | 44.7 | **ahead of all four** |
| 40k-line file: write | 9.0 | 110.2 | **7.0** | 117.5 | 7.3 | behind kickstart, NvChad |
| 40k-line file: tree-sitter highlighting | off | on | on | on | off | not the same work (see below) |
| 100k-line file: open | 49.0 | 40.5 | 81.0 | 1022.5 | **34.4** | behind NvChad, LazyVim |
| Plugins installed | 70 | 34 | n/a | 46 | 27 | |

## Reading the table

- **Clippy.** kickstart, AstroNvim and NvChad, set up as above, run no clippy: `none` means no clippy lint arrived within 20 s, so their rows are not a comparison of clippy speed. LazyVim's documented extra does run clippy on save, so that row is a real comparison, and xynovim is slower in it. Only xynovim showed a lint before the file was saved.
- **Large files do not do the same work.** On the 40k-line file xynovim and NvChad had tree-sitter highlighting off and the others on, which is part of any difference in open, stall and edit times. On the 100k-line file xynovim and LazyVim switched to big-file mode with no language server; kickstart, AstroNvim and NvChad attached `rust-analyzer`.
- **Total memory** is almost all `rust-analyzer` (703 MB under xynovim, 813 to 871 MB under the others), so it reflects each configuration's server settings more than Neovim; kickstart also ran a different `rust-analyzer` build.

## Limits

One run of the script per configuration on one machine; a demo crate of two files, so nothing here speaks about a large workspace (memory, indexing, clippy time). Startup is measured in a tmux pseudo-terminal and leaves out the terminal emulator's time to first paint. Raw data: `xynovim.json`, `lazyvim.json`, `kickstart.json`, `astronvim.json`, `nvchad.json`, each with a `.md` report next to it.
