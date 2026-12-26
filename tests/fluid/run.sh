#!/usr/bin/env bash
# examples/fluid in headless Chromium (WebGPU on SwiftShader), on a check build of the roc-boink
# web host (tests/fluid/fluid_web.mjs): the water of the dam break moves and draws on the GPU, a
# frame makes at most 2 allocations, and the command list keeps its place.
# Usage: tests/fluid/run.sh [checkout] [frames]. The checkout is a roc-boink checkout whose web
# hosts are built (`zig build host`), with its tools/ (node, Playwright, Chromium). It defaults to
# .tmp/roc-boink; a given one is linked there. Frames: 300.
# It builds a copy of the app with a tank of scale 1 and 1,056 particles: SwiftShader is too slow
# for the 4,446 particles of the app.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
boink=${1:-.tmp/roc-boink}
frames=${2:-300}
mkdir -p .tmp/fluid .tmp/cache
. tests/checkout.sh
checkout "$boink" fluid
roc=${ROC:-$root/tools/roc/roc}
[ -d "$boink/platforms/web/targets/wasm32" ] || { echo "fluid: $boink has no built web host (zig build host)" >&2; exit 2; }
export XDG_CACHE_HOME=$root/.tmp/cache
# -j1: nightly-2026-12-16 can segfault when its threads lower with --specialize=yes.
# The copy must be beside the app, for its relative imports.
app=examples/fluid/.check.roc
trap 'rm -f "$root/$app"' EXIT
sed -e 's/^scale = 1.62$/scale = 1/' -e 's/nx: 13, ny: 19, nz: 18,/nx: 8, ny: 12, nz: 11,/' -e 's/^count = 4446$/count = 1056/' examples/fluid/app.roc > "$app"
grep -q '^scale = 1$' "$app" || { echo "fluid: a size line of the app changed" >&2; exit 1; }
grep -q 'nx: 8, ny: 12, nz: 11,' "$app" || { echo "fluid: a size line of the app changed" >&2; exit 1; }
grep -q '^count = 1056$' "$app" || { echo "fluid: a size line of the app changed" >&2; exit 1; }
out=$(cd .tmp && "$roc" build -j1 --specialize=yes --opt=speed --target=wasm32 --wasm-stack-size=1048576 --no-cache --output="$root/.tmp/fluid/fluid.wasm" "../$app" 2>&1) || true
grep -q '^0 errors and 0 warnings' <<< "$out" || { echo "$out" >&2; echo "fluid: the example did not build" >&2; exit 1; }
export PW="$boink/tools/playwright/node_modules/playwright/index.mjs" PLAYWRIGHT_BROWSERS_PATH="$boink/tools/ms-playwright"
"$node" tests/fluid/fluid_web.mjs "$boink" .tmp/fluid/fluid.wasm "$frames"
