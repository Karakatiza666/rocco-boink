## rb-crowd: crowds on a 2D grid in GPU streams (`rb-gpu`). `Field` is a flow field: an integer
## distance field to the goals by relaxation, and a direction per cell to follow. `Settle` tells
## when the field needs no more steps. `Steer` moves up to 8,192 agents along the field: they
## keep off each other (the grid of `rb-gpu-prims`) and out of the walls. The same graphs run on
## the CPU executor of `rb-gpu`.
package
	[Field, Settle, Steer]
	{
		math: "../rocco-math/main.roc",
		prims: "../rb-gpu-prims/main.roc",
		rbgpu: "../rb-gpu/main.roc",
		roc: "nightly-2026-12-16-0107675",
	}
