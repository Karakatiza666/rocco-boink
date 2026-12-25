import math.Camera
import math.Frustum
import math.Std140
import math.Vec3
import math.Vec4
import prims.Compact
import prims.Scan
import rbgpu.Cpu
import rbgpu.Rg
import rbgpu.Words
import "visible.wgsl" as visible_source : Str
import "args.wgsl" as args_source : Str

## Frustum culling and distance LOD of instances on the GPU (no occlusion test). Each instance
## is a bounding sphere. A step tests each one against the six planes of the view, sorts it
## into one of 3 LODs by the distance from the eye, makes a dense index list per LOD, and
## writes the arguments of an indirect indexed draw per LOD.
##
## Streams, none doubled: 0 bounds (16 bytes: center, radius; the app writes them, a radius
## below 0 marks an empty slot), 1 to 3 the LOD words of each slot, then flags, positions and
## the scratch of the compaction, then the args (15 words). Params window 0: the view (44
## words). Events 0 to 2: the list of each LOD, whose words are `slot + 1`, so a vertex stage
## reads `list[instance_index] - 1u`.
Cull :: [].{

	## The indices of one mesh in the index buffer, for one LOD.
	Mesh : { index_count : U32, first_index : U32, base_vertex : I32 }

	Bound : { center : Vec3.Vec3, radius : F32 }

	## `count`: slots in use. `lod1` and `lod2`: the distances from the eye where LOD 1 and
	## LOD 2 start (use `Cull.far` for a LOD that is not used). `meshes`: one per LOD; a
	## missing one draws nothing.
	View : { frustum : Frustum.Frustum, eye : Vec3.Vec3, count : U32, lod1 : F32, lod2 : F32, meshes : List(Cull.Mesh) }

	## `capacity`: the most instances (at least 16 are made). `counts`: read the args back, for
	## `counts`; with `Bool.False` there is no readback and `gate` never holds. `latency`,
	## `max_steps`, `stall_frames`, `tag`: as `Rg.Spec`.
	Config : { capacity : U32, counts : Bool, latency : Rg.Latency, max_steps : U32, stall_frames : U32, tag : U32 }

	## A distance past every instance.
	far : F32
	far = 1.0e19

	## The slots of the streams of a config.
	slots : Cull.Config -> U32
	slots = |cfg| if (cfg.capacity < 16) 16 else cfg.capacity

	## The index of the args stream. LOD k draws from byte `20 k`.
	args_stream : Cull.Config -> U32
	args_stream = |cfg| 6 + Scan.levels(Cull.slots(cfg)).len().to_u32_wrap()

	spec : Cull.Config -> Rg.Spec
	spec = |cfg| {
		cap = Cull.slots(cfg)
		word = { stride: 4, doubled: Bool.False }
		# Streams 1 to args_stream: 3 LOD words, flags, positions, scratch, args.
		words = List.repeat(word, Cull.args_stream(cfg).to_u64())
		list = { stride: 4, cap, form: PerSlot }
		{
			capacity: cap,
			streams: [{ stride: 16, doubled: Bool.False }].concat(words),
			params_windows: 1,
			events: [list, list, list],
			reads: if (cfg.counts) [Records({ role: Fixed(Cull.args_stream(cfg)), first: 0, count: 15 })] else [],
			latency: cfg.latency,
			max_steps: cfg.max_steps,
			stall_frames: cfg.stall_frames,
			tag: cfg.tag,
		}
	}

	## `visible`, `args`, then the kernels of `Compact` for 1-word records.
	kernels : List(Rg.Kernel)
	kernels = [
		kernel_of(visible_source, [(Read, 0), (Read, 16), (ReadWrite, 4), (ReadWrite, 4), (ReadWrite, 4)], visible_twin),
		kernel_of(args_source, [(Read, 0), (Read, 4), (Read, 4), (Read, 4), (ReadWrite, 4)], args_twin),
	].concat(Compact.kernels(1))

	## The passes of one step: `visible`, a compaction per LOD, `args`.
	graph : Cull.Config -> Rg.Graph
	graph = |cfg| {
		cap = Cull.slots(cfg)
		levels = Scan.levels(cap).len().to_u32_wrap()
		var $scratch = []
		var $s = 0.U32
		while $s < levels {
			$scratch = $scratch.append(6 + $s)
			$s = $s + 1
		}
		visible = { kernel: 0, binds: [Params(0), Fixed(0), Fixed(1), Fixed(2), Fixed(3)], items: Slots, repeat: 1 }
		compact = |lod| Compact.passes({ at: 2, records: 1 + lod, len: cap, flags: 4, positions: 5, scratch: $scratch, event: lod })
		args = { kernel: 1, binds: [Params(0), Count(0), Count(1), Count(2), Fixed(Cull.args_stream(cfg))], items: Count(3), repeat: 1 }
		{
			kernels: Cull.kernels,
			passes: [visible].concat(compact(0)).concat(compact(1)).concat(compact(2)).append(args),
		}
	}

	## The view of a camera, with `count` instances, the LOD distances and the meshes.
	view_of : Camera.Camera, F32, { count : U32, lod1 : F32, lod2 : F32, meshes : List(Cull.Mesh) } -> Cull.View
	view_of = |cam, aspect, v| {
		frustum: Camera.frustum(cam, aspect),
		eye: cam.eye,
		count: v.count,
		lod1: v.lod1,
		lod2: v.lod2,
		meshes: v.meshes,
	}

	## The 44 words of the params window: 6 planes, eye and count, the squared LOD distances,
	## 2 words of 0, and 4 words per mesh (index_count, first_index, base_vertex, 0).
	param_words : Cull.View -> List(U32)
	param_words = |v| {
		var $out = Std140.frustum(List.with_capacity(44), v.frustum)
		$out = $out
			.append(F32.to_bits(v.eye.x))
			.append(F32.to_bits(v.eye.y))
			.append(F32.to_bits(v.eye.z))
			.append(v.count)
			.append(F32.to_bits(squared(v.lod1)))
			.append(F32.to_bits(squared(v.lod2)))
			.append(0)
			.append(0)
		var $k = 0.U64
		while $k < 3 {
			m = v.meshes.get($k) ?? { index_count: 0, first_index: 0, base_vertex: 0 }
			$out = $out.append(m.index_count).append(m.first_index).append(m.base_vertex.to_u32_wrap()).append(0)
			$k = $k + 1
		}
		$out
	}

	## Write the view of the next step: the words of `param_words`, straight into the pen. It
	## makes no list, so a frame that calls it does not allocate.
	params : Rg.Store(b), e, Cull.View -> e where [e.write_header : e, b, U64, U32 -> e, e.u32 : e, U32 -> e]
	params = |store, pen, v| {
		f = v.frustum
		var $p = plane(plane(plane(plane(plane(plane(store.params(pen, 0, 176), f.left), f.right), f.bottom), f.top), f.near), f.far)
		$p = $p
			.u32(F32.to_bits(v.eye.x))
			.u32(F32.to_bits(v.eye.y))
			.u32(F32.to_bits(v.eye.z))
			.u32(v.count)
			.u32(F32.to_bits(squared(v.lod1)))
			.u32(F32.to_bits(squared(v.lod2)))
			.u32(0)
			.u32(0)
		var $k = 0.U64
		while $k < 3 {
			m = v.meshes.get($k) ?? { index_count: 0, first_index: 0, base_vertex: 0 }
			$p = $p.u32(m.index_count).u32(m.first_index).u32(m.base_vertex.to_u32_wrap()).u32(0)
			$k = $k + 1
		}
		$p
	}

	## Write the spheres of slots `first` onwards. Nothing is written when they do not fit.
	put_bounds : Rg.Store(b), e, Cull.Config, U32, List(Cull.Bound) -> e where [e.write_header : e, b, U64, U32 -> e, e.u32 : e, U32 -> e]
	put_bounds = |store, pen, cfg, first, bounds| {
		n = bounds.len()
		if n == 0 or first.to_u64() + n > Cull.slots(cfg).to_u64() {
			pen
		} else {
			bounds.fold(
				store.put_range(pen, 0, first, n.to_u32_wrap()),
				|p, b| p.u32(F32.to_bits(b.center.x)).u32(F32.to_bits(b.center.y)).u32(F32.to_bits(b.center.z)).u32(F32.to_bits(b.radius)),
			)
		}
	}

	## Load task: the buffers (owner `App`) and the store. The args buffer also gets
	## `Indirect` usage. `args`: the buffer of the indirect draws (LOD k from byte `20 k`).
	## `lists`: the buffer of the list of each LOD (`slot + 1` words from byte 256). Then make
	## the pipelines with `Rg.compile!(compiler, store, Cull.graph(cfg))`.
	new! : g, Cull.Config, (b -> U64) => Try({ store : Rg.Store(b), args : b, lists : List(b) }, [Refused(Rg.Problem), Failed(e)])
		where [g.Rg.GpuMaker(b, sf, e)]
	new! = |maker, cfg, id| {
		spec_ = Cull.spec(cfg)
		sizes = match Rg.layout(spec_) {
			Ok(s) => s
			Err(p) => return Err(Refused(p))
		}
		args_at = Cull.args_stream(cfg).to_u64()
		var $made = List.with_capacity(sizes.len())
		var $bufs = List.with_capacity(sizes.len())
		var $i = 0.U64
		for size in sizes {
			usage = if ($i == args_at) [Storage, CopySrc, CopyDst, Indirect] else [Storage, Vertex, CopySrc, CopyDst]
			match maker.buffer!({ size, usage, owner: App }) {
				Ok(buf) => {
					$made = $made.append({ buf, id: id(buf) })
					$bufs = $bufs.append(buf)
				}
				Err(e) => return Err(Failed(e))
			}
			$i = $i + 1
		}
		store = match Rg.from_buffers(spec_, $made) {
			Ok(s) => s
			Err(p) => return Err(Refused(p))
		}
		# The buffers are the streams, the params buffer, the three lists, then the answers.
		match ($bufs.get(args_at), $bufs.get(args_at + 2), $bufs.get(args_at + 3), $bufs.get(args_at + 4)) {
			(Ok(args), Ok(l0), Ok(l1), Ok(l2)) => Ok({ store, args, lists: [l0, l1, l2] })
			_ => Err(Refused(Buffers))
		}
	}

	## The instance count of each LOD in the answer of `step` (with `counts: Bool.True`).
	counts : Rg.Store(b), U64 -> Try(List(U32), [Missing])
	counts = |store, step| {
		at = store.at_of(step, 0)?
		Ok([store.u32_at(at + 4), store.u32_at(at + 24), store.u32_at(at + 44)])
	}

	## With no GPU and no store: the list of each LOD (instance slots) and the 15 words of the
	## args. The oracle of the graph.
	cull : Cull.View, List(Cull.Bound) -> { lists : List(List(U32)), args : List(U32) }
	cull = |v, bounds| {
		var $l0 = []
		var $l1 = []
		var $l2 = []
		var $i = 0.U32
		for b in bounds {
			if $i < v.count and b.radius >= 0.0 and Frustum.sphere_visible(v.frustum, b.center, b.radius) {
				d = Vec3.sub(b.center, v.eye)
				d2 = d.x * d.x + d.y * d.y + d.z * d.z
				if d2 < squared(v.lod1) {
					$l0 = $l0.append($i)
				} else if d2 < squared(v.lod2) {
					$l1 = $l1.append($i)
				} else {
					$l2 = $l2.append($i)
				}
			}
			$i = $i + 1
		}
		lists = [$l0, $l1, $l2]
		var $args = []
		var $k = 0.U64
		for list in lists {
			m = v.meshes.get($k) ?? { index_count: 0, first_index: 0, base_vertex: 0 }
			$args = $args.append(m.index_count).append(list.len().to_u32_wrap()).append(m.first_index).append(m.base_vertex.to_u32_wrap()).append(0)
			$k = $k + 1
		}
		{ lists, args: $args }
	}
}

