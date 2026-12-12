#!/bin/sh
# Regenerates the captured test output the parser specs read, from tests/fixtures/nextest-ws with the real
# tools (cargo, cargo-nextest, script(1)). The flags are the ones lua/config/test_adapter.lua runs with.
# Temporary paths are replaced by /ws; durations, thread ids and run ids are whatever the run produced.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cp -r "$here/../nextest-ws" "$tmp/ws"
rm -rf "$tmp/ws/target"
cd "$tmp/ws"
export NEXTEST_HIDE_PROGRESS_BAR=1
unset NEXTEST_PROFILE CARGO_TARGET_DIR
flags="--workspace --no-fail-fast --status-level skip --failure-output immediate --success-output immediate"
clean() { sed "s|$tmp/ws|/ws|g; s|$HOME|/home/user|g; s|/tmp/rustdoctest[A-Za-z0-9]*|/tmp/rustdoctest|g"; }
cargo test --workspace --no-run -q
cargo nextest run $flags --color never 2>&1 | clean >"$here/nextest.txt" || true
cargo nextest run $flags --color never --profile ci 2>&1 | clean >"$here/nextest-ci.txt" || true
# as neotest records it: in a pty, with colours and terminal escapes
script -qfec "stty cols 100; cargo nextest run $flags" "$tmp/pty" >/dev/null 2>&1 || true
sed '1{/^Script started/d}; /^Script done/d' "$tmp/pty" | clean >"$here/nextest-pty.txt"
cargo test --workspace --no-fail-fast -- --show-output 2>&1 | clean >"$here/cargo-test-ws.txt" || true
# a run that never gets to the tests
printf '\npub fn broken() -> u32 {\n    "no"\n}\n' >>alpha/src/lib.rs
cargo nextest run $flags --color never 2>&1 | clean >"$here/nextest-build-error.txt" || true
