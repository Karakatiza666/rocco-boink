#!/usr/bin/env bash
# The B0 pass criteria of examples/rocks (tests/b0/rocks_web.mjs) on a roc-boink checkout whose
# web hosts are built (`zig build host` there), with its tools/ (node, Playwright, Chromium).
# Usage: tests/b0/run.sh [checkout] [frames]. The checkout defaults to .tmp/roc-boink (the path that
# examples/rocks/app.roc names, filled by scripts/fetch-roc-boink.sh); another one is linked there.
# Frames: 10000.
# Builds the game with --opt=speed (the pass run) and --opt=dev (counts logged only).
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
boink=${1:-.tmp/roc-boink}
frames=${2:-10000}
mkdir -p .tmp/b0 .tmp/cache
. tests/checkout.sh
checkout "$boink" b0
roc=${ROC:-$root/tools/roc/roc}
[ -d "$boink/platforms/web/targets/wasm32" ] || { echo "b0: $boink has no built web host (zig build host)" >&2; exit 2; }
export XDG_CACHE_HOME=$root/.tmp/cache
# -j1: nightly-2026-12-16 can segfault when its threads lower with --specialize=yes.
for opt in speed dev; do
	out=$(cd .tmp && "$roc" build -j1 --specialize=yes --opt=$opt --target=wasm32 --wasm-stack-size=1048576 --no-cache --output="$root/.tmp/b0/rocks-$opt.wasm" ../examples/rocks/app.roc 2>&1) || true
	grep -q '^0 errors and 0 warnings' <<< "$out" || { echo "$out" >&2; echo "b0: the game did not build ($opt)" >&2; exit 1; }
done
export PW="$boink/tools/playwright/node_modules/playwright/index.mjs" PLAYWRIGHT_BROWSERS_PATH="$boink/tools/ms-playwright"
"$node" tests/b0/rocks_web.mjs "$boink" .tmp/b0/rocks-speed.wasm "$frames"
[ -n "${B0_NO_DEV:-}" ] || "$node" tests/b0/rocks_web.mjs "$boink" .tmp/b0/rocks-dev.wasm 600 dev
