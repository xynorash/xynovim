# Line numbers compared

Sources read on 2026-12-13. "Documented" means what the linked page or source file lists; an option that page does not mention may still exist elsewhere (a plugin or extension), and where one is known it is named.

## What xynovim does (`lua/config/line_numbers.lua`)

Six modes (`both` default, `hybrid`, `relative`, `absolute`, `interval`, `off`), switching to absolute in insert mode and unfocused windows for `hybrid` / `relative` (and optionally on the `:` command line), a fixed six-digit number column, a saved choice, code windows only. Asserted on the screen grid in `tests/line-numbers_spec.lua`; captures from a real Ghostty 1.4.0 window in [screenshots/line-numbers](screenshots/line-numbers/).

## Others

| Editor / plugin | Documented | Source |
| --- | --- | --- |
| VS Code | `editor.lineNumbers` renders `off`, `relative` (the cursor line shows its absolute number), `interval` (every 10th, the cursor line and the last line) or plain numbers; `lineNumbersMinChars` defaults to 5. No side-by-side branch in the renderer; a third-party extension offers two columns ([vscode-double-line-numbers](https://github.com/slhsxcmy/vscode-double-line-numbers/), not tried). | [lineNumbers.ts](https://github.com/microsoft/vscode/blob/main/src/vs/editor/browser/viewParts/lineNumbers/lineNumbers.ts), [editorOptions.ts](https://github.com/microsoft/vscode/blob/main/src/vs/editor/common/config/editorOptions.ts) |
| RustRover / JetBrains IDEs | Settings, Editor, General, Appearance: Absolute, Relative, Hybrid. The page read is IntelliJ IDEA's (the same platform); no RustRover page listing the modes was found, and no IDE was run. | [Editor gutter](https://www.jetbrains.com/help/idea/editor-gutter.html) |
| Zed | `relative_line_numbers`: `disabled` (default), `enabled`, `wrapped` (wrapped screen lines are counted too); Vim mode `toggle_relative_line_numbers`: relative in normal, absolute in insert mode; `gutter.min_line_number_digits` 4. | [all settings](https://zed.dev/docs/reference/all-settings), [vim.md](https://github.com/zed-industries/zed/blob/main/docs/src/vim.md), [default.json](https://github.com/zed-industries/zed/blob/main/assets/settings/default.json) |
| Helix | `line-number`: `absolute` (default) or `relative`, which shows absolute numbers when unfocused or in insert mode; `gutters.line-numbers.min-width` 3. | [editor.md](https://docs.helix-editor.com/editor.html) |
| LazyVim | `relativenumber = true` with the snacks statuscolumn (hybrid), `<leader>uL` toggles relative numbers, `<leader>ul` all numbers. No insert-mode or focus switching in its config files. | [options.lua](https://github.com/LazyVim/LazyVim/blob/main/lua/lazyvim/config/options.lua), the installed copy pinned by `lazy-lock.json` |
| statuscol.nvim | A builder for the status column; its `lnumfunc` follows `number` / `relativenumber`. Two columns are possible with a segment you write yourself. | [README](https://github.com/luukvbaal/statuscol.nvim) |
| nvim-numbertoggle | Switches `relativenumber` off in insert mode, command line, unfocused windows and when Neovim loses focus. No options. | [numbertoggle.lua](https://github.com/sitiom/nvim-numbertoggle/blob/main/plugin/numbertoggle.lua) |

## Where it stands

| Item | Status | Against |
| --- | --- | --- |
| Absolute and relative side by side, built in and the default | ahead | Helix, Zed, the JetBrains options, VS Code itself (an extension can), LazyVim's defaults; statuscol.nvim users can build it |
| Absolute / relative / hybrid | level | all of the above |
| Interval | level with VS Code | not among the documented options of Helix, Zed, JetBrains |
| Absolute in insert mode and unfocused windows | level | Helix (built in), nvim-numbertoggle; Zed documents the insert half |
| Counting wrapped screen lines | behind | Zed's `wrapped`; here the distance counts buffer lines, which is what a count like `7j` moves by |
