## cloth: a grid of cloth in GPU streams (`gpu`). XPBD distance constraints (stretch,
## shear, bend), pins, gravity, damping, wind, up to 16 sphere, capsule and box colliders and a
## ground plane. The same graph runs on the CPU executor of `gpu`. Nothing is read back, so
## gameplay never sees the cloth. `Cloth.indices` is the index buffer for a draw of the mesh
## (`Solid.mesh_stream` of `draw`). There is no self collision and no tearing.
package
	[Cloth, Kernels]
	{
		math: "../math/main.roc",
		phys: "../phys/main.roc",
		rbgpu: "../gpu/main.roc",
		roc: "nightly-2026-12-16-0107675",
	}
