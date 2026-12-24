## rb-phys-gpu: the GPU backend of `rb-phys`. `GpuBack` is a 2D world of circles and boxes in
## `rb-gpu` streams: a uniform grid, a Jacobi contact solve, one event per slot and step, and
## the result in the wire layout at fixed offsets, read back with one `ReadBuffer`. `Kernels`
## holds the WGSL kernels of the step and their Roc twins for the CPU executor.
package
	[GpuBack, Kernels]
	{
		prims: "../rb-gpu-prims/main.roc",
		rbgpu: "../rb-gpu/main.roc",
		rbphys: "../rb-phys/main.roc",
		roc: "nightly-2026-12-16-0107675",
	}
