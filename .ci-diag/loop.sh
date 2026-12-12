#!/usr/bin/env bash
# TEMPORARY CI diagnostics for the theme-island hang (removed before merge).
# Runs the spec repeatedly, each time under gdb (our own child, so no sudo is needed),
# and stops at the first hang with the native and Lua stacks.
set -uo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
work=$(mktemp -d)
mkdir -p "$work/config"
ln -s "$repo" "$work/config/nvim"
export XDG_DATA_HOME=${XDG_DATA_HOME:-$HOME/.local/share}
export XDG_CONFIG_HOME=$work/config
export XYNO_TEST_SKIP_RUST=1
export XYNO_SPEC=$repo/tests/theme-island_spec.lua
nvim_bin=$(command -v nvim)
command -v gdb || { echo "no gdb on this runner"; }
end=$((SECONDS + ${DIAG_SECONDS:-900}))
i=0 hangs=0
while [ $SECONDS -lt $end ] && [ $hangs -lt 2 ]; do
  i=$((i + 1))
  export XDG_STATE_HOME=$work/$i/state XDG_CACHE_HOME=$work/$i/cache XYNO_TEST_TMP=$work/$i/tmp TMPDIR=$work/$i/tmp
  mkdir -p "$XDG_STATE_HOME" "$XDG_CACHE_HOME" "$TMPDIR"
  log=$work/$i.log
  cmd=("$nvim_bin" --headless --cmd "luafile $repo/.ci-diag/diag.lua" -S "$repo/tests/runner.lua")
  if command -v gdb >/dev/null 2>&1; then
    cmd=(gdb -q -batch -ex 'set print thread-events off' -ex 'handle SIGPIPE nostop noprint pass'
      -ex 'handle SIGTERM stop print nopass' -ex run
      -ex 'echo \n=== native stacks ===\n' -ex 'thread apply all bt' -ex kill --args "${cmd[@]}")
  fi
  "${cmd[@]}" </dev/null >"$log" 2>&1 &
  gpid=$!
  waited=0
  while kill -0 "$gpid" 2>/dev/null; do
    sleep 1
    waited=$((waited + 1))
    if [ $waited -eq 45 ]; then
      child=$(pgrep -P "$gpid" -x nvim | head -n1)
      child=${child:-$gpid}
      echo "iteration $i: no end after 45 s, gdb=$gpid nvim=$child"
      grep -E '^(Name|State|Threads)' "/proc/$child/status"
      kill -TERM "$child"
    fi
    if [ $waited -ge 120 ]; then
      kill -KILL "$gpid" 2>/dev/null
    fi
  done
  wait "$gpid"
  if [ $waited -ge 45 ] || ! grep -aq '^XYNO_RESULT passed=[0-9]* failed=0' "$log"; then
    hangs=$((hangs + 1))
    echo "================ iteration $i (${waited}s) ================"
    cat "$log"
  fi
  rm -rf "${work:?}/$i"
done
echo "diag: $i iterations, $hangs hung or failed"
rm -rf "$work"
[ $hangs -eq 0 ]
