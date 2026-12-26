#!/usr/bin/env bash
# examples/pile in headless Chromium (SwiftShader): the gameplay world in a real Web Worker
# gives the same bits as the world on the main thread, with the frame counters of the check host
# (tests/pile/pile_web.mjs). A second run has 2 fixed steps a frame (step_ns 8333333, latency
# Fixed(2)): a turn of more steps also allocates at most 2 times.
# Usage: tests/pile/run.sh [checkout] [frames]. The checkout is a roc-boink checkout of the
# commit in .roc-boink-version whose web hosts are built (`zig build host`), with its tools/ (node,
# Playwright, Chromium). It defaults to .tmp/roc-boink; a given one is linked there.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
boink=${1:-.tmp/roc-boink}
frames=${2:-2000}
mkdir -p .tmp/pile .tmp/cache
. tests/checkout.sh
checkout "$boink" pile
roc=${ROC:-$root/tools/roc/roc}
[ -d "$boink/platforms/web/targets/wasm32" ] || { echo "pile: $boink has no built web host (zig build host)" >&2; exit 2; }
export XDG_CACHE_HOME=$root/.tmp/cache
# The 2-step copy of the example, one folder deeper than examples/pile.
mkdir -p .tmp/pile/two
sed -e 's#"\.\./\.\./#"../../../#' \
	-e 's/^\tstep_ns: 16666667,$/\tstep_ns: 8333333,/' \
	-e 's/^config = { \.\.Phys\.config(64), dims: D2, hash_every: 1, events_cap: 128 }$/config = { ..Phys.config(64), dims: D2, hash_every: 1, events_cap: 128, latency: Fixed(2), step_ns: 8333333 }/' \
	-e 's/^fx_config = { \.\.Phys\.config(80), dims: D2, class: Cosmetic, events_cap: 128 }$/fx_config = { ..Phys.config(80), dims: D2, class: Cosmetic, events_cap: 128, step_ns: 8333333 }/' \
	examples/pile/app.roc > .tmp/pile/two/app.roc
[ "$(grep -c '8333333' .tmp/pile/two/app.roc)" = 3 ] || { echo "pile: the 2-step copy did not change step_ns in 3 places" >&2; exit 1; }
for name in pile two; do
	app=$([ $name = pile ] && echo examples/pile/app.roc || echo .tmp/pile/two/app.roc)
	# -j1: nightly-2026-12-16 can segfault when its threads lower with --specialize=yes.
	out=$(cd .tmp && "$roc" build -j1 --specialize=yes --opt=speed --target=wasm32 --wasm-stack-size=1048576 --no-cache --output="$root/.tmp/pile/$name.wasm" "$root/$app" 2>&1) || true
	grep -q '^0 errors and 0 warnings' <<< "$out" || { echo "$out" >&2; echo "pile: $app did not build" >&2; exit 1; }
done
export PW="$boink/tools/playwright/node_modules/playwright/index.mjs" PLAYWRIGHT_BROWSERS_PATH="$boink/tools/ms-playwright"
fails=0
echo "== 1 step a frame"
"$node" tests/pile/pile_web.mjs "$boink" .tmp/pile/pile.wasm "$frames" 1 || fails=$((fails + 1))
echo "== 2 steps a frame"
"$node" tests/pile/pile_web.mjs "$boink" .tmp/pile/two.wasm "$frames" 2 || fails=$((fails + 1))
[ "$fails" = 0 ] || { echo "pile: $fails runs failed" >&2; exit 1; }
