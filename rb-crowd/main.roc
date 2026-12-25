## rb-crowd: crowds on a 2D grid in GPU streams (`rb-gpu`). `Field` is a flow field: an integer
## distance field to the goals by relaxation, and a direction per cell to follow. `Settle` tells
## when the field needs no more steps. The same graph runs on the CPU executor of `rb-gpu`.
package
	[Field, Settle]
	{
		prims: "../rb-gpu-prims/main.roc",
		rbgpu: "../rb-gpu/main.roc",
		roc: "nightly-2026-12-16-0107675",
	}
