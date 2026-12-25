import rbgpu.Cpu
import rbgpu.Rg
import rbgpu.Words
import prims.Grid
import prims.Lbvh
import prims.Scan
import prims.Sort
import Rec

## The cases of the LBVH of rb-gpu-prims: builds of several box sets with ray and box queries, and
## a refit on a tree with boxes that moved.
LbvhCases :: [].{}

noise : U32, U64, U32 -> F32
noise = |seed, i, salt| {
	a = i.to_u32_wrap().times_wrap(2654435761).bitwise_xor(seed.times_wrap(40503)).bitwise_xor(salt.times_wrap(0x9E3779B9))
	b = a.bitwise_xor(a.shr_zf_wrap(15)).times_wrap(2246822519)
	c = b.bitwise_xor(b.shr_zf_wrap(13)).times_wrap(3266489917)
	c.bitwise_xor(c.shr_zf_wrap(16)).shr_zf_wrap(8).to_f32() / 16777216
}

upto : U64 -> List(U64)
upto = |n| {
	var $out = []
	var $i = 0.U64
	while $i < n {
		$out = $out.append($i)
		$i = $i + 1
	}
	$out
}

around : (F32, F32, F32), (F32, F32, F32) -> Lbvh.Aabb
around = |(x, y, z), (a, b, c)| { min: (x - a, y - b, z - c), max: (x + a, y + b, z + c) }

sample : U64, U32, F32, F32 -> List(Lbvh.Aabb)
sample = |n, seed, side, size|
	upto(n).map(|i| around((side * noise(seed, i, 1), side * noise(seed, i, 2), side * noise(seed, i, 3)), (0.1 + size * noise(seed, i, 4), 0.1 + size * noise(seed, i, 5), 0.1 + size * noise(seed, i, 6))))

rays_of : U64, U32, F32 -> List(Lbvh.Ray)
rays_of = |n, seed, side|
	upto(n).map(
		|i| {
			far = if (i % 4 == 0) 0.5 else 2.0
			o = (side * (0.5 + far * (noise(seed, i, 7) - 0.5)), side * (0.5 + far * (noise(seed, i, 8) - 0.5)), side * (-0.5 + far * noise(seed, i, 9)))
			(ox, oy, oz) = o
			(tx, ty, tz) = (side * noise(seed, i, 10), side * noise(seed, i, 11), side * noise(seed, i, 12))
			{ origin: o, dir: (tx - ox, ty - oy, tz - oz), tmax: if (i % 7 == 3) 0.3 else 1000.0 }
		},
	)

spec_of : U32, U32 -> Rg.Spec
spec_of = |capacity, cap| {
	words = Sort.table_words(capacity)
	wide = |n| { stride: Grid.stride(n, capacity), doubled: Bool.False }
	fixed = |stride| { stride, doubled: Bool.False }
	s = Lbvh.strides(capacity)
	{
		capacity,
		streams: [fixed(32), { stride: 8, doubled: Bool.True }, wide(words), wide(words), fixed(s.bounds), fixed(s.nodes), fixed(s.parents), fixed(s.flags), fixed(32), fixed(8), fixed(24), fixed(4 * (cap + 1))].concat(Scan.levels(words).map(wide)),
		params_windows: 1 + Lbvh.sort_windows,
		events: [],
		reads: [],
		latency: Fixed(1),
		max_steps: 1,
		stall_frames: 30,
		tag: 1,
	}
}

queries_passes : List(Rg.Pass)
queries_passes =
	Lbvh.ray_passes({ kernel: 0, params: 0, nodes: Fixed(5), rays: Fixed(8), hits: Fixed(9) })
		.concat(Lbvh.overlap_passes({ kernel: 0, params: 0, nodes: Fixed(5), queries: Fixed(10), results: Fixed(11) }))

build_graph : U32 -> Rg.Graph
build_graph = |capacity| {
	scratch = Scan.levels(Sort.table_words(capacity)).map_with_index(|_, i| Fixed(12 + i.to_u32_wrap()))
	roles = { kernel: 0, params: 0, sort_params: 1, boxes: Fixed(0), pairs: 1, table: Fixed(2), offsets: Fixed(3), scratch, bounds: Fixed(4), nodes: Fixed(5), parents: Fixed(6), flags: Fixed(7), capacity }
	{ kernels: Lbvh.kernels, passes: Lbvh.build_passes(roles).concat(queries_passes) }
}

refit_graph : Rg.Graph
refit_graph = {
	kernels: Lbvh.kernels,
	passes: Lbvh.refit_passes({ kernel: 0, params: 0, boxes: Fixed(0), nodes: Fixed(5), parents: Fixed(6), flags: Fixed(7) }).concat(queries_passes),
}

