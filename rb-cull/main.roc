## rb-cull: GPU frustum culling and distance LOD of instances by bounding spheres, on `rb-gpu`.
## The passes write one dense index list per LOD (through the compaction of `rb-gpu-prims`) and
## the arguments of one indirect indexed draw per LOD, so the CPU does not read the count. The
## same graph runs on the CPU executor of `rb-gpu`. It imports neither core nor a platform.
package
	[Cull]
	{
		math: "../rocco-math/main.roc",
		prims: "../rb-gpu-prims/main.roc",
		rbgpu: "../rb-gpu/main.roc",
		roc: "nightly-2026-12-16-0107675",
	}
