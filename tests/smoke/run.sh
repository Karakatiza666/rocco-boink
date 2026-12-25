#!/usr/bin/env bash
# examples/smoke in headless Chromium with WebGPU (SwiftShader): the grid fluid steps and draws
# on the GPU, a drag adds smoke, at most 2 allocations a turn (tests/smoke/smoke_web.mjs).
# Usage: tests/smoke/run.sh [checkout] [frames]. The checkout is a roc-boink checkout whose web
# hosts are built (`zig build host`), with its tools/ (node, Playwright, Chromium). It defaults to
# .tmp/roc-boink; a given one is linked there. Frames: 1000.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
boink=${1:-.tmp/roc-boink}
frames=${2:-1000}
mkdir -p .tmp/smoke .tmp/cache
. tests/checkout.sh
checkout "$boink" smoke
roc=${ROC:-$root/tools/roc/roc}
[ -d "$boink/platforms/web/targets/wasm32" ] || { echo "smoke: $boink has no built web host (zig build host)" >&2; exit 2; }
export XDG_CACHE_HOME=$root/.tmp/cache
# The check builds a copy with 128 by 96 cells: the counts of the example are for a hardware GPU.
trap 'rm -f examples/smoke/ci.roc' EXIT
sed -e 's/^cols = .*/cols = 128/' -e 's/^rows = .*/rows = 96/' examples/smoke/app.roc > examples/smoke/ci.roc
# -j1: nightly-2026-12-16 can segfault when its threads lower with --specialize=yes.
out=$(cd .tmp && "$roc" build -j1 --specialize=yes --opt=speed --target=wasm32 --wasm-stack-size=1048576 --no-cache --output="$root/.tmp/smoke/smoke.wasm" ../examples/smoke/ci.roc 2>&1) || true
grep -q '^0 errors and 0 warnings' <<< "$out" || { echo "$out" >&2; echo "smoke: the example did not build" >&2; exit 1; }
export PW="$boink/tools/playwright/node_modules/playwright/index.mjs" PLAYWRIGHT_BROWSERS_PATH="$boink/tools/ms-playwright"
"$node" tests/smoke/smoke_web.mjs "$boink" .tmp/smoke/smoke.wasm "$frames"
