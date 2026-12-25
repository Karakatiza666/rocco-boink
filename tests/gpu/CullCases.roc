import rbgpu.Cpu
import math.Camera
import cull.Cull
import Rec

## The cases of rb-cull: a field of instances seen by a camera that flies over it.
CullCases :: [].{}

meshes : List(Cull.Mesh)
meshes = [
	{ index_count: 36, first_index: 0, base_vertex: 0 },
	{ index_count: 12, first_index: 36, base_vertex: 8 },
	{ index_count: 6, first_index: 48, base_vertex: -1 },
]

field : U32, F32 -> List(Cull.Bound)
field = |count, spread| {
	var $out = List.with_capacity(count.to_u64())
	var $i = 0.U32
	while $i < count {
		x = ($i % 67).to_f32() * spread - 33.0 * spread + ($i % 7).to_f32() * 0.137
		y = ($i % 5).to_f32() * 1.3 - 2.0
		z = ($i // 67).to_f32() * spread - 30.0 + ($i % 11).to_f32() * 0.0713
		radius = if ($i % 13 == 7) -1.0 else ($i % 4).to_f32() * 0.41
		$out = $out.append({ center: { x, y, z }, radius })
		$i = $i + 1
	}
	$out
}

flight : Str, U32, U32, F32, U64 -> Str
flight = |name, capacity, count, spread, steps| {
	cfg = { capacity, counts: Bool.True, latency: Fixed(1), max_steps: 1, stall_frames: 30, tag: 3 }
	graph = Cull.graph(cfg)
	r = Cpu.start(Cull.spec(cfg), graph) ?? crash "start"
	ids = r.store.handles()
	var $store = r.store
	var $rec = Cull.put_bounds(r.store, Rec.new(r.cpu), cfg, 0, field(count, spread))
	var $arrivals = Cpu.Arrivals.from_bytes([1, 0, 0, 0])
	var $frames = []
	var $step = 0.U64
	while $step < steps {
		(s1, _) = $store.turn(Vsync).take($arrivals).gate()
		t = $step.to_f32()
		cam = Camera.fly({ x: t * 3.0 - 6.0, y: 4.0, z: 30.0 - t * 9.0 }, 3.1415927 + t * 0.6, -0.2)
		view = Cull.view_of(cam, 1.5, { count, lod1: 20.0, lod2: 55.0, meshes })
		(s2, rec) = s1.step(r.compiled, Cull.params(s1, $rec, view))
		(cpu, arrivals) = rec.executor().end_frame()
		$arrivals = arrivals
		$rec = rec.with_cpu(cpu)
		$frames = $frames.append($rec.frame(ids))
		$rec = $rec.cleared()
		(s3, _) = s2.turn(Vsync).take(arrivals).gate()
		$store = s3
		$step = $step + 1
	}
	cpu = $rec.executor()
	Rec.case({ name: "rb-cull ${name}", faults: cpu.faults().len(), kernels: graph.kernels, buffers: Rec.zeroed(cpu, ids), frames: $frames, extra: "" })
}

expect {
	dbg flight("16", 16, 10, 3.0, 3)
	dbg flight("1000", 1000, 900, 2.5, 5)
	dbg flight("4160", 4160, 4160, 1.7, 4)
	Bool.True
}
