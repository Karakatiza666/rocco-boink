#!/usr/bin/env bash
# Put a copy of the adapter packages/rocco of the checkout at .tmp/roc-boink at .tmp/rocco, the
# path that the examples name. The header of the copy names this repository: `core` of the
# checkout, and each rocconstein package from packages/ (not the adapter's own .tmp/rocconstein).
# So an app has one copy of each package type. A second run changes nothing; the checkout is not
# changed. scripts/fetch-roc-boink.sh and the browser checks (tests/checkout.sh) run it.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
src=$root/.tmp/roc-boink/packages/rocco
out=$root/.tmp/rocco
[ -f "$src/main.roc" ] || { echo "rocco: no packages/rocco in .tmp/roc-boink" >&2; exit 1; }
new=$(mktemp -d "$root/.tmp/rocco.XXXXXX")
trap 'rm -rf "$new"' EXIT
cp -R "$src/." "$new"
sed -e 's#"\.\./core/main\.roc"#"../roc-boink/packages/core/main.roc"#' \
	-e 's#"\.\./\.\./\.tmp/rocconstein/packages/#"../../packages/#' "$src/main.roc" > "$new/main.roc"
! grep -qF '.tmp/rocconstein/packages/' <(grep -v '^##' "$new/main.roc") || { echo "rocco: the header still names .tmp/rocconstein" >&2; exit 1; }
# Each path of the new header must be a file: a new kind of path in the adapter stops here.
while IFS= read -r path; do
	[ -f "$new/$path" ] || { echo "rocco: the header names $path, which is not here" >&2; exit 1; }
done < <(sed -n 's#^[[:space:]]*[a-z_]*: "\(\.[^"]*\)",$#\1#p' "$new/main.roc")
if [ -d "$out" ] && diff -rq "$new" "$out" >/dev/null; then
	exit 0
fi
chmod 755 "$new"
rm -rf "$out"
mv "$new" "$out"
