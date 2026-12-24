## rb-phys: one physics API for every backend (a CPU world, a Worker service, the GPU).
## `Sim(b)` is the main-side handle of one world. The contract with a backend is the wire
## format of `Wire`: a batch of records goes in, one result per step comes out.
package
	[Cast, Hash, Layout, Phys, Sim, Snapshot, Wire]
	{
		core: "../rb-core/main.roc",
		math: "../rocco-math/main.roc",
		roc: "nightly-2026-12-16-0107675",
	}
