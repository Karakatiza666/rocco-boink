import rbgpu.Cpu
import rbgpu.Rg
import prims.Compact
import prims.Grid
import prims.Scan
import rbphys.Layout
import rbphys.Phys
import rbphys.Sim
import rbphys.Wire
import rbgpu.Words
import Kernels

## The GPU backend of `rb-phys`: a 2D world of circles (`Sphere`) and boxes on the GPU, with the
## three backend methods of `Sim` (`caps`, `send`, `take`). `send` turns the batch of a step
## into `WriteBuffer` records, walks the step graph into the frame's pen and reads the result
## back with one `ReadBuffer`; `take` hands each arrived result to `Sim` where it lies, with no
## copy. The result is in the wire layout at the fixed offsets of `Layout.fixed`.
##
## The step: integrate (gravity, drives), cell keys, the uniform grid of `rb-gpu-prims`,
## `iterations` Jacobi turns of the contact solve, the velocities, per-slot events, compaction of
## the poses and the events, the answers of the asks, and the result header. Bodies move in x
## and y; z and the turn of a body stay as its spawn or its last `Place` set them, so a box keeps
## its angle. The world wraps: cell (x, y) is the cell (x mod w, y mod h) of the grid. A body
## larger than half a cell is in no cell; every other body tests it, and it tests every body.
##
## Mass is the volume of the 3D shape (density 1): a circle of radius r weighs as a sphere of
## radius r, a box as a box of depth 1 (4 hx hy), whatever its `hz`. A `Place` moves a body and
## stops it; a `Push` or `Kick` of the same step still acts.
##
## Events: at most one per slot and step, for the lower slot of a pair of which one reports:
## `Begin` when it starts to touch a partner (overlap, or a gap below `skin`), `End` when the
## partner stops. A removed body gives no `End` of its own. No `Hit` events, no state hash, no
## snapshots and no `correct` (`Caps.restore` is false).
##
## Use: build the backend with the config that `Sim.start` gets. On a device, `new!` in a load
## task; with no GPU, `cpu` runs the same graph on the `rb-gpu` CPU executor.
GpuBack(b, p) :: {
	store : Rg.Store(b),
	compiled : Rg.Compiled(p),
	caps : Phys.Caps,
	plan : GpuBack.Plan,
	world : { dt : F32, gx : F32, gy : F32, epoch : U32, grid_set : Bool },
	shapes : List(U32),
	large : List(U32),
	dslot : List(U32),
	drives : List(GpuBack.Drive),
	asks : List(U32),
}.{

	## `cell`: the size of a grid cell. `grid`: the cells of the wrapped grid (at least 3 by 3).
	## `origin`: the corner of cell (0, 0). `iterations`: Jacobi turns per step. `skin`: the gap
	## below which two bodies touch for events. `tag`: the tag of the readbacks (below 65536).
	Options : { cell : F32, grid : { w : U32, h : U32 }, origin : { x : F32, y : F32 }, iterations : U32, skin : F32, tag : U32 }

	## 1 m cells in a 64 by 64 grid, 4 iterations, a skin of 1 cm.
	options : GpuBack.Options
	options = { cell: 1.0, grid: { w: 64, h: 64 }, origin: { x: 0.0, y: 0.0 }, iterations: 4, skin: 0.01, tag: 0x5048 }

	## The fixed numbers of one world.
	Plan : {
		capacity : U32,
		opts : GpuBack.Options,
		cells : U32,
		pose_mode : U32,
		pose_cap : U32,
		pose_words : U32,
		events_cap : U32,
		asks_cap : U32,
		ask_stride : U32,
		pose_at : U32,
		event_at : U32,
		answer_at : U32,
		bytes : U32,
		grid_levels : List(U32),
		scan_levels : List(U32),
		gravity : { x : F32, y : F32 },
		dt : F32,
	}

	## The drives of one slot in one step, summed (push, kick) or last (aim, place).
	Drive : { slot : U32, flags : U32, fx : F32, fy : F32, ix : F32, iy : F32, avx : F32, avy : F32, amax : F32, px : F32, py : F32 }

	## The largest capacity of a GPU world. Measured on the web host with an AMD RDNA3 GPU (balls in
	## a 2D pile, one step a turn), the median time from the submit of a step to its end, on a
	## machine under load: 6 ms with 1000 and 4000 bodies, 10 to 14 ms with 10000, 20 to 42 ms with
	## 30000 and 80 to 250 ms with 100000 (the higher times under the higher load). No world above
	## this size runs near a game rate there. From 4000 bodies use `Fixed(2)`: at `Fixed(1)`, 44 of
	## 1000 steps missed their frame with 4000 bodies and 246 with 10000; at `Fixed(2)`, 3.
	## With every pose in the result, the readback limit of a frame refuses a smaller world first
	## (`Phys.admit`: about 32000 bodies at `max_steps` 4).
	max_capacity : U32
	max_capacity = 131072

	## The plan of a world, or the reasons why this backend cannot hold it.
	plan : Phys.Config, GpuBack.Options -> Try(GpuBack.Plan, [Refused(List(Str))])
	plan = |c, o| {
		reasons = [
			(c.dims == D3, "dims: the GPU world is 2D only"),
			(c.capacity == 0, "capacity: must be 1 or more"),
			(c.capacity > GpuBack.max_capacity, "capacity: above the limit of the GPU world (max_capacity)"),
			(o.grid.w < 3 or o.grid.h < 3, "grid: at least 3 by 3 cells"),
			(o.grid.w.to_u64() * o.grid.h.to_u64() >= 0xFFFF_FFFF, "grid: too many cells"),
			(!(o.cell > 0.0), "cell: must be above 0"),
			(o.iterations == 0, "iterations: must be 1 or more"),
			(o.tag > 0xFFFF, "tag: must be below 65536"),
			(c.hash_every != 0, "hash_every: the GPU world gives no state hash"),
		]
		var $out = []
		for (bad, reason) in reasons {
			if bad {
				$out = $out.append(reason)
			}
		}
		if !$out.is_empty() {
			return Err(Refused($out))
		}
		cells = o.grid.w * o.grid.h
		pose_cap = Phys.pose_capacity(c)
		l = Layout.fixed({ poses: pose_cap, events: c.events_cap.to_u64(), answers: c.asks_cap.to_u64(), velocities: c.out.velocities })
		pose_mode = match c.out.poses {
			All => 0
			Reporting => 1
			NoPoses => 2
		}
		Ok({
			capacity: c.capacity,
			opts: o,
			cells,
			pose_mode,
			pose_cap: pose_cap.to_u32_wrap(),
			pose_words: Layout.pose_words(c.out.velocities).to_u32_wrap(),
			events_cap: c.events_cap,
			asks_cap: c.asks_cap,
			ask_stride: Grid.stride(Kernels.ask_words * c.asks_cap, c.capacity),
			pose_at: l.pose_at.to_u32_wrap(),
			event_at: l.event_at.to_u32_wrap(),
			answer_at: l.answer_at.to_u32_wrap(),
			bytes: l.bytes.to_u32_wrap(),
			grid_levels: Scan.levels(cells + 1),
			scan_levels: Scan.levels(c.capacity),
			gravity: { x: c.gravity.x, y: c.gravity.y },
			dt: c.step_ns.to_f32() / 1.0e9,
		})
	}

	## The store spec of a plan: the streams in the order of `stream_*`, two count windows (the
	## poses and the events of the step) and no `Rg` reads (the backend reads its result itself).
	spec : GpuBack.Plan -> Rg.Spec
	spec = |pl| {
		n = pl.capacity
		s = |stride| { stride, doubled: Bool.False }
		wide = s(Grid.stride(pl.cells + 1, n))
		streams = [
			{ stride: 4 * Kernels.body_words, doubled: Bool.True },
			s(4 * Kernels.shape_words),
			s(4 * Kernels.look_words),
			s(4 * Kernels.drive_words),
			s(8),
			s(4),
			wide,
			wide,
			s(4),
			s(4),
			s(24),
			s(4 * pl.pose_words),
			s(4),
			s(4),
			s(pl.ask_stride),
			s(pl.ask_stride),
			s(4 * pl.pose_words),
			s(24),
			s(Grid.stride(pl.bytes // 4, n)),
		]
			.concat(pl.grid_levels.map(|words| s(Grid.stride(words, n))))
			.concat(pl.scan_levels.map(|_| s(4)))
		count = { stride: 4, cap: 1, form: PerSlot }
		{ capacity: n, streams, params_windows: 2, events: [count, count], reads: [], latency: Fixed(1), max_steps: 1, stall_frames: 30, tag: pl.opts.tag }
	}

	## The step graph of a plan.
	graph : GpuBack.Plan -> Rg.Graph
	graph = |pl| {
		n = pl.capacity
		grid_scratch = pl.grid_levels.map_with_index(|_, i| Fixed(first_scratch + i.to_u32_wrap()))
		scan_scratch = pl.scan_levels.map_with_index(|_, i| first_scratch + pl.grid_levels.len().to_u32_wrap() + i.to_u32_wrap())
		pass = |kernel, binds, items, repeat| { kernel, binds, items, repeat }
		slots = |kernel, binds| pass(kernel, binds, Slots, 1)
		whole = |stream| Range({ stream, first: 0, count: n })
		scan = Scan.passes({ at: k_scan, input: stream_flags, len: n, scratch: scan_scratch, out: stream_positions })
		poses =
			if pl.pose_cap == 0 {
				[]
			} else {
				[slots(k_flags, [Params(0), Fixed(stream_shape), Fixed(stream_flags)])]
					.concat(scan)
					.append(pass(k_pose_scatter, [whole(stream_pose_slots), whole(stream_flags), whole(stream_positions), Count(0), Fixed(stream_pose_out)], Count(n), 1))
			}
		events =
			if pl.events_cap == 0 {
				[]
			} else {
				[pass(k_event_flag, [whole(stream_event_slots), whole(stream_flags)], Count(n), 1)]
					.concat(scan)
					.append(pass(k_event_scatter, [whole(stream_event_slots), whole(stream_flags), whole(stream_positions), Count(1), Fixed(stream_event_out)], Count(n), 1))
			}
		answers =
			if pl.asks_cap == 0 {
				[]
			} else {
				[pass(k_answer, [Params(0), Cur(stream_body), Fixed(stream_shape), Fixed(stream_asks), Fixed(stream_answers)], Count(pl.asks_cap), 1)]
			}
		near = [Fixed(stream_starts), Fixed(stream_sorted), Fixed(stream_large)]
		passes =
			[
				slots(k_integrate, [Params(0), Cur(stream_body), Next(stream_body), Fixed(stream_shape), Fixed(stream_drive)]),
				slots(k_keys, [Params(0), Cur(stream_body), Fixed(stream_shape), Fixed(stream_keys)]),
			]
				.concat(Grid.passes({ kernel: k_grid, params: 1, cells: pl.cells, keys: Fixed(stream_keys), counts: Fixed(stream_counts), starts: Fixed(stream_starts), sorted: Fixed(stream_sorted), scratch: grid_scratch }))
				.append(pass(k_solve, [Params(0), Cur(stream_body), Next(stream_body), Fixed(stream_shape)].concat(near), Slots, pl.opts.iterations))
				.append(slots(k_finish, [Params(0), Cur(stream_body), Next(stream_body), Fixed(stream_shape), Fixed(stream_look), Fixed(stream_pose_slots)]))
				.append(slots(k_contacts, [Params(0), Cur(stream_body), Fixed(stream_shape)].concat(near).concat([Fixed(stream_contact), Fixed(stream_event_slots)])))
				.concat(poses)
				.concat(events)
				.concat(answers)
				.append(pass(k_head, [Params(0), Count(0), Count(1), Fixed(stream_result)], Count(1), 1))
		event_kernels = Compact.kernels(6).take_first(2)
		pose_kernels = Compact.kernels(pl.pose_words).sublist({ start: 1, len: 1 })
		{ kernels: Kernels.all.concat(Grid.kernels).concat(event_kernels).concat(pose_kernels), passes }
	}

	## On the CPU executor of `rb-gpu`: the backend and the pen that runs its records. Each frame,
	## seal into the pen, then `end_frame` gives the arrivals for `Sim.take`.
	cpu : Phys.Config, GpuBack.Options -> Try({ back : GpuBack(Cpu.Buf, U32), cpu : Cpu }, [Refused(List(Str))])
	cpu = |config, o| {
		pl = GpuBack.plan(config, o)?
		match Cpu.start(GpuBack.spec(pl), GpuBack.graph(pl)) {
			Ok(r) => Ok({ back: make(r.store, r.compiled, pl, 0), cpu: r.cpu })
			Err(p) => Err(Refused(["graph: ${Str.inspect(p)}"]))
		}
	}

	## Load task: the buffers and pipelines of the world on a device (`core.Gpu`). `id` gives the
	## handle of a buffer (`|b| b.id`). The device limits give `Caps.readback_bytes`.
	new! : g, Phys.Config, GpuBack.Options, (b -> U64) => Try(GpuBack(b, p), [Refused(List(Str)), Failed(e)])
		where [
			g.buffer! : g, { size : U64, usage : List([Storage, Uniform, Vertex, Index, CopySrc, CopyDst, Indirect]), owner : [Task, App, Surface(sf)] } => Try(b, e),
			g.limits! : g => Try(Rg.Limits, e),
			g.pipeline! : g, Rg.GpuKernel => Try(p, e),
		]
	new! = |gpu, config, o, id| {
		pl = GpuBack.plan(config, o)?
		limits = match gpu.limits!() {
			Ok(l) => l
			Err(e) => return Err(Failed(e))
		}
		if config.max_steps > limits.readback_records {
			return Err(Refused(["readback: max_steps is above the readbacks of one list"]))
		}
		made = match Rg.new!(gpu, GpuBack.spec(pl), id) {
			Ok(s) => s
			Err(Refused(p)) => return Err(Refused(["graph: ${Str.inspect(p)}"]))
			Err(Failed(e)) => return Err(Failed(e))
		}
		match Rg.compile!(gpu, made, GpuBack.graph(pl)) {
			Ok(compiled) => Ok(make(made, compiled, pl, limits.readback_bytes))
			Err(Refused(p)) => Err(Refused(["graph: ${Str.inspect(p)}"]))
			Err(Failed(e)) => Err(Failed(e))
		}
	}

	caps : GpuBack(b, p) -> Phys.Caps
	caps = |back| back.caps

	## The store of the world, for draws from its buffers (`stream_body` holds the positions).
	store : GpuBack(b, p) -> Rg.Store(b)
	store = |back| back.store

	## The plan of the world.
	plan_of : GpuBack(b, p) -> GpuBack.Plan
	plan_of = |back| back.plan

	## The stream of the bodies (doubled, records of `Kernels.body_words`).
	stream_body : U32
	stream_body = 0

	## Hand over the batch of `step`: the writes of its records, the passes and one `ReadBuffer`
	## of the result (tag of the options, stamp = the step).
	send : GpuBack(b, p), e, U64, List(U8) -> (GpuBack(b, p), e)
		where [
			e.write_header : e, b, U64, U32 -> e,
			e.u32 : e, U32 -> e,
			e.f32 : e, F32 -> e,
			e.dispatch_groups : e, p, { x : U32, y : U32, z : U32 }, U32 -> e,
			e.bind_at : e, U64, U64, U64 -> e,
			e.copy_buffer : e, b, U64, b, U64, U64 -> e,
			e.clear_buffer : e, b, U64, U64 -> e,
			e.read_buffer : e, b, U64, U32, { tag : U32, stamp : U64 } -> e,
		]
	send = |back, pen, step, batch| {
		{ store: st, compiled, caps: able, plan: pl, world, shapes, large, dslot, drives, asks } = back
		n = pl.capacity
		epoch =
			match Wire.batch_head(batch) {
				Ok(h) => h.epoch
				Err(_) => world.epoch
			}
		var $pen = if (world.grid_set) pen else Grid.params(st, pen, 1, { n, cells: pl.cells })
		var $dt = world.dt
		var $gx = world.gx
		var $gy = world.gy
		var $shapes = shapes
		var $large = large
		var $large_changed = !world.grid_set
		var $dslot = dslot
		var $drives = drives
		var $asks = asks
		var $at = Wire.first_record
		var $more = Bool.True
		while $more {
			match Wire.next(batch, $at) {
				Next(record, end) => {
					$at = end
					match record {
						Setup(s) => {
							$dt = s.step_ns.to_f32() / 1.0e9
							$gx = s.gravity.x
							$gy = s.gravity.y
						}
						Spawn(r) =>
							if r.slot < n {
								rec = shape_of(r.spec, r.gen, pl.opts.cell)
								$shapes = set_shape($shapes, r.slot, rec)
								$pen = st.put($pen, stream_body, r.slot).f32(r.spec.at.x).f32(r.spec.at.y).f32(0.0).f32(0.0).f32(r.spec.at.x).f32(r.spec.at.y)
								$pen = put_shape(st, $pen, $shapes, r.slot)
								$pen = put_look(st, $pen, r.slot, r.spec.at)
								$pen = st.put($pen, stream_contact, r.slot).u32(0).u32(0)
								was = $large.contains(r.slot)
								big = rec.flags.bitwise_and(2) != 0
								if was != big {
									$large = if (big) $large.append(r.slot) else $large.keep_if(|x| x != r.slot)
									$large_changed = Bool.True
								}
							}
						Remove(r) =>
							if is_live($shapes, r.slot, r.gen) {
								$shapes = set_shape($shapes, r.slot, dead)
								$pen = put_shape(st, $pen, $shapes, r.slot)
								$pen = st.put($pen, stream_contact, r.slot).u32(0).u32(0)
								if $large.contains(r.slot) {
									$large = $large.keep_if(|x| x != r.slot)
									$large_changed = Bool.True
								}
							}
						Drive(r) =>
							if is_live($shapes, r.slot, r.gen) {
								(ds, dl) = merge($dslot, $drives, r.slot, r.drive)
								$dslot = ds
								$drives = dl
								match r.drive {
									Place(pose) => {
										$pen = put_look(st, $pen, r.slot, pose)
										(c, s) = turn_of(pose)
										at = 11 * r.slot.to_u64()
										$shapes = poke($shapes, at + 9, c.to_bits())
										$shapes = poke($shapes, at + 10, s.to_bits())
										$pen = put_shape(st, $pen, $shapes, r.slot)
									}
									_ => {}
								}
							}
						Ask(r) =>
							if ($asks.len() // 10).to_u32_wrap() < pl.asks_cap {
								$asks = put_ask($asks, r.id, r.ask)
							}
						_ => {}
					}
				}
				_ => {
					$more = Bool.False
				}
			}
		}
		for d in $drives {
			$pen = st.put($pen, stream_drive, d.slot).u32(d.flags).f32(d.fx).f32(d.fy).f32(d.ix).f32(d.iy).f32(d.avx).f32(d.avy).f32(d.amax).f32(d.px).f32(d.py)
			$dslot = poke($dslot, d.slot.to_u64(), 0)
		}
		n_asks = ($asks.len() // 10).to_u32_wrap()
		if n_asks > 0 {
			records = (4 * $asks.len() + pl.ask_stride.to_u64() - 1) // pl.ask_stride.to_u64()
			$pen = st.put_range($pen, stream_asks, 0, records.to_u32_wrap())
			for w in $asks {
				$pen = $pen.u32(w)
			}
			var $pad = records * pl.ask_stride.to_u64() - 4 * $asks.len()
			while $pad > 0 {
				$pen = $pen.u32(0)
				$pad = $pad - 4
			}
		}
		if $large_changed and !$large.is_empty() {
			$pen = st.put_range($pen, stream_large, 0, $large.len().to_u32_wrap())
			for slot in $large {
				$pen = $pen.u32(slot)
			}
		}
		o = pl.opts
		$pen = st.params($pen, 0, 4 * Kernels.params_words)
			.u32(n)
			.u32(step.to_u32_wrap())
			.u32(step.shr_zf_wrap(32).to_u32_wrap())
			.u32(epoch)
			.u32(n_asks)
			.u32($large.len().to_u32_wrap())
			.u32(o.grid.w)
			.u32(o.grid.h)
			.f32($dt)
			.f32($gx)
			.f32($gy)
			.f32(o.cell)
			.f32(o.origin.x)
			.f32(o.origin.y)
			.f32(o.skin)
			.u32(pl.pose_mode)
			.u32(pl.pose_cap)
			.u32(pl.events_cap)
			.u32(pl.pose_at)
			.u32(pl.event_at)
			.u32(pl.answer_at)
			.u32(pl.pose_words)
		(st2, pen2) = st.step(compiled, $pen)
		pen3 =
			match st2.current(stream_result) {
				Ok(result) => {
					copy = |pn, stream, at, bytes|
						if bytes == 0 {
							pn
						} else {
							match st2.current(stream) {
								Ok(from) => pn.copy_buffer(from.buf, 0, result.buf, at.to_u64(), bytes)
								Err(_) => pn
							}
						}
					events = pl.events_cap.min(n).to_u64() * 4 * Layout.event_words
					p1 = copy(pen2, stream_pose_out, pl.pose_at, if (pl.pose_cap == 0) 0 else 4 * pl.pose_words.to_u64() * n.to_u64())
					p2 = copy(p1, stream_event_out, pl.event_at, events)
					p3 = copy(p2, stream_answers, pl.answer_at, 4 * Layout.answer_words * pl.asks_cap.to_u64())
					p3.read_buffer(result.buf, 0, pl.bytes, { tag: o.tag, stamp: step })
				}
				Err(_) => pen2
			}
		back2 = {
			store: st2,
			compiled,
			caps: able,
			plan: pl,
			world: { dt: $dt, gx: $gx, gy: $gy, epoch, grid_set: Bool.True },
			shapes: $shapes,
			large: $large,
			dslot: $dslot,
			drives: $drives.clear(),
			asks: $asks.clear(),
		}
		(back2, pen3)
	}

	## Hand each result of this world (its tag) that arrived in `arrivals` to `f`, in place:
	## `core.Frame.Arrivals` and `Cpu.Arrivals` have `fold` and `u32_at`.
	take : GpuBack(b, p), m, a, (a, Wire.Arrival, m -> a) -> (GpuBack(b, p), a)
		where [
			m.fold : m, a, (a, { tag : U32, stamp : U64, frame : U64, status : U32, at : U64, len : U32 } -> a) -> a,
			m.u32_at : m, U64 -> U32,
		]
	take = |back, arrivals, acc, f| {
		tag = back.plan.opts.tag
		got = arrivals.fold(acc, |s, r| if (r.tag == tag) f(s, { stamp: r.stamp, status: r.status, at: r.at, len: r.len }, arrivals) else s)
		(back, got)
	}
}

# The stream numbers of `spec`.
stream_shape : U32
stream_shape = 1

stream_look : U32
stream_look = 2

stream_drive : U32
stream_drive = 3

stream_contact : U32
stream_contact = 4

stream_keys : U32
stream_keys = 5

stream_counts : U32
stream_counts = 6

stream_starts : U32
stream_starts = 7

stream_sorted : U32
stream_sorted = 8

stream_large : U32
stream_large = 9

stream_event_slots : U32
stream_event_slots = 10

stream_pose_slots : U32
stream_pose_slots = 11

stream_flags : U32
stream_flags = 12

stream_positions : U32
stream_positions = 13

stream_asks : U32
stream_asks = 14

stream_answers : U32
stream_answers = 15

stream_pose_out : U32
stream_pose_out = 16

stream_event_out : U32
stream_event_out = 17

stream_result : U32
stream_result = 18

first_scratch : U32
first_scratch = 19

# The kernel numbers of `graph`: `Kernels.all`, then `Grid.kernels` (its scan at 5), then the
# event flag and scatter of `Compact` and the pose scatter.
k_integrate : U32
k_integrate = 0

k_keys : U32
k_keys = 1

k_solve : U32
k_solve = 2

k_finish : U32
k_finish = 3

k_contacts : U32
k_contacts = 4

k_flags : U32
k_flags = 5

k_answer : U32
k_answer = 6

k_head : U32
k_head = 7

k_grid : U32
k_grid = 8

k_scan : U32
k_scan = 13

k_event_flag : U32
k_event_flag = 18

k_event_scatter : U32
k_event_scatter = 19

k_pose_scatter : U32
k_pose_scatter = 20

pi : F32
pi = 3.14159265

dead : Kernels.Shape
dead = { kind: 0, form: 0, gen: 0, flags: 0, layer: 0, mask: 0, a: 0.0, b: 0.0, inv_mass: 0.0, c: 0.0, s: 0.0 }

make : Rg.Store(b), Rg.Compiled(p), GpuBack.Plan, U64 -> GpuBack(b, p)
make = |st, compiled, pl, readback_bytes| {
	n = pl.capacity.to_u64()
	{
		store: st,
		compiled,
		caps: {
			name: "rb-phys-gpu",
			version: 1,
			determinism: Device,
			dims3: Bool.False,
			shapes: [Sphere, Box],
			character: Bool.False,
			bullet: Bool.False,
			history: 0,
			min_latency: 1,
			capacity: pl.capacity,
			restore: Bool.False,
			readback_bytes,
		},
		plan: pl,
		world: { dt: pl.dt, gx: pl.gravity.x, gy: pl.gravity.y, epoch: 0, grid_set: Bool.False },
		shapes: List.repeat(0, n * Kernels.shape_words.to_u64()),
		large: List.with_capacity(16),
		dslot: List.repeat(0, n),
		drives: List.with_capacity(64),
		asks: List.with_capacity(Kernels.ask_words.to_u64() * pl.asks_cap.to_u64()),
	}
}

# The cosine and sine of the turn about z of a pose (its x and y parts are left out).
turn_of : Phys.Pose -> (F32, F32)
turn_of = |pose| {
	m = pose.qw * pose.qw + pose.qz * pose.qz
	if (m > 0.0) ((pose.qw * pose.qw - pose.qz * pose.qz) / m, 2.0 * pose.qw * pose.qz / m) else (1.0, 0.0)
}

shape_of : Phys.Spec, U32, F32 -> Kernels.Shape
shape_of = |spec, gen, cell| {
	kind = match spec.kind {
		Static => 1
		Kinematic => 2
		Dynamic => 3
		Character => 0
	}
	(form, a, b, mass, extent) = match spec.shape {
		Sphere(c) => (1, c.r, 0.0, 4.0 / 3.0 * pi * c.r * c.r * c.r, c.r)
		Box(x) => (2, x.hx, x.hy, 4.0 * x.hx * x.hy, (x.hx * x.hx + x.hy * x.hy).sqrt())
		_ => (0, 0.0, 0.0, 0.0, 0.0)
	}
	inv_mass = if (kind == 3 and mass > 0.0) 1.0 / mass else 0.0
	(c, s) = turn_of(spec.at)
	flags = U32.bitwise_or(if (spec.report) 1 else 0, if (2.0 * extent > cell) 2 else 0)
	{ kind: if (form == 0) 0 else kind, form, gen, flags, layer: spec.layer, mask: spec.mask, a, b, inv_mass, c, s }
}

# `list` with `v` at `i`; past the end it is left out. `list.set(i, v) ?? list` would keep a
# second reference to the list, so that every write copied the whole list.
poke : List(a), U64, a -> List(a)
poke = |list, i, v|
	if i < list.len() {
		list.set(i, v) ?? []
	} else {
		list
	}

set_shape : List(U32), U32, Kernels.Shape -> List(U32)
set_shape = |shapes, slot, s| {
	at = 11 * slot.to_u64()
	set = |l, k, w| poke(l, at + k, w)
	set(set(set(set(set(set(set(set(set(set(set(shapes, 0, s.kind), 1, s.form), 2, s.gen), 3, s.flags), 4, s.layer), 5, s.mask), 6, s.a.to_bits()), 7, s.b.to_bits()), 8, s.inv_mass.to_bits()), 9, s.c.to_bits()), 10, s.s.to_bits())
}

is_live : List(U32), U32, U32 -> Bool
is_live = |shapes, slot, gen| {
	at = 11 * slot.to_u64()
	(shapes.get(at) ?? 0) != 0 and (shapes.get(at + 2) ?? 0) == gen
}

put_shape : Rg.Store(b), e, List(U32), U32 -> e where [e.write_header : e, b, U64, U32 -> e, e.u32 : e, U32 -> e]
put_shape = |st, pen, shapes, slot| {
	at = 11 * slot.to_u64()
	var $pen = st.put(pen, stream_shape, slot)
	var $k = 0.U64
	while $k < 11 {
		$pen = $pen.u32(shapes.get(at + $k) ?? 0)
		$k = $k + 1
	}
	$pen
}

put_look : Rg.Store(b), e, U32, Phys.Pose -> e where [e.write_header : e, b, U64, U32 -> e, e.f32 : e, F32 -> e]
put_look = |st, pen, slot, pose| st.put(pen, stream_look, slot).f32(pose.z).f32(pose.qx).f32(pose.qy).f32(pose.qz).f32(pose.qw)

put_ask : List(U32), U32, Phys.Ask -> List(U32)
put_ask = |asks, id, ask| {
	(kind, dx, dy, w) = match ask.what {
		Ray(r) => (1, r.dx, r.dy, r.len)
		Overlap(o) => (2, 0.0, 0.0, o.r)
	}
	f = ask.from
	asks.append(id).append(kind).append(dx.to_bits()).append(dy.to_bits()).append(w.to_bits()).append(f.x.to_bits()).append(f.y.to_bits()).append(f.z.to_bits()).append(ask.mask).append(0)
}

# One drive into the drives of its slot in this step.
merge : List(U32), List(GpuBack.Drive), U32, Phys.Drive -> (List(U32), List(GpuBack.Drive))
merge = |dslot, drives, slot, drive| {
	index = dslot.get(slot.to_u64()) ?? 0
	zero = { slot, flags: 0, fx: 0.0, fy: 0.0, ix: 0.0, iy: 0.0, avx: 0.0, avy: 0.0, amax: 0.0, px: 0.0, py: 0.0 }
	d = if (index == 0) zero else drives.get((index - 1).to_u64()) ?? zero
	d2 = match drive {
		Push(f) => { ..d, flags: d.flags.bitwise_or(1), fx: d.fx + f.fx, fy: d.fy + f.fy }
		Kick(i) => { ..d, flags: d.flags.bitwise_or(2), ix: d.ix + i.ix, iy: d.iy + i.iy }
		Aim(a) => { ..d, flags: d.flags.bitwise_or(4), avx: a.vx, avy: a.vy, amax: a.max_force }
		Place(pose) => { ..d, flags: d.flags.bitwise_or(8), px: pose.x, py: pose.y }
		Move(_) => d
	}
	if index == 0 {
		(poke(dslot, slot.to_u64(), (drives.len() + 1).to_u32_wrap()), drives.append(d2))
	} else {
		(dslot, poke(drives, (index - 1).to_u64(), d2))
	}
}

# ------------------------------------------------------------ tests: the world through Sim

World : Sim(GpuBack(Cpu.Buf, U32))

Run : { sim : World, cpu : Cpu, arrivals : Cpu.Arrivals }

flat : U32 -> Phys.Config
flat = |capacity| { ..Phys.config(capacity), dims: D2, gravity: { x: 0.0, y: -10.0, z: 0.0 }, step_ns: 10000000, events_cap: 16, asks_cap: 4 }

opts : GpuBack.Options
opts = { ..GpuBack.options, cell: 2.0, grid: { w: 8, h: 8 }, iterations: 4, skin: 0.01 }

begin : Phys.Config, GpuBack.Options -> Run
begin = |c, o| {
	r = GpuBack.cpu(c, o) ?? crash "cpu"
	sim = Sim.start(c, r.back) ?? crash "start"
	{ sim, cpu: r.cpu, arrivals: Cpu.Arrivals.from_bytes([1, 0, 0, 0]) }
}

# One fixed step: turn, take, gate, gameplay `f`, seal, and the end of the frame.
tick : Run, (World -> World) -> Run
tick = |r, f| {
	(s1, _) = r.sim.turn(Vsync).take(r.arrivals).gate()
	(s2, cpu) = f(s1).seal(r.cpu)
	(cpu2, arrivals) = cpu.end_frame()
	{ sim: s2, cpu: cpu2, arrivals }
}

ticks : Run, U64 -> Run
ticks = |r, n| {
	var $r = r
	var $i = 0.U64
	while $i < n {
		$r = tick($r, |s| s)
		$i = $i + 1
	}
	$r
}

# Take the last result and gate the next step, as the next turn does.
view : Run -> World
view = |r| r.sim.turn(Vsync).take(r.arrivals).gate().0

add : Run, Phys.Spec -> (Run, Phys.Body)
add = |r, spec| {
	(s, got) = r.sim.add(spec)
	({ ..r, sim: s }, got ?? Phys.Body.make(999, 999))
}

xy : F32, F32 -> Phys.Pose
xy = |x, y| { ..Phys.identity, x, y }

ball : F32, F32, F32 -> Phys.Spec
ball = |x, y, r| { kind: Dynamic, shape: Sphere({ r: r }), material: 0, layer: 1, mask: 1, report: Bool.False, bullet: Bool.False, at: xy(x, y) }

slab : F32, F32, F32, F32 -> Phys.Spec
slab = |x, y, hx, hy| { kind: Static, shape: Box({ hx, hy, hz: 1.0 }), material: 0, layer: 1, mask: 1, report: Bool.False, bullet: Bool.False, at: xy(x, y) }

close : F32, F32, F32 -> Bool
close = |a, b, eps| (a - b).abs() <= eps

pose_of : World, Phys.Body -> Phys.Pose
pose_of = |s, body| s.pose(body) ?? xy(-999.0, -999.0)

events_of : World -> List(Phys.Event)
events_of = |s| s.fold_events([], |l, e| l.append(e))

expect GpuBack.plan({ ..flat(131072), out: { poses: NoPoses, velocities: Bool.False } }, opts).is_ok()
expect GpuBack.plan(flat(131073), opts).is_err()

# A ball falls with gravity: after 10 steps of 10 ms, v = -1 and y = 10 - 0.055.
expect {
	(r0, b) = add(begin(flat(4), opts), ball(5.0, 10.0, 0.5))
	s = view(ticks(r0, 10))
	p = pose_of(s, b)
	s.view_step() == 10 and close(p.x, 5.0, 0.0) and close(p.y, 9.945, 0.0001) and p.qw == 1.0 and s.hold_count() == 0
}

# Fixed(1) on the CPU executor: the result of step m is the view of step m + 1, with no hold.
expect {
	r = ticks(begin(flat(4), opts), 3)
	s = view(r)
	s.view_step() == 3 and s.hold_count() == 0 and s.late_count() == 0
}

# A ball rests on a large static floor box far from its cell, found by the list of large
# bodies, and touches it once: one Begin, no End.
expect {
	(r0, b) = add(begin({ ..flat(4), out: { poses: All, velocities: Bool.True } }, opts), { ..ball(14.0, 1.6, 0.5), report: Bool.True })
	(r1, floor) = add(r0, slab(8.0, 0.0, 20.0, 0.5))
	var $r = r1
	var $events = []
	var $i = 0
	while $i < 80 {
		$r = tick($r, |s| s)
		$events = $events.concat(events_of(view($r)))
		$i = $i + 1
	}
	s = view($r)
	p = pose_of(s, b)
	v = s.velocity(b) ?? { vx: 9.0, vy: 9.0, vz: 0.0, wx: 0.0, wy: 0.0, wz: 0.0 }
	close(p.y, 1.0, 0.02) and close(v.vy, 0.0, 0.2) and $events == [Begin({ a: b, b: floor })]
}

# Two overlapping balls with no gravity move apart along x by the same amount in one step.
expect {
	c = { ..flat(4), gravity: { x: 0.0, y: 0.0, z: 0.0 } }
	(r0, a) = add(begin(c, opts), ball(5.0, 5.0, 0.5))
	(r1, b) = add(r0, ball(5.6, 5.0, 0.5))
	s = view(ticks(r1, 1))
	pa = pose_of(s, a)
	pb = pose_of(s, b)
	close(pb.x - pa.x, 1.0, 0.01) and close(5.3 - pa.x, pb.x - 5.3, 0.0001) and close(pa.y, 5.0, 0.0)
}

# The grid wraps: bodies in one wrapped cell or in cells next to each other across the edge
# do not touch when they are far apart.
expect {
	c = { ..flat(4), gravity: { x: 0.0, y: 0.0, z: 0.0 } }
	(r0, a) = add(begin(c, opts), ball(0.5, 1.0, 0.5))
	(r1, b) = add(r0, ball(16.6, 1.0, 0.5))
	(r2, d) = add(r1, ball(15.8, 1.0, 0.5))
	s = view(ticks(r2, 3))
	pose_of(s, a).x == 0.5 and pose_of(s, b).x > 16.6 and pose_of(s, d).x < 15.8
}

# A box falls on a box and rests on it (box against box).
expect {
	(r0, _) = add(begin(flat(4), opts), slab(8.0, 0.0, 0.5, 0.5))
	(r1, b) = add(r0, { ..ball(8.2, 1.2, 0.5), shape: Box({ hx: 0.4, hy: 0.4, hz: 0.4 }) })
	p = pose_of(view(ticks(r1, 60)), b)
	close(p.y, 0.9, 0.02) and close(p.x, 8.2, 0.001)
}

# A box turned by 90 degrees has its half sizes swapped.
expect {
	half = 0.70710678
	turned = { ..slab(8.0, 0.0, 0.5, 2.0), at: { ..xy(8.0, 0.0), qz: half, qw: half } }
	(r0, _) = add(begin(flat(4), opts), turned)
	(r1, b) = add(r0, ball(8.0, 2.0, 0.5))
	p = pose_of(view(ticks(r1, 60)), b)
	close(p.y, 1.0, 0.02)
}

# Masks: a ball whose mask misses the layer of the floor falls through it.
expect {
	(r0, _) = add(begin(flat(4), opts), slab(8.0, 0.0, 20.0, 0.5))
	(r1, b) = add(r0, { ..ball(8.0, 1.2, 0.5), mask: 2 })
	pose_of(view(ticks(r1, 60)), b).y < 0.0
}

# A static or kinematic body does not move when a ball pushes it.
expect {
	c = { ..flat(4), gravity: { x: 0.0, y: 0.0, z: 0.0 } }
	(r0, k) = add(begin(c, opts), { ..ball(5.0, 5.0, 0.5), kind: Kinematic })
	(r1, _) = add(r0, ball(5.5, 5.0, 0.5))
	pose_of(view(ticks(r1, 4)), k).x == 5.0
}

# Drives: Kick changes the velocity by impulse * inverse mass; Push by force * inverse mass * dt;
# Aim of a kinematic body does nothing.
expect {
	c = { ..flat(4), gravity: { x: 0.0, y: 0.0, z: 0.0 }, out: { poses: All, velocities: Bool.True } }
	(r0, a) = add(begin(c, opts), ball(2.0, 2.0, 1.0))
	(r1, k) = add(r0, { ..ball(6.0, 2.0, 0.5), kind: Kinematic })
	(r2, q) = add(r1, ball(2.0, 6.0, 1.0))
	m = 4.0 / 3.0 * pi
	r3 = tick(r2, |s| s.drive(a, Kick({ ix: m, iy: 0.0, iz: 0.0 })).drive(k, Aim({ vx: 0.0, vy: 2.0, vz: 0.0, max_force: 0.0 })).drive(q, Push({ fx: 0.0, fy: 100.0 * m, fz: 0.0 })))
	s = view(r3)
	va = s.velocity(a) ?? { vx: 0.0, vy: 0.0, vz: 0.0, wx: 0.0, wy: 0.0, wz: 0.0 }
	vk = s.velocity(k) ?? { vx: 0.0, vy: 0.0, vz: 0.0, wx: 0.0, wy: 0.0, wz: 0.0 }
	vq = s.velocity(q) ?? { vx: 0.0, vy: 0.0, vz: 0.0, wx: 0.0, wy: 0.0, wz: 0.0 }
	close(va.vx, 1.0, 0.001) and vk.vy == 0.0 and pose_of(s, k).y == 2.0 and close(vq.vy, 1.0, 0.001)
}

# Drives of one step add up (Push, Kick); a drive lasts one step.
expect {
	c = { ..flat(4), gravity: { x: 0.0, y: 0.0, z: 0.0 }, out: { poses: All, velocities: Bool.True } }
	(r0, a) = add(begin(c, opts), ball(2.0, 2.0, 1.0))
	kick = Kick({ ix: 4.0 / 3.0 * pi, iy: 0.0, iz: 0.0 })
	r1 = tick(r0, |s| s.drive(a, kick).drive(a, kick))
	r2 = ticks(r1, 1)
	v = view(r2).velocity(a) ?? { vx: 0.0, vy: 0.0, vz: 0.0, wx: 0.0, wy: 0.0, wz: 0.0 }
	close(v.vx, 2.0, 0.001)
}

# A kinematic body has the velocity of its Place for that step only, and then stays there.
expect {
	c = { ..flat(4), gravity: { x: 0.0, y: 0.0, z: 0.0 }, out: { poses: All, velocities: Bool.True } }
	(r0, k) = add(begin(c, opts), { ..ball(5.0, 5.0, 0.5), kind: Kinematic })
	r1 = tick(r0, |s| s.drive(k, Place(xy(6.0, 7.0))))
	r2 = tick(r1, |s| s)
	speed = |r| view(r).velocity(k) ?? { vx: -1.0, vy: -1.0, vz: 0.0, wx: 0.0, wy: 0.0, wz: 0.0 }
	close(speed(r1).vx, 100.0, 0.001) and close(speed(r1).vy, 200.0, 0.001) and speed(r2).vx == 0.0 and speed(r2).vy == 0.0 and pose_of(view(r2), k) == pose_of(view(r1), k) and close(pose_of(view(r2), k).x, 6.0, 0.0001)
}

# Place stops a moving dynamic body; a Kick of the same step stays.
expect {
	c = { ..flat(4), gravity: { x: 0.0, y: 0.0, z: 0.0 }, out: { poses: All, velocities: Bool.True } }
	(r0, a) = add(begin(c, opts), ball(2.0, 2.0, 1.0))
	kick = Kick({ ix: 4.0 / 3.0 * pi, iy: 0.0, iz: 0.0 })
	r1 = tick(r0, |s| s.drive(a, kick))
	r2 = tick(r1, |s| s.drive(a, Place(xy(6.0, 2.0))))
	r3 = tick(r1, |s| s.drive(a, kick).drive(a, Place(xy(6.0, 2.0))))
	speed = |r| (view(r).velocity(a) ?? { vx: -1.0, vy: 0.0, vz: 0.0, wx: 0.0, wy: 0.0, wz: 0.0 }).vx
	speed(r2) == 0.0 and pose_of(view(r2), a).x == 6.0 and close(speed(r3), 1.0, 0.001)
}

# A box weighs as a box of depth 1, whatever its hz.
expect {
	c = { ..flat(4), gravity: { x: 0.0, y: 0.0, z: 0.0 }, out: { poses: All, velocities: Bool.True } }
	(r0, a) = add(begin(c, opts), { ..ball(2.0, 2.0, 0.5), shape: Box({ hx: 0.5, hy: 0.25, hz: 2.0 }) })
	r1 = tick(r0, |s| s.drive(a, Kick({ ix: 1.0, iy: 0.0, iz: 0.0 })))
	v = view(r1).velocity(a) ?? { vx: 0.0, vy: 0.0, vz: 0.0, wx: 0.0, wy: 0.0, wz: 0.0 }
	close(v.vx, 2.0, 0.001)
}

# Aim of a dynamic body is held to max_force.
expect {
	c = { ..flat(4), gravity: { x: 0.0, y: 0.0, z: 0.0 }, out: { poses: All, velocities: Bool.True } }
	(r0, a) = add(begin(c, opts), ball(2.0, 2.0, 1.0))
	r1 = tick(r0, |s| s.drive(a, Aim({ vx: 10.0, vy: 0.0, vz: 0.0, max_force: 100.0 * 4.0 / 3.0 * pi })))
	v = view(r1).velocity(a) ?? { vx: 0.0, vy: 0.0, vz: 0.0, wx: 0.0, wy: 0.0, wz: 0.0 }
	close(v.vx, 1.0, 0.001)
}

# Place moves a body and its turn; the view has the new pose.
expect {
	c = { ..flat(4), gravity: { x: 0.0, y: 0.0, z: 0.0 } }
	(r0, a) = add(begin(c, opts), ball(2.0, 2.0, 0.5))
	turned = { ..xy(7.0, 3.0), z: 4.0, qz: 1.0, qw: 0.0 }
	p = pose_of(view(tick(r0, |s| s.drive(a, Place(turned)))), a)
	p == turned
}

# A removed body leaves the poses; its slot holds a new body later.
expect {
	(r0, a) = add(begin(flat(4), opts), ball(2.0, 2.0, 0.5))
	(r1, b) = add(r0, ball(5.0, 2.0, 0.5))
	r2 = tick(r1, |s| s.remove(a))
	s = view(r2)
	s.pose(a).is_err() and s.pose(b).is_ok() and s.fold_bodies(0, |n, _, _| n + 1) == 1
}

# End when the partner stops to touch; Begin again when it comes back.
expect {
	c = { ..flat(4), gravity: { x: 0.0, y: 0.0, z: 0.0 } }
	(r0, a) = add(begin(c, opts), { ..ball(5.0, 5.0, 0.5), report: Bool.True })
	(r1, b) = add(r0, { ..ball(6.0, 5.0, 0.5), kind: Kinematic })
	r2 = tick(r1, |s| s)
	e1 = events_of(view(r2))
	r3 = tick(r2, |s| s.drive(b, Place(xy(8.0, 5.0))))
	e2 = events_of(view(r3))
	r4 = tick(r3, |s| s.drive(b, Place(xy(6.0, 5.0))))
	e3 = events_of(view(r4))
	e1 == [Begin({ a, b })] and e2 == [End({ a, b })] and e3 == [Begin({ a, b })]
}

# No events between two bodies of which none reports.
expect {
	(r0, _) = add(begin(flat(4), opts), slab(8.0, 0.0, 20.0, 0.5))
	(r1, _) = add(r0, ball(8.0, 1.0, 0.5))
	events_of(view(ticks(r1, 1))) == []
}

# A dead partner ends the contact of the lower slot.
expect {
	c = { ..flat(4), gravity: { x: 0.0, y: 0.0, z: 0.0 } }
	(r0, a) = add(begin(c, opts), { ..ball(5.0, 5.0, 0.5), kind: Kinematic, report: Bool.True })
	(r1, b) = add(r0, { ..ball(5.9, 5.0, 0.5), kind: Kinematic })
	r2 = ticks(r1, 1)
	r3 = tick(r2, |s| s.remove(b))
	events_of(view(r2)) == [Begin({ a, b })] and events_of(view(r3)) == [End({ a, b })]
}

# Asks: a ray hits the nearest body whose layer meets the mask; an overlap finds the box.
expect {
	c = { ..flat(4), gravity: { x: 0.0, y: 0.0, z: 0.0 } }
	(r0, near_box) = add(begin(c, opts), { ..slab(5.0, 5.0, 1.0, 1.0), layer: 2 })
	(r1, far_ball) = add(r0, { ..ball(9.0, 5.0, 0.5), kind: Static, layer: 3 })
	ray = { what: Ray({ dx: 2.0, dy: 0.0, dz: 0.0, len: 20.0 }), from: { ..xy(0.0, 5.0), z: 1.5 }, mask: 2, at: Now }
	(s1, i1) = r1.sim.ask(ray)
	(s2, i2) = s1.ask({ ..ray, mask: 1 })
	(s3, i3) = s2.ask({ ..ray, mask: 4 })
	(s4, i4) = s3.ask({ what: Overlap({ r: 0.5 }), from: xy(5.0, 6.2), mask: 0xFF, at: Now })
	s = view(tick({ ..r1, sim: s4 }, |x| x))
	ids = [i1, i2, i3, i4].map(|i| i ?? 99)
	got = ids.map(|i| s.answer(i))
	got
		== [
			Ready(Hit({ body: near_box, x: 4.0, y: 5.0, z: 1.5, nx: -1.0, ny: 0.0, nz: 0.0 })),
			Ready(Hit({ body: far_ball, x: 8.5, y: 5.0, z: 1.5, nx: -1.0, ny: 0.0, nz: 0.0 })),
			Ready(Miss),
			Ready(Hit({ body: near_box, x: 5.0, y: 6.0, z: 0.0, nx: 0.0, ny: 1.0, nz: 0.0 })),
		]
}

# A ray from inside a body does not hit it; a ray of no length hits nothing.
expect {
	c = { ..flat(4), gravity: { x: 0.0, y: 0.0, z: 0.0 } }
	(r0, _) = add(begin(c, opts), slab(5.0, 5.0, 1.0, 1.0))
	(s1, i1) = r0.sim.ask({ what: Ray({ dx: 1.0, dy: 0.0, dz: 0.0, len: 9.0 }), from: xy(5.0, 5.0), mask: 1, at: Now })
	(s2, i2) = s1.ask({ what: Ray({ dx: 0.0, dy: 0.0, dz: 1.0, len: 9.0 }), from: xy(0.0, 5.0), mask: 1, at: Now })
	s = view(tick({ ..r0, sim: s2 }, |x| x))
	s.answer(i1 ?? 99) == Ready(Miss) and s.answer(i2 ?? 99) == Ready(Miss)
}

# The result: one record of Phys.result_bytes, the header offsets of Layout.fixed.
expect {
	c = flat(4)
	(r0, _) = add(begin(c, opts), ball(1.0, 1.0, 0.5))
	r1 = ticks(r0, 2)
	l = Layout.fixed({ poses: 4, events: 16, answers: 4, velocities: Bool.False })
	got = r1.arrivals.fold([], |acc, a| acc.append((a.tag, a.stamp, a.status, a.len)))
	w = |k| r1.arrivals.u32_at(32 + 4 + 4 * k)
	got == [(opts.tag, 2, 200, Phys.result_bytes(c).to_u32_wrap())] and w(0) == Wire.result_magic and w(1) == 2 and w(6) == 1 and w(9).to_u64() == l.pose_at and w(10).to_u64() == l.event_at and w(11).to_u64() == l.answer_at and w(12) == 0
}

# Reporting: only bodies with `report` are in the poses; NoPoses: none.
expect {
	c = { ..flat(4), out: { poses: Reporting, velocities: Bool.False } }
	(r0, a) = add(begin(c, opts), ball(1.0, 4.0, 0.5))
	(r1, b) = add(r0, { ..ball(4.0, 4.0, 0.5), report: Bool.True })
	s = view(ticks(r1, 1))
	(r2, d) = add(begin({ ..c, out: { poses: NoPoses, velocities: Bool.False } }, opts), ball(1.0, 4.0, 0.5))
	none_seen = view(ticks(r2, 1))
	s.pose(a) == Err(NotInView) and s.pose(b).is_ok() and none_seen.pose(d) == Err(NotInView) and none_seen.view_step() == 1
}

# Events above events_cap: the first ones in slot order are kept.
expect {
	c = { ..flat(8), gravity: { x: 0.0, y: 0.0, z: 0.0 }, events_cap: 1 }
	(r0, a) = add(begin(c, opts), { ..ball(2.0, 2.0, 0.5), kind: Kinematic, report: Bool.True })
	(r1, b) = add(r0, { ..ball(2.9, 2.0, 0.5), kind: Kinematic })
	(r2, _) = add(r1, { ..ball(8.0, 8.0, 0.5), kind: Kinematic, report: Bool.True })
	(r3, _) = add(r2, { ..ball(8.9, 8.0, 0.5), kind: Kinematic })
	events_of(view(ticks(r3, 1))) == [Begin({ a, b })]
}

# A body larger than half a cell is in no cell: small bodies find it by the list of large ones,
# and it finds them by a test of every body.
expect {
	c = { ..flat(8), gravity: { x: 0.0, y: 0.0, z: 0.0 } }
	(r0, big) = add(begin(c, opts), { ..ball(7.0, 8.0, 3.0), report: Bool.True })
	(r1, small) = add(r0, { ..ball(10.4, 8.0, 0.5), kind: Kinematic })
	s = view(ticks(r1, 1))
	events_of(s) == [Begin({ a: big, b: small })] and pose_of(s, big).x < 7.0
}

# A load-time world and its steps give the same bytes in two runs.
expect {
	go = |_| {
		(r0, _) = add(begin(flat(4), opts), slab(8.0, 0.0, 20.0, 0.5))
		(r1, _) = add(r0, ball(8.0, 3.0, 0.5))
		(r2, _) = add(r1, ball(8.3, 4.2, 0.5))
		ticks(r2, 20).arrivals.bytes()
	}
	go(1) == go(2)
}

# Caps and admission: Fixed(1) is accepted; D3, hash_every, a small grid are refused.
expect {
	r = GpuBack.cpu(flat(4), opts) ?? crash "cpu"
	caps = r.back.caps()
	caps.min_latency == 1 and caps.determinism == Device and caps.capacity == 4 and !caps.restore and caps.history == 0 and Sim.start(flat(4), r.back).is_ok()
}

expect GpuBack.plan(Phys.config(4), opts) == Err(Refused(["dims: the GPU world is 2D only"]))
expect GpuBack.plan({ ..flat(4), hash_every: 2 }, opts) == Err(Refused(["hash_every: the GPU world gives no state hash"]))
expect GpuBack.plan(flat(4), { ..opts, grid: { w: 2, h: 8 } }) == Err(Refused(["grid: at least 3 by 3 cells"]))
expect GpuBack.plan(flat(4), { ..opts, cell: 0.0, iterations: 0 }) == Err(Refused(["cell: must be above 0", "iterations: must be 1 or more"]))
expect GpuBack.plan({ ..flat(4), capacity: 0 }, { ..opts, tag: 65536 }) == Err(Refused(["capacity: must be 1 or more", "tag: must be below 65536"]))

# A capsule is refused by `add`, with no record in the batch.
expect {
	r = begin(flat(4), opts)
	(_, got) = r.sim.add({ ..ball(1.0, 1.0, 0.5), shape: Capsule({ r: 0.5, half: 1.0 }) })
	got == Err(Unsupported("shape"))
}

# The graph of a big world fits the default limits of WebGPU.
expect {
	pl = GpuBack.plan({ ..flat(131072), out: { poses: NoPoses, velocities: Bool.False } }, { ..opts, grid: { w: 512, h: 512 } }) ?? crash "plan"
	Rg.check(GpuBack.spec(pl), GpuBack.graph(pl), Rg.default_limits).is_ok()
}

# The records of the other tags and lost answers: another tag is left out; status 9 is a loss.
expect {
	(r0, _) = add(begin(flat(4), opts), ball(1.0, 1.0, 0.5))
	r1 = ticks(r0, 1)
	bytes = r1.arrivals.bytes()
	other = Cpu.Arrivals.from_bytes(Words.set(bytes, 8, opts.tag + 1))
	lost = Cpu.Arrivals.from_bytes(Words.set(bytes, 28, 9))
	s_other = r1.sim.turn(Vsync).take(other)
	s_lost = r1.sim.turn(Vsync).take(lost)
	s_other.can_run() == Bool.False and s_lost.can_run() and s_lost.gate().1 == Lost({ step: 1, view: 0 })
}

# The kernels: one entry per twin, and every binding a slot of phys.wgsl.
expect Kernels.all.map(|k| k.gpu.entry) == ["integrate", "cell_keys", "solve", "finish", "contacts", "pose_flags", "answer", "result_head"]

# Contacts across the edge of the wrapped grid (a negative cell is cell w - 1).
expect {
	c = { ..flat(4), gravity: { x: 0.0, y: 0.0, z: 0.0 } }
	(r0, a) = add(begin(c, opts), ball(0.2, 3.0, 0.5))
	(r1, b) = add(r0, ball(-0.6, 3.0, 0.5))
	s = view(ticks(r1, 2))
	pose_of(s, a).x > 0.2 and pose_of(s, b).x < -0.6
}

# One Jacobi turn moves a body by the mean of its pushes: +0.2 and -0.05 give +0.075.
expect {
	c = { ..flat(4), gravity: { x: 0.0, y: 0.0, z: 0.0 } }
	(r0, _) = add(begin(c, { ..opts, iterations: 1 }), { ..ball(4.2, 3.0, 0.5), kind: Kinematic })
	(r1, b) = add(r0, ball(5.0, 3.0, 0.5))
	(r2, _) = add(r1, { ..ball(5.95, 3.0, 0.5), kind: Kinematic })
	close(pose_of(view(ticks(r2, 1)), b).x, 5.075, 0.0001)
}

# Two balls at one point go apart in opposite directions.
expect {
	c = { ..flat(4), gravity: { x: 0.0, y: 0.0, z: 0.0 } }
	(r0, a) = add(begin(c, opts), ball(5.0, 3.0, 0.5))
	(r1, b) = add(r0, ball(5.0, 3.0, 0.5))
	s = view(ticks(r1, 1))
	close(pose_of(s, b).x - pose_of(s, a).x, 1.0, 0.01)
}

# A drive in each of two steps: both act.
expect {
	c = { ..flat(4), gravity: { x: 0.0, y: 0.0, z: 0.0 }, out: { poses: All, velocities: Bool.True } }
	(r0, a) = add(begin(c, opts), ball(2.0, 2.0, 1.0))
	kick = Kick({ ix: 4.0 / 3.0 * pi, iy: 0.0, iz: 0.0 })
	r2 = tick(tick(r0, |s| s.drive(a, kick)), |s| s.drive(a, kick))
	v = view(r2).velocity(a) ?? { vx: 0.0, vy: 0.0, vz: 0.0, wx: 0.0, wy: 0.0, wz: 0.0 }
	close(v.vx, 2.0, 0.001)
}

# A removed floor no longer holds the ball.
expect {
	(r0, floor) = add(begin(flat(4), opts), slab(8.0, 0.0, 20.0, 0.5))
	(r1, b) = add(r0, ball(8.0, 1.0, 0.5))
	r2 = tick(ticks(r1, 10), |s| s.remove(floor))
	pose_of(view(ticks(r2, 60)), b).y < 0.0
}
