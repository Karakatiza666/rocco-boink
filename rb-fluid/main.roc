## rb-fluid: fluids that live in GPU streams (`rb-gpu`). `Sph`: particles in a box of walls with
## density, pressure and viscosity (smoothed particle hydrodynamics), sphere and box colliders
## from the bodies of a physics world, and emitters into a ring of slots. The neighbours come
## from the uniform grid of `rb-gpu-prims`. `Smoke`: a 2D grid fluid (stable fluids) with dye,
## for smoke and ink. Each graph also runs on the CPU executor of `rb-gpu`. Nothing is read back,
## so gameplay never sees a fluid. This package has no draw of its own: `Solid.stream` of
## `rb-draw` draws the particles of `Sph` from the buffer of `side` (stride 32, position
## `Xyz(0)`, `filled` records), in box coordinates (`examples/fluid`), and `Field` of `rb-draw`
## draws the dye of `Smoke` (`examples/smoke`).
package
	[Smoke, Sph]
	{
		math: "../rocco-math/main.roc",
		phys: "../rb-phys/main.roc",
		prims: "../rb-gpu-prims/main.roc",
		rbgpu: "../rb-gpu/main.roc",
		roc: "nightly-2026-12-16-0107675",
	}