# The 4 words of a plane.
plane : e, Vec4.Vec4 -> e where [e.u32 : e, U32 -> e]
plane = |pen, p| pen.u32(F32.to_bits(p.x)).u32(F32.to_bits(p.y)).u32(F32.to_bits(p.z)).u32(F32.to_bits(p.w))

# A distance squared; below 0 counts as 0.
squared : F32 -> F32
squared = |d| if (d <= 0.0) 0.0 else d * d

kernel_of : Str, List(([Read, ReadWrite, Surface], U32)), Rg.Twin -> Rg.Kernel
kernel_of = |source, bindings, twin| {
	gpu: { contract: 1, source, entry: "main", workgroup: 64, bindings: bindings.map_with_index(|(access, stride), i| { slot: i.to_u32_wrap(), access, stride }) },
	twin,
}

# ------------------------------------------------------------------ twins

win : List(List(U8)), U64 -> List(U8)
win = |windows, i| windows.get(i) ?? []

# Word i of the params window, as a float.
param_f32 : List(U8), U64 -> F32
param_f32 = |params, i| Words.get_f32(params, 4 * i)

# The six planes test of `inside` in visible.wgsl.
inside : List(U8), F32, F32, F32, F32 -> Bool
inside = |params, x, y, z, radius| {
	var $k = 0.U64
	var $in = Bool.True
	while $in and $k < 6 {
		at = 4 * $k
		d = param_f32(params, at) * x + param_f32(params, at + 1) * y + param_f32(params, at + 2) * z + param_f32(params, at + 3)
		$in = d >= -radius
		$k = $k + 1
	}
	$in
}

