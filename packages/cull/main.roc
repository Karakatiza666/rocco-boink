## cull: GPU frustum culling and distance LOD of instances by bounding spheres, on `gpu`.
## The passes write one dense index list per LOD (through the compaction of `gpu-prims`) and
## the arguments of one indirect indexed draw per LOD, so the CPU does not read the count. The
## same graph runs on the CPU executor of `gpu`. It imports neither core nor a platform.
package
	[Cull]
	{
		math: "../math/main.roc",
		prims: "../gpu-prims/main.roc",
		rbgpu: "../gpu/main.roc",
		roc: "nightly-2026-12-16-0107675",
	}
