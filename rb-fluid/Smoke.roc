import rbgpu.Cpu
import rbgpu.Rg
import rbgpu.Words
import SmokeKernels

## A fluid on a 2D grid (stable fluids) with dye, for smoke and ink: `width` by `height` square
## cells with walls on the four sides, all on the GPU (`b`: its buffers, `p`: its pipelines).
## Positions and velocities are in cells, x to the right and y down, as on a screen. Nothing is
## read back.
##
## One step: advect the velocity and add the splats, diffuse (viscosity), take the divergence,
## solve the pressure by Jacobi turns, project (the velocity then has no divergence) and advect
## the dye. The pressure of the last step is the first guess of the next one.
##
## In a fixed step: `splat` for each input, then `step`, on the same pen. The dye is a buffer of `width * height` colours of four
## floats (r, g, b, unused), which `rb-draw` `Field` draws.
##
## ```roc
## (fx1, list1) = fx.splat(enc.reset(), { x: 64, y: 90, radius: 6, vx: 0, vy: -40, r: 1, g: 0.5, b: 0 })
## (fx2, list2) = fx1.step(list1, dt)
## ```
##
## `on_cpu` runs the same graph on the CPU executor of `rb-gpu`, which is the oracle of the tests.
Smoke(b, p) :: {
	store : Rg.Store(b),
	compiled : Rg.Compiled(p),
	cfg : Smoke.Config,
	buffers : { a : { buf : b, id : U64 }, b : { buf : b, id : U64 } },
	params : b,
	splats : U32,
}.{

	## `iterations`: Jacobi turns of the pressure in each step. `viscosity`: in cells squared per
	## second; with 0 the graph has no diffusion, else `diffuse_iterations` Jacobi turns.
	## `drag`: the part of the velocity lost per second. `fade`: the part of the dye lost per
	## second. A viscosity that is 0 when the fluid is made stays 0.
	Config : {
		width : U32,
		height : U32,
		iterations : U32,
		diffuse_iterations : U32,
		viscosity : F32,
		drag : F32,
		fade : F32,
	}

	## An input of one step, in cells: at (x, y), with a smooth falloff to 0 at `radius`, (vx, vy)
	## cells per second are added to the velocity and (r, g, b) to the dye.
	Splat : { x : F32, y : F32, radius : F32, vx : F32, vy : F32, r : F32, g : F32, b : F32 }

	## The most splats of one step.
	max_splats : U32
	max_splats = 8

	## 40 pressure turns, no viscosity, no drag, the dye fades by a fifth each second.
	config : U32, U32 -> Smoke.Config
	config = |width, height| { width, height, iterations: 40, diffuse_iterations: 10, viscosity: 0, drag: 0, fade: 0.2 }

	## The store of a fluid, for `rb-gpu`: the dye, the velocity, the pressure (all doubled), the
	## right side of the diffusion and the divergence, then two params windows.
	spec : Smoke.Config -> Rg.Spec
	spec = |c| {
		capacity: c.width * c.height,
		streams: [{ stride: 16, doubled: Bool.True }, { stride: 8, doubled: Bool.True }, { stride: 4, doubled: Bool.True }, { stride: 8, doubled: Bool.False }, { stride: 4, doubled: Bool.False }],
		params_windows: 2,
		events: [],
		reads: [],
		latency: Fixed(1),
		max_steps: 4,
		stall_frames: 30,
		tag: 3,
	}

	## The passes of one step.
	graph : Smoke.Config -> Rg.Graph
	graph = |c| {
		diffusion =
			if c.viscosity > 0 and c.diffuse_iterations > 0 {
				[{ kernel: 1, binds: [Params(0), Fixed(3), Cur(1), Next(1)], items: Slots, repeat: c.diffuse_iterations }]
			} else {
				[]
			}
		{
			kernels: [SmokeKernels.advect, SmokeKernels.diffuse, SmokeKernels.divergence, SmokeKernels.pressure, SmokeKernels.project, SmokeKernels.dye],
			passes: [{ kernel: 0, binds: [Params(0), Params(1), Cur(1), Next(1), Fixed(3)], items: Slots, repeat: 1 }]
				.concat(diffusion)
				.concat([
					{ kernel: 2, binds: [Params(0), Cur(1), Fixed(4)], items: Slots, repeat: 1 },
					{ kernel: 3, binds: [Params(0), Cur(2), Fixed(4), Next(2)], items: Slots, repeat: c.iterations },
					{ kernel: 4, binds: [Params(0), Cur(1), Cur(2), Next(1)], items: Slots, repeat: 1 },
					{ kernel: 5, binds: [Params(0), Params(1), Cur(1), Cur(0), Next(0)], items: Slots, repeat: 1 },
				]),
		}
	}

	## A fluid on a store and graph made elsewhere. `buffers`: the two dye buffers. `params`:
	## the params buffer of the store.
	from : Smoke.Config, Rg.Store(b), Rg.Compiled(p), { a : { buf : b, id : U64 }, b : { buf : b, id : U64 } }, b -> Smoke(b, p)
	from = |cfg, store, compiled, pair, params| { store, compiled, cfg, buffers: pair, params, splats: 0 }

	## Load task: the buffers (owner `App`) and pipelines of a fluid. `maker` has
	## `core.GpuDevice.buffer!`, `compiler` is `core.Gpu`, `id` gives a buffer's handle.
	new! : g, h, Smoke.Config, (b -> U64) => Try(Smoke(b, p), [Refused(Rg.Problem), Failed(e)])
		where [g.Rg.GpuMaker(b, sf, e), h.Rg.GpuCompiler(p, e)]
	new! = |maker, compiler, cfg, id| {
		spec_ = Smoke.spec(cfg)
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
		compiled = Rg.compile!(compiler, store, Smoke.graph(cfg))?
		match ($made.get(0), $made.get(1), $made.get(params_index)) {
			(Ok(a), Ok(b2), Ok(params)) => Ok(Smoke.from(cfg, store, compiled, { a, b: b2 }, params.buf))
			_ => Err(Refused(Buffers))
		}
	}

	## A fluid on the CPU executor of `rb-gpu`, with no GPU: pass the `Cpu` to `step` as the
	## pen. `upload` copies its dye to a GPU buffer for a draw.
	on_cpu : Smoke.Config -> Try({ fx : Smoke(Cpu.Buf, U32), cpu : Cpu }, Rg.Problem)
	on_cpu = |cfg| {
		r = Cpu.start(Smoke.spec(cfg), Smoke.graph(cfg))?
		buf = |id| {
			handle : Cpu.Buf
			handle = { id, len: 16 * cfg.width.to_u64() * cfg.height.to_u64() }
			{ buf: handle, id }
		}
		params : Cpu.Buf
		params = { id: params_index + 1, len: 512 }
		Ok({ fx: Smoke.from(cfg, r.store, r.compiled, { a: buf(1), b: buf(2) }, params), cpu: r.cpu })
	}

	## The two dye buffers, for the bind groups of a draw.
	buffers : Smoke(b, p) -> { a : { buf : b, id : U64 }, b : { buf : b, id : U64 } }
	buffers = |fx| fx.buffers

	## The buffer that holds the dye after the last step (`A` or `B` of `buffers`).
	side : Smoke(b, p) -> [A, B]
	side = |fx|
		match fx.store.current(0) {
			Ok(c) => if (c.id == fx.buffers.a.id) A else B
			Err(_) => A
		}

	## Add an input to the next step: it writes it into `pen`. Past `max_splats` of one step it
	## is left out. It makes no allocation.
	splat : Smoke(b, p), e, Smoke.Splat -> (Smoke(b, p), e) where [e.write_header : e, b, U64, U32 -> e, e.u32 : e, U32 -> e]
	splat = |fx, pen, s| {
		{ store, compiled, cfg, buffers: bufs, params, splats } = fx
		if splats < Smoke.max_splats {
			written = pen.write_header(params, 256 + 32 * splats.to_u64(), 32)
				.u32(s.x.to_bits())
				.u32(s.y.to_bits())
				.u32(s.radius.to_bits())
				.u32(s.vx.to_bits())
				.u32(s.vy.to_bits())
				.u32(s.r.to_bits())
				.u32(s.g.to_bits())
				.u32(s.b.to_bits())
			({ store, compiled, cfg, buffers: bufs, params, splats: splats + 1 }, written)
		} else {
			({ store, compiled, cfg, buffers: bufs, params, splats }, pen)
		}
	}

	## One step of `dt` seconds with the splats since the last step.
	step : Smoke(b, p), e, F32 -> (Smoke(b, p), e)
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
		{ store, compiled, cfg, buffers: bufs, params, splats } = fx
		keep = |loss| {
			part = 1 - loss * dt
			if (part > 0) part else 0
		}
		p0 = store.params(pen, 0, 32)
			.u32(dt.to_bits())
			.u32(cfg.width)
			.u32(cfg.height)
			.u32(splats)
			.u32((cfg.viscosity * dt).to_bits())
			.u32(keep(cfg.drag).to_bits())
			.u32(keep(cfg.fade).to_bits())
			.u32(0)
		(next, p1) = store.step(compiled, p0)
		({ store: next, compiled, cfg, buffers: bufs, params, splats: 0 }, p1)
	}

	## For a CPU fluid: a `WriteBuffer` of its dye into `buffer` (`width * height` colours of 16
	## bytes), for a draw with a bind group on that buffer.
	upload : Smoke(Cpu.Buf, U32), Cpu, e, b -> e where [e.write_header : e, b, U64, U32 -> e, e.u32 : e, U32 -> e]
	upload = |fx, cpu, pen, buffer|
		match fx.store.current(0) {
			Ok(c) => write_bytes(pen.write_header(buffer, 0, 16 * fx.cfg.width * fx.cfg.height), cpu.bytes_of(c.buf), 0)
			Err(_) => pen
		}
}

