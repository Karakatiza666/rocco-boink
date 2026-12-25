#!/usr/bin/env bash
# Bundle the packages of rocconstein as Roc URL packages for a release, the way roc-boink does
# (its scripts/release.sh). Nothing is uploaded or tagged.
#
# Usage: scripts/release.sh VERSION CORE_URL [BASE_URL] [OUT_DIR]
#   VERSION   the version of rocconstein, MAJOR.MINOR.PATCH (its own line, not roc-boink's)
#   CORE_URL  the URL of roc-boink-core in the roc-boink release that this release builds on
#             (.../roc-boink-core-HASH.tar.zst, a row of its urls.txt)
#   BASE_URL  where the bundles will be downloaded from, default
#             https://github.com/Karakatiza666/rocconstein/releases/download/VERSION
#   OUT_DIR   default dist/VERSION; replaced as a whole, only after every check passed
# BOINK_DIR=DIR takes roc-boink's urls.txt and bundles from a local release folder (a dry run)
# and not from the directory of CORE_URL. ROC=/path/to/roc, default tools/roc/roc.
#
# Every folder of packages/ with a main.roc is one bundle, `<folder>-<hash>.tar.zst`. A folder with no
# main.roc (a stub) is not released. The bundles are made in dependency order, and each
# relative dependency in a header becomes the URL of the bundle made before it; the path to
# roc-boink's core becomes CORE_URL. So a release has one core URL.
# Then scripts/release-check.sh checks the folder as an app sees it.
set -euo pipefail
shopt -s inherit_errexit
cd "$(dirname "$0")/.."
root=$(pwd)
die() { echo "release.sh: $*" >&2; exit 1; }
. scripts/release-lib.sh

[ $# -ge 2 ] || die "usage: scripts/release.sh VERSION CORE_URL [BASE_URL] [OUT_DIR]"
version=$1
core_url=$2
base=${3:-https://github.com/Karakatiza666/rocconstein/releases/download/$version}
base=${base%/}
out=${4:-dist/$version}
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "the version $version is not MAJOR.MINOR.PATCH"
[[ $core_url =~ ^https://.+/roc-boink-core-[1-9A-HJ-NP-Za-km-z]+\.tar\.zst$ ]] || die "CORE_URL is not the URL of a roc-boink-core bundle: $core_url"
set_roc
pin=$(tr -d ' \n' <.roc-version)
nightly=$("$roc" version) || die "$roc version failed"
[[ $nightly =~ nightly-[0-9a-z-]+ ]] || die "$roc version names no nightly: $nightly"
[ "${BASH_REMATCH[0]}" = "$pin" ] || die ".roc-version is $pin, but $roc is ${BASH_REMATCH[0]}"
commit=$(git rev-parse HEAD)
dirty=$(release_guard)
python3 -I scripts/package-toml.py || die "a package.toml is missing or wrong"
# Only a release is replaced: an out_dir with other content is a wrong path.
if [ -d "$out" ] && [ -n "$(ls -A "$out")" ] && [ ! -f "$out/urls.txt" ]; then
  die "$out is not empty and holds no release (no urls.txt)"
fi

mkdir -p .tmp/release
stage=$(mktemp -d "$root/.tmp/release/$version.XXXXXX")
serve_pid=
trap '[ -z "$serve_pid" ] || kill "$serve_pid" 2>/dev/null || true; rm -rf "$stage"' EXIT
trap 'exit 143' TERM
new=$stage/out
home=$stage/home
mkdir -p "$new"
new_home "$home"
serve
boink_release "$core_url"
fetch "$home" "boink/${core_url##*/}" package

# The folders to release, in dependency order (a cycle or a path out of the repo fails).
order=$(python3 -I scripts/release-order.py order) || die "no dependency order"

# bundle NAME: bundle $stage/src/NAME (main.roc first) into $new, and print the file name.
bundle() {
  local dir=$stage/src/$1 tmp=$stage/bundle list log got files=()
  rm -rf "$tmp"
  mkdir -p "$tmp"
  list=$(cd "$dir" && find . -type f ! -path ./main.roc | sed 's#^\./##' | LC_ALL=C sort)
  while IFS= read -r f; do files+=("$f"); done <<<"$list"
  log=$(cd "$dir" && roc_in "$home" bundle --output-dir "$tmp" --compression 19 main.roc "${files[@]}" 2>&1) || true
  got=("$tmp"/*.tar.zst)
  if [ ${#got[@]} -ne 1 ] || [ ! -f "${got[0]}" ]; then
    printf '%s\n' "$log" >&2
    die "the bundle of $1 failed"
  fi
  mv "${got[0]}" "$new/$1-$(basename "${got[0]}")"
  printf '%s\n' "$1-$(basename "${got[0]}")"
}

: >"$new/urls.txt"
for name in $order; do
  dir=$stage/src/$name
  mkdir -p "$dir"
  # The sources (modules and the WGSL they import), the license files and package.toml.
  # bundle() puts every file at the root of the archive, where Talon reads package.toml.
  find "packages/$name" -maxdepth 1 -type f \( -name '*.roc' -o -name '*.wgsl' -o -name LICENSE \) -exec cp {} "$dir/" \;
  [ -f "$dir/LICENSE" ] || cp LICENSE "$dir/"
  cp NOTICE "packages/$name/package.toml" "$dir/"
  python3 -I scripts/release-order.py rewrite "$dir/main.roc" "$core_url" "$new/urls.txt" || die "the header of $name"
  file=$(bundle "$name")
  echo "$name $base/$file" >>"$new/urls.txt"
  fetch "$home" "out/$file" package
  echo "ok   $file" >&2
done

cp LICENSE NOTICE "$new/"
# manifest.json and header.roc (an app header with every URL of this release).
python3 -I scripts/release-order.py manifest "$new" "$version" "$commit$dirty" "${GITHUB_RUN_ID:-}" "$pin" "$base" \
  "$boink_core" "$boink_html" "$boink_web" "$(sed -n 's/^commit=//p' .roc-boink-version)"
(cd "$new" && find . -type f ! -name SHA256SUMS -printf '%P\n' | LC_ALL=C sort | xargs -d '\n' sha256sum >SHA256SUMS)

kill "$serve_pid" 2>/dev/null || true
serve_pid=
ROC=$roc scripts/release-check.sh "$new" || die "scripts/release-check.sh failed"

mkdir -p "$(dirname "$out")"
rm -rf "$out"
mv "$new" "$out"
echo "rocconstein $version in $out:" >&2
ls -l "$out" >&2
cat "$out/urls.txt"
