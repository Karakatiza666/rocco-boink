import rbgpu.Cpu
import rbgpu.Rg
import fluid.Smoke
import fluid.Sph
import Rec

## The cases of rb-fluid: a falling block of particles that meets a sphere and a box, and a grid
## fluid that two splats push.
FluidCases :: [].{}

pour : Str, Sph.Config, U32 -> Str
pour = |name, cfg, steps| {
	r = Sph.on_cpu(cfg) ?? crash "cpu"
	graph = Sph.graph(cfg)
	ids = (Rg.layout(Sph.spec(cfg)) ?? crash "layout").map_with_index(|_, i| i.to_u64() + 1)
	start = r.fx
		.sphere({ x: 0.25, y: 0.2, z: 0.25, r: 0.1, vx: 0.2, vy: 0, vz: 0 })
		.box({ x: 0.4, y: 0.1, z: 0.3, hx: 0.08, hy: 0.08, hz: 0.08, vx: 0, vy: 0, vz: 0 })
	(emitted, rec0) = start.emit(Rec.new(r.cpu), { x: 0.15, y: 0.25, z: 0.15, nx: 6, ny: 6, nz: 6, vx: 0.3, vy: -0.5, vz: 0, jitter: 0.1, seed: 7 })
	var $fx = emitted
	var $rec = rec0
	var $frames = []
	var $step = 0.U32
	while $step < steps {
		(fx, rec) = $fx.step($rec, 0.016666667)
		$fx = fx
		(cpu, _) = rec.executor().end_frame()
		$rec = rec.with_cpu(cpu)
		$frames = $frames.append($rec.frame(ids))
		$rec = $rec.cleared()
		$step = $step + 1
	}
	cpu = $rec.executor()
	Rec.case({ name: "rb-fluid ${name}", faults: cpu.faults().len(), kernels: graph.kernels, buffers: Rec.zeroed(cpu, ids), frames: $frames, extra: "" })
}

stir : Str, Smoke.Config, U32 -> Str
stir = |name, cfg, steps| {
	r = Smoke.on_cpu(cfg) ?? crash "cpu"
	graph = Smoke.graph(cfg)
	ids = (Rg.layout(Smoke.spec(cfg)) ?? crash "layout").map_with_index(|_, i| i.to_u64() + 1)
	var $fx = r.fx
	var $rec = Rec.new(r.cpu)
	var $frames = []
	var $step = 0.U32
	while $step < steps {
		t = $step.to_f32()
		(fx1, rec1) = $fx.splat($rec, { x: 4 + t, y: 7, radius: 4, vx: 6 - t, vy: -20, r: 1, g: 0.5, b: 0.1 })
		(fx2, rec2) = fx1.splat(rec1, { x: 11, y: 4 + t, radius: 5, vx: -15, vy: 4, r: 0.1, g: 0.3, b: 0.9 })
		(fx3, rec3) = fx2.step(rec2, 0.05)
		$fx = fx3
		(cpu, _) = rec3.executor().end_frame()
		$rec = rec3.with_cpu(cpu)
		$frames = $frames.append($rec.frame(ids))
		$rec = $rec.cleared()
		$step = $step + 1
	}
	cpu = $rec.executor()
	Rec.case({ name: "rb-fluid ${name}", faults: cpu.faults().len(), kernels: graph.kernels, buffers: Rec.zeroed(cpu, ids), frames: $frames, extra: "" })
}

expect {
	dbg stir("Smoke 32x24", { ..Smoke.config(32, 24), iterations: 20, drag: 0.3 }, 8)
	dbg stir("Smoke viscous 17x11, odd turns", { ..Smoke.config(17, 11), iterations: 7, viscosity: 8, diffuse_iterations: 5 }, 4)
	Bool.True
}

expect {
	dbg pour("D3 512", { ..Sph.config(512), substeps: 2, bounds: { width: 0.6, height: 0.6, depth: 0.6 } }, 8)
	dbg pour("D2 256", { ..Sph.config(256), dims: D2, substeps: 2, bounds: { width: 0.6, height: 0.6, depth: 0.6 } }, 8)
	Bool.True
}
