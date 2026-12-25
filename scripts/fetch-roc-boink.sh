#!/usr/bin/env bash
# Put the roc-boink checkout of .roc-boink-version at .tmp/roc-boink, the path that
# the examples name. A second run does nothing; after a new pin it moves the checkout to it.
# With ROC_BOINK_DIR=/path/to/roc-boink it links that checkout instead, and does not change it.
# It then runs scripts/rocco-adapter.sh, which puts the checkout's adapter packages/rocco at
# .tmp/rocco with its header paths changed to this repository.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
repo=$(sed -n 's/^repo=//p' "$root/.roc-boink-version")
commit=$(sed -n 's/^commit=//p' "$root/.roc-boink-version")
[[ -n $repo && $commit =~ ^[0-9a-f]{40}$ ]] || { echo "roc-boink: bad .roc-boink-version" >&2; exit 1; }
dest=$root/.tmp/roc-boink
mkdir -p "$root/.tmp"

if [ -n "${ROC_BOINK_DIR:-}" ]; then
	[ -f "$ROC_BOINK_DIR/packages/core/main.roc" ] || { echo "roc-boink: no packages/core in $ROC_BOINK_DIR" >&2; exit 1; }
	[ -L "$dest" ] || [ ! -e "$dest" ] || { echo "roc-boink: remove the directory $dest first" >&2; exit 1; }
	ln -sfn "$(cd "$ROC_BOINK_DIR" && pwd -P)" "$dest"
	have=$(git -C "$dest" rev-parse HEAD 2>/dev/null) || have=unknown
	[ "$have" = "$commit" ] || echo "roc-boink: note: $ROC_BOINK_DIR is at $have, the pin is $commit" >&2
	"$root/scripts/rocco-adapter.sh"
	echo "roc-boink: linked $ROC_BOINK_DIR"
	exit 0
fi

# A link from an earlier ROC_BOINK_DIR run: remove the link only.
[ ! -L "$dest" ] || rm "$dest"
if [ ! -e "$dest" ]; then
	git init -q "$dest"
	git -C "$dest" remote add origin "$repo"
fi
[ -d "$dest/.git" ] || { echo "roc-boink: $dest is not a checkout; remove it" >&2; exit 1; }
if [ "$(git -C "$dest" rev-parse -q --verify HEAD 2>/dev/null)" != "$commit" ]; then
	git -C "$dest" fetch -q --depth=1 --filter=blob:none "$repo" "$commit"
	git -C "$dest" checkout -q --detach "$commit"
fi
have=$(git -C "$dest" rev-parse HEAD)
[ "$have" = "$commit" ] || { echo "roc-boink: got $have, want $commit" >&2; exit 1; }
git -C "$dest" diff --quiet HEAD || { echo "roc-boink: $dest has local changes" >&2; exit 1; }
"$root/scripts/rocco-adapter.sh"
echo "roc-boink: $commit at .tmp/roc-boink"
