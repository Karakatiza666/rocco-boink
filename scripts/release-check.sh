#!/usr/bin/env bash
# Check a release folder of scripts/release.sh as an app sees it: an empty home and Roc cache,
# filled from a local server, then `roc check` of
#   - an app with the header of header.roc that imports every exposed module of every package,
#   - each examples/*/app.roc, with every path to a package or to roc-boink replaced by the
#     release URL.
# Before that: each bundle holds, at its root, the package.toml of its folder (byte for byte),
# and scripts/package-toml.py passes. Needs zstd.
#
# Usage: scripts/release-check.sh DIR
# roc-boink's core, html and web bundles come from the directory of the core URL that DIR
# names, or from a local release folder with BOINK_DIR=DIR2. ROC=/path/to/roc, default
# tools/roc/roc.
set -euo pipefail
shopt -s inherit_errexit
cd "$(dirname "$0")/.."
root=$(pwd)
die() { echo "release-check.sh: $*" >&2; exit 1; }
. scripts/release-lib.sh

[ $# -eq 1 ] && [ -f "$1/manifest.json" ] || die "usage: scripts/release-check.sh DIR (a folder of scripts/release.sh)"
dist=$(cd "$1" && pwd)
set_roc
(cd "$dist" && sha256sum --quiet -c SHA256SUMS) || die "SHA256SUMS does not match"
python3 -I scripts/package-toml.py || die "a package.toml is missing or wrong"
while read -r name url; do
  file=$dist/${url##*/}
  members=$(tar --zstd -tf "$file") || die "cannot list $file"
  grep -qx 'package.toml' <<<"$members" || die "$name: the bundle has no package.toml at its root"
  tar --zstd -xOf "$file" package.toml | cmp -s - "packages/$name/package.toml" || die "$name: package.toml of the bundle is not packages/$name/package.toml"
done <"$dist/urls.txt"
echo "ok   every bundle holds the package.toml of its folder"
core_url=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["roc_boink"]["core_url"])' "$dist/manifest.json")

mkdir -p .tmp/release
stage=$(mktemp -d "$root/.tmp/release/check.XXXXXX")
serve_pid=
trap '[ -z "$serve_pid" ] || kill "$serve_pid" 2>/dev/null || true; rm -rf "$stage"' EXIT
trap 'exit 143' TERM
cp -r "$dist" "$stage/out"
home=$stage/home
new_home "$home"
serve
boink_release "$core_url"
fetch_boink "$home"
while read -r name url; do
  fetch "$home" "out/${url##*/}" package
done <"$dist/urls.txt"

mkdir -p "$stage/check"
python3 -I scripts/release-order.py all-app "$dist" "$stage/check/all.roc"
check_ok "$home" "$stage/check/all.roc" || die "roc check of an app with every package failed"
echo "ok   an app with every package of the release"

cp -r examples "$stage/examples"
python3 -I scripts/release-order.py examples "$stage/examples" "$dist" || die "the examples still name a path"
for app in "$stage"/examples/*/app.roc; do
  name=$(basename "$(dirname "$app")")
  check_ok "$home" "$app" || die "roc check of examples/$name on the release URLs failed"
  echo "ok   examples/$name"
done
