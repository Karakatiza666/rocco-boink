#!/usr/bin/env bash
# examples/phys in headless Chromium: the physics world runs in a real Web Worker and gives the
# same bits as the world on the main thread (tests/phys/phys_web.mjs).
# Usage: tests/phys/run.sh [checkout]. The checkout is a roc-boink checkout of the branch
# rocco-boink whose web hosts are built (`zig build host`), with its tools/ (node, Playwright,
# Chromium). It defaults to .tmp/roc-boink; a given one is linked there.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
boink=${1:-.tmp/roc-boink}
mkdir -p .tmp/phys .tmp/cache
if [ "$boink" != .tmp/roc-boink ]; then
	ln -sfn "$(cd "$boink" && pwd)" .tmp/roc-boink
fi
boink=$(cd .tmp/roc-boink && pwd -P)
roc=${ROC:-$root/tools/roc/roc}
[ -d "$boink/platforms/web/targets/wasm32" ] || { echo "phys: $boink has no built web host (zig build host)" >&2; exit 2; }
export XDG_CACHE_HOME=$root/.tmp/cache
out=$(cd .tmp && "$roc" build --specialize=yes --opt=speed --target=wasm32 --wasm-stack-size=1048576 --no-cache --output="$root/.tmp/phys/phys.wasm" ../examples/phys/app.roc 2>&1) || true
grep -q '^0 errors and 0 warnings' <<< "$out" || { echo "$out" >&2; echo "phys: the example did not build" >&2; exit 1; }
export PW="$boink/tools/playwright/node_modules/playwright/index.mjs" PLAYWRIGHT_BROWSERS_PATH="$boink/tools/ms-playwright"
"$boink/tools/node/bin/node" tests/phys/phys_web.mjs "$boink" .tmp/phys/phys.wasm
