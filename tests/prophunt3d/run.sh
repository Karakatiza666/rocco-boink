#!/usr/bin/env bash
# examples/prophunt3d in headless Chromium (WebGPU on SwiftShader), on a check build of the
# roc-boink web host (tests/prophunt3d/prophunt3d_web.mjs). Four runs of a fresh page each:
#   local     one gameplay world in a Worker, scripted keys and mouse look, drawn by Solid: the
#             depth probe at the start, at most 2 allocations a turn
#   lockstep  two peers over a loopback: the state hashes are equal in every step
#   server    a client and a server with a delay: the client corrects from snapshots
#   nogpu     local play with no WebGPU: the effects world runs on the CPU, nothing is drawn
# Usage: tests/prophunt3d/run.sh [checkout] [turns] [runs...]. The checkout is a roc-boink checkout
# whose web hosts are built (`zig build host`), with its tools/ (node, Playwright, Chromium). It
# defaults to .tmp/roc-boink; a given one is linked there.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
boink=${1:-.tmp/roc-boink}
turns=${2:-1200}
shift $(( $# > 2 ? 2 : $# ))
runs=${*:-local lockstep server nogpu}
mkdir -p .tmp/prophunt3d .tmp/cache
. tests/checkout.sh
checkout "$boink" prophunt3d
roc=${ROC:-$root/tools/roc/roc}
[ -d "$boink/platforms/web/targets/wasm32" ] || { echo "prophunt3d: $boink has no built web host (zig build host)" >&2; exit 2; }
export XDG_CACHE_HOME=$root/.tmp/cache
# -j1: nightly-2026-12-16 can segfault when its threads lower with --specialize=yes.
out=$(cd .tmp && "$roc" build -j1 --specialize=yes --opt=speed --target=wasm32 --wasm-stack-size=1048576 --no-cache --output="$root/.tmp/prophunt3d/prophunt3d.wasm" ../examples/prophunt3d/app.roc 2>&1) || true
grep -q '^0 errors and 0 warnings' <<< "$out" || { echo "$out" >&2; echo "prophunt3d: the example did not build" >&2; exit 1; }
export PW="$boink/tools/playwright/node_modules/playwright/index.mjs" PLAYWRIGHT_BROWSERS_PATH="$boink/tools/ms-playwright"
fails=0
for run in $runs; do
	echo "== $run"
	"$node" tests/prophunt3d/prophunt3d_web.mjs "$boink" .tmp/prophunt3d/prophunt3d.wasm "$run" "$turns" || fails=$((fails + 1))
done
[ "$fails" = 0 ] || { echo "prophunt3d: $fails runs failed" >&2; exit 1; }
echo "prophunt3d: all runs passed"
