import rbgpu.Cpu
import rbgpu.Rg
import fluid.Sph
import Rec

## The cases of rb-fluid: a falling block of particles that meets a sphere and a box.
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

expect {
	dbg pour("D3 512", { ..Sph.config(512), substeps: 2, bounds: { width: 0.6, height: 0.6, depth: 0.6 } }, 8)
	dbg pour("D2 256", { ..Sph.config(256), dims: D2, substeps: 2, bounds: { width: 0.6, height: 0.6, depth: 0.6 } }, 8)
	Bool.True
}
