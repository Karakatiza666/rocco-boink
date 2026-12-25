#!/usr/bin/env bash
# examples/cull in headless Chromium with WebGPU (SwiftShader): the indirect draws of the culled
# lists show shapes, the count on the page matches the CPU frustum count of the same view, a turn
# changes it, at most 2 allocations a turn (tests/cull/cull_web.mjs).
# Usage: tests/cull/run.sh [checkout] [frames] [runs...]. The checkout is a roc-boink checkout
# whose web hosts are built (`zig build host`), with its tools/ (node, Playwright, Chromium). It
# defaults to .tmp/roc-boink; a given one is linked there. Frames: 600. Runs: `gpu` and `nogpu`
# (no WebGPU: the page shows a note and nothing is drawn).
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
boink=${1:-.tmp/roc-boink}
frames=${2:-600}
shift $(( $# < 2 ? $# : 2 ))
runs=${*:-gpu nogpu}
mkdir -p .tmp/cull .tmp/cache
. tests/checkout.sh
checkout "$boink" cull
roc=${ROC:-$root/tools/roc/roc}
[ -d "$boink/platforms/web/targets/wasm32" ] || { echo "cull: $boink has no built web host (zig build host)" >&2; exit 2; }
export XDG_CACHE_HOME=$root/.tmp/cache
# The check builds a copy with 8,192 shapes: the counts of the example are for a hardware GPU.
trap 'rm -f examples/cull/ci.roc' EXIT
sed -e 's/^count = .*/count = 8192/' -e 's/^columns = .*/columns = 91/' examples/cull/app.roc > examples/cull/ci.roc
# -j1: nightly-2026-12-16 can segfault when its threads lower with --specialize=yes.
out=$(cd .tmp && "$roc" build -j1 --specialize=yes --opt=speed --target=wasm32 --wasm-stack-size=1048576 --no-cache --output="$root/.tmp/cull/cull.wasm" ../examples/cull/ci.roc 2>&1) || true
grep -q '^0 errors and 0 warnings' <<< "$out" || { echo "$out" >&2; echo "cull: the example did not build" >&2; exit 1; }
export PW="$boink/tools/playwright/node_modules/playwright/index.mjs" PLAYWRIGHT_BROWSERS_PATH="$boink/tools/ms-playwright"
for run in $runs; do
	"$node" tests/cull/cull_web.mjs "$boink" .tmp/cull/cull.wasm "$run" "$frames"
done
