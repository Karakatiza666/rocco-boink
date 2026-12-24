## rb-gpu-prims: GPU primitives for graphs of `rb-gpu`. Each has a hand-written WGSL kernel and a
## Roc twin that writes the same bytes. `Reduce`: folds of words. `Scan`: the exclusive sum.
## `Compact`: per-slot event records into an event stream with a count.
package
	[Compact, Reduce, Scan]
	{
		rbgpu: "../rb-gpu/main.roc",
		roc: "nightly-2026-12-16-0107675",
	}