# The LOD of slot i, or 3 when it is in no list.
lod_of : List(U8), List(U8), U64 -> U32
lod_of = |params, bounds, i| {
	if i >= Words.get(params, 108).to_u64() {
		return 3
	}
	x = Words.get_f32(bounds, 16 * i)
	y = Words.get_f32(bounds, 16 * i + 4)
	z = Words.get_f32(bounds, 16 * i + 8)
	radius = Words.get_f32(bounds, 16 * i + 12)
	if !(radius >= 0.0 and inside(params, x, y, z, radius)) {
		return 3
	}
	dx = x - param_f32(params, 24)
	dy = y - param_f32(params, 25)
	dz = z - param_f32(params, 26)
	d2 = dx * dx + dy * dy + dz * dz
	if d2 < param_f32(params, 28) {
		0
	} else if d2 < param_f32(params, 29) {
		1
	} else {
		2
	}
}

visible_twin : Rg.Twin
visible_twin = |d, windows| {
	params = win(windows, 0)
	bounds = win(windows, 1)
	n = win(windows, 2).len() // 4
	out = Words.each(
		d.groups,
		d.workgroup,
		{ l0: win(windows, 2), l1: win(windows, 3), l2: win(windows, 4) },
		|o, id| {
			i = id.x.to_u64()
			if i >= n {
				o
			} else {
				lod = lod_of(params, bounds, i)
				{ l0, l1, l2 } = o
				{
					l0: Words.set(l0, 4 * i, if (lod == 0) id.x + 1 else 0),
					l1: Words.set(l1, 4 * i, if (lod == 1) id.x + 1 else 0),
					l2: Words.set(l2, 4 * i, if (lod == 2) id.x + 1 else 0),
				}
			}
		},
	)
	[params, bounds, out.l0, out.l1, out.l2]
}

