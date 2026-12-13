# Line number captures (2026-12-13)

A real Ghostty 1.4.0 window (`GDK_BACKEND=x11`, `--config-default-files=false`, font size 11, about 93 columns) running this config with Neovim 0.13.0 and copied plugin data, grabbed with `ffmpeg -f x11grab -window_id <id>`; the title bar is cropped off. The same throw-away crate in every shot, cursor on line 19. The breakpoint is real (`dap.toggle_breakpoint`), the "stopped" sign on line 16 and the warning on line 24 are placed by the capture script (no debug session was run), lines 9 to 12 are folded, line 35 differs from the git commit. See [../../line-numbers.md](../../line-numbers.md).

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
