## rb-particles: cosmetic particle populations that live in GPU streams (`rb-gpu`). A ring of
## slots, gravity, drag, walls, mirrors of gameplay bodies as moving circles, optional particle
## to particle contact through the grid of `rb-gpu-prims`, and a draw of the stream. The same
## graph runs on the CPU executor of `rb-gpu`. Nothing is read back, so gameplay never sees a
## particle.
package
	[Particles]
	{
		math: "../rocco-math/main.roc",
		phys: "../rb-phys/main.roc",
		prims: "../rb-gpu-prims/main.roc",
		rbdraw: "../rb-draw/main.roc",
		rbgpu: "../rb-gpu/main.roc",
		roc: "nightly-2026-12-16-0107675",
	}
