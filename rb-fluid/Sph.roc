import rbgpu.Cpu
import rbgpu.Rg
import rbgpu.Words
import prims.Grid
import prims.Scan
import phys.Phys
import phys.Sim
import math.Math
import math.Quat
import math.Vec3
import SphKernels

## A fluid of particles (smoothed particle hydrodynamics) in a box with walls, in a ring of
## `capacity` slots on the GPU (`b`: its buffers, `p`: its pipelines). Positions go from
## (0, 0, 0) to `bounds`, y up. A particle record is 32 bytes (x, y, z, vx, vy, vz, rho, p) in
## the buffer of `side`; a draw reads `filled` records from it. Each step finds the neighbours in a uniform grid, then
## the density and pressure, then the forces, then moves the particles. Nothing is read back.
##
## The methods write GPU command words into any pen with the methods of `core.Encoder`. In a
## fixed step: `emit`, `clear_colliders` and `mirror`, then `step`.
##
## ```roc
## fx1 = fx.clear_colliders().mirror(world, ball, Sphere({ r: 0.2 }))
## (fx2, list) = fx1.step(enc.reset(), dt)
## ```
##
## `dims: D2` is a fluid in one plane: every particle stays at half the depth.
## `on_cpu` runs the same graph on the CPU executor of `rb-gpu`, which is the oracle of the tests.
Sph(b, p) :: {
	store : Rg.Store(b),
	compiled : Rg.Compiled(p),
	cfg : Sph.Config,
	buffers : { a : { buf : b, id : U64 }, b : { buf : b, id : U64 } },
	mass : F32,
	cursor : U64,
	used : U64,
	colliders : List(F32),
}.{

	## `capacity`: slots of the ring; a full ring overwrites its oldest. `h`: the smoothing
	## radius. `spacing`: the particle distance of a block at rest; with `h` and `rest_density`
	## it gives the mass of a particle. `stiffness`: the pressure per unit of density above the
	## rest density (the square of the speed of sound). `viscosity`: in the units of Muller's
	## SPH paper. `radius`: of a particle at walls and colliders. `bounds`: the size of the box.
	## `origin`: the place of the box corner (0, 0, 0) in the world that `mirror` reads.
	## `bounce`: the part of the speed kept at a wall or a collider. `drag`: the part of the
	## speed lost per second (0 for water; more settles a fluid faster). `max_speed`: the most a
	## particle moves per second. `colliders`: the most colliders of a step. `substeps`: the
	## graph runs this many times per `step`, each with `dt / substeps`.
	Config : {
		capacity : U32,
		dims : [D2, D3],
		h : F32,
		spacing : F32,
		rest_density : F32,
		stiffness : F32,
		viscosity : F32,
		gravity : { x : F32, y : F32, z : F32 },
		bounds : { width : F32, height : F32, depth : F32 },
		origin : { x : F32, y : F32, z : F32 },
		bounce : F32,
		drag : F32,
		radius : F32,
		max_speed : F32,
		colliders : U32,
		substeps : U32,
	}

	## A block of `nx` by `ny` by `nz` particles, `spacing` apart, with its corner particle at
	## (x, y, z), all at the speed (vx, vy, vz). `jitter` moves each one by up to that part of
	## `spacing` along each axis; the same `seed` at the same ring cursor gives the same
	## particles. A `D2` fluid uses one layer at half the depth.
	Block : {
		x : F32,
		y : F32,
		z : F32,
		nx : U32,
		ny : U32,
		nz : U32,
		vx : F32,
		vy : F32,
		vz : F32,
		jitter : F32,
		seed : U32,
	}

	## Metres and seconds, water: a tank of 1 m, h 0.1 m, spacing 0.05 m, five substeps.
	config : U32 -> Sph.Config
	config = |capacity| {
		capacity,
		dims: D3,
		h: 0.1,
		spacing: 0.05,
		rest_density: 1000,
		stiffness: 100,
		viscosity: 3,
		gravity: { x: 0, y: -9.81, z: 0 },
		bounds: { width: 1, height: 1, depth: 1 },
		origin: { x: 0, y: 0, z: 0 },
		bounce: 0.2,
		drag: 0.0,
		radius: 0.025,
		max_speed: 4,
		colliders: 16,
		substeps: 5,
	}

	## The mass of a particle: a block at rest, `spacing` apart, has the rest density.
	mass_of : Sph.Config -> F32
	mass_of = |c| {
		h2 = c.h * c.h
		reach = if (c.spacing > 0) (c.h / c.spacing).to_u32_wrap().min(16) else 0
		deep = if (c.dims == D2) 0 else reach
		wide = 2 * reach + 1
		var $sum = 0.F32
		var $k = 0.U32
		while $k < 2 * deep + 1 {
			var $j = 0.U32
			while $j < wide {
				var $i = 0.U32
				while $i < wide {
					x = ($i.to_f32() - reach.to_f32()) * c.spacing
					y = ($j.to_f32() - reach.to_f32()) * c.spacing
					z = ($k.to_f32() - deep.to_f32()) * c.spacing
					d2 = x * x + y * y + z * z
					if d2 < h2 {
						q = h2 - d2
						$sum = $sum + q * q * q
					}
					$i = $i + 1
				}
				$j = $j + 1
			}
			$k = $k + 1
		}
		if ($sum > 0) c.rest_density / (poly6(c.h) * $sum) else 0
	}

	## The neighbour grid: cells of `h` or more, at most `max_cells` of them.
	grid : Sph.Config -> { cell : F32, cols : U32, rows : U32, deps : U32 }
	grid = |c| {
		count = |size, cell| (size / cell).to_u32_wrap().min(65535) + 1
		var $cell = if (c.h > 0) c.h else 1
		var $g = { cell: $cell, cols: 1, rows: 1, deps: 1 }
		var $fit = Bool.False
		while !$fit {
			$g = { cell: $cell, cols: count(c.bounds.width, $cell), rows: count(c.bounds.height, $cell), deps: if (c.dims == D2) 1 else count(c.bounds.depth, $cell) }
			$fit = $g.cols.to_u64() * $g.rows.to_u64() * $g.deps.to_u64() <= max_cells
			$cell = $cell * 1.25
		}
		$g
	}

	## The most colliders of a step: `colliders`, at most `capacity`.
	collider_limit : Sph.Config -> U32
	collider_limit = |c| c.colliders.min(c.capacity)

	## The store of a fluid, for `rb-gpu`.
	spec : Sph.Config -> Rg.Spec
	spec = |c| {
		g = Sph.grid(c)
		words = g.cols * g.rows * g.deps + 1
		wide = |n| { stride: Grid.stride(n, c.capacity), doubled: Bool.False }
		four = { stride: 4, doubled: Bool.False }
		{
			capacity: c.capacity,
			streams: [{ stride: 32, doubled: Bool.True }, { stride: 40, doubled: Bool.False }, four, wide(words), wide(words), four].concat(Scan.levels(words).map(wide)),
			params_windows: 2,
			events: [],
			reads: [],
			latency: Fixed(1),
			max_steps: 4,
			stall_frames: 30,
			tag: 2,
		}
	}

	## The passes of one substep: cell keys, the grid, density, force, integrate.
	graph : Sph.Config -> Rg.Graph
	graph = |c| {
		g = Sph.grid(c)
		cells = g.cols * g.rows * g.deps
		scratch = Scan.levels(cells + 1).map_with_index(|_, i| Fixed(6 + i.to_u32_wrap()))
		build = Grid.passes({ kernel: 4, params: 1, cells, keys: Fixed(2), counts: Fixed(3), starts: Fixed(4), sorted: Fixed(5), scratch })
		neighbours = [Params(0), Cur(0), Fixed(4), Fixed(5), Next(0)]
		{
			kernels: [SphKernels.keys, SphKernels.density, SphKernels.force, SphKernels.integrate].concat(Grid.kernels),
			passes: [{ kernel: 0, binds: [Params(0), Cur(0), Fixed(2)], items: Slots, repeat: 1 }]
				.concat(build)
				.concat([
					{ kernel: 1, binds: neighbours, items: Slots, repeat: 1 },
					{ kernel: 2, binds: neighbours, items: Slots, repeat: 1 },
					{ kernel: 3, binds: [Params(0), Cur(0), Fixed(1), Next(0)], items: Slots, repeat: 1 },
				]),
		}
	}

	## A fluid on a store and graph made elsewhere. `buffers`: the two particle buffers.
	from : Sph.Config, Rg.Store(b), Rg.Compiled(p), { a : { buf : b, id : U64 }, b : { buf : b, id : U64 } } -> Sph(b, p)
	from = |cfg, store, compiled, pair| {
		store,
		compiled,
		cfg,
		buffers: pair,
		mass: Sph.mass_of(cfg),
		cursor: 0,
		used: 0,
		colliders: List.with_capacity(10 * Sph.collider_limit(cfg).to_u64()),
	}

	## Load task: the buffers (owner `App`) and pipelines of a fluid. `maker` has
	## `core.GpuDevice.buffer!`, `compiler` is `core.Gpu`, `id` gives a buffer's handle.
	new! : g, h, Sph.Config, (b -> U64) => Try(Sph(b, p), [Refused(Rg.Problem), Failed(e)])
		where [g.Rg.GpuMaker(b, sf, e), h.Rg.GpuCompiler(p, e)]
	new! = |maker, compiler, cfg, id| {
		spec_ = Sph.spec(cfg)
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
		compiled = Rg.compile!(compiler, store, Sph.graph(cfg))?
		match ($made.get(0), $made.get(1)) {
			(Ok(a), Ok(b2)) => Ok(Sph.from(cfg, store, compiled, { a, b: b2 }))
			_ => Err(Refused(Buffers))
		}
	}

	## A fluid on the CPU executor of `rb-gpu`, with no GPU: pass the `Cpu` to `emit` and
	## `step` as the pen. `upload` copies its particles to a GPU buffer for a draw.
	on_cpu : Sph.Config -> Try({ fx : Sph(Cpu.Buf, U32), cpu : Cpu }, Rg.Problem)
	on_cpu = |cfg| {
		r = Cpu.start(Sph.spec(cfg), Sph.graph(cfg))?
		buf = |id| {
			handle : Cpu.Buf
			handle = { id, len: 32 * cfg.capacity.to_u64() }
			{ buf: handle, id }
		}
		Ok({ fx: Sph.from(cfg, r.store, r.compiled, { a: buf(1), b: buf(2) }), cpu: r.cpu })
	}

	## The two particle buffers, for the bind groups of a draw.
	buffers : Sph(b, p) -> { a : { buf : b, id : U64 }, b : { buf : b, id : U64 } }
	buffers = |fx| fx.buffers

	## The buffer that holds the particles after the last step (`A` or `B` of `buffers`).
	side : Sph(b, p) -> [A, B]
	side = |fx|
		match fx.store.current(0) {
			Ok(c) => if (c.id == fx.buffers.a.id) A else B
			Err(_) => A
		}

	## The slots that hold a particle: they are 0 to `filled - 1`, because the ring fills from
	## slot 0 and no particle dies. A draw of this many records needs no rule for dead slots
	## (`Solid.stream` draws every record up to its count).
	filled : Sph(b, p) -> U32
	filled = |fx| fx.used.to_u32_wrap()

	## The slot that the next new particle takes.
	cursor : Sph(b, p) -> U64
	cursor = |fx| fx.cursor

	## Write the particles of a block into the ring, at most `capacity` of them.
	emit : Sph(b, p), e, Sph.Block -> (Sph(b, p), e) where [e.write_header : e, b, U64, U32 -> e, e.u32 : e, U32 -> e]
	emit = |fx, pen, block| {
		{ store, compiled, cfg, buffers: bufs, mass, cursor: at, used, colliders } = fx
		cap = cfg.capacity.to_u64()
		layers = if (cfg.dims == D2) 1 else block.nz
		count = (block.nx.to_u64() * block.ny.to_u64() * layers.to_u64()).min(cap)
		head = count.min(cap - at)
		first = if (head == 0) pen else write_block(store.put_range(pen, 0, at.to_u32_wrap(), head.to_u32_wrap()), cfg, block, at, 0, head)
		rest = count - head
		written = if (rest == 0) first else write_block(store.put_range(first, 0, 0, rest.to_u32_wrap()), cfg, block, at, head, rest)
		next = if (cap == 0) 0 else (at + count) % cap
		({ store, compiled, cfg, buffers: bufs, mass, cursor: next, used: (used + count).min(cap), colliders }, written)
	}

	## Forget the colliders. They stay for every step until this.
	clear_colliders : Sph(b, p) -> Sph(b, p)
	clear_colliders = |fx| {
		{ store, compiled, cfg, buffers: bufs, mass, cursor: at, used, colliders } = fx
		{ store, compiled, cfg, buffers: bufs, mass, cursor: at, used, colliders: colliders.clear() }
	}

	## A sphere that the fluid flows round, in box coordinates, moving at (vx, vy, vz). Past
	## `collider_limit` it is left out.
	sphere : Sph(b, p), { x : F32, y : F32, z : F32, r : F32, vx : F32, vy : F32, vz : F32 } -> Sph(b, p)
	sphere = |fx, s| add_collider(fx, 0, { x: s.x, y: s.y, z: s.z, ex: s.r, ey: s.r, ez: s.r, vx: s.vx, vy: s.vy, vz: s.vz })

	## An axis aligned box of half sizes (hx, hy, hz), as `sphere`.
	box : Sph(b, p), { x : F32, y : F32, z : F32, hx : F32, hy : F32, hz : F32, vx : F32, vy : F32, vz : F32 } -> Sph(b, p)
	box = |fx, s| add_collider(fx, 1, { x: s.x, y: s.y, z: s.z, ex: s.hx, ey: s.hy, ez: s.hz, vx: s.vx, vy: s.vy, vz: s.vz })

	## The collider of a body of a physics world, at its pose and velocity (velocity 0 when the
	## world gives none). `shape` is the shape of the body: a sphere, or a box, which gives the
	## axis aligned box round it. Another shape, or a body that is gone or not in the view, gives
	## no collider.
	mirror : Sph(b, p), Sim(s), Phys.Body, Phys.Shape -> Sph(b, p)
	mirror = |fx, world, body, shape| {
		pose =
			match world.pose(body) {
				Ok(found) => found
				Err(_) => return fx
			}
		moving =
			match world.velocity(body) {
				Ok(v) => { x: v.vx, y: v.vy, z: v.vz }
				Err(_) => { x: 0, y: 0, z: 0 }
			}
		x = pose.x - fx.cfg.origin.x
		y = pose.y - fx.cfg.origin.y
		z = pose.z - fx.cfg.origin.z
		match shape {
			Sphere({ r }) => fx.sphere({ x, y, z, r, vx: moving.x, vy: moving.y, vz: moving.z })
			Box({ hx, hy, hz }) => {
				e = extent({ x: pose.qx, y: pose.qy, z: pose.qz, w: pose.qw }, hx, hy, hz)
				fx.box({ x, y, z, hx: e.x, hy: e.y, hz: e.z, vx: moving.x, vy: moving.y, vz: moving.z })
			}
			_ => fx
		}
	}

	## One step of `dt` seconds: the params and colliders, then `substeps` runs of the graph.
	step : Sph(b, p), e, F32 -> (Sph(b, p), e)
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
		{ store, compiled, cfg, buffers: bufs, mass, cursor: at, used, colliders } = fx
		g = Sph.grid(cfg)
		runs = if (cfg.substeps == 0) 1 else cfg.substeps
		count = (colliders.len() // 10).to_u32_wrap()
		damp = 1 - cfg.drag * dt / runs.to_f32()
		p0 = store.params(pen, 0, 96)
			.u32((dt / runs.to_f32()).to_bits())
			.u32(cfg.gravity.x.to_bits())
			.u32(cfg.gravity.y.to_bits())
			.u32(cfg.gravity.z.to_bits())
			.u32(cfg.bounds.width.to_bits())
			.u32(cfg.bounds.height.to_bits())
			.u32(cfg.bounds.depth.to_bits())
			.u32(cfg.bounce.to_bits())
			.u32(cfg.radius.to_bits())
			.u32(cfg.h.to_bits())
			.u32(mass.to_bits())
			.u32(cfg.rest_density.to_bits())
			.u32(cfg.stiffness.to_bits())
			.u32(cfg.viscosity.to_bits())
			.u32(poly6(cfg.h).to_bits())
			.u32(spiky(cfg.h).to_bits())
			.u32(g.cell.to_bits())
			.u32(g.cols)
			.u32(g.rows)
			.u32(g.deps)
			.u32(count)
			.u32(cfg.max_speed.to_bits())
			.u32(if (cfg.dims == D2) 1 else 0)
			.u32((if (damp > 0) damp else 0).to_bits())
		p1 = Grid.params(store, p0, 1, { n: cfg.capacity, cells: g.cols * g.rows * g.deps })
		p2 = if (count == 0) p1 else write_colliders(store.put_range(p1, 1, 0, count), colliders, 0)
		var $store = store
		var $pen = p2
		var $run = 0.U32
		while $run < runs {
			(next, written) = $store.step(compiled, $pen)
			$store = next
			$pen = written
			$run = $run + 1
		}
		({ store: $store, compiled, cfg, buffers: bufs, mass, cursor: at, used, colliders }, $pen)
	}

	## For a CPU fluid: a `WriteBuffer` of its particles into `buffer` (`capacity` records of
	## 32 bytes), for a draw with a bind group on that buffer.
	upload : Sph(Cpu.Buf, U32), Cpu, e, b -> e where [e.write_header : e, b, U64, U32 -> e, e.u32 : e, U32 -> e]
	upload = |fx, cpu, pen, buffer|
		match fx.store.current(0) {
			Ok(c) => write_bytes(pen.write_header(buffer, 0, 32 * fx.cfg.capacity), cpu.bytes_of(c.buf), 0)
			Err(_) => pen
		}
}

