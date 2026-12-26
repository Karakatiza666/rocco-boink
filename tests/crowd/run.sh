#!/usr/bin/env bash
# examples/crowd in headless Chromium (WebGPU on SwiftShader), on a check build of the roc-boink
# web host (tests/crowd/crowd_web.mjs): the agents move toward their goals, a click moves a goal
# and puts a wall, a frame makes at most 2 allocations, and the command list keeps its place.
# Usage: tests/crowd/run.sh [checkout] [steps]. The checkout is a roc-boink checkout of the
# commit in .roc-boink-version whose web hosts are built (`zig build host`), with its tools/ (node,
# Playwright, Chromium). It defaults to .tmp/roc-boink; a given one is linked there.
# It builds a copy of the app with a maze of scale 1, 300 agents of each goal and speed 5:
# SwiftShader is too slow for the 8,192 agents of the app.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
boink=${1:-.tmp/roc-boink}
frames=${2:-450}
mkdir -p .tmp/crowd .tmp/cache
. tests/checkout.sh
checkout "$boink" crowd
roc=${ROC:-$root/tools/roc/roc}
[ -d "$boink/platforms/web/targets/wasm32" ] || { echo "crowd: $boink has no built web host (zig build host)" >&2; exit 2; }
export XDG_CACHE_HOME=$root/.tmp/cache
# -j1: nightly-2026-12-16 can segfault when its threads lower with --specialize=yes.
# The copy must be beside the app, for its relative imports.
app=examples/crowd/.check.roc
trap 'rm -f "$root/$app"' EXIT
sed -e 's/^scale = 4$/scale = 1/' -e 's/^per_goal = 4092$/per_goal = 300/' -e 's/^\tspeed: 10,$/\tspeed: 5,/' examples/crowd/app.roc > "$app"
grep -q '^scale = 1$' "$app" || { echo "crowd: a size line of the app changed" >&2; exit 1; }
grep -q '^per_goal = 300$' "$app" || { echo "crowd: a size line of the app changed" >&2; exit 1; }
grep -q 'speed: 5,' "$app" || { echo "crowd: a size line of the app changed" >&2; exit 1; }
out=$(cd .tmp && "$roc" build -j1 --specialize=yes --opt=speed --target=wasm32 --wasm-stack-size=1048576 --no-cache --output="$root/.tmp/crowd/crowd.wasm" "../$app" 2>&1) || true
grep -q '^0 errors and 0 warnings' <<< "$out" || { echo "$out" >&2; echo "crowd: the example did not build" >&2; exit 1; }
export PW="$boink/tools/playwright/node_modules/playwright/index.mjs" PLAYWRIGHT_BROWSERS_PATH="$boink/tools/ms-playwright"
"$node" tests/crowd/crowd_web.mjs "$boink" .tmp/crowd/crowd.wasm "$frames"
