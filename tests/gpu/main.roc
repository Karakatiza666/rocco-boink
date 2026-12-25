## The cases of the GPU twin check (tests/gpu/run.sh). Each `dbg` in an `expect` of a module
## here prints one case: the command stream of its steps and the buffers that the CPU executor
## of `rb-gpu` holds after them. run.mjs replays them on WebGPU and compares.
##
## A new case is one `dbg` line in the module of its package. A new package is a new module
## `<Name>Cases.roc`, listed below, with its dependencies.
package
	[ClothCases, CrowdCases, CullCases, FluidCases, LbvhCases, ParticlesCases, PhysCases, PrimsCases, RaysCases, Rec, SteerCases]
	{
		cloth: "../../rb-cloth/main.roc",
		conf: "../../rb-phys-conformance/main.roc",
		core: "../../.tmp/roc-boink/packages/core/main.roc",
		crowd: "../../rb-crowd/main.roc",
		cull: "../../rb-cull/main.roc",
		field: "../../examples/rays/field/main.roc",
		fluid: "../../rb-fluid/main.roc",
		fx: "../../rb-particles/main.roc",
		math: "../../rocco-math/main.roc",
		physgpu: "../../rb-phys-gpu/main.roc",
		prims: "../../rb-gpu-prims/main.roc",
		rbdraw: "../../rb-draw/main.roc",
		rbgpu: "../../rb-gpu/main.roc",
		rbphys: "../../rb-phys/main.roc",
		roc: "nightly-2026-12-16-0107675",
	}
