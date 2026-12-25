## The GPU scene of examples/rays: boxes that move, a linear BVH over them (`Lbvh`), a fan of
## rays from a moving eye, and a marker at each hit. Each kernel has a CPU twin.
package
	[Field]
	{
		prims: "../../../packages/gpu-prims/main.roc",
		rbgpu: "../../../packages/gpu/main.roc",
		roc: "nightly-2026-12-16-0107675",
	}