# The params buffer in the order of `Rg.layout` of `spec`: after the six buffers of the three
# doubled streams and the two others.
params_index : U64
params_index = 8

# Recursion, so that the pen keeps one owner.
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

Run : { fx : Smoke(Cpu.Buf, U32), cpu : Cpu }

add : Run, Smoke.Splat -> Run
add = |r, s| {
	(fx, cpu) = r.fx.splat(r.cpu, s)
	{ fx, cpu }
}

# No pressure turns, no drag and no fade: a step is the advection alone.
still : U32, U32 -> Smoke.Config
still = |width, height| { ..Smoke.config(width, height), iterations: 0, fade: 0 }

run_of : Smoke.Config -> Run
run_of = |cfg| Smoke.on_cpu(cfg) ?? crash "on_cpu"

advance : Run, F32 -> Run
advance = |r, dt| {
	(fx, cpu) = r.fx.step(r.cpu, dt)
	{ fx, cpu }
}

advance_by : Run, F32, U32 -> Run
advance_by = |r, dt, n| if (n == 0) r else advance_by(advance(r, dt), dt, n - 1)

bytes_now : Run, U32 -> List(U8)
bytes_now = |r, stream|
	match r.fx.store.current(stream) {
		Ok(c) => r.cpu.bytes_of(c.buf)
		Err(_) => []
	}

