import rbdraw.Pen
import rbgpu.Cpu
import rbgpu.Rg
import rbgpu.Words
import prims.Grid
import prims.Scan
import phys.Phys
import phys.Sim
import math.Math
import Kernels
import "draw.wgsl" as draw_source : Str

## A population of particles in a ring of `capacity` slots on the GPU (`b`: its buffers, `p`:
## its pipelines). A burst writes new particles at the ring's cursor, a step runs the graph, and
## a draw reads the particle stream in the vertex shader. Nothing is read back.
##
## The methods write GPU command words into any pen with the methods of `core.Encoder`. In a
## fixed step: `emit`, `clear_mirrors` and `mirror`, then `step`. Then put every step before the
## first render pass and `draw` after it. With the sprites of `rb-draw` in one frame list:
##
## ```roc
## list = fx.step(enc.reset(), dt)
## list2 = list.padded(sprites.commands().drop_first(4))    # `Draw` clears and draws
## list3 = fx.draw(list2, scene)                            # over them
## ```
Particles(b, p) :: {
	store : Rg.Store(b),
	compiled : Rg.Compiled(p),
	cfg : Particles.Config,
	buffers : { a : { buf : b, id : U64 }, b : { buf : b, id : U64 } },
	cursor : U64,
	mirrors : List(F32),
}.{

	## `capacity`: slots of the ring; a full ring overwrites its oldest. `gravity` in units per
	## second squared, `drag` the part of the speed lost per second, `bounce` the part of the
	## speed kept at a wall or a mirror. `radius`: of a particle, for contacts. `bounds`: walls
	## at 0 and these sizes (0: none). `collide`: particles push each other (needs a radius and
	## bounds); `stiffness` turns that push into speed. `mirrors`: the most mirrors of a step.
	## `sim`: a particle is at `offset + scale * (x, y)` of a body of the world that it mirrors.
	Config : {
		capacity : U32,
		gravity : { x : F32, y : F32 },
		drag : F32,
		bounce : F32,
		radius : F32,
		bounds : { width : F32, height : F32 },
		collide : Bool,
		stiffness : F32,
		mirrors : U32,
		sim : { scale_x : F32, scale_y : F32, x : F32, y : F32 },
	}

	## `count` new particles at (x, y), with headings within `spread` radians of `angle`,
	## speeds and lives in the ranges. The same `seed` at the same ring cursor gives the same
	## particles.
	Burst : {
		x : F32,
		y : F32,
		angle : F32,
		spread : F32,
		speed_min : F32,
		speed_max : F32,
		ttl_min : F32,
		ttl_max : F32,
		sprite : Pen.Sprite,
		count : U32,
		seed : U32,
	}

	## Pixels, y down: gravity 300 down, walls at 800 by 600, radius 2, no contacts.
	config : U32 -> Particles.Config
	config = |capacity| {
		capacity,
		gravity: { x: 0, y: 300 },
		drag: 0.0,
		bounce: 0.5,
		radius: 2,
		bounds: { width: 800, height: 600 },
		collide: Bool.False,
		stiffness: 0.2,
		mirrors: 16,
		sim: { scale_x: 1, scale_y: 1, x: 0, y: 0 },
	}

	## True when particles push each other.
	collides : Particles.Config -> Bool
	collides = |c| c.collide and c.radius > 0 and c.bounds.width > 0 and c.bounds.height > 0

	## The contact grid: cells of two radii or more, at most 1024 in a row or column.
	grid : Particles.Config -> { cell : F32, cols : U32, rows : U32 }
	grid = |c|
		if Particles.collides(c) {
			long = if (c.bounds.width > c.bounds.height) c.bounds.width else c.bounds.height
			near = 2 * c.radius
			cell = if (near * 1023 < long) long / 1023 else near
			{ cell, cols: (c.bounds.width / cell).to_u32_wrap() + 1, rows: (c.bounds.height / cell).to_u32_wrap() + 1 }
		} else {
			{ cell: 1, cols: 1, rows: 1 }
		}

	## The most mirrors of a step: `mirrors`, at most `capacity`.
	mirror_limit : Particles.Config -> U32
	mirror_limit = |c| c.mirrors.min(c.capacity)

	## The store of a population, for `rb-gpu`.
	spec : Particles.Config -> Rg.Spec
	spec = |c| {
		base = [{ stride: 32, doubled: Bool.True }, { stride: 20, doubled: Bool.False }]
		streams =
			if Particles.collides(c) {
				g = Particles.grid(c)
				words = g.cols * g.rows + 1
				wide = |n| { stride: Grid.stride(n, c.capacity), doubled: Bool.False }
				four = { stride: 4, doubled: Bool.False }
				base.concat([four, wide(words), wide(words), four]).concat(Scan.levels(words).map(wide))
			} else {
				base
			}
		{
			capacity: c.capacity,
			streams,
			params_windows: 2,
			events: [],
			reads: [],
			latency: Fixed(1),
			max_steps: 4,
			stall_frames: 30,
			tag: 1,
		}
	}

	## The passes of one step: move; with contacts, also cell keys, the grid and the push.
	graph : Particles.Config -> Rg.Graph
	graph = |c| {
		move = { kernel: 0, binds: [Params(0), Cur(0), Fixed(1), Next(0)], items: Slots, repeat: 1 }
		if Particles.collides(c) {
			g = Particles.grid(c)
			cells = g.cols * g.rows
			scratch = Scan.levels(cells + 1).map_with_index(|_, i| Fixed(6 + i.to_u32_wrap()))
			build = Grid.passes({ kernel: 3, params: 1, cells, keys: Fixed(2), counts: Fixed(3), starts: Fixed(4), sorted: Fixed(5), scratch })
			{
				kernels: [Kernels.step, Kernels.keys, Kernels.push].concat(Grid.kernels),
				passes: [move, { kernel: 1, binds: [Params(0), Cur(0), Fixed(2)], items: Slots, repeat: 1 }]
					.concat(build)
					.append({ kernel: 2, binds: [Params(0), Cur(0), Fixed(4), Fixed(5), Next(0)], items: Slots, repeat: 1 }),
			}
		} else {
			{ kernels: [Kernels.step], passes: [move] }
		}
	}

	## A population on a store and graph made elsewhere. `buffers`: the two particle buffers.
	from : Particles.Config, Rg.Store(b), Rg.Compiled(p), { a : { buf : b, id : U64 }, b : { buf : b, id : U64 } } -> Particles(b, p)
	from = |cfg, store, compiled, pair| {
		store,
		compiled,
		cfg,
		buffers: pair,
		cursor: 0,
		mirrors: List.with_capacity(5 * Particles.mirror_limit(cfg).to_u64()),
	}

	## Load task: the buffers (owner `App`) and pipelines of a population. `maker` has
	## `core.GpuDevice.buffer!`, `compiler` is `core.Gpu`, `id` gives a buffer's handle.
	new! : g, h, Particles.Config, (b -> U64) => Try(Particles(b, p), [Refused(Rg.Problem), Failed(e)])
		where [g.Rg.GpuMaker(b, sf, e), h.Rg.GpuCompiler(p, e)]
	new! = |maker, compiler, cfg, id| {
		spec_ = Particles.spec(cfg)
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
		compiled = Rg.compile!(compiler, store, Particles.graph(cfg))?
		match ($made.get(0), $made.get(1)) {
			(Ok(a), Ok(b2)) => Ok(Particles.from(cfg, store, compiled, { a, b: b2 }))
			_ => Err(Refused(Buffers))
		}
	}

	## A population on the CPU executor of `rb-gpu`, with no GPU: pass the `Cpu` to `emit` and
	## `step` as the pen. `upload` copies its particles to a GPU buffer for a draw.
	on_cpu : Particles.Config -> Try({ fx : Particles(Cpu.Buf, U32), cpu : Cpu }, Rg.Problem)
	on_cpu = |cfg| {
		r = Cpu.start(Particles.spec(cfg), Particles.graph(cfg))?
		buf = |id| {
			handle : Cpu.Buf
			handle = { id, len: 32 * cfg.capacity.to_u64() }
			{ buf: handle, id }
		}
		Ok({ fx: Particles.from(cfg, r.store, r.compiled, { a: buf(1), b: buf(2) }), cpu: r.cpu })
	}

	## The two particle buffers, for the bind groups of `draw`.
	buffers : Particles(b, p) -> { a : { buf : b, id : U64 }, b : { buf : b, id : U64 } }
	buffers = |fx| fx.buffers

	## The slot that the next new particle takes.
	cursor : Particles(b, p) -> U64
	cursor = |fx| fx.cursor

	## Write the particles of a burst into the ring, at most `capacity` of them.
	emit : Particles(b, p), e, Particles.Burst -> (Particles(b, p), e) where [e.write_header : e, b, U64, U32 -> e, e.u32 : e, U32 -> e]
	emit = |fx, pen, burst| {
		{ store, compiled, cfg, buffers: bufs, cursor: at, mirrors } = fx
		cap = cfg.capacity.to_u64()
		count = burst.count.to_u64().min(cap)
		head = count.min(cap - at)
		first = if (head == 0) pen else write_burst(store.put_range(pen, 0, at.to_u32_wrap(), head.to_u32_wrap()), burst, at, 0, head)
		rest = count - head
		written = if (rest == 0) first else write_burst(store.put_range(first, 0, 0, rest.to_u32_wrap()), burst, at, head, rest)
		next = if (cap == 0) 0 else (at + count) % cap
		({ store, compiled, cfg, buffers: bufs, cursor: next, mirrors }, written)
	}

	## Forget the mirrors. They stay for every step until this.
	clear_mirrors : Particles(b, p) -> Particles(b, p)
	clear_mirrors = |fx| {
		{ store, compiled, cfg, buffers: bufs, cursor: at, mirrors } = fx
		{ store, compiled, cfg, buffers: bufs, cursor: at, mirrors: mirrors.clear() }
	}

	## A circle that particles bounce off, in particle units, moving at (vx, vy). Past
	## `mirror_limit` it is left out.
	mirror_at : Particles(b, p), { x : F32, y : F32, r : F32, vx : F32, vy : F32 } -> Particles(b, p)
	mirror_at = |fx, m| {
		{ store, compiled, cfg, buffers: bufs, cursor: at, mirrors } = fx
		kept =
			if mirrors.len() < 5 * Particles.mirror_limit(cfg).to_u64() {
				mirrors.append(m.x).append(m.y).append(m.r).append(m.vx).append(m.vy)
			} else {
				mirrors
			}
		{ store, compiled, cfg, buffers: bufs, cursor: at, mirrors: kept }
	}

	## The mirror of a body of a physics world, as a circle of `radius` in world units, at its
	## pose and velocity in the view (`Config.sim`; velocity 0 when the world gives none). A
	## body that is gone or not in the view gives no mirror.
	mirror : Particles(b, p), Sim(s), Phys.Body, F32 -> Particles(b, p)
	mirror = |fx, world, body, radius| {
		at =
			match world.pose(body) {
				Ok(pose) => pose
				Err(_) => return fx
			}
		moving =
			match world.velocity(body) {
				Ok(v) => (v.vx, v.vy)
				Err(_) => (0.F32, 0.F32)
			}
		t = fx.cfg.sim
		r = radius * (if (t.scale_x < 0) 0 - t.scale_x else t.scale_x)
		fx.mirror_at({ x: t.x + t.scale_x * at.x, y: t.y + t.scale_y * at.y, r, vx: t.scale_x * moving.0, vy: t.scale_y * moving.1 })
	}

	## One step of `dt` seconds: the params and mirrors, then the passes.
	step : Particles(b, p), e, F32 -> (Particles(b, p), e)
		where [
			e.write_header : e, b, U64, U32 -> e,
			e.u32 : e, U32 -> e,
			e.dispatch_groups : e, p, { x : U32, y : U32, z : U32 }, U32 -> e,
			e.bind_at : e, U64, U64, U64 -> e,
			e.copy_buffer : e, b, U64, b, U64, U64 -> e,
			e.clear_buffer : e, b, U64, U64 -> e,
			e.read_buffer : e, b, U64, U32, { tag : U32, stamp : U64 } -> e,
		]
	step = |fx, pen, dt| {
		{ store, compiled, cfg, buffers: bufs, cursor: at, mirrors } = fx
		g = Particles.grid(cfg)
		count = (mirrors.len() // 5).to_u32_wrap()
		damp = 1 - cfg.drag * dt
		kick = if (dt > 0) cfg.stiffness / dt else 0
		p0 = store.params(pen, 0, 52)
			.u32(dt.to_bits())
			.u32(cfg.gravity.x.to_bits())
			.u32(cfg.gravity.y.to_bits())
			.u32((if (damp > 0) damp else 0).to_bits())
			.u32(cfg.bounce.to_bits())
			.u32(cfg.bounds.width.to_bits())
			.u32(cfg.bounds.height.to_bits())
			.u32(cfg.radius.to_bits())
			.u32(count)
			.u32(kick.to_bits())
			.u32(g.cell.to_bits())
			.u32(g.cols)
			.u32(g.rows)
		p1 = if (Particles.collides(cfg)) Grid.params(store, p0, 1, { n: cfg.capacity, cells: g.cols * g.rows }) else p0
		p2 = if (count == 0) p1 else write_floats(store.put_range(p1, 1, 0, count), mirrors, 0)
		(stepped, p3) = store.step(compiled, p2)
		({ store: stepped, compiled, cfg, buffers: bufs, cursor: at, mirrors }, p3)
	}

	## For a CPU population: a `WriteBuffer` of its particles into `buffer` (`capacity` records
	## of 32 bytes), for a draw with a bind group on that buffer.
	upload : Particles(Cpu.Buf, U32), Cpu, e, b -> e where [e.write_header : e, b, U64, U32 -> e, e.u32 : e, U32 -> e]
	upload = |fx, cpu, pen, buffer|
		match fx.store.current(0) {
			Ok(c) => write_bytes(pen.write_header(buffer, 0, 32 * fx.cfg.capacity), cpu.bytes_of(c.buf), 0)
			Err(_) => pen
		}

	## The WGSL of the draw, entries `vertex` and `fragment`. Its bind group 0: the view uniform
	## of `rb-draw` (binding 0), the particle buffer (1, read only), the atlas and its sampler.
	source : Str
	source = draw_source

	## The render pipeline for a target of `format` (the record of roc-boink's `Render.Shape`).
	shape : [Screen, Rgba8, Rgba16Float] -> {
		contract : U32,
		source : Str,
		vertex : Str,
		fragment : Str,
		buffers : List({ stride : U32, step : [PerVertex, PerInstance], attributes : List({ location : U32, format : [F32, F32x2, F32x3, F32x4, U32, U8x4Norm], offset : U32 }) }),
		groups : List(List({ binding : U32, stages : [VertexStage, FragmentStage, BothStages], kind : [Uniform({ size : U32, dynamic : Bool }), Storage({ stride : U32 }), Texture2d, Sampler] })),
		topology : [Triangles, TriangleStrip, Lines, Points],
		cull : [None, Back, Front],
		depth : [NoDepth, Depth({ compare : [Less, LessEqual, Greater, Always], write : Bool })],
		color_targets : List({ format : [Screen, Rgba8, Rgba16Float], blend : [Replace, Alpha, Add] }),
	}
	shape = |format| {
		contract: 1,
		source: draw_source,
		vertex: "vertex",
		fragment: "fragment",
		buffers: [],
		groups: [
			[
				{ binding: 0, stages: VertexStage, kind: Uniform({ size: 16, dynamic: False }) },
				{ binding: 1, stages: VertexStage, kind: Storage({ stride: 32 }) },
				{ binding: 2, stages: FragmentStage, kind: Texture2d },
				{ binding: 3, stages: FragmentStage, kind: Sampler },
			],
		],
		topology: Triangles,
		cull: None,
		depth: NoDepth,
		color_targets: [{ format, blend: Alpha }],
	}

	## One render pass over what is in `target`: every slot, with the bind group of the buffer
	## that holds the particles after the last step (`a`, `b`: the groups on `buffers`).
	draw : Particles(b, p), e, { target : U64, pipeline : U64, a : U64, b : U64 } -> e where [e.u32 : e, U32 -> e]
	draw = |fx, pen, s| {
		group =
			match fx.store.current(0) {
				Ok(c) => if (c.id == fx.buffers.a.id) s.a else s.b
				Err(_) => s.a
			}
		draw_pass(pen, s.target, s.pipeline, group, fx.cfg.capacity)
	}

	## As `draw`, for a buffer that `upload` wrote, with its one bind group.
	draw_uploaded : Particles(Cpu.Buf, U32), e, { target : U64, pipeline : U64, group : U64 } -> e where [e.u32 : e, U32 -> e]
	draw_uploaded = |fx, pen, s| draw_pass(pen, s.target, s.pipeline, s.group, fx.cfg.capacity)
}

# `BeginPass` with `Keep`, the pipeline, the group, one draw of 6 vertices a slot, `EndPass`.
draw_pass : e, U64, U64, U64, U32 -> e where [e.u32 : e, U32 -> e]
draw_pass = |pen, target, pipeline, group, capacity|
	pen
		.u32(0x0009_0101)
		.u32(target.to_u32_wrap())
		.u32(1)
		.u32(0)
		.u32(0)
		.u32(0)
		.u32(0)
		.u32(0)
		.u32(0)
		.u32(0x0002_0103)
		.u32(pipeline.to_u32_wrap())
		.u32(0x0004_0104)
		.u32(0)
		.u32(group.to_u32_wrap())
		.u32(0)
		.u32(0x0005_0107)
		.u32(6)
		.u32(capacity)
		.u32(0)
		.u32(0)
		.u32(0x0001_0102)

# A number from 0 to 1 for particle `i` of `seed` and `salt`.
noise : U32, U64, U32 -> F32
noise = |seed, i, salt| {
	a = i.to_u32_wrap().times_wrap(2654435761).bitwise_xor(seed.times_wrap(40503)).bitwise_xor(salt.times_wrap(0x9E3779B9))
	b = a.bitwise_xor(a.shr_zf_wrap(15)).times_wrap(2246822519)
	c = b.bitwise_xor(b.shr_zf_wrap(13)).times_wrap(3266489917)
	c.bitwise_xor(c.shr_zf_wrap(16)).shr_zf_wrap(8).to_f32() / 16777216
}

# Particles `done` to `n - 1` of this part of a burst that started at ring slot `start`.
# Recursion, so that the pen keeps one owner.
write_burst : e, Particles.Burst, U64, U64, U64 -> e where [e.u32 : e, U32 -> e]
write_burst = |pen, burst, start, done, n| write_from(pen, burst, start + done, done, n)

write_from : e, Particles.Burst, U64, U64, U64 -> e where [e.u32 : e, U32 -> e]
write_from = |pen, burst, key, i, left|
	if left == 0 {
		pen
	} else {
		seed = burst.seed
		heading = burst.angle + burst.spread * (2 * noise(seed, key, 1) - 1)
		speed = burst.speed_min + (burst.speed_max - burst.speed_min) * noise(seed, key, 2)
		ttl = burst.ttl_min + (burst.ttl_max - burst.ttl_min) * noise(seed, key, 3)
		next = pen
			.u32(burst.x.to_bits())
			.u32(burst.y.to_bits())
			.u32((speed * Math.cos(heading)).to_bits())
			.u32((speed * Math.sin(heading)).to_bits())
			.u32(0)
			.u32(ttl.to_bits())
			.u32(burst.sprite.look())
			.u32(0)
		write_from(next, burst, key + 1, i + 1, left - 1)
	}

write_floats : e, List(F32), U64 -> e where [e.u32 : e, U32 -> e]
write_floats = |pen, xs, i|
	match xs.get(i) {
		Ok(x) => write_floats(pen.u32(x.to_bits()), xs, i + 1)
		Err(_) => pen
	}

write_bytes : e, List(U8), U64 -> e where [e.u32 : e, U32 -> e]
write_bytes = |pen, bytes, at|
	if at + 4 > bytes.len() {
		pen
	} else {
		write_bytes(pen.u32(Words.get(bytes, at)), bytes, at + 4)
	}

# ------------------------------------------------------------ tests

Rec :: { words : List(U32) }.{
	write_header : Rec, Cpu.Buf, U64, U32 -> Rec
	write_header = |r, buf, offset, count| { words: r.words.append(0x0201).append(buf.id.to_u32_wrap()).append(offset.to_u32_wrap()).append(count) }

	u32 : Rec, U32 -> Rec
	u32 = |r, w| { words: r.words.append(w) }
}

rec : Rec
rec = { words: [] }

Run : { fx : Particles(Cpu.Buf, U32), cpu : Cpu }

One : { x : F32, y : F32, vx : F32, vy : F32, age : F32, ttl : F32 }

# No gravity, walls or drag: each test turns on what it looks at.
bare : U32 -> Particles.Config
bare = |capacity| { ..Particles.config(capacity), gravity: { x: 0, y: 0 }, bounce: 0.5, radius: 1, bounds: { width: 0, height: 0 }, mirrors: 4 }

run_of : Particles.Config -> Run
run_of = |cfg| Particles.on_cpu(cfg) ?? crash "on_cpu"

still : F32, F32 -> One
still = |x, y| { x, y, vx: 0, vy: 0, age: 0, ttl: 10 }

# The records of `ps` from slot 0.
seed_with : Run, List(One) -> Run
seed_with = |r, ps| {
	var $cpu = r.fx.store.put_range(r.cpu, 0, 0, ps.len().to_u32_wrap())
	for p in ps {
		$cpu = $cpu.f32(p.x).f32(p.y).f32(p.vx).f32(p.vy).f32(p.age).f32(p.ttl).u32(7).u32(0)
	}
	{ fx: r.fx, cpu: $cpu }
}

advance : Run, F32 -> Run
advance = |r, dt| {
	(fx, cpu) = r.fx.step(r.cpu, dt)
	{ fx, cpu }
}

record : List(U8), U64 -> One
record = |bytes, i| {
	f = |w| Words.get_f32(bytes, 32 * i + 4 * w)
	{ x: f(0), y: f(1), vx: f(2), vy: f(3), age: f(4), ttl: f(5) }
}

bytes_now : Run -> List(U8)
bytes_now = |r|
	match r.fx.store.current(0) {
		Ok(c) => r.cpu.bytes_of(c.buf)
		Err(_) => []
	}

one : Run, U64 -> One
one = |r, i| record(bytes_now(r), i)

close : F32, F32 -> Bool
close = |a, b| {
	d = a - b
	d < 0.001 and d > -0.001
}

at_point : One, F32, F32, F32, F32 -> Bool
at_point = |p, x, y, vx, vy| close(p.x, x) and close(p.y, y) and close(p.vx, vx) and close(p.vy, vy)

dot : Pen.Sprite
dot = Pen.sprite_of({ cell: 1, size: 4 })

burst_of : U32 -> Particles.Burst
burst_of = |count| { x: 3, y: 4, angle: 0, spread: 0, speed_min: 2, speed_max: 2, ttl_min: 1, ttl_max: 1, sprite: dot, count, seed: 9 }

expect Particles.config(8).gravity == { x: 0, y: 300 } and !Particles.collides(Particles.config(8))

expect {
	c = { ..Particles.config(8), collide: True }
	Particles.collides(c) and Particles.grid(c) == { cell: 4, cols: 201, rows: 151 }
}

# Small particles in a wide field: the cells grow, at most 1024 a row.
expect {
	g = Particles.grid({ ..Particles.config(8), collide: True, radius: 0.25, bounds: { width: 2046, height: 1023 } })
	g == { cell: 2, cols: 1024, rows: 512 }
}

expect !Particles.collides({ ..Particles.config(8), collide: True, radius: 0 }) and !Particles.collides({ ..Particles.config(8), collide: True, bounds: { width: 0, height: 5 } }) and !Particles.collides({ ..Particles.config(8), collide: True, bounds: { width: 5, height: 0 } })

expect Particles.mirror_limit(Particles.config(8)) == 8 and Particles.mirror_limit(Particles.config(1000)) == 16

# Both graphs pass the checks at the default limits of WebGPU.
expect {
	plain = Particles.config(100000)
	contact = { ..plain, collide: True }
	Rg.check(Particles.spec(plain), Particles.graph(plain), Rg.default_limits).is_ok() and Rg.check(Particles.spec(contact), Particles.graph(contact), Rg.default_limits).is_ok()
}

# A burst: a header for its slots, then 8 words a particle; the cursor moves on.
expect {
	r = run_of(bare(8))
	(fx, pen) = r.fx.emit(rec, burst_of(2))
	first = [0x0201, 1, 0, 64, F32.to_bits(3), F32.to_bits(4), F32.to_bits(2), 0, 0, F32.to_bits(1), dot.look(), 0]
	pen.words.take_first(12) == first and pen.words.len() == 4 + 16 and fx.cursor() == 2
}

# The ring wraps: a second header from slot 0; no more than `capacity` in one burst.
expect {
	r = run_of(bare(8))
	(fx, _) = r.fx.emit(rec, burst_of(6))
	(fx2, pen) = fx.emit(rec, burst_of(3))
	(fx3, full) = fx2.emit(rec, burst_of(100))
	pen.words.take_first(4) == [0x0201, 1, 192, 64] and pen.words.drop_first(4 + 16).take_first(4) == [0x0201, 1, 0, 32] and pen.words.len() == 8 + 24 and fx2.cursor() == 1 and full.words.len() == 8 + 64 and fx3.cursor() == 1
}

# An empty burst writes nothing.
expect {
	r = run_of(bare(8))
	(fx, pen) = r.fx.emit(rec, burst_of(0))
	pen.words == [] and fx.cursor() == 0
}

# Headings stay within the spread, speeds and lives in their ranges, and particles differ.
expect {
	r = run_of(bare(32))
	(fx, cpu) = r.fx.emit(r.cpu, { x: 0, y: 0, angle: 1.0, spread: 0.5, speed_min: 3, speed_max: 5, ttl_min: 1, ttl_max: 2, sprite: dot, count: 32, seed: 1 })
	run = { fx, cpu }
	var $ok = Bool.True
	var $low = 2.F32
	var $high = 0.F32
	var $i = 0.U64
	while $i < 32 {
		p = one(run, $i)
		speed = Math.sqrt(p.vx * p.vx + p.vy * p.vy)
		heading = Math.atan2({ x: p.vx, y: p.vy })
		$ok = $ok and speed >= 2.999 and speed <= 5.001 and heading >= 0.499 and heading <= 1.501 and p.ttl >= 1 and p.ttl <= 2 and p.age == 0
		$low = if (heading < $low) heading else $low
		$high = if (heading > $high) heading else $high
		$i = $i + 1
	}
	$ok and $low < 0.7 and $high > 1.3 and one(run, 0).vx != one(run, 1).vx and one(run, 0).ttl != one(run, 1).ttl and cpu.faults() == []
}

# The speeds use the whole range.
expect {
	r = run_of(bare(64))
	(fx, cpu) = r.fx.emit(r.cpu, { x: 0, y: 0, angle: 0, spread: 0, speed_min: 0, speed_max: 1, ttl_min: 1, ttl_max: 1, sprite: dot, count: 64, seed: 3 })
	run = { fx, cpu }
	var $lo = 1.F32
	var $hi = 0.F32
	var $i = 0.U64
	while $i < 64 {
		v = one(run, $i).vx
		$lo = if (v < $lo) v else $lo
		$hi = if (v > $hi) v else $hi
		$i = $i + 1
	}
	$lo < 0.1 and $hi > 0.9
}

# Gravity, then drag, then the move with the new speed; the age goes up.
expect {
	cfg = { ..bare(4), gravity: { x: 2, y: 4 }, drag: 0.5 }
	r = advance(seed_with(run_of(cfg), [{ x: 1, y: 1, vx: 3, vy: 0, age: 0, ttl: 10 }]), 0.5)
	p = one(r, 0)
	at_point(p, 2.5, 1.75, 3, 1.5) and p.age == 0.5 and p.ttl == 10 and r.cpu.faults() == []
}

# Drag above 1 per step stops a particle; it does not turn it.
expect at_point(one(advance(seed_with(run_of({ ..bare(4), drag: 4.0 }), [{ x: 1, y: 1, vx: 3, vy: 0, age: 0, ttl: 10 }]), 0.5), 0), 1, 1, 0, 0)

# A dead particle does not move, and the second step goes on from the first.
expect {
	r = seed_with(run_of({ ..bare(4), gravity: { x: 0, y: 4 } }), [{ x: 1, y: 1, vx: 1, vy: 0, age: 1, ttl: 1 }, still(5, 5)])
	r2 = advance(advance(r, 0.5), 0.5)
	dead = one(r2, 0)
	at_point(dead, 1, 1, 1, 0) and dead.age == 1 and at_point(one(r2, 1), 5, 8, 0, 4)
}

# The four walls, at the radius; the speed turns back, times the bounce.
expect {
	cfg = { ..bare(4), bounds: { width: 10, height: 10 } }
	r = advance(seed_with(run_of(cfg), [{ x: 2, y: 5, vx: -4, vy: 0, age: 0, ttl: 9 }, { x: 8, y: 5, vx: 4, vy: 0, age: 0, ttl: 9 }, { x: 5, y: 2, vx: 0, vy: -4, age: 0, ttl: 9 }, { x: 5, y: 8, vx: 0, vy: 4, age: 0, ttl: 9 }]), 0.5)
	at_point(one(r, 0), 1, 5, 2, 0) and at_point(one(r, 1), 9, 5, -2, 0) and at_point(one(r, 2), 5, 1, 0, 2) and at_point(one(r, 3), 5, 9, 0, -2)
}

# With one size 0 there are no walls.
expect at_point(one(advance(seed_with(run_of({ ..bare(4), bounds: { width: 10, height: 0 } }), [{ x: 2, y: 5, vx: -8, vy: 0, age: 0, ttl: 9 }]), 0.5), 0), -2, 5, -8, 0)

# A mirror pushes a particle to its rim (mirror radius plus particle radius) and turns the
# speed into it back.
expect {
	r0 = seed_with(run_of(bare(4)), [{ x: 0, y: 0, vx: 4, vy: 0, age: 0, ttl: 9 }])
	r = advance({ ..r0, fx: r0.fx.mirror_at({ x: 4, y: 0, r: 2, vx: 0, vy: 0 }) }, 0.5)
	at_point(one(r, 0), 1, 0, -2, 0) and r.cpu.faults() == []
}

# A moving mirror gives a particle at rest its speed (and the bounce); one that moves away
# leaves the speed.
expect {
	r0 = seed_with(run_of(bare(4)), [still(1, 0), still(9, 0)])
	fx = r0.fx.mirror_at({ x: 0, y: 0, r: 1, vx: 3, vy: 0 }).mirror_at({ x: 10, y: 0, r: 1, vx: 3, vy: 0 })
	r = advance({ ..r0, fx }, 0.5)
	at_point(one(r, 0), 2, 0, 4.5, 0) and at_point(one(r, 1), 8, 0, 0, 0)
}

# A particle in the middle of a mirror goes up out of it.
expect at_point(one(advance({ ..seed_with(run_of(bare(4)), [still(3, 3)]), fx: run_of(bare(4)).fx.mirror_at({ x: 3, y: 3, r: 2, vx: 0, vy: 0 }) }, 0.5), 0), 3, 0, 0, 0)

# Mirrors stay until cleared, and at most `mirror_limit` of them.
expect {
	m = |x| { x, y: 0, r: 1, vx: 0, vy: 0 }
	r0 = seed_with(run_of(bare(4)), [still(40, 0)])
	full = r0.fx.mirror_at(m(0)).mirror_at(m(10)).mirror_at(m(20)).mirror_at(m(30)).mirror_at(m(40))
	kept = advance({ ..r0, fx: full }, 0.5)
	gone = advance({ ..kept, fx: kept.fx.clear_mirrors() }, 0.5)
	at_point(one(kept, 0), 40, 0, 0, 0) and at_point(one(gone, 0), 40, 0, 0, 0) and gone.cpu.faults() == [] and kept.fx.mirrors.len() == 20 and gone.fx.mirrors == [] and at_point(one(advance({ ..r0, fx: r0.fx.mirror_at(m(40)) }, 0.5), 0), 40, -2, 0, 0)
}

touching : U32 -> Particles.Config
touching = |capacity| { ..bare(capacity), collide: True, stiffness: 0.5, bounds: { width: 20, height: 20 } }

# Two that overlap part by half each, and the push becomes speed.
expect {
	r = advance(seed_with(run_of(touching(4)), [still(5, 5), still(6, 5)]), 0.5)
	at_point(one(r, 0), 4.5, 5, -0.5, 0) and at_point(one(r, 1), 6.5, 5, 0.5, 0) and r.cpu.faults() == []
}

# In two cells, across and down: both find each other. Two particles on one point part by slot.
expect {
	r = advance(seed_with(run_of(touching(4)), [still(3.5, 3.5), still(4.5, 4.5), still(10, 10), still(10, 10)]), 0.5)
	a = one(r, 0)
	b = one(r, 1)
	a.x < 3.5 and a.y < 3.5 and close(a.x, a.y) and b.x > 4.5 and close(b.x + a.x, 8) and at_point(one(r, 2), 9, 10, -1, 0) and at_point(one(r, 3), 11, 10, 1, 0)
}

# Two that only touch and a dead one inside another stay.
expect {
	r = advance(seed_with(run_of(touching(4)), [still(5, 5), still(7, 5), { x: 10, y: 10, vx: 0, vy: 0, age: 2, ttl: 1 }, still(10.5, 10)]), 0.5)
	at_point(one(r, 0), 5, 5, 0, 0) and at_point(one(r, 1), 7, 5, 0, 0) and at_point(one(r, 2), 10, 10, 0, 0) and at_point(one(r, 3), 10.5, 10, 0, 0)
}

# Contacts over several steps: the parity of the two flips comes back, and the pile spreads.
expect {
	r = seed_with(run_of(touching(64)), [still(5, 5), still(5.5, 5), still(6, 5), still(5.5, 5.5)])
	r2 = advance(advance(advance(r, 0.1), 0.1), 0.1)
	(r2.fx.store.current(0) ?? { buf: { id: 0, len: 0 }, id: 0 }).id == r2.fx.buffers().a.id and one(r2, 0).x < 5 and one(r2, 2).x > 6 and r2.cpu.faults() == []
}

# The cell of a live particle is its row times the columns plus its column, held inside the
# grid; a dead one is in none.
expect {
	cfg = touching(4)
	r = seed_with(run_of(cfg), [still(5, 13), still(100, 100), still(-3, -3), { x: 5, y: 5, vx: 0, vy: 0, age: 1, ttl: 1 }])
	params = Words.bytes_of([0, 0, 0, 0, 0, 0, 0, F32.to_bits(1), 0, 0, F32.to_bits(2), 11, 11])
	keys = Kernels.keys.twin
	out = keys({ groups: { x: 1, y: 1, z: 1 }, workgroup: 64 }, [params, bytes_now(r), List.repeat(0, 16)])
	Words.words_of(out.get(2) ?? []) == [68, 120, 0, 0xFFFF_FFFF]
}

# The draw: a pass that keeps the target, one instanced draw of every slot, with the group of
# the buffer that holds the last step.
expect {
	r = run_of(bare(8))
	s = { target: 11, pipeline: 12, a: 13, b: 14 }
	r2 = advance(r, 0.5)
	before = r.fx.draw(rec, s).words
	after = r2.fx.draw(rec, s).words
	before == [0x0009_0101, 11, 1, 0, 0, 0, 0, 0, 0, 0x0002_0103, 12, 0x0004_0104, 0, 13, 0, 0x0005_0107, 6, 8, 0, 0, 0x0001_0102] and after == before.set(13, 14).ok_or([])
}

# A CPU population: its particles go to a GPU buffer, and draw with one group.
expect {
	r = advance(seed_with(run_of(bare(2)), [still(1, 2), still(3, 4)]), 0.5)
	target : Cpu.Buf
	target = { id: 50, len: 64 }
	words = r.fx.upload(r.cpu, rec, target).words
	drawn = r.fx.draw_uploaded(rec, { target: 1, pipeline: 2, group: 3 }).words
	words.take_first(4) == [0x0201, 50, 0, 64] and words.drop_first(4) == Words.words_of(bytes_now(r)) and drawn.sublist({ start: 13, len: 1 }) == [3] and drawn.len() == 21
}

expect Particles.source.contains("fn vertex(") and Particles.shape(Rgba8).color_targets == [{ format: Rgba8, blend: Alpha }]

# A physics backend that runs nothing: the poses of a new world are those of the specs.
Idle := {}.{
	caps : Idle -> Phys.Caps
	caps = |_| { name: "idle", version: 1, determinism: Exact, dims3: True, shapes: [Sphere], character: False, bullet: False, history: 0, min_latency: 1, capacity: 8, restore: False, readback_bytes: 0 }

	send : Idle, p, U64, List(U8) -> (Idle, p)
	send = |b, p, _, _| (b, p)
}

# The mirror of a body: its place scaled and moved, its radius scaled; a removed body none.
expect {
	spec = { kind: Kinematic, shape: Sphere({ r: 1.0 }), material: 0, layer: 1, mask: 1, report: False, bullet: False, at: { ..Phys.identity, x: 2, y: 3 } }
	world = match Sim.start(Phys.config(8), Idle.{}) {
		Ok(w) => w
		Err(_) => crash "sim"
	}
	(world2, added) = world.add(spec)
	body = added ?? crash "add"
	cfg = { ..bare(4), sim: { scale_x: 10, scale_y: -10, x: 100, y: 200 } }
	mirrored = run_of(cfg).fx.mirror(world2, body, 0.5)
	removed = run_of(cfg).fx.mirror(world2.remove(body), body, 0.5)
	flipped = run_of({ ..cfg, sim: { scale_x: -10, scale_y: 10, x: 0, y: 0 } }).fx.mirror(world2, body, 0.5)
	mirrored.mirrors == [120, 170, 5, 0, 0] and removed.mirrors == [] and flipped.mirrors == [-20, 30, 5, 0, 0]
}