# Case `name`: one step from the puts and params. It also gives the buffers of the tree streams
# (nodes, parents, flags) after it.
emit : Str, U32, U32, Rg.Graph, List(Lbvh.Aabb), List(Lbvh.Ray), List(Lbvh.Aabb), List({ stream : U32, bytes : List(U8) }) -> (Str, List(List(U8)))
emit = |name, capacity, cap, graph, boxes, rays, queries, tree| {
	r = Cpu.start(spec_of(capacity, cap), graph) ?? crash "start"
	n = boxes.len().to_u32_wrap()
	put_words = |c, stream, count, words| words.fold(r.store.put_range(c, stream, 0, count), |c2, w| c2.u32(w))
	cpu0 = put_words(r.cpu, 0, n, boxes.fold([], |acc, b| acc.append(0xB0).concat(Lbvh.box_record(b)).append(0)))
	cpu1 = put_words(cpu0, 8, rays.len().to_u32_wrap(), rays.fold([], |acc, ray| acc.concat(Lbvh.ray_record(ray))))
	cpu2 = put_words(cpu1, 10, queries.len().to_u32_wrap(), queries.fold([], |acc, q| acc.concat(Lbvh.box_record(q))))
	cpu3 = tree.fold(cpu2, |c, t| put_words(c, t.stream, capacity, Words.words_of(t.bytes)))
	cpu4 = Lbvh.params(r.store, cpu3, 0, { n, box_words: 8, box_at: 1, rays: rays.len().to_u32_wrap(), queries: queries.len().to_u32_wrap(), cap })
	cpu5 = Lbvh.sort_params(r.store, cpu4, 1, n)
	handles = r.store.handles()
	(store, rec) = r.store.step(r.compiled, Rec.new(cpu5))
	cpu = rec.executor()
	cur = |i|
		match store.current(i) {
			Ok(c) => cpu.bytes_of(c.buf)
			Err(_) => []
		}
	text = Rec.case({ name: "rb-gpu-prims lbvh ${name}", faults: cpu.faults().len(), kernels: graph.kernels, buffers: Rec.filled(cpu5, handles), frames: [rec.frame(handles)], extra: "" })
	(text, [cur(5), cur(6), cur(7)])
}

build_case : Str, U32, U32, List(Lbvh.Aabb), List(Lbvh.Ray), List(Lbvh.Aabb) -> Str
build_case = |name, capacity, cap, boxes, rays, queries| emit(name, capacity, cap, build_graph(capacity), boxes, rays, queries, []).0

refit_case : U64 -> Str
refit_case = |count| {
	boxes = sample(count, 13, 60, 2)
	(_, tree) = emit("first", 1000, 5, build_graph(1000), boxes, [], [], [])
	moved = boxes.map_with_index(|b, i| around(((b.min.0 + b.max.0) / 2 + 6 * noise(14, i, 1) - 3, (b.min.1 + b.max.1) / 2, (b.min.2 + b.max.2) / 2), (1.0, 2.0 * noise(14, i, 2) + 0.1, 0.5)))
	streams = [{ stream: 5, bytes: tree.get(0) ?? [] }, { stream: 6, bytes: tree.get(1) ?? [] }, { stream: 7, bytes: tree.get(2) ?? [] }]
	emit("refit 1000", 1000, 5, refit_graph, moved, rays_of(512, 14, 60), sample(256, 15, 60, 6), streams).0
}

expect {
	dbg build_case("none", 4, 2, [], rays_of(3, 1, 10), sample(2, 9, 10, 2))
	dbg build_case("one", 1, 2, [around((1, 2, 3), (1, 1, 1))], [{ origin: (1, 2, -5), dir: (0, 0, 1), tmax: 100 }], [around((2, 2, 2), (0.5, 0.5, 0.5))])
	dbg build_case("two", 9, 4, sample(2, 3, 10, 3), rays_of(8, 3, 10), sample(4, 4, 10, 4))
	dbg build_case("corners", 8, 1, upto(8).map(|i| around((if (i % 2 == 1) 1.0 else 0.0, if (i // 2 % 2 == 1) 1.0 else 0.0, if (i // 4 == 1) 1.0 else 0.0), (0.25, 0.25, 0.25))), [], [])
	dbg build_case("equal", 6, 8, List.repeat(around((3, 3, 3), (1, 1, 1)), 6), rays_of(6, 2, 6), [around((3, 3, 3), (0.1, 0.1, 0.1))])
	dbg build_case("flat 300", 300, 2, sample(300, 7, 50, 2).map(|b| { ..b, min: (b.min.0, b.min.1, 0.0), max: (b.max.0, b.max.1, 0.0) }), rays_of(24, 7, 50), sample(20, 8, 50, 10))
	dbg build_case("650", 700, 3, sample(650, 11, 100, 3), rays_of(64, 11, 100), sample(40, 12, 100, 8))
	dbg build_case("1000", 1000, 8, sample(960, 21, 120, 2).concat(List.repeat(around((7, 7, 7), (1, 1, 1)), 40)), rays_of(1000, 21, 120), sample(256, 22, 120, 6))
	dbg refit_case(1000)
	Bool.True
}
