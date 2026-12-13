# Running xynovim against the local plugin clones

`lazy-lock.json` pins every `xyno-*.nvim` plugin to a published commit. All nine (rust, imports, crates, macros,
new, guard, history, clipboard, sandbox) are pinned at the commits merged into their `main` branches (xyno-sandbox.nvim at
`266db2b`, which includes the policy preview), so work that exists only on a plugin's `dev` branch is not live in xynovim. To try unmerged work together (and to run the specs and benchmarks against it) point
xynovim at the clones:

```sh
export XYNOVIM_DEV_PLUGINS=~/projects/xyno-plugins   # the folder that holds xyno-rust.nvim, xyno-imports.nvim, ...
nvim                                                 # these clones are loaded, in place of ~/.local/share/nvim/lazy/xyno-*
```

or through the wrapper, which also prints what is checked out:

```sh
scripts/dev-plugins.sh status       # plugin, branch, last commit, "(uncommitted changes)"
scripts/dev-plugins.sh nvim         # nvim with the clones
scripts/dev-plugins.sh test         # scripts/test.sh with the clones (same arguments), e.g. test macros-deps clipboard
scripts/plugin-tests.sh              # each clone's own suite (nvim -l tests/run.lua), with the parsers, snacks.nvim, blink.cmp and auto-save.nvim of this install pointed at, so the specs that need them run instead of skipping
scripts/dev-plugins.sh bench        # scripts/bench/bench.sh with the clones
```

(`scripts/test.lua` works too: `XYNOVIM_DEV_PLUGINS=... nvim -l scripts/test.lua`.)

## What it does

`lua/config/lazy.lua` reads `XYNOVIM_DEV_PLUGINS`. If it names a directory, lazy.nvim's `dev` option is set to that
directory with the pattern `xynorash/xyno-`, so every `xynorash/xyno-*` plugin is loaded from `<dir>/<plugin name>`
(`<dir>/xyno-rust.nvim`, ...). A plugin without a clone there falls back to the normal checkout. If the variable is
unset (the default) nothing changes; if it names something that is not a directory you get one warning and the pinned
plugins.

- Nothing is fetched, installed, pushed or changed: lazy treats the clones as local plugins and never runs `update`,
  `restore` or `clean` on them. The real install under `~/.local/share/nvim/lazy` is not read for these plugins.
- The clones are used as they are (whatever branch and working tree they have). Check with
  `scripts/dev-plugins.sh status`; a plugin on a feature branch or with uncommitted edits is tested like that.
- `lazy-lock.json` is not rewritten by a dev run. The specs that compare the install with the lockfile
  (`startup-and-options`) skip the plugins that are local clones.

## Making the dev work the pinned version

Done for all nine plugins (the lock holds their merged `main` commits, or for rust, sandbox, guard, clipboard and history the head of their `next` branch until that pull request is merged; `nvim --headless "+Lazy! restore" +qa` brings an older install onto them). For the next merge, move the lockfile with the commands below (run by you; they fetch from GitHub and
write `lazy-lock.json`, so they are not part of the dev mode). Commit the changed lock lines in this repository.

```sh
unset XYNOVIM_DEV_PLUGINS
nvim --headless "+Lazy! update xyno-rust.nvim xyno-imports.nvim xyno-macros.nvim xyno-crates.nvim xyno-history.nvim xyno-sandbox.nvim xyno-clipboard.nvim xyno-guard.nvim xyno-new.nvim" +qa
git diff lazy-lock.json
```

To put the install back on the lockfile (also fixes any drift the `lazy-lock.json` spec reports):

```sh
nvim --headless "+Lazy! restore" +qa
```

## Specs that need the dev versions

A few specs check behaviour that only exists on the plugins' `dev` branches (the OSC 52 fallback in
`clipboard-e2e`, the xyno-sandbox policy preview in `agent-99-guard`, ...). With the pinned plugins of the 2026-11-13 run they skipped with a
message that names `XYNOVIM_DEV_PLUGINS`; since the lock moved to the merged commits (the xyno-sandbox one included) they
run in the default mode. On an install older than the lock they still skip, with a message that says to run `Lazy! restore`.

## Results of the integration run (2026-11-13)

(Measured before the lock moved to the merged plugin commits: the "pinned" rows are the old pins. They are not re-measured here.)

Same machine, `scripts/test.sh` (pinned plugins) against `scripts/dev-plugins.sh test` (clones on `dev`), 64 spec files each, one whole-suite run per mode:

| Mode | Passed | Failed | Skipped | Time |
|---|---|---|---|---|
| pinned (`lazy-lock.json`) | 1368 | 1 (README spec count, fixed) | 43 | 660 s |
| dev clones | 1386 | 1 (same) | 25 | 666 s |

The 18 extra passes in dev mode (the 18 skips that turn into runs) are the specs of the newer plugin features that skip against the pinned plugins. The run of 2026-11-12 (49 files: 1137 and 1185 passed, 1 failed each) failed `startup-and-options` on 10 installed plugins that were off the lockfile; on 2026-11-13 the installed plugins are at the pinned commits again and the check passes (I did not run `Lazy restore`; if it fails on your install, `nvim --headless "+Lazy! restore" +qa` is the fix and is yours to run).

Specs that failed in an earlier full dev run and were fixed or are load-dependent: `agent-99-guard` (the plugin now starts `/usr/bin/env` and `/usr/bin/bwrap` by absolute path; the spec compares base names), `debug-values` (a Noice notice raced the notify capture; the spec now looks for its message among the captured ones) and `keymaps-rust` "rv extracts into a variable" (timed out once under load, passed in the final run and in two reruns). Specs that skip against the pinned plugins with a message naming `XYNOVIM_DEV_PLUGINS`: `rust-ide-features` (run configurations, the code-action menu, organize on save), the real-popup checks of `ui-community`, the policy-preview and checkpoint specs of `agent-99-guard`, the OSC 52 fallback in `clipboard-e2e`. Each clone's own suite (`nvim -l tests/run.lua`): clipboard 41, crates 113, guard 63, history 158, imports 67, macros 283, new 230, rust 405, sandbox 897 passed, none failed (sandbox: 1 expected failure).