max_cells : U64
max_cells = 262144

pi : F32
pi = 3.14159265

# The factor of the poly6 kernel, 315 / (64 pi h^9).
poly6 : F32 -> F32
poly6 = |h| {
	h3 = h * h * h
	315.0 / (64.0 * pi * h3 * h3 * h3)
}

# The factor of the gradient of the spiky kernel and of the Laplacian of the viscosity kernel,
# 45 / (pi h^6).
spiky : F32 -> F32
spiky = |h| {
	h3 = h * h * h
	45.0 / (pi * h3 * h3)
}

Fields : { x : F32, y : F32, z : F32, ex : F32, ey : F32, ez : F32, vx : F32, vy : F32, vz : F32 }

# Appends one by one: a list literal would allocate on every step.
add_collider : Sph(b, p), F32, Fields -> Sph(b, p)
add_collider = |fx, kind, f| {
	{ store, compiled, cfg, buffers: bufs, mass, cursor: at, used, colliders } = fx
	kept =
		if colliders.len() < 10 * Sph.collider_limit(cfg).to_u64() {
			colliders.append(kind).append(f.x).append(f.y).append(f.z).append(f.ex).append(f.ey).append(f.ez).append(f.vx).append(f.vy).append(f.vz)
		} else {
			colliders
		}
	{ store, compiled, cfg, buffers: bufs, mass, cursor: at, used, colliders: kept }
}

