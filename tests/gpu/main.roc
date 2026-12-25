## The cases of the GPU twin check (tests/gpu/run.sh). Each `dbg` in an `expect` of a module
## here prints one case: the command stream of its steps and the buffers that the CPU executor
## of `gpu` holds after them. run.mjs replays them on WebGPU and compares.
##
## A new case is one `dbg` line in the module of its package. A new package is a new module
## `<Name>Cases.roc`, listed below, with its dependencies.
package
	[ClothCases, CrowdCases, CullCases, FluidCases, LbvhCases, ParticlesCases, PhysCases, PrimsCases, RaysCases, Rec, SteerCases]
	{
		cloth: "../../packages/cloth/main.roc",
		conf: "../../packages/phys-conformance/main.roc",
		core: "../../.tmp/roc-boink/packages/core/main.roc",
		crowd: "../../packages/crowd/main.roc",
		cull: "../../packages/cull/main.roc",
		field: "../../examples/rays/field/main.roc",
		fluid: "../../packages/fluid/main.roc",
		fx: "../../packages/particles/main.roc",
		math: "../../packages/math/main.roc",
		physgpu: "../../packages/phys-gpu/main.roc",
		prims: "../../packages/gpu-prims/main.roc",
		rbdraw: "../../packages/draw/main.roc",
		rbgpu: "../../packages/gpu/main.roc",
		rbphys: "../../packages/phys/main.roc",
		roc: "nightly-2026-12-16-0107675",
	}