args_twin : Rg.Twin
args_twin = |_, windows| {
	params = win(windows, 0)
	var $args = win(windows, 4)
	var $k = 0.U64
	while $k < 3 {
		count = Words.get(win(windows, 1 + $k), 0)
		# Mesh k: words 32 + 4 k of the params.
		mesh = 128 + 16 * $k
		at = 20 * $k
		$args = Words.set($args, at, Words.get(params, mesh))
		$args = Words.set($args, at + 4, count)
		$args = Words.set($args, at + 8, Words.get(params, mesh + 4))
		$args = Words.set($args, at + 12, Words.get(params, mesh + 8))
		$args = Words.set($args, at + 16, 0)
		$k = $k + 1
	}
	[params, win(windows, 1), win(windows, 2), win(windows, 3), $args]
}

# ------------------------------------------------------------------ tests

config : U32 -> Cull.Config
config = |capacity| { capacity, counts: Bool.True, latency: Fixed(1), max_steps: 1, stall_frames: 30, tag: 3 }

meshes : List(Cull.Mesh)
meshes = [
	{ index_count: 36, first_index: 0, base_vertex: 0 },
	{ index_count: 12, first_index: 36, base_vertex: 8 },
	{ index_count: 6, first_index: 48, base_vertex: -1 },
]