# The half sizes of the axis aligned box round a turned box.
extent : Quat.Quat, F32, F32, F32 -> Vec3.Vec3
extent = |q, hx, hy, hz| {
	a = Quat.rotate({ x: hx, y: 0, z: 0 }, q)
	b = Quat.rotate({ x: 0, y: hy, z: 0 }, q)
	c = Quat.rotate({ x: 0, y: 0, z: hz }, q)
	{ x: abs(a.x) + abs(b.x) + abs(c.x), y: abs(a.y) + abs(b.y) + abs(c.y), z: abs(a.z) + abs(b.z) + abs(c.z) }
}

abs : F32 -> F32
abs = |v| if (v < 0) 0 - v else v

# The words of the colliders. The first word of each is its kind, as an integer.
write_colliders : e, List(F32), U64 -> e where [e.u32 : e, U32 -> e]
write_colliders = |pen, xs, i|
	match xs.get(i) {
		Ok(x) => {
			word = if (i % 10 == 0) (if (x == 0) 0 else 1) else x.to_bits()
			write_colliders(pen.u32(word), xs, i + 1)
		}
		Err(_) => pen
	}

# A number from -1 to 1 for particle `key` of `seed` and `salt`.
noise : U32, U64, U32 -> F32
noise = |seed, key, salt| {
	a = key.to_u32_wrap().times_wrap(2654435761).bitwise_xor(seed.times_wrap(40503)).bitwise_xor(salt.times_wrap(0x9E3779B9))
	b = a.bitwise_xor(a.shr_zf_wrap(15)).times_wrap(2246822519)
	c = b.bitwise_xor(b.shr_zf_wrap(13)).times_wrap(3266489917)
	c.bitwise_xor(c.shr_zf_wrap(16)).shr_zf_wrap(8).to_f32() / 8388608 - 1
}

