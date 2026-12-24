#!/usr/bin/env bash
# examples/pile in headless Chromium (SwiftShader): the gameplay world in a real Web Worker
# gives the same bits as the world on the main thread, with the frame counters of the check host
# (tests/pile/pile_web.mjs).
# Usage: tests/pile/run.sh [checkout] [frames]. The checkout is a roc-boink checkout of the
# branch rocco-boink whose web hosts are built (`zig build host`), with its tools/ (node,
# Playwright, Chromium). It defaults to .tmp/roc-boink; a given one is linked there.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
boink=${1:-.tmp/roc-boink}
frames=${2:-2000}
mkdir -p .tmp/pile .tmp/cache
if [ "$boink" != .tmp/roc-boink ]; then
	ln -sfn "$(cd "$boink" && pwd)" .tmp/roc-boink
fi
boink=$(cd .tmp/roc-boink && pwd -P)
roc=${ROC:-$root/tools/roc/roc}
[ -d "$boink/platforms/web/targets/wasm32" ] || { echo "pile: $boink has no built web host (zig build host)" >&2; exit 2; }
export XDG_CACHE_HOME=$root/.tmp/cache
out=$(cd .tmp && "$roc" build --specialize=yes --opt=speed --target=wasm32 --wasm-stack-size=1048576 --no-cache --output="$root/.tmp/pile/pile.wasm" ../examples/pile/app.roc 2>&1) || true
grep -q '^0 errors and 0 warnings' <<< "$out" || { echo "$out" >&2; echo "pile: the example did not build" >&2; exit 1; }
export PW="$boink/tools/playwright/node_modules/playwright/index.mjs" PLAYWRIGHT_BROWSERS_PATH="$boink/tools/ms-playwright"
"$boink/tools/node/bin/node" tests/pile/pile_web.mjs "$boink" .tmp/pile/pile.wasm "$frames"
