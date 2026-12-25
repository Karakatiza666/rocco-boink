import rbgpu.Cpu
import rbgpu.Rg
import rbgpu.Words
import math.Math
import math.Quat
import math.Vec3
import phys.Phys
import phys.Sim
import Kernels

## A grid of `cols` by `rows` vertices on the GPU (`b`: its buffers, `p`: its pipelines).
## `init` writes the first positions, a step runs the graph, and the position and normal
## buffers hold the mesh. Vertex `row * cols + col` starts at `origin + col * right +
## row * down`, and that layout gives the rest lengths. Nothing is read back.
##
## The methods write GPU command words into any pen with the methods of `core.Encoder`. At the
## start: `init`. In a fixed step: `clear_colliders`, `add_collider` or `mirror` (or `mirror_all`
## for both), `set_wind`, then `step`, before the first render pass.
##
## To draw, make an index buffer of `indices` once, and pass `positions`, `normals`,
## `index_count` and `mesh_layout` to `Solid.mesh_stream` of `rb-draw` after the step. The
## buffer of `positions` changes with each step, so take it each frame. `examples/cloth` shows
## this.
##
## Limits: at most 128 by 128 vertices; no self collision; no tearing; colliders do not give
## their speed or a friction to the cloth; a vertex is tested, not the triangles, so a small or
## sharp collider can pass between vertices.
Cloth(b, p) :: {
	store : Rg.Store(b),
	compiled : Rg.Compiled(p),
	cfg : Cloth.Config,
	buffers : { a : { buf : b, id : U64 }, b : { buf : b, id : U64 } },
	wind : Vec3.Vec3,
	colliders : List(U32),
}.{

	## `pins`: vertices that never move. `compliance`: the softness of the stretch, shear and
	## bend constraints (0: rigid). `drag`: the part of the speed difference to the wind along
	## the normal that a vertex takes per second. `damping`: the part of the speed lost per
	## second. `substeps`: parts of a step, each with `iterations` turns of the solver; more
	## substeps give stiffer cloth. `omega`: over-relaxation of a turn. `thickness`: the
	## distance that a vertex keeps from colliders and the ground. `colliders`: the most
	## colliders of a step, at most 16.
	Config : {
		cols : U32,
		rows : U32,
		origin : Vec3.Vec3,
		right : Vec3.Vec3,
		down : Vec3.Vec3,
		pins : List(U32),
		gravity : Vec3.Vec3,
		wind : Vec3.Vec3,
		drag : F32,
		damping : F32,
		compliance : { stretch : F32, shear : F32, bend : F32 },
		substeps : U32,
		iterations : U32,
		omega : F32,
		thickness : F32,
		ground : [NoGround, Ground(F32)],
		colliders : U32,
	}

	## A collider in world units. A box has half sizes and a rotation; a capsule goes from `a`
	## to `b`.
	Collider : [
		Sphere({ at : Vec3.Vec3, r : F32 }),
		Capsule({ a : Vec3.Vec3, b : Vec3.Vec3, r : F32 }),
		Box({ at : Vec3.Vec3, half : Vec3.Vec3, turn : Quat.Quat }),
	]

	## A curtain of spacing 0.1 that hangs from its two top corners, the top at y = 2.
	config : U32, U32 -> Cloth.Config
	config = |cols, rows| {
		cols,
		rows,
		origin: { x: 0 - 0.05 * (cols - 1).to_f32(), y: 2, z: 0 },
		right: { x: 0.1, y: 0, z: 0 },
		down: { x: 0, y: -0.1, z: 0 },
		pins: [0, cols - 1],
		gravity: { x: 0, y: -9.8, z: 0 },
		wind: { x: 0, y: 0, z: 0 },
		drag: 2,
		damping: 0.5,
		compliance: { stretch: 0, shear: 0.000001, bend: 0.0001 },
		substeps: 16,
		iterations: 1,
		omega: 1.5,
		thickness: 0.02,
		ground: NoGround,
		colliders: 16,
	}

	## What is wrong with a config; empty when it is good.
	problems : Cloth.Config -> List(Str)
	problems = |c| {
		count = c.cols * c.rows
		rules = [
			(c.cols >= 2 and c.cols <= 128 and c.rows >= 2 and c.rows <= 128, "cols and rows are 2 to 128"),
			(c.substeps >= 1 and c.substeps <= 64 and c.iterations >= 1 and c.iterations <= 64, "substeps and iterations are 1 to 64"),
			(c.colliders >= 1 and c.colliders <= 16, "colliders is 1 to 16"),
			(Vec3.length(c.right) > 0 and Vec3.length(c.down) > 0, "right and down are not zero"),
			(c.pins.fold(Bool.True, |ok, v| ok and v < count), "a pin is a vertex of the grid"),
		]
		rules.fold(
			[],
			|out, (ok, text)| if (ok) out else out.append(text),
		)
	}

	## The number of vertices.
	vertices : Cloth.Config -> U32
	vertices = |c| c.cols * c.rows

	## The number of indices of `indices`: two triangles for each cell of the grid.
	index_count : Cloth.Config -> U32
	index_count = |c| 6 * (c.cols - 1) * (c.rows - 1)

	## The bytes of the index buffer of the mesh (`Index16`; a whole number of words). The
	## triangles turn counterclockwise seen from the side that the normals point to.
	indices : Cloth.Config -> List(U8)
	indices = |c| {
		var $out = List.with_capacity(2 * Cloth.index_count(c).to_u64())
		var $row = 0.U32
		while $row + 1 < c.rows {
			var $col = 0.U32
			while $col + 1 < c.cols {
				a = $row * c.cols + $col
				d = a + c.cols
				$out = $out |> index(a) |> index(d) |> index(a + 1) |> index(a + 1) |> index(d) |> index(d + 1)
				$col = $col + 1
			}
			$row = $row + 1
		}
		$out
	}

	## Where a draw reads the three floats of a vertex in the buffers of `positions` and
	## `normals`: the layout of `Solid.mesh_shape`.
	mesh_layout : { position : { stride : U32, offset : U32 }, normal : { stride : U32, offset : U32 } }
	mesh_layout = { position: { stride: 16, offset: 0 }, normal: { stride: 16, offset: 0 } }

	## The most colliders of a step.
	collider_limit : Cloth.Config -> U32
	collider_limit = |c| c.colliders.min(Cloth.vertices(c)).min(16)

	## The store of a cloth, for `rb-gpu`: the vertex stream (doubled), the motion stream, the
	## lambdas (doubled), the normals and the colliders.
	spec : Cloth.Config -> Rg.Spec
	spec = |c| {
		capacity: Cloth.vertices(c),
		streams: [
			{ stride: 16, doubled: Bool.True },
			{ stride: 16, doubled: Bool.False },
			{ stride: 48, doubled: Bool.True },
			{ stride: 16, doubled: Bool.False },
			{ stride: 48, doubled: Bool.False },
		],
		params_windows: 1,
		events: [],
		reads: [],
		latency: Fixed(1),
		max_steps: 4,
		stall_frames: 30,
		tag: 2,
	}

	## The passes of one step: for each substep predict, `iterations` times solve and collide,
	## then velocity; after the last substep the normals.
	graph : Cloth.Config -> Rg.Graph
	graph = |c| {
		pass = |kernel, binds| { kernel, binds, items: Slots, repeat: 1 }
		predict = pass(0, [Params(0), Cur(0), Fixed(1), Next(0), Next(2)])
		solve = pass(1, [Params(0), Cur(0), Next(0), Cur(2), Next(2)])
		collide = pass(2, [Params(0), Cur(0), Fixed(4), Next(0)])
		velocity = pass(3, [Params(0), Cur(0), Fixed(1), Fixed(3)])
		var $substep = [predict]
		var $i = 0.U32
		while $i < c.iterations {
			$substep = $substep.append(solve).append(collide)
			$i = $i + 1
		}
		$substep = $substep.append(velocity)
		var $passes = []
		var $s = 0.U32
		while $s < c.substeps {
			$passes = $passes.concat($substep)
			$s = $s + 1
		}
		{
			kernels: [Kernels.predict, Kernels.solve, Kernels.collide, Kernels.velocity, Kernels.normals],
			passes: $passes.append(pass(4, [Params(0), Cur(0), Fixed(3)])),
		}
	}

	## A cloth on a store and graph made elsewhere. `buffers`: the two vertex buffers.
	from : Cloth.Config, Rg.Store(b), Rg.Compiled(p), { a : { buf : b, id : U64 }, b : { buf : b, id : U64 } } -> Cloth(b, p)
	from = |cfg, store, compiled, pair| {
		store,
		compiled,
		cfg,
		buffers: pair,
		wind: cfg.wind,
		colliders: List.with_capacity(12 * Cloth.collider_limit(cfg).to_u64()),
	}

	## Load task: the buffers (owner `App`) and pipelines of a cloth. `maker` has
	## `core.GpuDevice.buffer!`, `compiler` is `core.Gpu`, `id` gives a buffer's handle.
	new! : g, h, Cloth.Config, (b -> U64) => Try(Cloth(b, p), [Invalid(List(Str)), Refused(Rg.Problem), Failed(e)])
		where [g.Rg.GpuMaker(b, sf, e), h.Rg.GpuCompiler(p, e)]
	new! = |maker, compiler, cfg, id| {
		wrong = Cloth.problems(cfg)
		if !wrong.is_empty() {
			return Err(Invalid(wrong))
		}
		spec_ = Cloth.spec(cfg)
		sizes = match Rg.layout(spec_) {
			Ok(s) => s
			Err(e) => return Err(Refused(e))
		}
		var $made = List.with_capacity(sizes.len())
		for size in sizes {
			match maker.buffer!({ size, usage: [Storage, Vertex, CopySrc, CopyDst], owner: App }) {
				Ok(buf) => {
					$made = $made.append({ buf, id: id(buf) })
				}
				Err(e) => return Err(Failed(e))
			}
		}
		store = match Rg.from_buffers(spec_, $made) {
			Ok(s) => s
			Err(e) => return Err(Refused(e))
		}
		compiled = match Rg.compile!(compiler, store, Cloth.graph(cfg)) {
			Ok(c) => c
			Err(Refused(e)) => return Err(Refused(e))
			Err(Failed(e)) => return Err(Failed(e))
		}
		match ($made.get(0), $made.get(1)) {
			(Ok(a), Ok(b2)) => Ok(Cloth.from(cfg, store, compiled, { a, b: b2 }))
			_ => Err(Refused(Buffers))
		}
	}

	## A cloth on the CPU executor of `rb-gpu`, with no GPU: pass the `Cpu` to `init` and
	## `step` as the pen.
	on_cpu : Cloth.Config -> Try({ cloth : Cloth(Cpu.Buf, U32), cpu : Cpu }, [Invalid(List(Str)), Refused(Rg.Problem)])
	on_cpu = |cfg| {
		wrong = Cloth.problems(cfg)
		if !wrong.is_empty() {
			return Err(Invalid(wrong))
		}
		r = match Cpu.start(Cloth.spec(cfg), Cloth.graph(cfg)) {
			Ok(x) => x
			Err(e) => return Err(Refused(e))
		}
		buf = |id| {
			handle : Cpu.Buf
			handle = { id, len: 16 * Cloth.vertices(cfg).to_u64() }
			{ buf: handle, id }
		}
		Ok({ cloth: Cloth.from(cfg, r.store, r.compiled, { a: buf(1), b: buf(2) }), cpu: r.cpu })
	}

	## The two vertex buffers, `a` then `b`, for draws.
	buffers : Cloth(b, p) -> { a : { buf : b, id : U64 }, b : { buf : b, id : U64 } }
	buffers = |c| c.buffers

	## The vertex buffer after the last step (16 bytes a vertex: x, y, z, inverse mass).
	positions : Cloth(b, p) -> Try({ buf : b, id : U64 }, [NoStream])
	positions = |c| c.store.current(0)

	## The normal buffer (16 bytes a vertex: x, y, z, 0). It does not change between buffers.
	normals : Cloth(b, p) -> Try({ buf : b, id : U64 }, [NoStream])
	normals = |c| c.store.current(3)

	## Write every vertex at its first place, pins pinned, with no speed. Also a reset.
	init : Cloth(b, p), e -> e where [e.write_header : e, b, U64, U32 -> e, e.u32 : e, U32 -> e]
	init = |c, pen| {
		count = Cloth.vertices(c.cfg)
		placed = write_grid(c.store.put_range(pen, 0, 0, count), c.cfg, 0)
		write_zeros(c.store.put_range(placed, 1, 0, count), 4 * count.to_u64())
	}

	## Pin vertex `v` at `at`. Call it again to move a pinned vertex (a curtain rail).
	pin : Cloth(b, p), e, U32, Vec3.Vec3 -> e where [e.write_header : e, b, U64, U32 -> e, e.u32 : e, U32 -> e]
	pin = |c, pen, v, at|
		if v >= Cloth.vertices(c.cfg) {
			pen
		} else {
			c.store.put(pen, 0, v).u32(at.x.to_bits()).u32(at.y.to_bits()).u32(at.z.to_bits()).u32(0)
		}

	## Let go of a pinned vertex. It starts at rest where it is.
	release : Cloth(b, p), e, U32 -> e where [e.write_header : e, b, U64, U32 -> e, e.u32 : e, U32 -> e]
	release = |c, pen, v|
		if v >= Cloth.vertices(c.cfg) {
			pen
		} else {
			match c.store.current(0) {
				Ok(target) => pen.write_header(target.buf, 16 * v.to_u64() + 12, 4).u32(F32.to_bits(1))
				Err(_) => pen
			}
		}

	## The wind of the next steps, in units per second.
	set_wind : Cloth(b, p), Vec3.Vec3 -> Cloth(b, p)
	set_wind = |c, wind| {
		{ store, compiled, cfg, buffers: bufs, wind: _, colliders } = c
		{ store, compiled, cfg, buffers: bufs, wind, colliders }
	}

	## Forget the colliders. They stay for every step until this.
	clear_colliders : Cloth(b, p) -> Cloth(b, p)
	clear_colliders = |c| {
		{ store, compiled, cfg, buffers: bufs, wind, colliders } = c
		{ store, compiled, cfg, buffers: bufs, wind, colliders: colliders.clear() }
	}

	## A collider for the next steps. Past `collider_limit` it is left out.
	add_collider : Cloth(b, p), Cloth.Collider -> Cloth(b, p)
	add_collider = |c, collider| {
		{ store, compiled, cfg, buffers: bufs, wind, colliders } = c
		kept =
			if colliders.len() < 12 * Cloth.collider_limit(cfg).to_u64() {
				append_collider(colliders, collider)
			} else {
				colliders
			}
		{ store, compiled, cfg, buffers: bufs, wind, colliders: kept }
	}

	## The collider of a body of a physics world, with the shape that it was made with, at its
	## pose in the view. A body that is gone or not in the view, a hull or a mesh gives none.
	mirror : Cloth(b, p), Sim(s), Phys.Body, Phys.Shape -> Cloth(b, p)
	mirror = |c, world, body, shape| {
		at =
			match world.pose(body) {
				Ok(pose) => pose
				Err(_) => return c
			}
		centre = { x: at.x, y: at.y, z: at.z }
		turn = { x: at.qx, y: at.qy, z: at.qz, w: at.qw }
		match shape {
			Sphere({ r }) => c.add_collider(Sphere({ at: centre, r }))
			Box({ hx, hy, hz }) => c.add_collider(Box({ at: centre, half: { x: hx, y: hy, z: hz }, turn }))
			Capsule({ r, half }) => {
				axis = Quat.rotate({ x: 0, y: half, z: 0 }, turn)
				c.add_collider(Capsule({ a: Vec3.sub(centre, axis), b: Vec3.add(centre, axis), r }))
			}
			_ => c
		}
	}

	## Replace the colliders with the mirrors of `bodies` of a world, in order, as `mirror`.
	## Pass only the bodies near the cloth: past `collider_limit` they are left out.
	mirror_all : Cloth(b, p), Sim(s), List((Phys.Body, Phys.Shape)) -> Cloth(b, p)
	mirror_all = |c, world, bodies| bodies.fold(c.clear_colliders(), |acc, (body, shape)| acc.mirror(world, body, shape))

	## One step of `dt` seconds: the params and colliders, then the passes. A step of 0 or less
	## does nothing.
	step : Cloth(b, p), e, F32 -> (Cloth(b, p), e)
		where [
			e.write_header : e, b, U64, U32 -> e,
			e.u32 : e, U32 -> e,
			e.dispatch_groups : e, p, { x : U32, y : U32, z : U32 }, U32 -> e,
			e.bind_at : e, U64, U64, U64 -> e,
			e.copy_buffer : e, b, U64, b, U64, U64 -> e,
			e.clear_buffer : e, b, U64, U64 -> e,
			e.read_buffer : e, b, U64, U32, { tag : U32, stamp : U64 } -> e,
		]
	step = |c, pen, dt| {
		if !(dt > 0) {
			return (c, pen)
		}
		{ store, compiled, cfg, buffers: bufs, wind, colliders } = c
		h = dt / cfg.substeps.to_f32()
		inv_h = 1 / h
		h2 = h * h
		(ground, has_ground) =
			match cfg.ground {
				Ground(y) => (y, 1.U32)
				NoGround => (0, 0)
			}
		count = (colliders.len() // 12).to_u32_wrap()
		lengths = rests(cfg)
		damp = 1 - cfg.damping * h
		p0 = store.params(pen, 0, 104)
			.u32(h.to_bits())
			.u32(cfg.gravity.x.to_bits())
			.u32(cfg.gravity.y.to_bits())
			.u32(cfg.gravity.z.to_bits())
			.u32(wind.x.to_bits())
			.u32(wind.y.to_bits())
			.u32(wind.z.to_bits())
			.u32((if (damp > 0) damp else 0).to_bits())
			.u32((cfg.drag * h).max(0).min(1).to_bits())
			.u32(cfg.omega.to_bits())
			.u32((cfg.compliance.stretch / h2).to_bits())
			.u32((cfg.compliance.shear / h2).to_bits())
			.u32((cfg.compliance.bend / h2).to_bits())
			.u32(lengths.u.to_bits())
			.u32(lengths.v.to_bits())
			.u32(lengths.d1.to_bits())
			.u32(lengths.d2.to_bits())
			.u32(lengths.bu.to_bits())
			.u32(lengths.bv.to_bits())
			.u32(ground.to_bits())
			.u32(has_ground)
			.u32(cfg.thickness.to_bits())
			.u32(cfg.cols)
			.u32(cfg.rows)
			.u32(count)
			.u32(inv_h.to_bits())
		p1 = if (count == 0) p0 else write_words(store.put_range(p0, 4, 0, count), colliders, 0)
		(stepped, p2) = store.step(compiled, p1)
		({ store: stepped, compiled, cfg, buffers: bufs, wind, colliders }, p2)
	}
}

index : List(U8), U32 -> List(U8)
index = |out, v| out.append(v.to_u8_wrap()).append(v.shr_zf_wrap(8).to_u8_wrap())

# The rest lengths, in the order of the params words: columns, rows, the two diagonals, then
# the two bend lengths.
rests : Cloth.Config -> { u : F32, v : F32, d1 : F32, d2 : F32, bu : F32, bv : F32 }
rests = |c| {
	u = Vec3.length(c.right)
	v = Vec3.length(c.down)
	{ u, v, d1: Vec3.length(Vec3.add(c.right, c.down)), d2: Vec3.length(Vec3.sub(c.right, c.down)), bu: 2 * u, bv: 2 * v }
}

# The vertex words of vertex `i` on. Recursion, so that the pen keeps one owner.
write_grid : e, Cloth.Config, U32 -> e where [e.u32 : e, U32 -> e]
write_grid = |pen, cfg, i|
	if i >= cfg.cols * cfg.rows {
		pen
	} else {
		col = (i % cfg.cols).to_f32()
		row = (i // cfg.cols).to_f32()
		x = cfg.origin.x + col * cfg.right.x + row * cfg.down.x
		y = cfg.origin.y + col * cfg.right.y + row * cfg.down.y
		z = cfg.origin.z + col * cfg.right.z + row * cfg.down.z
		weight = if (cfg.pins.contains(i)) 0.F32 else 1
		write_grid(pen.u32(x.to_bits()).u32(y.to_bits()).u32(z.to_bits()).u32(weight.to_bits()), cfg, i + 1)
	}

write_zeros : e, U64 -> e where [e.u32 : e, U32 -> e]
write_zeros = |pen, left| if (left == 0) pen else write_zeros(pen.u32(0), left - 1)

write_words : e, List(U32), U64 -> e where [e.u32 : e, U32 -> e]
write_words = |pen, words, i|
	match words.get(i) {
		Ok(w) => write_words(pen.u32(w), words, i + 1)
		Err(_) => pen
	}

# The 12 words of a collider.
append_collider : List(U32), Cloth.Collider -> List(U32)
append_collider = |out, collider| {
	zero = { x: 0.F32, y: 0.F32, z: 0.F32 }
	match collider {
		Sphere({ at, r }) => append_words(out, 0, at, zero, r, Quat.identity)
		Capsule({ a, b, r }) => append_words(out, 1, a, b, r, Quat.identity)
		Box({ at, half, turn }) => append_words(out, 2, at, half, 0, turn)
	}
}

append_words : List(U32), U32, Vec3.Vec3, Vec3.Vec3, F32, Quat.Quat -> List(U32)
append_words = |out, kind, c, e, r, q|
	out
		.append(kind)
		.append(c.x.to_bits())
		.append(c.y.to_bits())
		.append(c.z.to_bits())
		.append(e.x.to_bits())
		.append(e.y.to_bits())
		.append(e.z.to_bits())
		.append(r.to_bits())
		.append(q.x.to_bits())
		.append(q.y.to_bits())
		.append(q.z.to_bits())
		.append(q.w.to_bits())

# ------------------------------------------------------------ tests

Run : { cloth : Cloth(Cpu.Buf, U32), cpu : Cpu }

Vertex : { x : F32, y : F32, z : F32, w : F32 }

# No damping, drag or gravity unless a test turns it on; one substep of one iteration.
bare : U32, U32 -> Cloth.Config
bare = |cols, rows| { ..Cloth.config(cols, rows), pins: [], gravity: { x: 0, y: 0, z: 0 }, damping: 0, drag: 0, substeps: 1, iterations: 1, thickness: 0 }

start : Cloth.Config -> Run
start = |cfg| {
	r = Cloth.on_cpu(cfg) ?? crash "on_cpu"
	{ cloth: r.cloth, cpu: r.cloth.init(r.cpu) }
}

advance : Run, F32, U32 -> Run
advance = |r, dt, steps| {
	var $cloth = r.cloth
	var $cpu = r.cpu
	var $i = 0.U32
	while $i < steps {
		(cloth, cpu) = $cloth.step($cpu, dt)
		$cloth = cloth
		$cpu = cpu
		$i = $i + 1
	}
	{ cloth: $cloth, cpu: $cpu }
}

bytes_of_positions : Run -> List(U8)
bytes_of_positions = |r|
	match r.cloth.positions() {
		Ok(c) => r.cpu.bytes_of(c.buf)
		Err(_) => []
	}

vertex_at : List(U8), U64 -> Vertex
vertex_at = |bytes, i| {
	f = |w| Words.get_f32(bytes, 16 * i + 4 * w)
	{ x: f(0), y: f(1), z: f(2), w: f(3) }
}

one : Run, U64 -> Vertex
one = |r, i| vertex_at(bytes_of_positions(r), i)

# The record of vertex i, written directly: put a vertex where a test wants it.
place : Run, U32, Vec3.Vec3, F32 -> Run
place = |r, i, at, w| {
	cpu = r.cloth.store.put(r.cpu, 0, i).f32(at.x).f32(at.y).f32(at.z).f32(w)
	{ ..r, cpu }
}

close : F32, F32 -> Bool
close = |a, b| {
	d = a - b
	d < 0.001 and d > -0.001
}

at_point : Vertex, F32, F32, F32 -> Bool
at_point = |p, x, y, z| close(p.x, x) and close(p.y, y) and close(p.z, z)

finite : Run -> Bool
finite = |r| {
	bytes = bytes_of_positions(r)
	var $ok = !bytes.is_empty()
	var $i = 0.U64
	while $i < bytes.len() {
		v = Words.get_f32(bytes, $i)
		$ok = $ok and v > -1000000 and v < 1000000
		$i = $i + 4
	}
	$ok
}

# The longest grid edge over its rest length.
stretch : Run, Cloth.Config -> F32
stretch = |r, cfg| {
	bytes = bytes_of_positions(r)
	cols = cfg.cols.to_u64()
	rows = cfg.rows.to_u64()
	var $worst = 0.F32
	var $i = 0.U64
	while $i < cols * rows {
		a = vertex_at(bytes, $i)
		ratio = |j, rest| {
			b = vertex_at(bytes, j)
			Math.sqrt((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y) + (a.z - b.z) * (a.z - b.z)) / rest
		}
		if $i % cols + 1 < cols {
			$worst = $worst.max(ratio($i + 1, Vec3.length(cfg.right)))
		}
		if $i // cols + 1 < rows {
			$worst = $worst.max(ratio($i + cols, Vec3.length(cfg.down)))
		}
		$i = $i + 1
	}
	$worst
}

expect Cloth.problems(Cloth.config(128, 128)) == [] and Cloth.vertices(Cloth.config(32, 24)) == 768

expect
	Cloth.problems({ ..Cloth.config(8, 8), cols: 129 }).len() == 1
		and Cloth.problems({ ..Cloth.config(8, 8), rows: 1, pins: [] }).len() == 1
		and Cloth.problems({ ..Cloth.config(8, 8), substeps: 0 }).len() == 1
		and Cloth.problems({ ..Cloth.config(8, 8), iterations: 65 }).len() == 1
		and Cloth.problems({ ..Cloth.config(8, 8), colliders: 17 }).len() == 1
		and Cloth.problems({ ..Cloth.config(8, 8), right: { x: 0, y: 0, z: 0 } }).len() == 1
		and Cloth.problems({ ..Cloth.config(8, 8), pins: [64] }).len() == 1
		and Cloth.on_cpu({ ..Cloth.config(8, 8), cols: 1 }).is_err()

expect Cloth.collider_limit({ ..Cloth.config(2, 2), colliders: 16 }) == 4 and Cloth.collider_limit({ ..Cloth.config(8, 8), colliders: 3 }) == 3

# The largest graph passes the checks at the default limits of WebGPU.
expect Rg.check(Cloth.spec(Cloth.config(128, 128)), Cloth.graph(Cloth.config(128, 128)), Rg.default_limits).is_ok()

# Each substep is predict, solve and collide for each iteration, velocity; then normals.
expect {
	cfg = { ..Cloth.config(4, 4), substeps: 2, iterations: 2 }
	Cloth.graph(cfg).passes.map(|p| p.kernel) == [0, 1, 2, 1, 2, 3, 0, 1, 2, 1, 2, 3, 4]
}

# The first places, with the pins pinned.
expect {
	cfg = { ..bare(3, 2), origin: { x: 1, y: 2, z: 3 }, right: { x: 1, y: 0, z: 0 }, down: { x: 0, y: -2, z: 0 }, pins: [2] }
	r = start(cfg)
	at_point(one(r, 0), 1, 2, 3) and at_point(one(r, 2), 3, 2, 3) and at_point(one(r, 4), 2, 0, 3) and one(r, 2).w == 0 and one(r, 1).w == 1 and r.cpu.faults() == []
}

# With no pins the cloth falls as one: gravity over two steps of one substep.
expect {
	cfg = { ..bare(3, 3), gravity: { x: 0, y: -10, z: 0 }, substeps: 1 }
	r = advance(start(cfg), 0.1, 2)
	at_point(one(r, 0), -0.1, 1.7, 0) and at_point(one(r, 8), 0.1, 1.5, 0) and r.cpu.faults() == []
}

# Damping takes part of the speed.
expect {
	cfg = { ..bare(2, 2), gravity: { x: 0, y: -10, z: 0 }, damping: 5 }
	at_point(one(advance(start(cfg), 0.1, 2), 0), -0.05, 1.75, 0)
}

# A step of no time changes nothing.
expect {
	r = start({ ..bare(2, 2), gravity: { x: 0, y: -10, z: 0 } })
	at_point(one(advance(r, 0, 3), 0), -0.05, 2, 0)
}

# Pins do not move.
expect {
	cfg = Cloth.config(4, 4)
	r = advance(start(cfg), 0.0167, 20)
	at_point(one(r, 0), -0.15, 2, 0) and at_point(one(r, 3), 0.15, 2, 0) and one(r, 12).y < 1.71 and finite(r) and r.cpu.faults() == []
}

# A pin that moves takes its cloth; a released vertex falls.
expect {
	cfg = { ..Cloth.config(3, 3), substeps: 4 }
	r = start(cfg)
	moved = { ..r, cpu: r.cloth.pin(r.cpu, 0, { x: -0.5, y: 2, z: 0 }) }
	r2 = advance(moved, 0.0167, 10)
	freed = { ..r2, cpu: r2.cloth.release(r2.cloth.release(r2.cpu, 0), 2) }
	r3 = advance(freed, 0.0167, 10)
	at_point(one(r2, 0), -0.5, 2, 0) and one(r2, 3).x < -0.15 and one(r3, 0).w == 1 and one(r3, 0).y < 1.95 and one(r3, 2).y < 1.98 and r3.cpu.faults() == []
}

# A vertex outside the grid is not pinned or released.
expect {
	r = start(bare(2, 2))
	pen = r.cloth.release(r.cloth.pin(r.cpu, 4, { x: 0, y: 0, z: 0 }), 4)
	pen.faults() == [] and bytes_of_positions({ ..r, cpu: pen }) == bytes_of_positions(r)
}

# A stretched cloth comes back to its rest size, and stays centred.
expect {
	cfg = { ..bare(3, 3), substeps: 4, iterations: 2, damping: 8 }
	r = start(cfg)
	pulled = place(place(r, 0, { x: -0.15, y: 2, z: 0 }, 1), 2, { x: 0.15, y: 2, z: 0 }, 1)
	r2 = advance(pulled, 0.0167, 60)
	stretch(r2, cfg) < 1.05 and close(one(r2, 0).x + one(r2, 2).x, 0) and r2.cpu.faults() == []
}

# The two ends of a constraint keep the same lambda.
expect {
	cfg = { ..Cloth.config(4, 4), substeps: 1, iterations: 3 }
	r = advance(start(cfg), 0.0167, 5)
	lambdas = match r.cloth.store.current(2) {
		Ok(c) => r.cpu.bytes_of(c.buf)
		Err(_) => []
	}
	# Vertices 5 and 6, 5 and 10, 5 and 13 (bend), and 9 and 6 are pairs with no pin.
	pair = |i, k, j| Words.get(lambdas, 48 * i + 4 * k) == Words.get(lambdas, 48 * j + 4 * k.bitwise_xor(1))
	pair(5, 1, 6) and pair(5, 5, 10) and pair(5, 11, 13) and pair(9, 6, 6) and Words.get_f32(lambdas, 48 * 5 + 4) != 0
}

# A soft constraint stretches more than a rigid one.
expect {
	soft = { ..Cloth.config(3, 4), substeps: 4, compliance: { stretch: 0.01, shear: 0.01, bend: 0.01 } }
	hard = { ..soft, compliance: { stretch: 0, shear: 0.000001, bend: 0.0001 } }
	a = stretch(advance(start(soft), 0.0167, 30), soft)
	b = stretch(advance(start(hard), 0.0167, 30), hard)
	a > b + 0.05
}

# A hanging cloth for 240 steps keeps every edge within 10 percent and stays finite.
expect {
	cfg = Cloth.config(8, 8)
	r = advance(start(cfg), 0.0167, 240)
	s = stretch(r, cfg)
	s < 1.1 and s > 1.001 and finite(r) and one(r, 56).y < 1.35 and r.cpu.faults() == []
}

# A mirror-symmetric scene stays symmetric: a curtain that a ball at x = 0 pushes.
expect {
	cfg = { ..Cloth.config(6, 6), substeps: 4 }
	r = start(cfg)
	ball = { ..r, cloth: r.cloth.add_collider(Sphere({ at: { x: 0, y: 1.7, z: -0.1 }, r: 0.2 })) }
	r2 = advance(ball, 0.0167, 30)
	var $ok = one(r2, 14).z > 0.01
	var $row = 0.U64
	while $row < 6 {
		var $col = 0.U64
		while $col < 3 {
			a = one(r2, 6 * $row + $col)
			b = one(r2, 6 * $row + 5 - $col)
			$ok = $ok and close(a.x, 0 - b.x) and close(a.y, b.y) and close(a.z, b.z)
			$col = $col + 1
		}
		$row = $row + 1
	}
	$ok and r2.cpu.faults() == []
}

# A 2 by 2 cloth of spread vertices, one collider each: what one step does with no speed.
collided : Cloth.Config, List(Cloth.Collider), Vec3.Vec3 -> Vertex
collided = |cfg, colliders, at| {
	r = start(cfg)
	placed = place(place(place(place(r, 0, at, 1), 1, { x: 50, y: 0, z: 0 }, 1), 2, { x: 0, y: 50, z: 0 }, 1), 3, { x: 0, y: 0, z: 50 }, 1)
	cloth = colliders.fold(placed.cloth, |c, x| c.add_collider(x))
	# Rigid rest lengths pull toward the far vertices, so the solve is off here.
	soft = { ..placed, cloth: with_omega(cloth, 0) }
	one(advance(soft, 0.0167, 1), 0)
}

with_omega : Cloth(Cpu.Buf, U32), F32 -> Cloth(Cpu.Buf, U32)
with_omega = |c, omega| {
	{ store, compiled, cfg, buffers: bufs, wind, colliders } = c
	{ store, compiled, cfg: { ..cfg, omega }, buffers: bufs, wind, colliders }
}

thick : Cloth.Config
thick = { ..bare(2, 2), thickness: 0.1 }

# A sphere: out to the radius plus the thickness; from the centre, up; outside, no push.
expect
	at_point(collided(thick, [Sphere({ at: { x: 1, y: 1, z: 1 }, r: 0.4 })], { x: 1.2, y: 1, z: 1 }), 1.5, 1, 1)
		and at_point(collided(thick, [Sphere({ at: { x: 1, y: 1, z: 1 }, r: 0.4 })], { x: 1, y: 1, z: 1 }), 1, 1.5, 1)
		and at_point(collided(thick, [Sphere({ at: { x: 1, y: 1, z: 1 }, r: 0.4 })], { x: 1.6, y: 1, z: 1 }), 1.6, 1, 1)

# A capsule: from the nearest point of its axis, past an end from the end.
expect {
	pill = Capsule({ a: { x: 0, y: 1, z: 0 }, b: { x: 2, y: 1, z: 0 }, r: 0.4 })
	at_point(collided(thick, [pill], { x: 1.5, y: 1.2, z: 0 }), 1.5, 1.5, 0) and at_point(collided(thick, [pill], { x: -0.3, y: 1, z: 0 }), -0.5, 1, 0) and at_point(collided(thick, [pill], { x: 2.4, y: 1, z: 0 }), 2.5, 1, 0)
}

# A box: out through the nearest face, on the side of the vertex.
expect {
	cube = |half| Box({ at: { x: 1, y: 1, z: 1 }, half, turn: Quat.identity })
	wide = cube({ x: 1, y: 0.4, z: 1 })
	at_point(collided(thick, [wide], { x: 1, y: 1.2, z: 1 }), 1, 1.5, 1) and at_point(collided(thick, [wide], { x: 1, y: 0.8, z: 1 }), 1, 0.5, 1) and at_point(collided(thick, [cube({ x: 0.4, y: 1, z: 1 })], { x: 0.8, y: 1, z: 1 }), 0.5, 1, 1) and at_point(collided(thick, [cube({ x: 1, y: 1, z: 0.4 })], { x: 1, y: 1, z: 1.2 }), 1, 1, 1.5) and at_point(collided(thick, [wide], { x: 1, y: 1.6, z: 1 }), 1, 1.6, 1)
}

# A turned box pushes along its own axis: a quarter turn about z makes x the thin side.
expect {
	h = Math.sqrt(0.5)
	turned = Box({ at: { x: 1, y: 1, z: 1 }, half: { x: 1, y: 0.4, z: 1 }, turn: { x: 0, y: 0, z: h, w: h } })
	at_point(collided(thick, [turned], { x: 1.2, y: 1, z: 1 }), 1.5, 1, 1)
}

# The ground holds a vertex at its height plus the thickness; a pinned vertex stays.
expect {
	cfg = { ..thick, ground: Ground(1.0) }
	r = start({ ..cfg, gravity: { x: 0, y: -10, z: 0 }, pins: [1], origin: { x: 0, y: 1, z: 0 }, down: { x: 0, y: 0, z: 0.1 } })
	r2 = advance(r, 0.0167, 30)
	at_point(collided(cfg, [], { x: 0, y: 0, z: 0 }), 0, 1.1, 0) and close(one(r2, 0).y, 1.1) and close(one(r2, 3).y, 1.1) and close(one(r2, 1).y, 1)
}

# A pinned vertex is not pushed.
expect at_point(one(advance({ ..start({ ..thick, pins: [0] }), cloth: start({ ..thick, pins: [0] }).cloth.add_collider(Sphere({ at: { x: -0.05, y: 2, z: 0 }, r: 1 })) }, 0.0167, 1), 0), -0.05, 2, 0)

# Colliders stay until cleared, and at most `collider_limit` of them.
expect {
	ball = |x| Sphere({ at: { x, y: 0, z: 0 }, r: 1 })
	r = start({ ..bare(2, 2), colliders: 2 })
	full = r.cloth.add_collider(ball(1)).add_collider(ball(2)).add_collider(ball(3))
	full.colliders.len() == 24 and full.clear_colliders().colliders == []
}

# The wind moves a cloth along its normal; the normals of a flat curtain face +z. In-plane
# wind does not move it.
expect {
	cfg = { ..bare(3, 3), drag: 5, substeps: 2 }
	blown = advance(start({ ..cfg, wind: { x: 0, y: 0, z: 2 } }), 0.05, 4)
	along = start(cfg)
	along2 = advance({ ..along, cloth: along.cloth.set_wind({ x: 2, y: 0, z: 0 }) }, 0.05, 4)
	normal = match blown.cloth.normals() {
		Ok(c) => vertex_at(blown.cpu.bytes_of(c.buf), 4)
		Err(_) => { x: 0, y: 0, z: 0, w: 0 }
	}
	one(blown, 4).z > 0.05 and at_point(normal, 0, 0, 1) and close(one(along2, 4).x, 0) and blown.cpu.faults() == []
}

# The normals of the edges and corners face the same way.
expect {
	r = advance(start(bare(3, 3)), 0.01, 1)
	bytes = match r.cloth.normals() {
		Ok(c) => r.cpu.bytes_of(c.buf)
		Err(_) => []
	}
	var $ok = bytes.len() == 16 * 9
	var $i = 0.U64
	while $i < 9 {
		$ok = $ok and at_point(vertex_at(bytes, $i), 0, 0, 1)
		$i = $i + 1
	}
	$ok
}

# A backend that runs nothing: the poses of a new world are those of the specs.
Idle := {}.{
	caps : Idle -> Phys.Caps
	caps = |_| { name: "idle", version: 1, determinism: Exact, dims3: True, shapes: [Sphere, Box, Capsule], character: False, bullet: False, history: 0, min_latency: 1, capacity: 8, restore: False, readback_bytes: 0 }

	send : Idle, p, U64, List(U8) -> (Idle, p)
	send = |b, p, _, _| (b, p)
}

# The mirrors of bodies: each shape at its pose, a capsule along its turned local y, and no
# mirror of a removed body.
expect {
	h = Math.sqrt(0.5)
	body_spec = |shape, at| { kind: Kinematic, shape, material: 0, layer: 1, mask: 1, report: False, bullet: False, at }
	world = match Sim.start(Phys.config(8), Idle.{}) {
		Ok(w) => w
		Err(_) => crash "sim"
	}
	pill = Capsule({ r: 0.5, half: 1.0 })
	lying = { ..Phys.identity, x: 2, y: 3, z: 4, qz: h, qw: h }
	(world2, added) = world.add(body_spec(pill, lying))
	body = added ?? crash "add"
	r = start(bare(4, 4))
	words = r.cloth.mirror(world2, body, pill).colliders
	ball = r.cloth.mirror(world2, body, Sphere({ r: 0.5 })).colliders
	box = r.cloth.mirror(world2, body, Box({ hx: 1, hy: 2, hz: 3 })).colliders
	gone = r.cloth.mirror(world2.remove(body), body, pill).colliders
	f = |list, i| F32.from_bits(list.get(i) ?? 0)
	all = r.cloth.add_collider(Sphere({ at: { x: 9, y: 9, z: 9 }, r: 1 })).mirror_all(world2, [(body, Sphere({ r: 0.5 })), (body, pill)]).colliders
	all == ball.concat(words) and words.len() == 12 and words.get(0) == Ok(1) and close(f(words, 1), 3) and close(f(words, 2), 3) and close(f(words, 4), 1) and close(f(words, 5), 3) and close(f(words, 3), 4) and close(f(words, 7), 0.5) and ball.get(0) == Ok(0) and f(ball, 1) == 2 and box.get(0) == Ok(2) and f(box, 4) == 1 and f(box, 6) == 3 and close(f(box, 10), h) and gone == [] and r.cloth.mirror(world2, body, Mesh(1)).colliders == []
}

# Gravity acts on each axis.
expect {
	cfg = { ..bare(2, 2), gravity: { x: 5, y: -10, z: 3 } }
	at_point(one(advance(start(cfg), 0.1, 1), 0), 0, 1.9, 0.03)
}

# The params window of a step: the parts of the step, the compliances over h squared.
expect {
	cfg = { ..bare(2, 2), substeps: 2, compliance: { stretch: 1, shear: 2, bend: 3 }, damping: 1, drag: 4 }
	r = advance(start(cfg), 0.5, 1)
	params = r.cpu.bytes_at(8)
	f = |w| Words.get_f32(params, 4 * w)
	f(0) == 0.25 and f(7) == 0.75 and f(8) == 1 and f(10) == 16 and f(11) == 32 and f(12) == 48 and f(25) == 4
}

# A substep starts with no lambdas: a cloth at rest stays, whatever the two buffers held.
expect {
	cfg = { ..bare(3, 3), compliance: { stretch: 0.001, shear: 0.001, bend: 0.001 } }
	r = start(cfg)
	var $cpu = r.cpu
	# The two lambda buffers.
	for id in [4, 5] {
		buf : Cpu.Buf
		buf = { id, len: 48 * 9 }
		$cpu = $cpu.write_header(buf, 0, 48 * 9)
		var $k = 0.U32
		while $k < 12 * 9 {
			$cpu = $cpu.f32(5)
			$k = $k + 1
		}
	}
	r2 = advance({ ..r, cpu: $cpu }, 0.01, 1)
	at_point(one(r2, 0), -0.1, 2, 0) and at_point(one(r2, 8), 0.1, 1.8, 0) and r2.cpu.faults() == []
}

# Every collider pushes, not only the first.
expect {
	far = Sphere({ at: { x: 9, y: 9, z: 9 }, r: 0.4 })
	near = Sphere({ at: { x: 1, y: 1, z: 1 }, r: 0.4 })
	at_point(collided(thick, [far, near], { x: 1.2, y: 1, z: 1 }), 1.5, 1, 1)
}

# `set_wind` changes the wind of the next steps.
expect {
	cfg = { ..bare(3, 3), drag: 5, substeps: 2 }
	r = start(cfg)
	one(advance({ ..r, cloth: r.cloth.set_wind({ x: 0, y: 0, z: 2 }) }, 0.05, 4), 4).z > 0.05
}

# The index buffer of a 3 by 2 grid: two triangles a cell.
expect {
	cfg = Cloth.config(3, 2)
	Cloth.index_count(cfg) == 12 and Cloth.indices(cfg) == [0, 0, 3, 0, 1, 0, 1, 0, 3, 0, 4, 0, 1, 0, 4, 0, 2, 0, 2, 0, 4, 0, 5, 0]
}

# Every triangle turns counterclockwise seen from the side of the normals (+z), each cell
# once, also past 256 vertices.
expect {
	cfg = Cloth.config(20, 20)
	bytes = Cloth.indices(cfg)
	at = |k| (bytes.get(2 * k) ?? 0).to_u64() + 256 * (bytes.get(2 * k + 1) ?? 0).to_u64()
	p = |v| { x: (v % 20).to_f32(), y: 0 - (v // 20).to_f32() }
	var $ok = bytes.len() == 2 * Cloth.index_count(cfg).to_u64() and bytes.len() % 4 == 0
	var $area = 0.F32
	var $t = 0.U64
	while $t < Cloth.index_count(cfg).to_u64() {
		a = p(at($t))
		b = p(at($t + 1))
		c = p(at($t + 2))
		z = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
		$ok = $ok and z == 1
		$area = $area + z / 2
		$t = $t + 3
	}
	$ok and $area == 361
}

expect Cloth.mesh_layout == { position: { stride: 16, offset: 0 }, normal: { stride: 16, offset: 0 } }
