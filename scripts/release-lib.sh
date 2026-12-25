# Helpers of scripts/release.sh and scripts/release-check.sh (sourced, not run). The caller sets
# `root`, `roc` (an absolute path) and `stage` (its work directory, the root of the local
# server), and has `die`. The method is that of roc-boink (scripts/release-lib.sh there).

# set_roc: the compiler $ROC, default tools/roc/roc, else roc of PATH.
set_roc() {
  roc=${ROC:-}
  [ -n "$roc" ] || { [ -x "$root/tools/roc/roc" ] && roc=$root/tools/roc/roc; } || roc=$(command -v roc) || die "no roc: set ROC=/path/to/roc"
  [ -x "$roc" ] || die "$roc is not a program"
  roc=$(cd "$(dirname "$roc")" && pwd)/$(basename "$roc")
}

# serve: serve $stage on 127.0.0.1 at a free port. Sets serve_port and serve_pid; the caller
# stops serve_pid in its EXIT trap.
serve() {
  python3 -I -c '
import functools, http.server, os, sys
handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=sys.argv[1])
server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
with open(sys.argv[2] + ".new", "w") as f:
    f.write(str(server.server_port))
os.rename(sys.argv[2] + ".new", sys.argv[2])
server.serve_forever()
' "$stage" "$stage/port" >"$stage/server.log" 2>&1 &
  serve_pid=$!
  for _ in $(seq 100); do
    [ -f "$stage/port" ] && { serve_port=$(cat "$stage/port"); return 0; }
    kill -0 "$serve_pid" 2>/dev/null || break
    sleep 0.1
  done
  cat "$stage/server.log" >&2
  die "the local server did not start"
}

# new_home DIR: an empty home and Roc cache. The packages that core names by URL (roc-msgpack)
# are copied from the user's package cache when they are there; Roc downloads the others.
new_home() {
  local from=${XDG_CACHE_HOME:-$HOME/.cache}/roc/packages to=$1/.cache/roc/packages hash
  rm -rf "$1"
  mkdir -p "$to"
  [ "${RELEASE_NO_SEED:-}" != 1 ] || return 0
  for hash in 76GhcDHxkgvpuyZfUwZzjWCoGgL22CQnPznu7HTVx1k8; do
    if [ -d "$from/$hash" ] && [ -f "$from/$hash.deps" ]; then
      cp -RL "$from/$hash" "$from/$hash.deps" "$to/"
    fi
  done
}

# roc_in HOME ARG...: roc with that home and its Roc cache.
roc_in() {
  local home=$1
  shift
  HOME="$home" XDG_CACHE_HOME="$home/.cache" timeout 590 "$roc" "$@"
}

# fetch HOME PATH package|platform: download the bundle PATH (below $stage) into the Roc cache
# of HOME. Roc keeps a download by its content hash, so a header that names the release URL of
# the same bundle finds it there, with no upload.
fetch() {
  local dir=$stage/fetch url="http://127.0.0.1:$serve_port/$2" hash log
  hash=${2##*-}
  hash=${hash%.tar.zst}
  rm -rf "$dir"
  mkdir -p "$dir"
  if [ "$3" = platform ]; then
    printf 'app [] {\n\tpf: platform "%s",\n}\n' "$url" >"$dir/main.roc"
  else
    printf 'package [] {\n\tdep: "%s",\n}\n' "$url" >"$dir/main.roc"
  fi
  if ! log=$(roc_in "$1" deps "$dir/main.roc" 2>&1) || [ ! -d "$1/.cache/roc/packages/$hash" ]; then
    printf '%s\n' "$log" >&2
    sed 's/^/  server: /' "$stage/server.log" >&2
    die "cannot fetch $2 from the local server"
  fi
}

# boink_release CORE_URL: the roc-boink release that CORE_URL is part of, into $stage/boink:
# urls.txt and the bundles of roc-boink-core, roc-boink-html and roc-boink-web. They come from
# the directory BOINK_DIR (a local release folder, for a dry run), else from the directory of
# CORE_URL. Sets boink_core, boink_html and boink_web to the release URLs.
boink_release() {
  local core=$1 name url file
  mkdir -p "$stage/boink"
  if [ -n "${BOINK_DIR:-}" ]; then
    cp "$BOINK_DIR/urls.txt" "$stage/boink/urls.txt" || die "no urls.txt in BOINK_DIR"
  else
    curl -sSfL -o "$stage/boink/urls.txt" "${core%/*}/urls.txt" || die "cannot download ${core%/*}/urls.txt"
  fi
  boink_core=$(url_of roc-boink-core "$stage/boink") || die "urls.txt of roc-boink has no roc-boink-core"
  boink_html=$(url_of roc-boink-html "$stage/boink") || die "urls.txt of roc-boink has no roc-boink-html"
  boink_web=$(url_of roc-boink-web "$stage/boink") || die "urls.txt of roc-boink has no roc-boink-web"
  [ "$boink_core" = "$core" ] || die "the core URL $core is not the one of roc-boink's urls.txt: $boink_core"
  for url in "$boink_core" "$boink_html" "$boink_web"; do
    file=${url##*/}
    if [ -n "${BOINK_DIR:-}" ]; then
      cp "$BOINK_DIR/$file" "$stage/boink/$file" || die "no $file in BOINK_DIR"
    else
      curl -sSfL -o "$stage/boink/$file" "$url" || die "cannot download $url"
    fi
  done
}

# fetch_boink HOME: the three bundles of boink_release into the Roc cache of HOME.
fetch_boink() {
  fetch "$1" "boink/${boink_core##*/}" package
  fetch "$1" "boink/${boink_html##*/}" package
  fetch "$1" "boink/${boink_web##*/}" platform
}

# url_of NAME DIR: the URL of a bundle in DIR/urls.txt.
url_of() { sed -n "s/^$1 //p" "$2/urls.txt" | grep .; }

# check_ok HOME FILE: roc check of FILE has no error. Warnings (unused imports) are allowed.
check_ok() {
  local log
  log=$(roc_in "$1" check -j1 --specialize=yes "$2" 2>&1) || true
  if ! grep -qE '^No errors found|^── 0 errors? and|[^0-9]0 errors?( and|$)' <<<"$log" || grep -qE '^── ✗ |[1-9][0-9]* errors? and' <<<"$log"; then
    printf '%s\n' "$log" >&2
    return 1
  fi
}

# release_guard: the tree has no tracked change and no untracked file. Prints `-dirty` for the
# commit of manifest.json when RELEASE_ALLOW_DIRTY=1 (a local experiment, never published).
release_guard() {
  local changes
  changes=$(git -C "$root" status --porcelain) || die "git status failed"
  [ -n "$changes" ] || return 0
  if [ "${RELEASE_ALLOW_DIRTY:-}" = 1 ]; then
    echo "release: WARNING: dirty tree (RELEASE_ALLOW_DIRTY=1, never a published release)" >&2
    printf %s -dirty
    return 0
  fi
  printf '%s\n' "$changes" | head -n 5 >&2
  die "a release needs a clean tree (RELEASE_ALLOW_DIRTY=1 for a local experiment)"
}
