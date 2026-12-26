#!/usr/bin/env bash
# Bundle the packages of rocconstein as Roc URL packages for a release, the way roc-boink does
# (its scripts/release.sh). Nothing is uploaded or tagged.
#
# Usage: scripts/release.sh VERSION [BASE_URL] [OUT_DIR]
#   VERSION   the version of rocconstein, MAJOR.MINOR.PATCH (its own line, not roc-boink's)
#   BASE_URL  where the bundles will be downloaded from, default
#             https://github.com/Karakatiza666/rocconstein/releases/download/VERSION
#   OUT_DIR   default dist/VERSION; replaced as a whole, only after every check passed
# ROC=/path/to/roc, default tools/roc/roc. BOINK_DIR=DIR goes to scripts/release-check.sh.
#
# Every folder of packages/ with a main.roc is one bundle, `<folder>-<hash>.tar.zst`. A folder with no
# main.roc (a stub) is not released. The bundles are made in dependency order, and each
# relative dependency in a header becomes the URL of the bundle made before it. No package
# depends on a package of another repository, so the release needs no URL of roc-boink.
# Then scripts/release-check.sh checks the folder as an app sees it.
set -euo pipefail
shopt -s inherit_errexit
cd "$(dirname "$0")/.."
root=$(pwd)
die() { echo "release.sh: $*" >&2; exit 1; }
. scripts/release-lib.sh

[ $# -ge 1 ] && [ $# -le 3 ] || die "usage: scripts/release.sh VERSION [BASE_URL] [OUT_DIR]"
version=$1
base=${2:-https://github.com/Karakatiza666/rocconstein/releases/download/$version}
base=${base%/}
out=${3:-dist/$version}
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "the version $version is not MAJOR.MINOR.PATCH"
[[ $base =~ ^https?://[^[:space:]]+$ && $base != *.tar.zst ]] || die "BASE_URL is not the URL of a folder of bundles: $base"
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
  # The sources (modules and the WGSL they import), the license files, package.toml and README.md.
  # bundle() puts every file at the root of the archive, where Talon reads package.toml.
  find "packages/$name" -maxdepth 1 -type f \( -name '*.roc' -o -name '*.wgsl' -o -name LICENSE \) -exec cp {} "$dir/" \;
  [ -f "$dir/LICENSE" ] || cp LICENSE "$dir/"
  cp NOTICE "packages/$name/package.toml" "packages/$name/README.md" "$dir/"
  python3 -I scripts/release-order.py rewrite "$dir/main.roc" "$new/urls.txt" || die "the header of $name"
  file=$(bundle "$name")
  echo "$name $base/$file" >>"$new/urls.txt"
  fetch "$home" "out/$file" package
  echo "ok   $file" >&2
done

cp LICENSE NOTICE "$new/"
# manifest.json and header.roc (an app header with every URL of this release; the app adds its platform).
python3 -I scripts/release-order.py manifest "$new" "$version" "$commit$dirty" "${GITHUB_RUN_ID:-}" "$pin" "$base"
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
