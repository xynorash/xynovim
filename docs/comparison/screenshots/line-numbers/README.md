# Line number captures (2026-12-13)

A real Ghostty 1.4.0 window (`GDK_BACKEND=x11`, `--config-default-files=false`, font size 11, about 93 columns) running this config with Neovim 0.13.0 and copied plugin data, grabbed with `ffmpeg -f x11grab -window_id <id>`; the title bar is cropped off. The mode captures use the same throw-away crate, cursor on line 19: the breakpoint is real (`dap.toggle_breakpoint`), the "stopped" sign on line 16 and the warning on line 24 are placed by the capture script, lines 9 to 12 are folded, line 35 differs from the git commit. The code starts in the same column in all of them. See [../../line-numbers.md](../../line-numbers.md).

| Mode | Island Dark | Island Light |
| --- | --- | --- |
| `both` (default) | `both-dark.png` | `both-light.png` |
| `hybrid` | `hybrid-dark.png` | `hybrid-light.png` |
| `relative` | `relative-dark.png` | `relative-light.png` |
| `absolute` | `absolute-dark.png` | `absolute-light.png` |
| `interval` | `interval-dark.png` | `interval-light.png` |
| `off` | `off-dark.png` | `off-light.png` |
| `hybrid` in insert mode | `hybrid-insert-dark.png` | |
| `both`, high contrast | `both-high-contrast-dark.png` | |

| Situation | File |
| --- | --- |
| A real codelldb session stopped on line 18, which also carries mark `a` (the mark is drawn instead of the DapStopped arrow) | `stop-mark-dark.png`, `stop-mark-light.png`, `stop-mark-high-contrast-dark.png` |
| `:Gitsigns diffthis HEAD` at 93 columns (`both` is `hybrid` in each half; the revision buffer on the left) | `diffthis-dark.png`, `diffthis-light.png` |
| A normal file above a 2.4 MB file (Snacks' `bigfile`) | `bigfile-dark.png` |
| Real rust-analyzer and bacon-ls diagnostics (E0308 on line 31) next to a git change mark on line 26, captured after `feat/line-numbers` was merged with `fix/nvim-0.13` and the sandbox pin (95 columns, its own throw-away crate) | `diagnostics-dark.png` |

Measured in the stopped-line captures (digit ink against the band): Island Dark 6.04:1 (without the fix the verifier measured 1.66:1), high contrast 7.91:1, Island Light 13.88:1.
