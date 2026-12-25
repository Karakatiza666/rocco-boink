## particles: cosmetic particle populations that live in GPU streams (`gpu`). A ring of
## slots, gravity, drag, walls, mirrors of gameplay bodies as moving circles, optional particle
## to particle contact through the grid of `gpu-prims`, and a draw of the stream. The same
## graph runs on the CPU executor of `gpu`. Nothing is read back, so gameplay never sees a
## particle.
package
	[Particles]
	{
		math: "../math/main.roc",
		phys: "../phys/main.roc",
		prims: "../gpu-prims/main.roc",
		rbdraw: "../draw/main.roc",
		rbgpu: "../gpu/main.roc",
		roc: "nightly-2026-12-16-0107675",
	}
