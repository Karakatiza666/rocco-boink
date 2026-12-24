## rb-gpu-prims: GPU primitives for graphs of `rb-gpu`. Each has a hand-written WGSL kernel and a
## Roc twin for the CPU executor. `Reduce`: folds of words. `Scan`: the exclusive sum.
## `Compact`: per-slot event records into an event stream with a count. `Grid`: a uniform grid
## from one cell key per slot. `Sort`: sorts of key and value pairs, bitonic or stable radix.
package
	[Compact, Grid, Reduce, Scan, Sort]
	{
		rbgpu: "../rb-gpu/main.roc",
		roc: "nightly-2026-12-16-0107675",
	}
