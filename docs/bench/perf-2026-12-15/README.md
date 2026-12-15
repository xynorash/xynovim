# Startup work after the first paint, 2026-12-15

What was measured: `scripts/bench/bench.sh --only startup,lsp,large -n 10 --trials 5`, the same demo crate, on the same machine (Ryzen 7 5800X, Linux 7.3.8, Neovim 0.13.0), alternating the tree before this change (`13674ea8`, "before") and after it (`next`, "after"): before, after, before, after. **The machine was not quiet**: other work on it gave load averages of 3.4, 2.2, 0.8 and 1.5 at the four starts, so absolute numbers are higher than in [compare-2026-12-13](../compare-2026-12-13/README.md) (no-file UIEnter 42 ms there, 41 to 47 here). Only the alternating pairs are comparable. Raw data: `before-1.json`, `before-2.json`, `after-1.json`, `after-2.json`. Times are ms, each cell is the median of 10 starts (5 trials for diagnostics) of the two runs, shown as run 1 / run 2.

| Measure | before | after |
|---|---|---|
| Start with a `.rs` file: `UIEnter` | 209.1 / 202.2 | **72.7 / 76.7** |
| Start with a `.rs` file: ready (all `VeryLazy` plugins loaded) | 321.2 / 309.3 | 285.8 / 293.5 |
| Start with no file: `UIEnter` | 47.3 / 41.6 | 42.5 / 42.8 |
| Start with no file: ready | 96.6 / 82.1 | 82.7 / 83.8 |
| Cold first run, `NVIM STARTED` | 89.7 / 77.8 | 78.3 / 77.1 |
| rust-analyzer type error shown, while typing | 29.8 / 28.6 | 29.1 / 28.6 |
| rust-analyzer type error shown, after `:write` | 40.8 / 29.3 | 31.6 / 30.7 |
| Clippy lint shown, while typing | 578.2 / 574.6 | 569.3 / 568.6 |
| Clippy lint shown, after `:write` | 570.5 / 571.5 | 570.2 / 568.7 |
| Neovim RSS with a `.rs` file, idle (MB) | 61.5 / 62.5 | 61.1 / 61.2 |
| Idle CPU of Neovim (% of one core) | 0.6 / 0.5 | 0.5 / 0.6 |
| 40k-line file: first `:edit` right after startup | 143.7 / 156.5 | 134.0 / 134.4 |
| 40k-line file: longest stall in 5 s idle | 121.0 / 121.9 | 112.7 / 116.2 |
| 40k-line file: 200 page-downs | 502.4 / 474.4 | 464.5 / 473.1 |
| 40k-line file: edit in the middle | 18.3 / 20.5 | 17.7 / 17.7 |

## What changed

- **A file named on the command line no longer holds up the first screen.** In a terminal UI, lazy.nvim's `BufReadPre` / `BufReadPost` loads (lspconfig + mason, gitsigns, autotag, treesitter-context, lint, todo-comments), LazyVim's treesitter `FileType` handler (indents, folds, highlighter), snacks' `quickfile` and the snacks indent guides ran before `UIEnter`. `lua/config/ts_defer.lua` records those events, lets the UI come up, and replays them right after `UIEnter` (lazy's own handlers are fired for the recorded buffers, and the plugins they load get the `FileType` / `BufEnter` / `BufWinEnter` that already happened). Headless runs, and every file opened later, behave as before. The settled state is the same: `tests/startup-deferral_spec.lua` starts the editor in tmux with and without the deferral and compares the loaded plugins, the highlighter, indent guides, `indentexpr`, `foldmethod` and the number of buffer-local mappings after a few seconds. Switch off with `vim.g.xynovim_ts_defer = false`.
- **Not faster, and said so:** the "ready" time of the `.rs` start only fell by 10 to 30 ms. The deferred work (60 ms of tree-sitter query compilation for Rust, 22 ms of lspconfig + mason, the rest) still runs, now after the first screen instead of before it; what the user gains is a screen that is up about 130 ms sooner, while input typed in the next 100 ms waits for that work.
- **With no file named, the Rust queries and lspconfig are prepared in idle time** (`config.ts_defer.prewarm`, 400 ms after `VeryLazy`, one query per event-loop turn, `vim.g.xynovim_ts_prewarm = false` to stop): compiling the Rust highlights / injections / indents / folds queries is 60 ms of CPU inside tree-sitter and lspconfig + mason 22 ms, all of which the first `:edit main.rs` used to pay. In a tmux session with 1.5 s between startup and the first `:edit` of the 40 000-line file the first open fell from 133 ms to 44 ms (3 openings of the same file: 133 / 30 / 21 before, 46 / 27 / 22 after). **The bench's `large` mode does not see this**: its probe opens the file about 20 ms after `VeryLazy`, before the idle work has run, so its first-open number (134 against 144 to 157 ms) only shows the smaller changes.

## Still behind, and why

- **No file, `UIEnter`** (42 ms against NvChad 14 and LazyVim 21 on 2026-12-13): lazy.nvim's own set-up is 13 to 15 ms, 70 plugin specs are evaluated, `xyno-rust.nvim` (the supervision and statusline autocmds have to exist from startup) loads its modules for 3 to 5 ms, the colour scheme 2 ms. None of it is one thing to defer; this change does not touch it.
- **A `.rs` file, `UIEnter`** is 73 to 77 ms here against NvChad's 20 on the earlier run: the Rust ftplugins (`rust.vim`, rustaceanvim, `after/ftplugin/rust.lua` with the spell file) and the syntax file still run before the first screen.
- **Neovim memory** (61 MB with a `.rs` file open, 31 MB with none; Lua heap 9 MB / 15 MB) is unchanged: the plugins are the same plugins.
- **Idle CPU** (0.5 %): three timers that belong to upstream plugins wake the editor about 100 times a second: lualine's 16 ms refresh checker, which-key's 50 ms mode poll and snacks' 50 ms statuscolumn cache clear. Letting lualine's checker read its queue in the timer callback instead of scheduling a call made no measurable difference (the wake-up itself costs more than the call) and moved a highlight spec, so it was dropped; the options that would help (`refresh.refresh_time` of lualine, `statuscolumn.refresh` of snacks) trade latency for it and were not changed.
- **rust-analyzer type error** (29 ms): measured in a tmux session, the `didChange` goes out 1.2 ms after the edit and the diagnostic arrives 14 to 28 ms later (rust-analyzer's own time, noisy under load); nothing in the editor's path was found to remove.
- **The 40k-line file**: the longest stall after opening (113 to 116 ms) is the tree-sitter parse of the whole file (130 ms of samples) and the `didOpen` write of the text to rust-analyzer (81 ms of samples). NvChad does neither for this file, so this row compares different work.
