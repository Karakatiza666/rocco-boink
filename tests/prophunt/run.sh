#!/usr/bin/env bash
# examples/prophunt in headless Chromium (WebGPU on SwiftShader), on a check build of the
# roc-boink web host (tests/prophunt/prophunt_web.mjs). Four runs of a fresh page each:
#   local     one gameplay world in a Worker, scripted keys
#   lockstep  two peers over a loopback: the state hashes are equal in every step
#   server    a client and a server with a delay: the client corrects from snapshots
#   nogpu     local play with no WebGPU: the effects world runs on the CPU
# Usage: tests/prophunt/run.sh [checkout] [turns] [runs...]. The checkout is a roc-boink checkout
# of the branch rocco-boink whose web hosts are built (`zig build host`), with its tools/ (node,
# Playwright, Chromium). It defaults to .tmp/roc-boink; a given one is linked there.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
boink=${1:-.tmp/roc-boink}
turns=${2:-1200}
shift $(( $# > 2 ? 2 : $# ))
runs=${*:-local lockstep server nogpu}
mkdir -p .tmp/prophunt .tmp/cache
if [ "$boink" != .tmp/roc-boink ]; then
	ln -sfn "$(cd "$boink" && pwd)" .tmp/roc-boink
fi
boink=$(cd .tmp/roc-boink && pwd -P)
roc=${ROC:-$root/tools/roc/roc}
[ -d "$boink/platforms/web/targets/wasm32" ] || { echo "prophunt: $boink has no built web host (zig build host)" >&2; exit 2; }
export XDG_CACHE_HOME=$root/.tmp/cache
out=$(cd .tmp && "$roc" build --specialize=yes --opt=speed --target=wasm32 --wasm-stack-size=1048576 --no-cache --output="$root/.tmp/prophunt/prophunt.wasm" ../examples/prophunt/app.roc 2>&1) || true
grep -q '^0 errors and 0 warnings' <<< "$out" || { echo "$out" >&2; echo "prophunt: the example did not build" >&2; exit 1; }
export PW="$boink/tools/playwright/node_modules/playwright/index.mjs" PLAYWRIGHT_BROWSERS_PATH="$boink/tools/ms-playwright"
fails=0
for run in $runs; do
	echo "== $run"
	"$boink/tools/node/bin/node" tests/prophunt/prophunt_web.mjs "$boink" .tmp/prophunt/prophunt.wasm "$run" "$turns" || fails=$((fails + 1))
done
[ "$fails" = 0 ] || { echo "prophunt: $fails runs failed" >&2; exit 1; }
echo "prophunt: all runs passed"
