#!/usr/bin/env bash
# examples/cloth in headless Chromium (WebGPU on SwiftShader), on a check build of the roc-boink
# web host (tests/cloth/cloth_web.mjs): the curtain is drawn from the cloth buffers and moves, the
# frame dispatches compute and draws the mesh, at most 2 allocations a frame, and the command list
# keeps its place.
# Usage: tests/cloth/run.sh [checkout] [frames]. The checkout is a roc-boink checkout of the
# commit in .roc-boink-version whose web hosts are built (`zig build host`), with its tools/ (node,
# Playwright, Chromium). It defaults to .tmp/roc-boink; a given one is linked there.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
boink=${1:-.tmp/roc-boink}
frames=${2:-600}
mkdir -p .tmp/cloth .tmp/cache
. tests/checkout.sh
checkout "$boink" cloth
roc=${ROC:-$root/tools/roc/roc}
[ -d "$boink/platforms/web/targets/wasm32" ] || { echo "cloth: $boink has no built web host (zig build host)" >&2; exit 2; }
export XDG_CACHE_HOME=$root/.tmp/cache
# -j1: nightly-2026-12-16 can segfault when its threads lower with --specialize=yes.
out=$(cd .tmp && "$roc" build -j1 --specialize=yes --opt=speed --target=wasm32 --wasm-stack-size=1048576 --no-cache --output="$root/.tmp/cloth/cloth.wasm" ../examples/cloth/app.roc 2>&1) || true
grep -q '^0 errors and 0 warnings' <<< "$out" || { echo "$out" >&2; echo "cloth: the example did not build" >&2; exit 1; }
export PW="$boink/tools/playwright/node_modules/playwright/index.mjs" PLAYWRIGHT_BROWSERS_PATH="$boink/tools/ms-playwright"
"$node" tests/cloth/cloth_web.mjs "$boink" .tmp/cloth/cloth.wasm "$frames"
