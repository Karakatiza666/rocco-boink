# Sourced by the browser checks, at the repo root: checkout <given> <label> links the roc-boink
# checkout at .tmp/roc-boink, makes the adapter copy .tmp/rocco from it, and sets `boink` (its
# path) and `node` (its tools/, else PATH).
checkout() {
	if [ "$(cd "$1" && pwd -P)" != "$(cd .tmp/roc-boink 2>/dev/null && pwd -P)" ]; then
		[ -L .tmp/roc-boink ] || [ ! -e .tmp/roc-boink ] || { echo "$2: remove the directory .tmp/roc-boink first" >&2; exit 2; }
		ln -sfn "$(cd "$1" && pwd)" .tmp/roc-boink
	fi
	scripts/rocco-adapter.sh
	boink=$(cd .tmp/roc-boink && pwd -P)
	node=$boink/tools/node/bin/node
	[ -x "$node" ] || node=node
}
