## rb-phys-cpu: the CPU world of rb-phys (`CpuWorld`) and the backend that runs it on the main
## thread (`Inline`). The world reads batches and writes results in the wire format of
## `rb-phys`, so the same `run` serves a Worker service and a server.
package
	[CpuWorld, Golden, Inline, Mesh]
	{
		core: "../rb-core/main.roc",
		math: "../rocco-math/main.roc",
		phys: "../rb-phys/main.roc",
		roc: "nightly-2026-12-16-0107675",
	}