# A field of spheres on a grid around the origin, with radii from 0 to 1.5 and one empty slot
# in each 13.
field : U32 -> List(Cull.Bound)
field = |count| {
	var $out = List.with_capacity(count.to_u64())
	var $i = 0.U32
	while $i < count {
		x = ($i % 17).to_f32() * 5.0 - 40.0
		y = ($i % 3).to_f32() * 2.0 - 2.0
		z = ($i // 17).to_f32() * 5.0 - 40.0
		radius = if ($i % 13 == 7) -1.0 else ($i % 4).to_f32() * 0.5
		$out = $out.append({ center: { x, y, z }, radius })
		$i = $i + 1
	}
	$out
}

# The camera of step `s` of a scripted path: it flies along -z and turns.
path_view : U32, U32 -> Cull.View
path_view = |s, count| {
	t = s.to_f32()
	cam = Camera.fly({ x: t * 3.0 - 6.0, y: 4.0, z: 30.0 - t * 9.0 }, 3.1415927 + t * 0.6, -0.2)
	Cull.view_of(cam, 1.5, { count, lod1: 20.0, lod2: 45.0, meshes })
}

# A view that looks along -z from the origin, 90 degrees both ways, from 1 to 100.
ahead : U32, F32, F32 -> Cull.View
ahead = |count, lod1, lod2| {
	cam = { eye: { x: 0.0, y: 0.0, z: 0.0 }, target: { x: 0.0, y: 0.0, z: -1.0 }, up: { x: 0.0, y: 1.0, z: 0.0 }, fovy: 1.5707964, near: 1.0, far: 100.0 }
	Cull.view_of(cam, 1.0, { count, lod1, lod2, meshes })
}

ball : F32, F32 -> Cull.Bound
ball = |x, z| { center: { x, y: 0.0, z }, radius: 0.0 }

# The graph on the CPU executor, one step per view, with the bounds written before the first.
run : Cull.Config, List(Cull.Bound), List(Cull.View) -> { steps : List({ lists : List(List(U32)), args : List(U32) }), counts : List(List(U32)), faults : List(Str) }
run = |cfg, bounds, views| {
	g = Cull.graph(cfg)
	r = Cpu.start(Cull.spec(cfg), g) ?? crash "run"
	handles = r.store.handles()
	args_at = Cull.args_stream(cfg).to_u64()
	var $store = r.store
	var $cpu = Cull.put_bounds(r.store, r.cpu, cfg, 0, bounds)
	var $arrivals = Cpu.Arrivals.from_bytes([1, 0, 0, 0])
	var $steps = []
	var $counts = []
	for v in views {
		(s1, _) = $store.turn(Vsync).take($arrivals).gate()
		(s2, cpu1) = s1.step(r.compiled, Cull.params(s1, $cpu, v))
		(cpu2, arrivals) = cpu1.end_frame()
		$arrivals = arrivals
		$cpu = cpu2
		$store = s2
		var $lists = []
		var $k = 0.U64
		while $k < 3 {
			bytes = cpu2.bytes_at(handles.get(args_at + 2 + $k) ?? 0)
			count = Words.get(bytes, 0).to_u64()
			$lists = $lists.append(Words.words_of(bytes.sublist({ start: 256, len: 4 * count })).map(|w| w - 1))
			$k = $k + 1
		}
		args = Words.words_of(cpu2.bytes_at(handles.get(args_at) ?? 0).sublist({ start: 0, len: 60 }))
		$steps = $steps.append({ lists: $lists, args })
		(s3, _) = $store.turn(Vsync).take(arrivals).gate()
		$store = s3
		$counts = $counts.append(Cull.counts(s3, s3.next_step() - 1) ?? [])
	}
	{ steps: $steps, counts: $counts, faults: $cpu.faults() }
}

# The graph equals `cull` for each view, and its readback holds the counts.
agrees : U32, U32, List(Cull.View) -> Bool
agrees = |capacity, count, views| {
	bounds = field(count)
	got = run(config(capacity), bounds, views)
	want = views.map(|v| Cull.cull(v, bounds))
	got.faults == []
		and got.steps == want
		and got.counts == want.map(|w| w.lists.map(|l| l.len().to_u32_wrap()))
}

# The counts of a scripted camera path.
expect agrees(289, 289, [path_view(0, 289), path_view(1, 289), path_view(2, 289), path_view(3, 289), path_view(4, 289)])

# The path sees all three LODs and culls some.
expect {
	r = Cull.cull(path_view(1, 289), field(289))
	sizes = r.lists.map(|l| l.len())
	seen = sizes.fold(0, |n, m| n + m)
	sizes.all(|n| n > 0) and seen < 260
}

# Fewer slots than capacity, a count below the bounds, more than one block of 64, and a small
# capacity (16 slots are made).
expect agrees(200, 130, [path_view(1, 100)]) and agrees(3, 3, [path_view(1, 3)])

# Two levels of scratch.
expect agrees(4160, 4160, [path_view(2, 4160)])

# Each plane through the graph: just inside, then just outside, along -z at depth 10.
expect {
	bounds = [ball(-9.9, -10.0), ball(-10.1, -10.0), ball(9.9, -10.0), ball(10.1, -10.0), ball(0.0, -1.1), ball(0.0, -0.9), ball(0.0, -99.0), ball(0.0, -101.0), ball(0.0, 10.0)]
	r = run(config(16), bounds, [ahead(9, Cull.far, Cull.far)])
	r.steps.map(|s| s.lists) == [[[0, 2, 4, 6], [], []]]
}

# The radius counts: a sphere behind a plane by less than its radius is seen.
expect {
	b = |radius| { center: { x: -11.0, y: 0.0, z: -10.0 }, radius }
	Cull.cull(ahead(2, Cull.far, Cull.far), [b(0.8), b(0.6)]).lists == [[0], [], []]
}

# An empty slot (radius below 0) and a slot past the count are in no list.
expect {
	bounds = [{ center: { x: 0.0, y: 0.0, z: -5.0 }, radius: -0.5 }, ball(0.0, -5.0), ball(0.0, -6.0)]
	run(config(16), bounds, [ahead(2, Cull.far, Cull.far)]).steps.map(|s| s.lists) == [[[1], [], []]]
}

# The LOD edges: the distance where a LOD starts belongs to that LOD.
expect {
	bounds = [ball(0.0, -9.5), ball(0.0, -10.0), ball(0.0, -19.5), ball(0.0, -20.0), ball(0.0, -50.0)]
	v = ahead(5, 10.0, 20.0)
	r = run(config(16), bounds, [v])
	r.steps.map(|s| s.lists) == [[[0], [1, 2], [3, 4]]] and Cull.cull(v, bounds).lists == [[0], [1, 2], [3, 4]]
}

# The LOD distance is from the eye, not along the view.
expect {
	v = ahead(1, 10.0, 20.0)
	run(config(16), [ball(8.0, -8.0)], [v]).steps.map(|s| s.lists) == [[[], [0], []]]
}

# The args in the WebGPU layout: index_count, instance_count, first_index, base_vertex,
# first_instance.
expect {
	bounds = [ball(0.0, -5.0), ball(0.0, -15.0), ball(0.0, -16.0), ball(0.0, -25.0), ball(0.0, -26.0), ball(0.0, -27.0)]
	r = run(config(16), bounds, [ahead(6, 10.0, 20.0)])
	r.steps.map(|s| s.args) == [[36, 1, 0, 0, 0, 12, 2, 36, 8, 0, 6, 3, 48, 0xFFFF_FFFF, 0]]
}

# A view with no mesh draws nothing.
expect {
	v = { ..ahead(1, Cull.far, Cull.far), meshes: [] }
	Cull.cull(v, [ball(0.0, -5.0)]).args == [0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
}

expect {
	words = Cull.param_words(ahead(7, -1.0, 3.0))
	v = ahead(7, -1.0, 3.0)
	words.len() == 44
		and words.sublist({ start: 0, len: 24 }) == Std140.frustum([], v.frustum)
		and words.get(27) == Ok(7)
		and words.get(28) == Ok(F32.to_bits(0.0))
		and words.get(29) == Ok(F32.to_bits(9.0))
		and words.sublist({ start: 32, len: 4 }) == [36, 0, 0, 0]
}

# Bounds that do not fit are not written.
expect {
	cfg = config(16)
	r = Cpu.start(Cull.spec(cfg), Cull.graph(cfg)) ?? crash "start"
	cpu = Cull.put_bounds(r.store, Cull.put_bounds(r.store, r.cpu, cfg, 15, [ball(1.0, 1.0), ball(1.0, 1.0)]), cfg, 0, [])
	cpu.faults() == [] and cpu.bytes_at(r.store.handles().get(0) ?? 0).all(|b| b == 0)
}

# No readback: the spec has no reads, so `gate` never holds.
expect Cull.spec({ ..config(100), counts: Bool.False }).reads == []

expect Cull.args_stream(config(1)) == 6 and Cull.args_stream(config(4096)) == 7 and Cull.args_stream(config(262144)) == 8

# The graph fits the default limits of WebGPU at the largest size of 0.0.9.
expect {
	cfg = config(262144)
	Rg.check(Cull.spec(cfg), Cull.graph(cfg), Rg.default_limits).is_ok()
}
