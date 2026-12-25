import rbgpu.Cpu
import rbgpu.Rg
import rbgpu.Words
import prims.Grid
import prims.Lbvh
import prims.Scan
import prims.Sort
import "boxes.wgsl" as boxes_source : Str
import "rays.wgsl" as rays_source : Str
import "markers.wgsl" as markers_source : Str
import "report.wgsl" as report_source : Str

## The scene of examples/rays. One step of a graph moves the boxes (`boxes.wgsl`), builds or
## refits the tree over them, makes the rays of the fan (`rays.wgsl`), casts them and writes a
## marker instance for each hit (`markers.wgsl`). `report.wgsl` puts the hit count and one hit of
## each row of the fan into the small stream that is read back. Every value of the boxes, the eye and the ray
## targets is a multiple of 1 / 64 below 64 in size, so it is exact in F32.
##
## | Stream | Records | Stride |
## | --- | --- | --- |
## | 0 | the boxes: min and max | 24 |
## | 1 | the sort pairs of the tree, doubled | 8 |
## | 2 to 7 | the tree: sort table and offsets, bounds, nodes, parents, flags | |
## | 8, 9 | rays and hits | 32, 8 |
## | 10, 11 | the instances of the boxes and of the markers | 48 |
## | 12 | the report: the hit count, then `side` hits | 8 |
Field :: [].{

	## `boxes` boxes and a fan of `side` by `side` rays (`side` a power of 2).
	Size : { boxes : U32, side : U32 }

	## The streams that the app draws and reads.
	hit_stream : U32
	hit_stream = 9

	box_instances : U32
	box_instances = 10

	marker_instances : U32
	marker_instances = 11

	report_stream : U32
	report_stream = 12

	## The ray of report record 1 + k: one of each row of the fan.
	sampled : Field.Size, U32 -> U32
	sampled = |size, k| k * size.side + (k * 37).rem_by(size.side)

	## The tag of the readbacks.
	tag : U32
	tag = 9

	rays : Field.Size -> U32
	rays = |size| size.side * size.side

	## The slots of each stream: enough for the boxes and the rays.
	capacity : Field.Size -> U32
	capacity = |size| size.boxes.max(Field.rays(size))

	## A step reads the report back. A step waits when the answer of 2 steps before is not there, so
	## a slow GPU slows the scene; after 600 frames of waiting the answer counts as lost.
	spec : Field.Size -> Rg.Spec
	spec = |size| {
		slots = Field.capacity(size)
		words = Sort.table_words(slots)
		wide = |n| { stride: Grid.stride(n, slots), doubled: Bool.False }
		fixed = |stride| { stride, doubled: Bool.False }
		s = Lbvh.strides(slots)
		{
			capacity: slots,
			streams: [fixed(24), { stride: 8, doubled: Bool.True }, wide(words), wide(words), fixed(s.bounds), fixed(s.nodes), fixed(s.parents), fixed(s.flags), fixed(32), fixed(8), fixed(48), fixed(48), fixed(8)].concat(Scan.levels(words).map(wide)),
			params_windows: 2 + Lbvh.sort_windows,
			events: [],
			reads: [Records({ role: Fixed(Field.report_stream), first: 0, count: 1 + size.side })],
			latency: WhenReady({ max: 2 }),
			max_steps: 1,
			stall_frames: 600,
			tag: Field.tag,
		}
	}

	## The kernels: those of `Lbvh`, then `boxes`, `rays`, `markers` and `report`.
	kernels : {} -> List(Rg.Kernel)
	kernels = |{}| Lbvh.kernels.concat(
		[
			kernel_of(boxes_source, [(Read, 0), (ReadWrite, 24), (ReadWrite, 48)], boxes_twin),
			kernel_of(rays_source, [(Read, 0), (ReadWrite, 32)], rays_twin),
			kernel_of(markers_source, [(Read, 0), (Read, 8), (ReadWrite, 48)], markers_twin),
			kernel_of(report_source, [(Read, 0), (Read, 8), (ReadWrite, 8)], report_twin),
		],
	)

	## The step that builds the tree again.
	build_graph : Field.Size -> Rg.Graph
	build_graph = |size| {
		slots = Field.capacity(size)
		scratch = Scan.levels(Sort.table_words(slots)).map_with_index(|_, i| Fixed(13 + i.to_u32_wrap()))
		roles = { kernel: 0, params: 0, sort_params: 2, boxes: Fixed(0), pairs: 1, table: Fixed(2), offsets: Fixed(3), scratch, bounds: Fixed(4), nodes: Fixed(5), parents: Fixed(6), flags: Fixed(7), capacity: slots }
		graph_of(size, Lbvh.build_passes(roles))
	}

	## The step that keeps the tree and sets its boxes again. Only after a build.
	refit_graph : Field.Size -> Rg.Graph
	refit_graph = |size| graph_of(size, Lbvh.refit_passes({ kernel: 0, params: 0, boxes: Fixed(0), nodes: Fixed(5), parents: Fixed(6), flags: Fixed(7) }))

	## The params of step `step`, before the step.
	params : Rg.Store(b), e, Field.Size, U32 -> e where [e.write_header : e, b, U64, U32 -> e, e.u32 : e, U32 -> e]
	params = |store, pen, size, step| {
		p0 = Lbvh.params(store, pen, 0, { n: size.boxes, box_words: 6, box_at: 0, rays: Field.rays(size), queries: 0, cap: 0 })
		p1 = store.params(p0, 1, 16).u32(size.boxes).u32(step).u32(size.side).u32(0)
		Lbvh.sort_params(store, p1, 2, size.boxes)
	}

	## The eye of step `step`, as the kernels have it.
	eye : U32 -> (F32, F32, F32)
	eye = |step| (
		wave(step.times_wrap(0x0030_0000)).to_f32() * 0.015625 - 32,
		28,
		wave(step.times_wrap(0x0024_0000).plus_wrap(0x4000_0000)).to_f32() * 0.015625 - 32,
	)

	## The point on the ground that ray i aims at.
	target : Field.Size, U32 -> (F32, F32, F32)
	target = |size, i| {
		cell = 64.0 / size.side.to_f32()
		((i.rem_by(size.side).to_f32() + 0.5) * cell - 32, 0, ((i // size.side).to_f32() + 0.5) * cell - 32)
	}

	## Box i at step `step`, as the `boxes` kernel writes it.
	box_of : U32, U32 -> Lbvh.Aabb
	box_of = |i, step| {
		(x, y, z) = centre(i, step)
		h = half_of(i)
		{ min: (x - h, y - h, z - h), max: (x + h, y + h, z + h) }
	}
}

kernel_of : Str, List(([Read, ReadWrite, Surface], U32)), Rg.Twin -> Rg.Kernel
kernel_of = |source, bindings, twin| {
	gpu: { contract: 1, source, entry: "main", workgroup: 64, bindings: bindings.map_with_index(|(access, stride), i| { slot: i.to_u32_wrap(), access, stride }) },
	twin,
}

# The scene passes around the tree passes: boxes, tree, rays, casts, markers.
graph_of : Field.Size, List(Rg.Pass) -> Rg.Graph
graph_of = |size, tree| {
	n = Lbvh.kernels.len().to_u32_wrap()
	scene = Params(1)
	passes = [{ kernel: n, binds: [scene, Fixed(0), Fixed(Field.box_instances)], items: Count(size.boxes), repeat: 1 }]
		.concat(tree)
		.append({ kernel: n + 1, binds: [scene, Fixed(8)], items: Count(Field.rays(size)), repeat: 1 })
		.concat(Lbvh.ray_passes({ kernel: 0, params: 0, nodes: Fixed(5), rays: Fixed(8), hits: Fixed(Field.hit_stream) }))
		.append({ kernel: n + 2, binds: [scene, Fixed(Field.hit_stream), Fixed(Field.marker_instances)], items: Count(Field.rays(size)), repeat: 1 })
		.append({ kernel: n + 3, binds: [scene, Fixed(Field.hit_stream), Fixed(Field.report_stream)], items: Count(1), repeat: 1 })
	{ kernels: Field.kernels({}), passes }
}

# ------------------------------------------------------------------ the math of the kernels

mix_bits : U32, U32 -> U32
mix_bits = |i, k| {
	a = i.times_wrap(2654435761).bitwise_xor(k.times_wrap(0x9E37_79B9))
	b = a.bitwise_xor(a.shr_zf_wrap(15)).times_wrap(2246822519)
	c = b.bitwise_xor(b.shr_zf_wrap(13)).times_wrap(3266489917)
	c.bitwise_xor(c.shr_zf_wrap(16))
}

wave : U32 -> U32
wave = |p| (if (p < 0x8000_0000) p else p.bitwise_not()).shr_zf_wrap(19)

phase : U32, U32, U32 -> U32
phase = |i, axis, step| mix_bits(i, axis).plus_wrap(step.times_wrap(mix_bits(i, 3 + axis).shr_zf_wrap(11) + 0x0020_0000))

centre : U32, U32 -> (F32, F32, F32)
centre = |i, step| (
	wave(phase(i, 0, step)).to_f32() * 0.015625 - 32,
	wave(phase(i, 1, step)).shr_zf_wrap(2).to_f32() * 0.015625 + 0.75,
	wave(phase(i, 2, step)).to_f32() * 0.015625 - 32,
)

half_of : U32 -> F32
half_of = |i| mix_bits(i, 6).bitwise_and(31).to_f32() * 0.015625 + 0.25

win : List(List(U8)), U64 -> List(U8)
win = |windows, i| windows.get(i) ?? []

word : List(U8), U64 -> U32
word = |bytes, i| Words.get(bytes, 4 * i)

# Write `values` from word `at`.
put_words : List(U8), U64, List(U32) -> List(U8)
put_words = |bytes, at, values| {
	var $b = bytes
	var $k = at
	for v in values {
		$b = Words.set($b, 4 * $k, v)
		$k = $k + 1
	}
	$b
}

instance_words : (F32, F32, F32), U32, F32 -> List(U32)
instance_words = |(x, y, z), colour, size| [x.to_bits(), y.to_bits(), z.to_bits(), colour, 0, 0, 0, 0x3F80_0000, size.to_bits(), size.to_bits(), size.to_bits(), 0]

boxes_twin : Rg.Twin
boxes_twin = |_, windows| {
	params = win(windows, 0)
	n = word(params, 0)
	step = word(params, 1)
	var $boxes = win(windows, 1)
	var $instances = win(windows, 2)
	var $i = 0.U32
	while $i < n {
		i = $i
		(x, y, z) = centre(i, step)
		h = half_of(i)
		c = mix_bits(i, 7)
		colour = (60 + c.bitwise_and(63)).bitwise_or((90 + c.shr_zf_wrap(8).bitwise_and(63)).shl_wrap(8)).bitwise_or(200.U32.shl_wrap(16)).bitwise_or(0xFF00_0000)
		$boxes = put_words($boxes, 6 * i.to_u64(), Lbvh.box_record(Field.box_of(i, step)))
		$instances = put_words($instances, 12 * i.to_u64(), instance_words((x, y, z), colour, h))
		$i = $i + 1
	}
	[params, $boxes, $instances]
}

inverse_of : F32 -> F32
inverse_of = |d|
	if d.abs() < 1.0e-30 {
		if (d.to_bits() >= 0x8000_0000) -1.0e30 else 1.0e30
	} else {
		1.0 / d
	}

rays_twin : Rg.Twin
rays_twin = |_, windows| {
	params = win(windows, 0)
	step = word(params, 1)
	side = word(params, 2)
	(ex, ey, ez) = Field.eye(step)
	var $rays = win(windows, 1)
	var $i = 0.U32
	while $i < side * side {
		(tx, ty, tz) = Field.target({ boxes: 0, side }, $i)
		record = [ex.to_bits(), ey.to_bits(), ez.to_bits(), 0x3F80_0000, inverse_of(tx - ex).to_bits(), inverse_of(ty - ey).to_bits(), inverse_of(tz - ez).to_bits(), 0]
		$rays = put_words($rays, 8 * $i.to_u64(), record)
		$i = $i + 1
	}
	[params, $rays]
}

markers_twin : Rg.Twin
markers_twin = |_, windows| {
	params = win(windows, 0)
	step = word(params, 1)
	side = word(params, 2)
	hits = win(windows, 1)
	(ex, ey, ez) = Field.eye(step)
	var $instances = win(windows, 2)
	var $i = 0.U32
	while $i < side * side {
		k = $i.to_u64()
		(tx, _, tz) = Field.target({ boxes: 0, side }, $i)
		t = F32.from_bits(word(hits, 2 * k + 1))
		hit = word(hits, 2 * k) != Lbvh.none
		at = if (hit) (ex + (tx - ex) * t, ey - ey * t, ez + (tz - ez) * t) else (0.0, 0.0, 0.0)
		size = if (hit) 0.125 else 0.0
		$instances = put_words($instances, 12 * k, instance_words(at, 0xFF20_E0FF, size))
		$i = $i + 1
	}
	[params, hits, $instances]
}

report_twin : Rg.Twin
report_twin = |_, windows| {
	params = win(windows, 0)
	side = word(params, 2)
	hits = win(windows, 1)
	var $report = win(windows, 2)
	var $found = 0.U32
	var $i = 0.U32
	while $i < side * side {
		if word(hits, 2 * $i.to_u64()) != Lbvh.none {
			$found = $found + 1
		}
		$i = $i + 1
	}
	$report = put_words($report, 0, [$found, 0])
	var $k = 0.U32
	while $k < side {
		at = 2 * Field.sampled({ boxes: 0, side }, $k).to_u64()
		$report = put_words($report, 2 * ($k.to_u64() + 1), [word(hits, at), word(hits, at + 1)])
		$k = $k + 1
	}
	[params, hits, $report]
}

# ------------------------------------------------------------------ tests

# Every value of the boxes and of the eye is a multiple of 1 / 64 below 64 in size.
expect {
	exact = |v| v.abs() < 64 and (v * 64).to_i64_wrap().to_f32() == v * 64
	var $ok = Bool.True
	var $i = 0.U32
	while $i < 200 {
		b = Field.box_of($i, $i.times_wrap(977))
		(ex, ey, ez) = Field.eye($i.times_wrap(977))
		$ok = $ok and exact(b.min.0) and exact(b.min.1) and exact(b.max.2) and exact(ex) and exact(ey) and exact(ez)
		$i = $i + 1
	}
	$ok
}

small : Field.Size
small = { boxes: 60, side: 8 }

Run : { store : Rg.Store(Cpu.Buf), build : Rg.Compiled(U32), refit : Rg.Compiled(U32), cpu : Cpu }

start : Field.Size -> Run
start = |size| {
	made = Cpu.start(Field.spec(size), Field.build_graph(size)) ?? crash "start"
	refit = Rg.compile(made.store, Field.refit_graph(size), Rg.cpu_limits, upto(Field.kernels({}).len().to_u32_wrap())) ?? crash "compile"
	{ store: made.store, build: made.compiled, refit: refit, cpu: made.cpu }
}

advance : Run, Field.Size, U32, Bool -> Run
advance = |r, size, step, build| {
	cpu0 = Field.params(r.store, r.cpu, size, step)
	compiled = if (build) r.build else r.refit
	(store, cpu) = r.store.step(compiled, cpu0)
	{ store, build: r.build, refit: r.refit, cpu }
}

# The hits of the graph are the nearest boxes that `Lbvh.ray_of` finds by brute force, after a
# build and after refits.
agrees : Run, Field.Size, U32 -> Bool
agrees = |r, size, step| {
	boxes = upto(size.boxes).map(|i| Field.box_of(i, step))
	bytes = match r.store.current(Field.hit_stream) {
		Ok(c) => r.cpu.bytes_of(c.buf)
		Err(_) => []
	}
	(ex, ey, ez) = Field.eye(step)
	upto(Field.rays(size)).fold(
		Bool.True,
		|ok, i| {
			(tx, ty, tz) = Field.target(size, i)
			want = Lbvh.ray_of(boxes, { origin: (ex, ey, ez), dir: (tx - ex, ty - ey, tz - ez), tmax: 1 })
			ok and word(bytes, 2 * i.to_u64()) == want.slot
		},
	)
}

upto : U32 -> List(U32)
upto = |n| {
	var $out = []
	var $i = 0.U32
	while $i < n {
		$out = $out.append($i)
		$i = $i + 1
	}
	$out
}

expect {
	r1 = advance(start(small), small, 1, Bool.True)
	r2 = advance(r1, small, 2, Bool.False)
	r3 = advance(r2, small, 60, Bool.False)
	agrees(r1, small, 1) and agrees(r2, small, 2) and agrees(r3, small, 60) and r3.cpu.faults() == []
}

# Some rays hit a box and some do not.
expect {
	r = advance(start(small), small, 1, Bool.True)
	bytes = match r.store.current(Field.hit_stream) {
		Ok(c) => r.cpu.bytes_of(c.buf)
		Err(_) => []
	}
	hit = upto(Field.rays(small)).count_if(|i| word(bytes, 2 * i.to_u64()) != Lbvh.none)
	hit > 0 and hit < Field.rays(small).to_u64()
}

expect Rg.check(Field.spec({ boxes: 1500, side: 64 }), Field.build_graph({ boxes: 1500, side: 64 }), Rg.default_limits).is_ok()

expect Rg.check(Field.spec({ boxes: 1500, side: 64 }), Field.refit_graph({ boxes: 1500, side: 64 }), Rg.default_limits).is_ok()

# The report: the count of hits, then the hit of one ray of each row.
expect {
	r = advance(start(small), small, 1, Bool.True)
	bytes = |i|
		match r.store.current(i) {
			Ok(c) => r.cpu.bytes_of(c.buf)
			Err(_) => []
		}
	hits = bytes(Field.hit_stream)
	report = bytes(Field.report_stream)
	found = upto(Field.rays(small)).count_if(|i| word(hits, 2 * i.to_u64()) != Lbvh.none)
	sampled = upto(small.side).fold(
		Bool.True,
		|ok, k| {
			at = 2 * Field.sampled(small, k).to_u64()
			out = 2 * (k.to_u64() + 1)
			ok and word(report, out) == word(hits, at) and word(report, out + 1) == word(hits, at + 1)
		},
	)
	word(report, 0).to_u64() == found and sampled
}

# A box is 0.5 to 1.5 wide, and the sampled rays go down the rows and across the columns.
expect {
	narrow = upto(100).fold(
		Bool.True,
		|ok, i| {
			b = Field.box_of(i, 7)
			w = b.max.0 - b.min.0
			ok and w >= 0.5 and w <= 1.5
		},
	)
	narrow and Field.sampled(small, 1) == 13 and Field.sampled(small, 2) == 18
}

# The marker of a ray that hits has a size; the marker of a miss has none.
expect {
	r = advance(start(small), small, 1, Bool.True)
	bytes = |i|
		match r.store.current(i) {
			Ok(c) => r.cpu.bytes_of(c.buf)
			Err(_) => []
		}
	hits = bytes(Field.hit_stream)
	markers = bytes(Field.marker_instances)
	upto(Field.rays(small)).fold(
		Bool.True,
		|ok, i| {
			size = word(markers, 12 * i.to_u64() + 8)
			want = if (word(hits, 2 * i.to_u64()) != Lbvh.none) 0x3E00_0000 else 0
			ok and size == want
		},
	)
}
