#!/usr/bin/env bash
# Download the Roc nightly of .roc-version to tools/roc/roc (Linux x86_64), for CI.
set -euo pipefail
cd "$(dirname "$0")/.."
pin=$(cat .roc-version)
nightly=${pin#nightly-}
test -n "$nightly"
mkdir -p .tmp/roc tools/roc
curl -sSfL -o .tmp/roc.tar.gz "https://github.com/roc-lang/nightlies/releases/download/nightly-$nightly/roc_nightly-linux_x86_64-$nightly.tar.gz"
tar -xzf .tmp/roc.tar.gz -C .tmp/roc
found=$(find .tmp/roc -type f -name roc | head -1)
cp "$found" tools/roc/roc
chmod +x tools/roc/roc
tools/roc/roc version
