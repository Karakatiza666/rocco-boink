## phys-cpu: the CPU world of phys (`CpuWorld`) and the backend that runs it on the main
## thread (`Inline`). The world reads batches and writes results in the wire format of
## `phys`, so the same `run` serves a Worker service and a server.
package
	[CpuWorld, Golden, Inline, Mesh]
	{
		core: "../core/main.roc",
		math: "../math/main.roc",
		phys: "../phys/main.roc",
		roc: "nightly-2026-12-16-0107675",
	}
