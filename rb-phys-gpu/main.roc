## rb-phys-gpu: the GPU backend of `rb-phys`. `GpuBack` is a world of `rb-gpu` streams, 2D
## (circles and boxes) or 3D (spheres and boxes that turn): a uniform grid, a Jacobi contact
## solve, one event per slot and step, and the result in the wire layout at fixed offsets, read
## back with one `ReadBuffer`. `Kernels` holds the WGSL kernels of a 2D step and `Kernels3`
## those of a 3D step, each with their Roc twins for the CPU executor.
package
	[GpuBack, Kernels, Kernels3]
	{
		prims: "../rb-gpu-prims/main.roc",
		rbgpu: "../rb-gpu/main.roc",
		rbphys: "../rb-phys/main.roc",
		roc: "nightly-2026-12-16-0107675",
	}
