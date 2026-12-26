#!/usr/bin/env bash
# examples/rays in headless Chromium (WebGPU on SwiftShader), on a check build of the roc-boink
# web host (tests/rays/rays_web.mjs): the boxes move, the tree and the rays run on the GPU, hits
# come back, the boxes, markers and lines draw, and the allocations of a frame stay small. It
# builds a copy of the app with 500 boxes, 256 rays and a canvas 300 pixels high: SwiftShader
# cannot keep up with the 16,384 boxes, 4,096 rays and 600 pixels of the app, and its queue of
# frames would grow without end.
# Usage: tests/rays/run.sh [checkout] [frames]. The checkout is a roc-boink checkout of the
# commit in .roc-boink-version whose web hosts are built (`zig build host`), with its tools/ (node,
# Playwright, Chromium). It defaults to .tmp/roc-boink; a given one is linked there.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
boink=${1:-.tmp/roc-boink}
frames=${2:-600}
mkdir -p .tmp/rays .tmp/cache
. tests/checkout.sh
checkout "$boink" rays
roc=${ROC:-$root/tools/roc/roc}
[ -d "$boink/platforms/web/targets/wasm32" ] || { echo "rays: $boink has no built web host (zig build host)" >&2; exit 2; }
export XDG_CACHE_HOME=$root/.tmp/cache
# -j1: nightly-2026-12-16 can segfault when its threads lower with --specialize=yes.
# The copy must be beside the app, for its relative imports.
app=examples/rays/.check.roc
trap 'rm -f "$root/$app"' EXIT
sed -e 's/^size = { boxes: 16384, side: 64 }$/size = { boxes: 500, side: 16 }/' -e 's/height: 600px; display: block/height: 300px; display: block/' examples/rays/app.roc > "$app"
grep -q '^size = { boxes: 500, side: 16 }$' "$app" || { echo "rays: the size line of the app changed" >&2; exit 1; }
out=$(cd .tmp && "$roc" build -j1 --specialize=yes --opt=speed --target=wasm32 --wasm-stack-size=1048576 --no-cache --output="$root/.tmp/rays/rays.wasm" "../$app" 2>&1) || true
grep -q '^0 errors and 0 warnings' <<< "$out" || { echo "$out" >&2; echo "rays: the example did not build" >&2; exit 1; }
export PW="$boink/tools/playwright/node_modules/playwright/index.mjs" PLAYWRIGHT_BROWSERS_PATH="$boink/tools/ms-playwright"
"$node" tests/rays/rays_web.mjs "$boink" .tmp/rays/rays.wasm "$frames"
