#!/usr/bin/env bash
# examples/solid in headless Chromium with WebGPU (SwiftShader): the depth test (a near cube
# hides a far one), seven indexed draws a frame, at most 2 allocations a turn
# (tests/solid/solid_web.mjs).
# Usage: tests/solid/run.sh [checkout] [frames]. The checkout is a roc-boink checkout whose web
# hosts are built (`zig build host`), with its tools/ (node, Playwright, Chromium). It defaults to
# .tmp/roc-boink; a given one is linked there. Frames: 2000.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
boink=${1:-.tmp/roc-boink}
frames=${2:-2000}
mkdir -p .tmp/solid .tmp/cache
. tests/checkout.sh
checkout "$boink" solid
roc=${ROC:-$root/tools/roc/roc}
[ -d "$boink/platforms/web/targets/wasm32" ] || { echo "solid: $boink has no built web host (zig build host)" >&2; exit 2; }
export XDG_CACHE_HOME=$root/.tmp/cache
# -j1: nightly-2026-12-16 can segfault when its threads lower with --specialize=yes.
out=$(cd .tmp && "$roc" build -j1 --specialize=yes --opt=speed --target=wasm32 --wasm-stack-size=1048576 --no-cache --output="$root/.tmp/solid/solid.wasm" ../examples/solid/app.roc 2>&1) || true
grep -q '^0 errors and 0 warnings' <<< "$out" || { echo "$out" >&2; echo "solid: the example did not build" >&2; exit 1; }
export PW="$boink/tools/playwright/node_modules/playwright/index.mjs" PLAYWRIGHT_BROWSERS_PATH="$boink/tools/ms-playwright"
"$node" tests/solid/solid_web.mjs "$boink" .tmp/solid/solid.wasm "$frames"
