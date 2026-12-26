#!/usr/bin/env bash
# Check a release folder of scripts/release.sh as an app sees it: an empty home and Roc cache,
# filled from a local server, then `roc check` of a package that names every release URL and
# imports every exposed module of every package. No platform and no host build is needed.
# Before that: each bundle holds, at its root, the package.toml and the README.md of its folder
# (byte for byte),
# each dependency in its header is a URL of this release, and scripts/package-toml.py passes.
# Needs zstd.
#
# Usage: scripts/release-check.sh DIR
# With BOINK_DIR=DIR2 (a release folder of roc-boink: urls.txt and the bundles) it also checks
# each examples/*/app.roc, with every path to a package or to roc-boink replaced by a release
# URL. The roc-boink release must fit the Roc nightly and the examples of this repository.
# ROC=/path/to/roc, default tools/roc/roc.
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
  grep -qx 'README.md' <<<"$members" || die "$name: the bundle has no README.md at its root"
  tar --zstd -xOf "$file" README.md | cmp -s - "packages/$name/README.md" || die "$name: README.md of the bundle is not packages/$name/README.md"
done <"$dist/urls.txt"
echo "ok   every bundle holds the package.toml and the README.md of its folder"
python3 -I scripts/release-order.py headers "$dist" || die "a bundle header names a dependency that is not in the release"

mkdir -p .tmp/release
stage=$(mktemp -d "$root/.tmp/release/check.XXXXXX")
serve_pid=
trap '[ -z "$serve_pid" ] || kill "$serve_pid" 2>/dev/null || true; rm -rf "$stage"' EXIT
trap 'exit 143' TERM
cp -r "$dist" "$stage/out"
home=$stage/home
new_home "$home"
serve
while read -r name url; do
  fetch "$home" "out/${url##*/}" package
done <"$dist/urls.txt"

mkdir -p "$stage/check"
python3 -I scripts/release-order.py all-package "$dist" "$stage/check"
check_ok "$home" "$stage/check/main.roc" || die "roc check of a package that imports every package failed"
echo "ok   a package that imports every module of every package"

if [ -z "${BOINK_DIR:-}" ]; then
  echo "skip the examples (they need a roc-boink platform: BOINK_DIR=DIR)"
  exit 0
fi
boink_release
fetch_boink "$home"
cp -r examples "$stage/examples"
python3 -I scripts/release-order.py examples "$stage/examples" "$dist" "$stage/boink/urls.txt" || die "the examples still name a path"
for app in "$stage"/examples/*/app.roc; do
  name=$(basename "$(dirname "$app")")
  check_ok "$home" "$app" || die "roc check of examples/$name on the release URLs failed"
  echo "ok   examples/$name"
done
