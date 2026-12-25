import rbgpu.Cpu
import rbgpu.Rg
import cloth.Cloth
import Rec

## The cases of rb-cloth: a curtain with a sphere, a capsule and a box collider, wind, and a pin
## that is released and set again.
ClothCases :: [].{}

curtain : Str, Cloth.Config, U32 -> Str
curtain = |name, cfg, steps| {
	r = Cloth.on_cpu(cfg) ?? crash "cpu"
	graph = Cloth.graph(cfg)
	ids = (Rg.layout(Cloth.spec(cfg)) ?? crash "layout").map_with_index(|_, i| i.to_u64() + 1)
	h = 0.38268343
	w = 0.9238795
	var $cloth = r.cloth
		.add_collider(Sphere({ at: { x: -0.2, y: 1.6, z: -0.08 }, r: 0.2 }))
		.add_collider(Capsule({ a: { x: 0.1, y: 1.4, z: -0.1 }, b: { x: 0.4, y: 1.5, z: 0.05 }, r: 0.1 }))
		.add_collider(Box({ at: { x: 0.2, y: 1.75, z: 0.06 }, half: { x: 0.15, y: 0.1, z: 0.08 }, turn: { x: 0, y: h, z: 0, w } }))
	# The commands of `init` are those of the first frame.
	var $rec = $cloth.init(Rec.new(r.cpu))
	var $frames = []
	var $step = 0.U32
	while $step < steps {
		$cloth = $cloth.set_wind({ x: 0.5, y: 0, z: if ($step % 10 < 5) 3 else -1 })
		(c2, rec) = $cloth.step($rec, 0.016666667)
		$cloth = c2
		$rec = rec
		if $step == 8 {
			$rec = $cloth.release($rec, 0)
		}
		if $step == 12 {
			$rec = $cloth.pin($rec, 0, { x: -0.6, y: 1.9, z: 0.1 })
		}
		(cpu, _) = $rec.executor().end_frame()
		$rec = $rec.with_cpu(cpu)
		$frames = $frames.append($rec.frame(ids))
		$rec = $rec.cleared()
		$step = $step + 1
	}
	cpu = $rec.executor()
	Rec.case({ name: "rb-cloth ${name}", faults: cpu.faults().len(), kernels: graph.kernels, buffers: Rec.zeroed(cpu, ids), frames: $frames, extra: "" })
}

expect {
	dbg curtain("curtain 12x10", { ..Cloth.config(12, 10), substeps: 4, iterations: 2, ground: Ground(1.2) }, 30)
	dbg curtain("curtain 8x8 default", Cloth.config(8, 8), 16)
	Bool.True
}