# Particles `done` to `done + n - 1` of a block that started at ring slot `start`.
write_block : e, Sph.Config, Sph.Block, U64, U64, U64 -> e where [e.u32 : e, U32 -> e]
write_block = |pen, cfg, block, start, done, n| write_from(pen, cfg, block, start + done, done, n)

# Recursion, so that the pen keeps one owner.
write_from : e, Sph.Config, Sph.Block, U64, U64, U64 -> e where [e.u32 : e, U32 -> e]
write_from = |pen, cfg, block, key, i, left|
	if left == 0 {
		pen
	} else {
		nx = block.nx.to_u64()
		ny = block.ny.to_u64()
		ix = (i % nx).to_f32()
		iy = ((i // nx) % ny).to_f32()
		iz = (i // (nx * ny)).to_f32()
		shake = block.jitter * cfg.spacing
		flat = cfg.dims == D2
		x = block.x + ix * cfg.spacing + shake * noise(block.seed, key, 1)
		y = block.y + iy * cfg.spacing + shake * noise(block.seed, key, 2)
		z = if (flat) cfg.bounds.depth / 2 else block.z + iz * cfg.spacing + shake * noise(block.seed, key, 3)
		next = pen
			.u32(x.to_bits())
			.u32(y.to_bits())
			.u32(z.to_bits())
			.u32(block.vx.to_bits())
			.u32(block.vy.to_bits())
			.u32((if (flat) 0 else block.vz).to_bits())
			.u32(cfg.rest_density.to_bits())
			.u32(0)
		write_from(next, cfg, block, key + 1, i + 1, left - 1)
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

Run : { fx : Sph(Cpu.Buf, U32), cpu : Cpu }

One : { x : F32, y : F32, z : F32, vx : F32, vy : F32, vz : F32, rho : F32, p : F32 }

# No gravity, a box of 1 m, one run a step, a particle alone has the rest density (the spacing
# of its mass is h).
bare : U32 -> Sph.Config
bare = |capacity| { ..Sph.config(capacity), gravity: { x: 0, y: 0, z: 0 }, spacing: 0.1, stiffness: 1, viscosity: 0, bounce: 0.5, max_speed: 100, substeps: 1, colliders: 4 }

run_of : Sph.Config -> Run
run_of = |cfg| Sph.on_cpu(cfg) ?? crash "on_cpu"

going : F32, F32, F32, F32, F32, F32 -> One
going = |x, y, z, vx, vy, vz| { x, y, z, vx, vy, vz, rho: 1000, p: 0 }

still : F32, F32, F32 -> One
still = |x, y, z| going(x, y, z, 0, 0, 0)

# The records of `ps` from slot 0.
seed_with : Run, List(One) -> Run
seed_with = |r, ps| {
	var $cpu = r.fx.store.put_range(r.cpu, 0, 0, ps.len().to_u32_wrap())
	for p in ps {
		$cpu = $cpu.f32(p.x).f32(p.y).f32(p.z).f32(p.vx).f32(p.vy).f32(p.vz).f32(p.rho).f32(p.p)
	}
	{ fx: r.fx, cpu: $cpu }
}

advance : Run, F32 -> Run
advance = |r, dt| {
	(fx, cpu) = r.fx.step(r.cpu, dt)
	{ fx, cpu }
}

advance_by : Run, F32, U32 -> Run
advance_by = |r, dt, n| if (n == 0) r else advance_by(advance(r, dt), dt, n - 1)

bytes_now : Run -> List(U8)
bytes_now = |r|
	match r.fx.store.current(0) {
		Ok(c) => r.cpu.bytes_of(c.buf)
		Err(_) => []
	}

record : List(U8), U64 -> One
record = |bytes, i| {
	f = |w| Words.get_f32(bytes, 32 * i + 4 * w)
	{ x: f(0), y: f(1), z: f(2), vx: f(3), vy: f(4), vz: f(5), rho: f(6), p: f(7) }
}

one : Run, U64 -> One
one = |r, i| record(bytes_now(r), i)

near : F32, F32, F32 -> Bool
near = |a, b, tolerance| {
	d = a - b
	d < tolerance and d > 0 - tolerance
}

close : F32, F32 -> Bool
close = |a, b| near(a, b, 0.0001)

is_at : One, F32, F32, F32 -> Bool
is_at = |p, x, y, z| close(p.x, x) and close(p.y, y) and close(p.z, z)

goes : One, F32, F32, F32 -> Bool
goes = |p, vx, vy, vz| close(p.vx, vx) and close(p.vy, vy) and close(p.vz, vz)

# One particle after one step of 0.1 s in `cfg`, with the colliders that `add` gives.
after_one : Sph.Config, One, (Sph(Cpu.Buf, U32) -> Sph(Cpu.Buf, U32)) -> One
after_one = |cfg, p, add| {
	r = seed_with(run_of(cfg), [p])
	one(advance({ ..r, fx: add(r.fx) }, 0.1), 0)
}

# As `after_one` with no collider.
alone : Sph.Config, One -> One
alone = |cfg, p| after_one(cfg, p, |fx| fx)

ball : F32, F32, F32, F32, F32 -> { x : F32, y : F32, z : F32, r : F32, vx : F32, vy : F32, vz : F32 }
ball = |x, y, z, r, vx| { x, y, z, r, vx, vy: 0, vz: 0 }

block_at : F32, F32, F32, U32, U32, U32 -> Sph.Block
block_at = |x, y, z, nx, ny, nz| { x, y, z, nx, ny, nz, vx: 0, vy: 0, vz: 0, jitter: 0, seed: 7 }

expect Sph.config(64).gravity.y == -9.81 and Sph.config(64).dims == D3

expect Sph.grid(Sph.config(8)) == { cell: 0.1, cols: 11, rows: 11, deps: 11 } and Sph.grid({ ..Sph.config(8), dims: D2 }).deps == 1

# A box of many cells: the cells grow until there are at most 262144.
expect {
	g = Sph.grid({ ..Sph.config(8), bounds: { width: 20, height: 20, depth: 20 } })
	g.cell > 0.1 and g.cols.to_u64() * g.rows.to_u64() * g.deps.to_u64() <= 262144 and g.cols > 50
}

expect Sph.collider_limit(Sph.config(8)) == 8 and Sph.collider_limit(Sph.config(1000)) == 16

# The graph and the store pass the checks of a WebGPU device with the default limits.
expect {
	flat = { ..Sph.config(32768), dims: D2 }
	full = Sph.config(32768)
	Rg.check(Sph.spec(full), Sph.graph(full), Rg.default_limits).is_ok() and Rg.check(Sph.spec(flat), Sph.graph(flat), Rg.default_limits).is_ok()
}

expect SphKernels.force.gpu.source.contains("fn main(") and SphKernels.integrate.gpu.bindings.len() == 4

# A block at the spacing of the mass has the rest density in its middle: in 3D and in one plane.
expect {
	middle = |dims, nz| {
		cfg = { ..Sph.config(125), dims, gravity: { x: 0, y: 0, z: 0 }, stiffness: 0.0, substeps: 1 }
		r0 = run_of(cfg)
		(fx, cpu) = r0.fx.emit(r0.cpu, block_at(0.3, 0.3, 0.3, 5, 5, nz))
		(advance({ fx, cpu }, 0.001), fx)
	}
	(solid, _) = middle(D3, 5)
	(plane, _) = middle(D2, 1)
	near(one(solid, 62).rho, 1000, 0.5) and near(one(plane, 12).rho, 1000, 0.5) and solid.cpu.faults() == [] and plane.cpu.faults() == []
}

# Two particles half of h apart: the density of both is rho0 (1 + 0.75^3), the pressure is
# k (rho - rho0), and each gets the same push away from the other.
expect {
	r = advance(seed_with(run_of(bare(4)), [still(0.5, 0.5, 0.5), still(0.55, 0.5, 0.5)]), 0.01)
	a = one(r, 0)
	b = one(r, 1)
	near(a.rho, 1421.875, 0.5) and near(b.rho, a.rho, 0.001) and near(a.p, 421.875, 0.5) and near(a.vx, -0.0477, 0.0002) and near(b.vx, 0.0477, 0.0002) and goes({ ..a, vx: 0 }, 0, 0, 0) and close(a.x, 0.5 + a.vx * 0.01) and r.cpu.faults() == []
}

# Along y and z too, and across the border of a cell.
expect {
	r = advance(seed_with(run_of(bare(4)), [still(0.5, 0.48, 0.5), still(0.5, 0.53, 0.5), still(0.2, 0.2, 0.28), still(0.2, 0.2, 0.33)]), 0.01)
	near(one(r, 0).vy, -0.0477, 0.0002) and near(one(r, 1).vy, 0.0477, 0.0002) and near(one(r, 2).vz, -0.0477, 0.0002) and near(one(r, 3).vz, 0.0477, 0.0002)
}

# Two particles on one point are pushed apart along x by their slots.
expect {
	r = advance(seed_with(run_of(bare(4)), [still(0.5, 0.5, 0.5), still(0.5, 0.5, 0.5)]), 0.01)
	one(r, 0).vx < -0.01 and close(one(r, 1).vx, 0 - one(r, 0).vx)
}

# A pair below the rest density has no pressure: it does not pull together.
expect {
	r = advance(seed_with(run_of({ ..bare(4), spacing: 0.05, stiffness: 100 }), [still(0.5, 0.5, 0.5), still(0.55, 0.5, 0.5)]), 0.01)
	one(r, 0).p == 0 and one(r, 0).rho < 1000 and goes(one(r, 0), 0, 0, 0) and goes(one(r, 1), 0, 0, 0)
}

# Viscosity brings the speeds together and keeps their sum.
expect {
	cfg = { ..bare(4), stiffness: 0, viscosity: 1 }
	r = advance(seed_with(run_of(cfg), [still(0.5, 0.5, 0.5), going(0.55, 0.5, 0.5, 0, 1, 1)]), 0.01)
	a = one(r, 0)
	b = one(r, 1)
	near(a.vy, 0.00226, 0.00001) and near(a.vz, a.vy, 0.000001) and near(a.vy + b.vy, 1, 0.00001) and a.vx == 0
}

# A dead slot (rho 0) does not move and adds no density.
expect {
	dead = { ..going(0.52, 0.5, 0.5, 1, 1, 1), rho: 0 }
	r = advance(seed_with(run_of({ ..bare(4), gravity: { x: 0, y: -10, z: 0 } }), [still(0.5, 0.5, 0.5), dead]), 0.1)
	near(one(r, 0).rho, 1000, 0.5) and is_at(one(r, 1), 0.52, 0.5, 0.5) and goes(one(r, 1), 1, 1, 1) and one(r, 1).rho == 0 and one(r, 2).rho == 0 and is_at(one(r, 2), 0, 0, 0)
}

# The key of a live particle is its cell, held inside the grid; a dead one is in none.
expect {
	cfg = bare(4)
	r = seed_with(run_of(cfg), [still(0.25, 0.35, 0.45), still(-1, -1, -1), still(9, 9, 9), { ..still(0.5, 0.5, 0.5), rho: 0 }])
	params = Words.bytes_of([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, F32.to_bits(0.1), 11, 11, 11, 0, 0, 0, 0])
	keys = SphKernels.keys.twin
	out = keys({ groups: { x: 1, y: 1, z: 1 }, workgroup: 64 }, [params, bytes_now(r), List.repeat(0, 16)])
	Words.words_of(out.get(2) ?? []) == [4 * 121 + 3 * 11 + 2, 0, 1330, 0xFFFF_FFFF]
}

# Only the first 64 slots of a cell are neighbours: the last of 80 on one point sees 64 of them,
# the first sees 63 and itself.
expect {
	r = advance(seed_with(run_of({ ..bare(80), stiffness: 0 }), List.repeat(still(0.55, 0.55, 0.55), 80)), 0.001)
	near(one(r, 0).rho, 64000, 20) and near(one(r, 79).rho, 65000, 20)
}

# Gravity makes the speed, then the speed the move, in each of the substeps.
expect {
	p = alone({ ..bare(2), gravity: { x: 1, y: -10, z: 2 }, substeps: 2 }, still(0.5, 0.5, 0.5))
	goes(p, 0.1, -1, 0.2) and is_at(p, 0.5075, 0.425, 0.515)
}

# Drag takes a part of the speed each second, and does not turn it.
expect {
	slow = alone({ ..bare(2), drag: 5.0 }, going(0.5, 0.5, 0.5, 1, -1, 2))
	stop = alone({ ..bare(2), drag: 20.0 }, going(0.5, 0.5, 0.5, 1, -1, 2))
	goes(slow, 0.5, -0.5, 1) and is_at(slow, 0.55, 0.45, 0.6) and goes(stop, 0, 0, 0)
}

# No particle goes faster than `max_speed`.
expect {
	p = alone({ ..bare(2), max_speed: 2 }, going(0.5, 0.5, 0.5, 0, 6, 8))
	goes(p, 0, 1.2, 1.6) and is_at(p, 0.5, 0.62, 0.66)
}

# The six walls, at the radius; the speed turns back, times the bounce. A speed away from the
# wall that the particle is past stays away from it.
expect {
	cfg = { ..bare(2), bounds: { width: 1, height: 2, depth: 3 } }
	low = alone(cfg, going(0.1, 0.1, 0.1, -2, -4, -6))
	high = alone(cfg, going(0.9, 1.9, 2.9, 2, 4, 6))
	is_at(low, 0.025, 0.025, 0.025) and goes(low, 1, 2, 3) and is_at(high, 0.975, 1.975, 2.975) and goes(high, -1, -2, -3)
}

# A particle past a wall comes back with its speed turned inwards, whatever its sign.
expect {
	p = alone(bare(2), going(-0.5, 1.5, 0.5, 1, -1, 0))
	is_at(p, 0.025, 0.975, 0.5) and goes(p, 0.5, -0.5, 0)
}

# A flat fluid keeps its plane: z and vz stay, whatever the gravity, and there is no z wall.
expect {
	cfg = { ..bare(2), dims: D2, gravity: { x: 0, y: -10, z: 5 }, bounds: { width: 1, height: 1, depth: 0.01 } }
	p = alone(cfg, going(0.5, 0.5, 0.005, 0, 0, 3))
	close(p.z, 0.005) and p.vz == 0 and close(p.vy, -1)
}

# A sphere pushes a particle to its rim (its radius plus the particle radius) and turns the
# speed into it back.
expect {
	p = after_one(bare(2), going(0.45, 0.5, 0.5, 1, 0, 0), |fx| fx.sphere(ball(0.6, 0.5, 0.5, 0.1, 0)))
	is_at(p, 0.475, 0.5, 0.5) and goes(p, -0.5, 0, 0)
}

# A speed that leaves stays; a moving sphere gives a particle at rest its speed and the bounce.
expect {
	leaves = after_one(bare(2), going(0.55, 0.5, 0.5, -0.5, 0, 0), |fx| fx.sphere(ball(0.6, 0.5, 0.5, 0.1, 0)))
	pushed = after_one(bare(2), still(0.55, 0.5, 0.5), |fx| fx.sphere(ball(0.6, 0.5, 0.5, 0.1, -2)))
	goes(leaves, -0.5, 0, 0) and is_at(leaves, 0.475, 0.5, 0.5) and goes(pushed, -3, 0, 0)
}

# In the middle of a sphere a particle goes up; along the other axes the rim is found too.
expect {
	up = after_one(bare(2), still(0.5, 0.5, 0.5), |fx| fx.sphere(ball(0.5, 0.5, 0.5, 0.1, 0)))
	side_y = after_one(bare(2), going(0.5, 0.45, 0.5, 0, 0.5, 0), |fx| fx.sphere(ball(0.5, 0.6, 0.5, 0.1, 0)))
	side_z = after_one(bare(2), going(0.5, 0.5, 0.45, 0, 0, 0.5), |fx| fx.sphere(ball(0.5, 0.5, 0.6, 0.1, 0)))
	is_at(up, 0.5, 0.625, 0.5) and is_at(side_y, 0.5, 0.475, 0.5) and close(side_y.vy, -0.25) and is_at(side_z, 0.5, 0.5, 0.475) and close(side_z.vz, -0.25)
}

# A box gives a particle out through its nearest face, on each of the six sides.
expect {
	box = |fx| fx.box({ x: 0.5, y: 0.5, z: 0.5, hx: 0.1, hy: 0.2, hz: 0.3, vx: 0, vy: 0, vz: 0 })
	out = |x, y, z, vx, vy, vz| after_one(bare(2), going(x, y, z, vx, vy, vz), box)
	right = out(0.59, 0.5, 0.5, -0.1, 0, 0)
	left = out(0.41, 0.5, 0.5, 0.1, 0, 0)
	top = out(0.5, 0.69, 0.5, 0, -0.1, 0)
	bottom = out(0.5, 0.31, 0.5, 0, 0.1, 0)
	front = out(0.5, 0.5, 0.79, 0, 0, -0.1)
	back = out(0.5, 0.5, 0.21, 0, 0, 0.1)
	is_at(right, 0.625, 0.5, 0.5) and goes(right, 0.05, 0, 0) and is_at(left, 0.375, 0.5, 0.5) and goes(left, -0.05, 0, 0)
		and is_at(top, 0.5, 0.725, 0.5) and goes(top, 0, 0.05, 0) and is_at(bottom, 0.5, 0.275, 0.5) and goes(bottom, 0, -0.05, 0)
		and is_at(front, 0.5, 0.5, 0.825) and goes(front, 0, 0, 0.05) and is_at(back, 0.5, 0.5, 0.175) and goes(back, 0, 0, -0.05)
}

# A particle that only touches a box with its radius is pushed out; a second collider acts
# after the first; a box that moves along y or z gives that speed.
expect {
	box = |x, y, z, vx, vy, vz| |fx| fx.box({ x, y, z, hx: 0.1, hy: 0.1, hz: 0.1, vx, vy, vz })
	touch = after_one(bare(2), still(0.61, 0.5, 0.5), box(0.5, 0.5, 0.5, 0, 0, 0))
	second = after_one(bare(2), still(0.61, 0.5, 0.5), |fx| fx.sphere(ball(0.2, 0.2, 0.2, 0.01, 0)).sphere(ball(0.7, 0.5, 0.5, 0.1, 0)))
	up = after_one(bare(2), still(0.5, 0.59, 0.5), box(0.5, 0.5, 0.5, 0, 2, 0))
	out = after_one(bare(2), still(0.5, 0.5, 0.59), box(0.5, 0.5, 0.5, 0, 0, 2))
	is_at(touch, 0.625, 0.5, 0.5) and is_at(second, 0.575, 0.5, 0.5) and goes(up, 0, 3, 0) and goes(out, 0, 0, 3)
}

# Outside a box nothing changes, even level with two of its faces.
expect {
	box = |fx| fx.box({ x: 0.5, y: 0.5, z: 0.5, hx: 0.1, hy: 0.1, hz: 0.1, vx: 1, vy: 1, vz: 1 })
	p = after_one(bare(2), still(0.7, 0.5, 0.5), box)
	q = after_one(bare(2), still(0.5, 0.7, 0.5), box)
	r = after_one(bare(2), still(0.5, 0.5, 0.7), box)
	is_at(p, 0.7, 0.5, 0.5) and is_at(q, 0.5, 0.7, 0.5) and is_at(r, 0.5, 0.5, 0.7)
}

# A moving box gives its speed and the bounce along the face; one that leaves gives nothing.
expect {
	hits = after_one(bare(2), going(0.59, 0.5, 0.5, 0, 0.3, 0), |fx| fx.box({ x: 0.5, y: 0.5, z: 0.5, hx: 0.1, hy: 0.2, hz: 0.3, vx: 2, vy: 9, vz: 0 }))
	leaves = after_one(bare(2), still(0.59, 0.5, 0.5), |fx| fx.box({ x: 0.5, y: 0.5, z: 0.5, hx: 0.1, hy: 0.2, hz: 0.3, vx: -2, vy: 0, vz: 0 }))
	goes(hits, 3, 0.3, 0) and goes(leaves, 0, 0, 0) and is_at(leaves, 0.625, 0.5, 0.5)
}

# A flat fluid does not leave a box through a z face, even when that face is nearest.
expect {
	cfg = { ..bare(2), dims: D2 }
	box = |fx| fx.box({ x: 0.5, y: 0.5, z: 0.5, hx: 0.3, hy: 0.2, hz: 0.01, vx: 0, vy: 0, vz: 0 })
	along_y = after_one(cfg, still(0.5, 0.69, 0.5), box)
	along_x = after_one(cfg, still(0.79, 0.5, 0.5), box)
	is_at(along_y, 0.5, 0.725, 0.5) and is_at(along_x, 0.825, 0.5, 0.5)
}

# Colliders stay until cleared, at most `collider_limit` of them, and they are written as kind
# and nine numbers.
expect {
	r0 = seed_with(run_of(bare(4)), [still(0.5, 0.5, 0.5)])
	far = |fx| fx.sphere(ball(0.9, 0.9, 0.9, 0.01, 0))
	full = far(far(far(far(r0.fx)))).sphere(ball(0.5, 0.5, 0.5, 0.1, 0))
	kept = advance({ ..r0, fx: r0.fx.sphere(ball(0.5, 0.45, 0.5, 0.1, 0)) }, 0.1)
	again = advance(kept, 0.1)
	left_out = advance({ ..r0, fx: full }, 0.1)
	two = r0.fx.sphere(ball(0.1, 0.2, 0.3, 0.4, 0.5)).box({ x: 1, y: 2, z: 3, hx: 4, hy: 5, hz: 6, vx: 7, vy: 8, vz: 9 })
	written = write_colliders(rec, two.colliders, 0).words
	is_at(one(again, 0), 0.5, 0.575, 0.5) and again.fx.colliders.len() == 10 and again.fx.clear_colliders().colliders == []
		and full.colliders.len() == 40 and is_at(one(left_out, 0), 0.5, 0.5, 0.5) and written.len() == 20
		and written.take_first(5) == [0, F32.to_bits(0.1), F32.to_bits(0.2), F32.to_bits(0.3), F32.to_bits(0.4)]
		and written.drop_first(10).take_first(2) == [1, F32.to_bits(1)] and written.drop_first(19) == [F32.to_bits(9)]
}

# A block: a header for its slots, then 8 words a particle, x fastest; the cursor moves on.
expect {
	r = run_of(bare(16))
	(fx, pen) = r.fx.emit(rec, block_at(0.1, 0.2, 0.3, 2, 2, 2))
	words = pen.words
	at = |i, w| F32.from_bits(words.get(4 + 8 * i + w) ?? 0)
	words.take_first(4) == [0x0201, 1, 0, 256] and words.len() == 4 + 64 and fx.cursor() == 8 and close(at(0, 0), 0.1) and close(at(0, 1), 0.2)
		and close(at(0, 2), 0.3) and close(at(1, 0), 0.2) and close(at(2, 1), 0.3) and close(at(2, 0), 0.1) and close(at(4, 2), 0.4) and at(0, 6) == 1000 and at(0, 7) == 0
}

# The ring wraps with a second header from slot 0; no more than `capacity` in one block.
expect {
	r = run_of(bare(8))
	(fx, _) = r.fx.emit(rec, block_at(0, 0, 0, 6, 1, 1))
	(fx2, pen) = fx.emit(rec, block_at(0, 0, 0, 3, 1, 1))
	(fx3, full) = fx2.emit(rec, block_at(0, 0, 0, 10, 10, 1))
	(fx4, none) = fx3.emit(rec, block_at(0, 0, 0, 0, 1, 1))
	pen.words.take_first(4) == [0x0201, 1, 192, 64] and pen.words.drop_first(4 + 16).take_first(4) == [0x0201, 1, 0, 32] and fx2.cursor() == 1 and full.words.len() == 8 + 64 and fx3.cursor() == 1 and none.words == [] and fx4.cursor() == 1
}

# `filled` counts the slots written: it grows with each block and stops at `capacity`.
expect {
	r = run_of(bare(8))
	(a, _) = r.fx.emit(rec, block_at(0, 0, 0, 3, 1, 1))
	(b, _) = a.emit(rec, block_at(0, 0, 0, 3, 1, 1))
	(c, _) = b.emit(rec, block_at(0, 0, 0, 3, 1, 1))
	r.fx.filled() == 0 and a.filled() == 3 and b.filled() == 6 and c.filled() == 8 and c.cursor() == 1 and c.clear_colliders().filled() == 8
}

# A flat block is one layer at half the depth, with no z speed.
expect {
	r = run_of({ ..bare(16), dims: D2 })
	(_, pen) = r.fx.emit(rec, { ..block_at(0.1, 0.2, 0.3, 2, 1, 5), vx: 1, vy: 2, vz: 3 })
	pen.words.len() == 4 + 16 and pen.words.drop_first(4).take_first(6) == [F32.to_bits(0.1), F32.to_bits(0.2), F32.to_bits(0.5), F32.to_bits(1), F32.to_bits(2), 0]
}

# Jitter moves each particle by at most that part of the spacing, by the seed, not all the same.
expect {
	r = run_of(bare(64))
	emit = |seed| {
		(fx, cpu) = r.fx.emit(r.cpu, { ..block_at(0.5, 0.5, 0.5, 64, 1, 1), jitter: 0.2, seed })
		{ fx, cpu }
	}
	a = emit(1)
	b = emit(2)
	var $ok = Bool.True
	var $spread = 0.F32
	var $i = 0.U64
	while $i < 64 {
		p = one(a, $i)
		dy = p.y - 0.5
		$ok = $ok and near(p.x, 0.5 + $i.to_f32() * 0.1, 0.0201) and near(p.y, 0.5, 0.0201) and near(p.z, 0.5, 0.0201)
		$spread = if (abs(dy) > $spread) abs(dy) else $spread
		$i = $i + 1
	}
	$ok and $spread > 0.01 and one(a, 0).y != one(a, 1).y and one(a, 0).y != one(b, 0).y and one(a, 0).x - 0.5 != one(a, 0).y - 0.5
}

# The CPU fluid goes to a GPU buffer for a draw; `side` names the buffer of the last step.
expect {
	r = advance(seed_with(run_of(bare(2)), [still(0.1, 0.2, 0.3), still(0.4, 0.5, 0.6)]), 0.1)
	target : Cpu.Buf
	target = { id: 50, len: 64 }
	words = r.fx.upload(r.cpu, rec, target).words
	words.take_first(4) == [0x0201, 50, 0, 64] and words.drop_first(4) == Words.words_of(bytes_now(r)) and r.fx.side() == B and run_of(bare(2)).fx.side() == A and advance(r, 0.1).fx.side() == A and r.fx.buffers().b.id == 2
}

# Momentum: with no gravity and no wall in reach, the pressure and the viscosity keep the sum
# of the speeds (all particles have one mass).
expect {
	cfg = { ..bare(64), spacing: 0.05, stiffness: 20, viscosity: 1, max_speed: 100, bounds: { width: 2, height: 2, depth: 2 } }
	r0 = run_of(cfg)
	(fx, cpu) = r0.fx.emit(r0.cpu, { x: 0.9, y: 0.9, z: 0.9, nx: 4, ny: 4, nz: 4, vx: 0.3, vy: -0.2, vz: 0.1, jitter: 0.3, seed: 5 })
	start = { fx, cpu }
	end = advance_by(start, 0.004, 8)
	total = |r| {
		var $x = 0.F32
		var $y = 0.F32
		var $z = 0.F32
		var $fast = 0.F32
		var $i = 0.U64
		while $i < 64 {
			p = one(r, $i)
			$x = $x + p.vx
			$y = $y + p.vy
			$z = $z + p.vz
			$fast = if (abs(p.vx - 0.3) > $fast) abs(p.vx - 0.3) else $fast
			$i = $i + 1
		}
		{ x: $x, y: $y, z: $z, fast: $fast }
	}
	t = total(end)
	near(t.x, 19.2, 0.05) and near(t.y, -12.8, 0.05) and near(t.z, 6.4, 0.05) and t.fast > 0.05 and end.cpu.faults() == []
}

# A block of 1000 particles in a tank of its own footprint: after it settles, the density
# inside is within 5 % of rho0, every particle is in the box, and every number is finite.
expect {
	cfg = { ..Sph.config(1000), bounds: { width: 0.5, height: 1, depth: 0.5 }, drag: 30.0, substeps: 1 }
	r0 = run_of(cfg)
	(fx, cpu) = r0.fx.emit(r0.cpu, block_at(0.025, 0.025, 0.025, 10, 10, 10))
	r = advance_by({ fx, cpu }, 1.0 / 300.0, 45)
	b = bytes_now(r)
	var $sum = 0.F32
	var $inner = 0.F32
	var $inside = Bool.True
	var $i = 0.U64
	while $i < 1000 {
		p = record(b, $i)
		finite = abs(p.vx) < 10 and abs(p.vy) < 10 and abs(p.vz) < 10 and p.rho > 0 and p.rho < 10000
		$inside = $inside and finite and p.x >= 0.024 and p.x <= 0.476 and p.y >= 0.024 and p.y <= 0.976 and p.z >= 0.024 and p.z <= 0.476
		if p.x > 0.1 and p.x < 0.4 and p.z > 0.1 and p.z < 0.4 and p.y > 0.1 and p.y < 0.3 {
			$sum = $sum + p.rho
			$inner = $inner + 1
		}
		$i = $i + 1
	}
	$inside and $inner > 100 and near($sum / $inner, 1000, 50) and r.cpu.faults() == []
}

# A physics backend that runs nothing: the poses of a new world are those of the specs.
Idle := {}.{
	caps : Idle -> Phys.Caps
	caps = |_| { name: "idle", version: 1, determinism: Exact, dims3: True, shapes: [Sphere, Box], character: False, bullet: False, history: 0, min_latency: 1, capacity: 8, restore: False, readback_bytes: 0 }

	send : Idle, p, U64, List(U8) -> (Idle, p)
	send = |b, p, _, _| (b, p)
}

# The mirror of a body: its place from the origin of the box; a box turned a quarter about z
# swaps its half sizes; a capsule and a removed body give none.
expect {
	at = { ..Phys.identity, x: 2, y: 3, z: 4 }
	turned = { ..at, qz: 0.70710678, qw: 0.70710678 }
	spec = |shape, pose| { kind: Kinematic, shape, material: 0, layer: 1, mask: 1, report: False, bullet: False, at: pose }
	world = match Sim.start(Phys.config(8), Idle.{}) {
		Ok(w) => w
		Err(_) => crash "sim"
	}
	(world2, ball_body) = world.add(spec(Sphere({ r: 0.5 }), at))
	(world3, box_body) = world2.add(spec(Box({ hx: 1.0, hy: 2.0, hz: 3.0 }), turned))
	a = ball_body ?? crash "add"
	b = box_body ?? crash "add"
	fx = run_of({ ..bare(4), origin: { x: 1, y: 1, z: 1 } }).fx
	mirrored = fx.mirror(world3, a, Sphere({ r: 0.5 })).colliders
	boxed = fx.mirror(world3, b, Box({ hx: 1.0, hy: 2.0, hz: 3.0 })).colliders
	other = fx.mirror(world3, a, Capsule({ r: 1.0, half: 1.0 })).colliders
	gone = fx.mirror(world3.remove(a), a, Sphere({ r: 0.5 })).colliders
	sizes = boxed.drop_first(4).take_first(3)
	mirrored == [0, 1, 2, 3, 0.5, 0.5, 0.5, 0, 0, 0] and boxed.take_first(4) == [1, 1, 2, 3] and near(sizes.get(0) ?? 0, 2, 0.001) and near(sizes.get(1) ?? 0, 1, 0.001) and near(sizes.get(2) ?? 0, 3, 0.001) and other == [] and gone == []
}