# The velocity of the face of cell (i, j): stream 1.
u_of : Run, U64, U64 -> F32
u_of = |r, i, j| Words.get_f32(bytes_now(r, 1), 8 * (j * r.fx.cfg.width.to_u64() + i))

v_of : Run, U64, U64 -> F32
v_of = |r, i, j| Words.get_f32(bytes_now(r, 1), 8 * (j * r.fx.cfg.width.to_u64() + i) + 4)

# The red, green and blue of the dye of cell (i, j).
dye_of : Run, U64, U64 -> (F32, F32, F32)
dye_of = |r, i, j| {
	at = 16 * (j * r.fx.cfg.width.to_u64() + i)
	b = bytes_now(r, 0)
	(Words.get_f32(b, at), Words.get_f32(b, at + 4), Words.get_f32(b, at + 8))
}

red : Run, U64, U64 -> F32
red = |r, i, j| dye_of(r, i, j).0

near : F32, F32, F32 -> Bool
near = |a, b, tolerance| {
	d = a - b
	d < tolerance and d > 0 - tolerance
}

close : F32, F32 -> Bool
close = |a, b| near(a, b, 0.0001)

# Set the velocity of every cell (`Cur` of stream 1), and a red dye spot at (i, j).
start : Run, (U32, U32 -> (F32, F32)), U32, U32 -> Run
start = |r, field, at_i, at_j| {
	w = r.fx.cfg.width
	n = w * r.fx.cfg.height
	var $cpu = r.fx.store.put_range(r.cpu, 1, 0, n)
	var $c = 0.U32
	while $c < n {
		(u, v) = field($c % w, $c // w)
		$cpu = $cpu.f32(u).f32(v)
		$c = $c + 1
	}
	spot = r.fx.store.put_range($cpu, 0, at_j * w + at_i, 1).f32(1).f32(0).f32(0).f32(0)
	{ fx: r.fx, cpu: spot }
}

# The largest flow out of a cell.
worst_divergence : Run -> F32
worst_divergence = |r| {
	w = r.fx.cfg.width.to_u64()
	h = r.fx.cfg.height.to_u64()
	var $worst = 0.F32
	var $j = 0.U64
	while $j < h {
		var $i = 0.U64
		while $i < w {
			right = if ($i + 1 < w) u_of(r, $i + 1, $j) else 0
			below = if ($j + 1 < h) v_of(r, $i, $j + 1) else 0
			d = right - u_of(r, $i, $j) + below - v_of(r, $i, $j)
			m = if (d < 0) 0 - d else d
			$worst = if (m > $worst) m else $worst
			$i = $i + 1
		}
		$j = $j + 1
	}
	$worst
}

splat_at : F32, F32, F32, F32, F32, F32 -> Smoke.Splat
splat_at = |x, y, radius, vx, vy, r| { x, y, radius, vx, vy, r, g: 0.5, b: 0.25 }

expect Smoke.config(16, 8).iterations == 40

# The graph and the store pass the checks of a WebGPU device with the default limits, at 256 by
# 256 and with diffusion.
expect {
	plain = Smoke.config(256, 256)
	thick = { ..plain, viscosity: 2 }
	Rg.check(Smoke.spec(plain), Smoke.graph(plain), Rg.default_limits).is_ok() and Rg.check(Smoke.spec(thick), Smoke.graph(thick), Rg.default_limits).is_ok()
}

# Diffusion is a pass only with viscosity and turns.
expect {
	plain = Smoke.graph(Smoke.config(8, 8))
	thick = Smoke.graph({ ..Smoke.config(8, 8), viscosity: 1 })
	none = Smoke.graph({ ..Smoke.config(8, 8), viscosity: 1, diffuse_iterations: 0 })
	plain.passes.len() == 5 and thick.passes.len() == 6 and none.passes.len() == 5
}

expect SmokeKernels.pressure.gpu.source.contains("fn main(") and SmokeKernels.dye.gpu.bindings.len() == 5

# Nothing moves and nothing shows with no input.
expect {
	r = advance(run_of(Smoke.config(5, 4)), 0.1)
	bytes_now(r, 0) == List.repeat(0, 320) and bytes_now(r, 1) == List.repeat(0, 160) and r.cpu.faults() == []
}

# A splat adds its velocity and dye with the falloff (1 - d^2 / r^2)^2, once. Dye at the centre
# (3.5, 2.5) of cell (3, 2); the x face of that cell is half a cell to the left.
expect {
	r0 = run_of(still(8, 6))
	one = advance(add(r0, splat_at(3.5, 2.5, 1, 4, 8, 2)), 0.001)
	two = advance(one, 0.001)
	(r, g, b) = dye_of(one, 3, 2)
	close(r, 2) and close(g, 0.5) and close(b, 0.25) and close(u_of(one, 3, 2), 4 * 0.5625) and close(u_of(one, 4, 2), 4 * 0.5625)
		and close(v_of(one, 3, 2), 8 * 0.5625) and close(v_of(one, 3, 3), 8 * 0.5625) and red(one, 5, 2) == 0 and near(red(two, 3, 2), 2, 0.05)
}

# The faces on the walls stay 0, whatever the splat.
expect {
	r0 = run_of(still(6, 6))
	r = advance(add(r0, splat_at(0.5, 0.5, 4, 3, 5, 1)), 0.001)
	u_of(r, 0, 0) == 0 and u_of(r, 0, 2) == 0 and v_of(r, 0, 0) == 0 and v_of(r, 2, 0) == 0 and u_of(r, 1, 0) > 0 and v_of(r, 0, 1) > 0
}

# A velocity of one cell per second carries the dye one cell in a second: to the right.
expect {
	r = advance(start(run_of(still(10, 6)), |_, _| (1, 0), 4, 3), 1)
	close(red(r, 5, 3), 1) and close(red(r, 4, 3), 0) and close(red(r, 6, 3), 0)
}

# Half a cell gives half of each; and down along y.
expect {
	right = advance(start(run_of(still(10, 6)), |_, _| (1, 0), 4, 3), 0.5)
	down = advance(start(run_of(still(6, 10)), |_, _| (0, 1), 3, 4), 1)
	close(red(right, 4, 3), 0.5) and close(red(right, 5, 3), 0.5) and close(red(down, 3, 5), 1) and close(red(down, 3, 4), 0)
}

# The velocity is carried along itself, between the faces around the point it came from. With
# x velocity i on face i and half a second, face i came from i / 2; with y velocity j, the same
# down the y faces.
expect {
	along_x = advance(start(run_of(still(10, 8)), |i, _| (i.to_f32(), 0), 0, 0), 0.5)
	along_y = advance(start(run_of(still(8, 10)), |_, j| (0, j.to_f32()), 0, 0), 0.5)
	close(u_of(along_x, 4, 3), 2) and close(u_of(along_x, 3, 3), 1.5) and close(v_of(along_y, 3, 4), 2) and close(v_of(along_y, 3, 3), 1.5)
}

# The x faces are half a cell below the corner and the y faces half a cell to its right: a
# velocity that changes across its own axis stays.
expect {
	rows = advance(start(run_of(still(10, 8)), |_, j| (j.to_f32(), 0), 0, 0), 0.1)
	cols = advance(start(run_of(still(10, 8)), |i, _| (0, i.to_f32()), 0, 0), 0.1)
	close(u_of(rows, 6, 2), 2) and close(v_of(cols, 3, 5), 3)
}

# A point next to a wall takes the 0 of the wall face, whatever the buffer holds there.
expect {
	left = advance(start(run_of(still(8, 8)), |_, _| (1, 0), 0, 0), 0.5)
	top = advance(start(run_of(still(8, 8)), |_, _| (0, 1), 0, 0), 0.5)
	close(u_of(left, 1, 3), 0.5) and close(v_of(top, 3, 1), 0.5)
}

# The dye moves at the mean of the two faces of its cell: after the step the x velocity of face
# i is i / 2, so cell 4 came from 4.5 - 2.25 / 2 = 3.375, seven eighths of it from cell 3.
expect {
	r = advance(start(run_of(still(10, 8)), |i, _| (i.to_f32(), 0), 3, 3), 0.5)
	close(red(r, 4, 3), 0.875)
}

# Drag and fade take a part of the velocity and of the dye each second, down to nothing.
expect {
	cfg = { ..still(10, 6), drag: 0.5, fade: 0.25 }
	r = advance(start(run_of(cfg), |_, _| (1, 0), 4, 3), 1)
	gone = advance(start(run_of({ ..cfg, drag: 3, fade: 3 }), |_, _| (1, 0), 4, 3), 1)
	close(u_of(r, 5, 3), 0.5) and close(red(r, 5, 3) + red(r, 4, 3), 0.75) and u_of(gone, 5, 3) == 0 and red(gone, 4, 3) == 0
}

# The projection takes the flow out of each cell away; with no turns it is still there.
expect {
	field = |i, j| (((i * 7 + j * 3) % 5).to_f32() - 2, ((i * 3 + j * 11) % 7).to_f32() - 3)
	raw = advance(start(run_of(still(8, 8)), field, 4, 4), 0.001)
	clean = advance(start(run_of({ ..still(8, 8), iterations: 200 }), field, 4, 4), 0.001)
	worst_divergence(raw) > 1 and worst_divergence(clean) < 0.02 and clean.cpu.faults() == []
}

# The pressure of the last step is the first guess: a second step of few turns goes on.
expect {
	field = |i, _| (if (i == 4) 1.0 else 0.0, 0.0)
	r1 = advance(start(run_of({ ..still(8, 4), iterations: 6 }), field, 0, 0), 0.001)
	r2 = advance(r1, 0.001)
	worst_divergence(r2) < worst_divergence(r1) and bytes_now(r1, 2) != List.repeat(0, 128)
}

# Viscosity spreads a fast face to its neighbours and takes from its speed.
expect {
	spike = |i, j| (if (i == 4 and j == 4) 1.0 else 0.0, 0.0)
	thin = advance(start(run_of(still(9, 9)), spike, 0, 0), 0.001)
	thick = advance(start(run_of({ ..still(9, 9), viscosity: 1000, diffuse_iterations: 8 }), spike, 0, 0), 0.001)
	u_of(thin, 3, 4) < 0.01 and u_of(thick, 3, 4) > 0.05 and u_of(thick, 4, 3) > 0.05 and u_of(thick, 4, 4) < 0.6 and u_of(thick, 0, 4) == 0
}

# The dye flips its buffer in each step; `side` names the buffer of the last one.
expect {
	r = run_of(Smoke.config(4, 4))
	r1 = advance(r, 0.1)
	r2 = advance(r1, 0.1)
	r.fx.side() == A and r1.fx.side() == B and r2.fx.side() == A and r.fx.buffers().b.id == 2 and r2.cpu.faults() == []
}

# `splat` writes its 8 words into the second params window, `step` the count into the first;
# then the count starts again. At most 8 splats.
expect {
	r = run_of(Smoke.config(4, 4))
	var $r = r
	var $i = 0.U32
	while $i < 10 {
		$r = add($r, splat_at($i.to_f32(), 1, 1, 0, 0, 1))
		$i = $i + 1
	}
	full = $r.fx.splats
	done = advance($r, 0.5)
	params = Words.words_of(done.cpu.bytes_at(9))
	full == 8 and done.fx.splats == 0 and params.take_first(4) == [F32.to_bits(0.5), 4, 4, 8] and params.drop_first(64).take_first(2) == [F32.to_bits(0), F32.to_bits(1)] and params.drop_first(64 + 56).take_first(1) == [F32.to_bits(7)] and done.cpu.faults() == []
}

# The CPU dye goes to a GPU buffer for a draw.
expect {
	r0 = run_of(still(4, 3))
	r = advance(add(r0, splat_at(1.5, 1.5, 1, 0, 0, 2)), 0.001)
	target : Cpu.Buf
	target = { id: 50, len: 192 }
	words = r.fx.upload(r.cpu, rec, target).words
	words.take_first(4) == [0x0201, 50, 0, 192] and words.drop_first(4) == Words.words_of(bytes_now(r, 0))
}

# A grid of no cells is refused.
expect Smoke.on_cpu(Smoke.config(0, 4)).is_err()
