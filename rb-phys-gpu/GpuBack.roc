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
import Kernels3

## The GPU backend of `rb-phys`: a 2D world of circles (`Sphere`) and boxes, or a 3D world of
## spheres and boxes that turn, on the GPU, with the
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
## A `D3` world: spheres and boxes move and turn in 3D (rotation as a quaternion). The step:
## drives, cell keys on an x, y, z grid (27 cells near each body), the contacts of the step
## (sphere and sphere, sphere and box, box and box with up to 4 points; at most 8 points per
## body), then `substeps` substeps of one Jacobi turn each (XPBD: predict, solve, velocities).
## With `restitution` above 0 each substep ends with a velocity pass (`bounce`).
## The solve takes the points of each partner together (their depths, and the friction at their
## middle) and splits the mass of a body over its partners, so a stack does not sink, a face that
## lands stays down and static friction holds. Depth that is there at the start of a substep goes
## out at 3 m/s at most. Mass is the volume (a box 8 hx hy hz, a sphere 4/3 pi r^3) and the
## inertia that of a solid of density 1. A kinematic body moves only by a `Place` of one step: it
## gets the velocity to arrive there and moves at it in the substeps, and it ends the step at the
## place. `Aim` does not move it. Friction acts against its move, so a kinematic body carries
## what stands on it and pushes at its own speed. The options `restitution` and
## `linear_damping` and `angular_damping` are of the whole world (`Phys.Spec.material` is not
## read). No gyroscopic term. The grid wraps in z too.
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
	world : { dt : F32, gx : F32, gy : F32, gz : F32, epoch : U32, grid_set : Bool },
	shapes : List(U32),
	large : List(U32),
	dslot : List(U32),
	drives : List(GpuBack.Drive),
	asks : List(U32),
}.{

	## `cell`: the size of a grid cell. `grid`: the cells of the wrapped grid (at least 3 by 3).
	## `depth`: the cells of the grid on z in a `D3` world (at least 3). `origin`: the corner of
	## cell (0, 0); `origin_z` its z in a `D3` world. `iterations`: Jacobi turns per step of a `D2`
	## world. `substeps`: the substeps of a `D3` world, each with one Jacobi turn. `friction`: the
	## friction of every contact of a `D3` world. `restitution`: the share (0 to 1) of the speed
	## of an impact that a contact of a `D3` world gives back; above 0 each substep has one more
	## pass, and contacts slower than 2 |g| h do not bounce. `linear_damping` and
	## `angular_damping`: the share per second that the velocities of a dynamic body of a `D3`
	## world lose (0: none), as `v / (1 + damping h)` in each substep. `skin`: the gap below which
	## two bodies touch for events. `tag`: the tag of the readbacks (below 65536).
	Options : {
		cell : F32,
		grid : { w : U32, h : U32 },
		depth : U32,
		origin : { x : F32, y : F32 },
		origin_z : F32,
		iterations : U32,
		substeps : U32,
		friction : F32,
		restitution : F32,
		linear_damping : F32,
		angular_damping : F32,
		skin : F32,
		tag : U32,
	}

	## 1 m cells in a 64 by 64 grid (16 deep in 3D), 4 iterations in 2D, 8 substeps in 3D, friction
	## 0.5, no restitution, no damping, a skin of 1 cm.
	options : GpuBack.Options
	options = { cell: 1.0, grid: { w: 64, h: 64 }, depth: 16, origin: { x: 0.0, y: 0.0 }, origin_z: 0.0, iterations: 4, substeps: 8, friction: 0.5, restitution: 0.0, linear_damping: 0.0, angular_damping: 0.0, skin: 0.01, tag: 0x5048 }

	## The fixed numbers of one world.
	Plan : {
		dims3 : Bool,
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
		gravity : { x : F32, y : F32, z : F32 },
		dt : F32,
	}

	## The drives of one slot in one step, summed (push, kick) or last (aim, place).
	Drive : { slot : U32, flags : U32, fx : F32, fy : F32, fz : F32, ix : F32, iy : F32, iz : F32, avx : F32, avy : F32, avz : F32, amax : F32, place : Phys.Pose }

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
		dims3 = c.dims == D3
		deep = if (dims3) o.depth else 1
		reasons = [
			(c.capacity == 0, "capacity: must be 1 or more"),
			(c.capacity > GpuBack.max_capacity, "capacity: above the limit of the GPU world (max_capacity)"),
			(o.grid.w < 3 or o.grid.h < 3, "grid: at least 3 by 3 cells"),
			(dims3 and o.depth < 3, "depth: at least 3 cells"),
			(o.grid.w.to_u64() * o.grid.h.to_u64() * deep.to_u64() >= 0xFFFF_FFFF, "grid: too many cells"),
			(dims3 and o.substeps == 0, "substeps: must be 1 or more"),
			(dims3 and !(o.restitution >= 0.0 and o.restitution <= 1.0), "restitution: must be 0 to 1"),
			(dims3 and !(o.linear_damping >= 0.0 and o.angular_damping >= 0.0), "damping: must be 0 or more"),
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
		cells = o.grid.w * o.grid.h * deep
		ask_words = if (dims3) Kernels3.ask_words else Kernels.ask_words
		pose_cap = Phys.pose_capacity(c)
		l = Layout.fixed({ poses: pose_cap, events: c.events_cap.to_u64(), answers: c.asks_cap.to_u64(), velocities: c.out.velocities })
		pose_mode = match c.out.poses {
			All => 0
			Reporting => 1
			NoPoses => 2
		}
		Ok({
			dims3,
			capacity: c.capacity,
			opts: o,
			cells,
			pose_mode,
			pose_cap: pose_cap.to_u32_wrap(),
			pose_words: Layout.pose_words(c.out.velocities).to_u32_wrap(),
			events_cap: c.events_cap,
			asks_cap: c.asks_cap,
			ask_stride: Grid.stride(ask_words * c.asks_cap, c.capacity),
			pose_at: l.pose_at.to_u32_wrap(),
			event_at: l.event_at.to_u32_wrap(),
			answer_at: l.answer_at.to_u32_wrap(),
			bytes: l.bytes.to_u32_wrap(),
			grid_levels: Scan.levels(cells + 1),
			scan_levels: Scan.levels(c.capacity),
			gravity: c.gravity,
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
		(body, shape, look, drive) =
			if pl.dims3 {
				(Kernels3.body_words, Kernels3.shape_words, Kernels3.entry_words * Kernels3.manifold_points, Kernels3.drive_words)
			} else {
				(Kernels.body_words, Kernels.shape_words, Kernels.look_words, Kernels.drive_words)
			}
		streams = [
			{ stride: 4 * body, doubled: Bool.True },
			s(4 * shape),
			s(4 * look),
			s(4 * drive),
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
		# The kernel numbers: those of the kernel list, then `Grid.kernels` (its scan at 5), then
		# the event flag and scatter of `Compact` and the pose scatter.
		own = if (pl.dims3) Kernels3.all else Kernels.all
		k_grid = own.len().to_u32_wrap()
		k_scan = k_grid + 5
		k_event_flag = k_grid + 10
		k_event_scatter = k_event_flag + 1
		k_pose_scatter = k_event_flag + 2
		(k_flags, k_answer, k_head) = if (pl.dims3) (8, 9, 10) else (5, 6, 7)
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
		grid = Grid.passes({ kernel: k_grid, params: 1, cells: pl.cells, keys: Fixed(stream_keys), counts: Fixed(stream_counts), starts: Fixed(stream_starts), sorted: Fixed(stream_sorted), scratch: grid_scratch })
		moves = [Params(0), Cur(stream_body), Next(stream_body), Fixed(stream_shape)]
		step =
			if pl.dims3 {
				solve = slots(4, moves.append(Fixed(stream_look)))
				# With restitution, `bounce` gives the velocities, so each substep starts with
				# `predict`; without it, `advance` gives them.
				bounces = pl.opts.restitution > 0.0
				after = if (bounces) [solve, slots(11, moves.append(Fixed(stream_look)))] else [solve]
				later = if (bounces) 3 else 5
				var $subs = [slots(3, moves)].concat(after)
				var $k = 1.U32
				while $k < pl.opts.substeps {
					$subs = $subs.append(slots(later, moves)).concat(after)
					$k = $k + 1
				}
				[
					slots(0, moves.append(Fixed(stream_drive))),
					slots(1, [Params(0), Cur(stream_body), Fixed(stream_shape), Fixed(stream_keys)]),
				]
					.concat(grid)
					.append(slots(2, [Params(0), Cur(stream_body), Fixed(stream_shape)].concat(near).append(Fixed(stream_look))))
					.concat($subs)
					.append(slots(6, moves.concat([Fixed(stream_drive), Fixed(stream_pose_slots)])))
					.append(slots(7, [Params(0), Cur(stream_body), Fixed(stream_shape)].concat(near).concat([Fixed(stream_contact), Fixed(stream_event_slots)])))
			} else {
				[
					slots(k_integrate, moves.append(Fixed(stream_drive))),
					slots(k_keys, [Params(0), Cur(stream_body), Fixed(stream_shape), Fixed(stream_keys)]),
				]
					.concat(grid)
					.append(pass(k_solve, moves.concat(near), Slots, pl.opts.iterations))
					.append(slots(k_finish, moves.concat([Fixed(stream_look), Fixed(stream_pose_slots)])))
					.append(slots(k_contacts, [Params(0), Cur(stream_body), Fixed(stream_shape)].concat(near).concat([Fixed(stream_contact), Fixed(stream_event_slots)])))
			}
		passes =
			step
				.concat(poses)
				.concat(events)
				.concat(answers)
				.append(pass(k_head, [Params(0), Count(0), Count(1), Fixed(stream_result)], Count(1), 1))
		event_kernels = Compact.kernels(6).take_first(2)
		pose_kernels = Compact.kernels(pl.pose_words).sublist({ start: 1, len: 1 })
		{ kernels: own.concat(Grid.kernels).concat(event_kernels).concat(pose_kernels), passes }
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
		var $gz = world.gz
		sw = shape_stride(pl)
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
							$gz = s.gravity.z
						}
						Spawn(r) =>
							if r.slot < n {
								at = r.spec.at
								(words, big) =
									if pl.dims3 {
										rec = shape3_of(r.spec, r.gen, pl.opts.cell)
										(Kernels3.shape_list(rec), rec.flags.bitwise_and(2) != 0)
									} else {
										rec = shape_of(r.spec, r.gen, pl.opts.cell)
										(Kernels.shape_words_of(rec), rec.flags.bitwise_and(2) != 0)
									}
								$shapes = set_shape($shapes, r.slot, words)
								$pen =
									if pl.dims3 {
										q = unit_turn(at)
										st.put($pen, stream_body, r.slot).f32(at.x).f32(at.y).f32(at.z).f32(q.qx).f32(q.qy).f32(q.qz).f32(q.qw).f32(0.0).f32(0.0).f32(0.0).f32(0.0).f32(0.0).f32(0.0).f32(0.0).f32(0.0).f32(0.0).f32(0.0).f32(0.0).f32(0.0)
									} else {
										p1 = st.put($pen, stream_body, r.slot).f32(at.x).f32(at.y).f32(0.0).f32(0.0).f32(at.x).f32(at.y)
										put_look(st, p1, r.slot, at)
									}
								$pen = put_shape(st, $pen, $shapes, r.slot, sw)
								$pen = st.put($pen, stream_contact, r.slot).u32(0).u32(0)
								was = $large.contains(r.slot)
								if was != big {
									$large = if (big) $large.append(r.slot) else $large.keep_if(|x| x != r.slot)
									$large_changed = Bool.True
								}
							}
						Remove(r) =>
							if is_live($shapes, r.slot, r.gen, sw) {
								$shapes = set_shape($shapes, r.slot, List.repeat(0, sw.to_u64()))
								$pen = put_shape(st, $pen, $shapes, r.slot, sw)
								$pen = st.put($pen, stream_contact, r.slot).u32(0).u32(0)
								if $large.contains(r.slot) {
									$large = $large.keep_if(|x| x != r.slot)
									$large_changed = Bool.True
								}
							}
						Drive(r) =>
							if is_live($shapes, r.slot, r.gen, sw) {
								(ds, dl) = merge($dslot, $drives, r.slot, r.drive)
								$dslot = ds
								$drives = dl
								match r.drive {
									Place(pose) =>
										if !pl.dims3 {
											$pen = put_look(st, $pen, r.slot, pose)
											(c, s) = turn_of(pose)
											at = 11 * r.slot.to_u64()
											$shapes = poke($shapes, at + 9, c.to_bits())
											$shapes = poke($shapes, at + 10, s.to_bits())
											$pen = put_shape(st, $pen, $shapes, r.slot, sw)
										}
									_ => {}
								}
							}
						Ask(r) =>
							if ($asks.len() // 10).to_u32_wrap() < pl.asks_cap {
								$asks = put_ask($asks, r.id, r.ask, pl.dims3)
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
			$pen =
				if pl.dims3 {
					q = unit_turn(d.place)
					st.put($pen, stream_drive, d.slot).u32(d.flags).f32(d.fx).f32(d.fy).f32(d.fz).f32(d.ix).f32(d.iy).f32(d.iz).f32(d.avx).f32(d.avy).f32(d.avz).f32(d.amax).f32(d.place.x).f32(d.place.y).f32(d.place.z).f32(q.qx).f32(q.qy).f32(q.qz).f32(q.qw)
				} else {
					st.put($pen, stream_drive, d.slot).u32(d.flags).f32(d.fx).f32(d.fy).f32(d.ix).f32(d.iy).f32(d.avx).f32(d.avy).f32(d.amax).f32(d.place.x).f32(d.place.y)
				}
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
		$pen =
			if pl.dims3 {
				p3 = {
					n,
					step_lo: step.to_u32_wrap(),
					step_hi: step.shr_zf_wrap(32).to_u32_wrap(),
					epoch,
					asks: n_asks,
					large: $large.len().to_u32_wrap(),
					gw: o.grid.w,
					gh: o.grid.h,
					gd: o.depth,
					substeps: o.substeps,
					dt: $dt,
					h: $dt / o.substeps.to_f32(),
					gx: $gx,
					gy: $gy,
					gz: $gz,
					cell: o.cell,
					ox: o.origin.x,
					oy: o.origin.y,
					oz: o.origin_z,
					skin: o.skin,
					friction: o.friction,
					relax: relax,
					push: push_speed,
					pose_mode: pl.pose_mode,
					pose_cap: pl.pose_cap,
					events_cap: pl.events_cap,
					pose_at: pl.pose_at,
					event_at: pl.event_at,
					answer_at: pl.answer_at,
					pose_words: pl.pose_words,
					restitution: o.restitution,
					lin_keep: 1.0 / (1.0 + o.linear_damping * ($dt / o.substeps.to_f32())),
					ang_keep: 1.0 / (1.0 + o.angular_damping * ($dt / o.substeps.to_f32())),
				}
				var $p = st.params($pen, 0, 4 * Kernels3.params_words)
				for w in Kernels3.params_list(p3) {
					$p = $p.u32(w)
				}
				$p
			} else {
				st.params($pen, 0, 4 * Kernels.params_words)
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
			}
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
			world: { dt: $dt, gx: $gx, gy: $gy, gz: $gz, epoch, grid_set: Bool.True },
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

# The numbers of the kernels of a 2D step in `Kernels.all`.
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

pi : F32
pi = 3.14159265

# The step of the solve of a D3 world is applied in full (mass splitting needs no mean).
relax : F32
relax = 1.0

# The most speed at which depth from before a substep goes out (m/s).
push_speed : F32
push_speed = 3.0

# The rotation of a pose made a unit quaternion (identity when it is 0).
unit_turn : Phys.Pose -> { qx : F32, qy : F32, qz : F32, qw : F32 }
unit_turn = |p| {
	m = (p.qx * p.qx + p.qy * p.qy + p.qz * p.qz + p.qw * p.qw).sqrt()
	if (m > 0.0) { qx: p.qx / m, qy: p.qy / m, qz: p.qz / m, qw: p.qw / m } else { qx: 0.0, qy: 0.0, qz: 0.0, qw: 1.0 }
}

# The shape record of a body of a D3 world: mass and inertia of the 3D shape at density 1.
shape3_of : Phys.Spec, U32, F32 -> Kernels3.Shape
shape3_of = |spec, gen, cell| {
	kind = match spec.kind {
		Static => 1
		Kinematic => 2
		Dynamic => 3
		Character => 0
	}
	(form, h, mass, extent) = match spec.shape {
		Sphere(c) => (1, { x: c.r, y: 0.0, z: 0.0 }, 4.0 / 3.0 * pi * c.r * c.r * c.r, c.r)
		Box(x) => (2, { x: x.hx, y: x.hy, z: x.hz }, 8.0 * x.hx * x.hy * x.hz, (x.hx * x.hx + x.hy * x.hy + x.hz * x.hz).sqrt())
		_ => (0, { x: 0.0, y: 0.0, z: 0.0 }, 0.0, 0.0)
	}
	moving = kind == 3 and mass > 0.0
	inv_mass = if (moving) 1.0 / mass else 0.0
	inertia =
		if form == 1 {
			i = 0.4 * mass * h.x * h.x
			{ x: i, y: i, z: i }
		} else {
			{ x: mass / 3.0 * (h.y * h.y + h.z * h.z), y: mass / 3.0 * (h.x * h.x + h.z * h.z), z: mass / 3.0 * (h.x * h.x + h.y * h.y) }
		}
	inv = |v| if (moving and v > 0.0) 1.0 / v else 0.0
	flags = U32.bitwise_or(if (spec.report) 1 else 0, if (2.0 * extent > cell) 2 else 0)
	{ kind: if (form == 0) 0 else kind, form, gen, flags, layer: spec.layer, mask: spec.mask, h, inv_mass, inv_i: { x: inv(inertia.x), y: inv(inertia.y), z: inv(inertia.z) } }
}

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
			dims3: pl.dims3,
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
		world: { dt: pl.dt, gx: pl.gravity.x, gy: pl.gravity.y, gz: pl.gravity.z, epoch: 0, grid_set: Bool.False },
		shapes: List.repeat(0, n * shape_stride(pl).to_u64()),
		large: List.with_capacity(16),
		dslot: List.repeat(0, n),
		drives: List.with_capacity(64),
		asks: List.with_capacity(10 * pl.asks_cap.to_u64()),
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

# The words of one shape record of the plan.
shape_stride : GpuBack.Plan -> U32
shape_stride = |pl| if (pl.dims3) Kernels3.shape_words else Kernels.shape_words

set_shape : List(U32), U32, List(U32) -> List(U32)
set_shape = |shapes, slot, words| {
	at = words.len() * slot.to_u64()
	var $out = shapes
	var $k = 0.U64
	for w in words {
		$out = poke($out, at + $k, w)
		$k = $k + 1
	}
	$out
}

is_live : List(U32), U32, U32, U32 -> Bool
is_live = |shapes, slot, gen, sw| {
	at = sw.to_u64() * slot.to_u64()
	(shapes.get(at) ?? 0) != 0 and (shapes.get(at + 2) ?? 0) == gen
}

put_shape : Rg.Store(b), e, List(U32), U32, U32 -> e where [e.write_header : e, b, U64, U32 -> e, e.u32 : e, U32 -> e]
put_shape = |st, pen, shapes, slot, sw| {
	at = sw.to_u64() * slot.to_u64()
	var $pen = st.put(pen, stream_shape, slot)
	var $k = 0.U64
	while $k < sw.to_u64() {
		$pen = $pen.u32(shapes.get(at + $k) ?? 0)
		$k = $k + 1
	}
	$pen
}

put_look : Rg.Store(b), e, U32, Phys.Pose -> e where [e.write_header : e, b, U64, U32 -> e, e.f32 : e, F32 -> e]
put_look = |st, pen, slot, pose| st.put(pen, stream_look, slot).f32(pose.z).f32(pose.qx).f32(pose.qy).f32(pose.qz).f32(pose.qw)

put_ask : List(U32), U32, Phys.Ask, Bool -> List(U32)
put_ask = |asks, id, ask, dims3| {
	(kind, dx, dy, dz, w) = match ask.what {
		Ray(r) => (1, r.dx, r.dy, r.dz, r.len)
		Overlap(o) => (2, 0.0, 0.0, 0.0, o.r)
	}
	f = ask.from
	if dims3 {
		asks.append(id).append(kind).append(dx.to_bits()).append(dy.to_bits()).append(dz.to_bits()).append(w.to_bits()).append(f.x.to_bits()).append(f.y.to_bits()).append(f.z.to_bits()).append(ask.mask)
	} else {
		asks.append(id).append(kind).append(dx.to_bits()).append(dy.to_bits()).append(w.to_bits()).append(f.x.to_bits()).append(f.y.to_bits()).append(f.z.to_bits()).append(ask.mask).append(0)
	}
}

# One drive into the drives of its slot in this step.
merge : List(U32), List(GpuBack.Drive), U32, Phys.Drive -> (List(U32), List(GpuBack.Drive))
merge = |dslot, drives, slot, drive| {
	index = dslot.get(slot.to_u64()) ?? 0
	zero = { slot, flags: 0, fx: 0.0, fy: 0.0, fz: 0.0, ix: 0.0, iy: 0.0, iz: 0.0, avx: 0.0, avy: 0.0, avz: 0.0, amax: 0.0, place: Phys.identity }
	d = if (index == 0) zero else drives.get((index - 1).to_u64()) ?? zero
	d2 = match drive {
		Push(f) => { ..d, flags: d.flags.bitwise_or(1), fx: d.fx + f.fx, fy: d.fy + f.fy, fz: d.fz + f.fz }
		Kick(i) => { ..d, flags: d.flags.bitwise_or(2), ix: d.ix + i.ix, iy: d.iy + i.iy, iz: d.iz + i.iz }
		Aim(a) => { ..d, flags: d.flags.bitwise_or(4), avx: a.vx, avy: a.vy, avz: a.vz, amax: a.max_force }
		Place(pose) => { ..d, flags: d.flags.bitwise_or(8), place: pose }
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

expect GpuBack.plan(Phys.config(4), opts).is_ok() and GpuBack.plan(Phys.config(4), { ..opts, depth: 2, substeps: 0 }) == Err(Refused(["depth: at least 3 cells", "substeps: must be 1 or more"]))
expect GpuBack.plan(flat(4), { ..opts, depth: 2, substeps: 0 }).is_ok()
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

# ------------------------------------------------------------ tests: a 3D world

solid : U32 -> Phys.Config
solid = |capacity| { ..Phys.config(capacity), gravity: { x: 0.0, y: -10.0, z: 0.0 }, step_ns: 10000000, events_cap: 16, asks_cap: 4 }

opts3 : GpuBack.Options
opts3 = { ..opts, depth: 8 }

no_gravity : Phys.Config
no_gravity = { ..solid(4), gravity: { x: 0.0, y: 0.0, z: 0.0 }, out: { poses: All, velocities: Bool.True } }

at3 : F32, F32, F32 -> Phys.Pose
at3 = |x, y, z| { ..Phys.identity, x, y, z }

ball3 : F32, F32, F32, F32 -> Phys.Spec
ball3 = |x, y, z, r| { ..ball(0.0, 0.0, r), at: at3(x, y, z) }

block : Phys.Kind, Phys.Pose, F32, F32, F32 -> Phys.Spec
block = |kind, at, hx, hy, hz| { ..ball(0.0, 0.0, 1.0), kind, shape: Box({ hx, hy, hz }), at }

floor3 : Phys.Spec
floor3 = block(Static, at3(0.0, -0.5, 0.0), 6.0, 0.5, 6.0)

still : Phys.Velocity
still = { vx: 9.0, vy: 9.0, vz: 9.0, wx: 9.0, wy: 9.0, wz: 9.0 }

# The world y of the local axis k of a pose (1: upright on that axis).
up_of : Phys.Pose, U32 -> F32
up_of = |p, k| {
	q = { x: p.qx, y: p.qy, z: p.qz, w: p.qw }
	e = if (k == 0) { x: 1.0, y: 0.0, z: 0.0 } else if (k == 1) { x: 0.0, y: 1.0, z: 0.0 } else { x: 0.0, y: 0.0, z: 1.0 }
	Kernels3.rot(q, e).y.abs()
}

# A sphere falls with gravity in 8 substeps a step: after 10 steps of 10 ms, v = -1 and
# y = 10 - 10 h^2 80 81 / 2 (h = 1.25 ms).
expect {
	(r0, b) = add(begin({ ..solid(4), out: { poses: All, velocities: Bool.True } }, opts3), ball3(1.0, 10.0, 2.0, 0.5))
	s = view(ticks(r0, 10))
	p = pose_of(s, b)
	v = s.velocity(b) ?? still
	close(p.x, 1.0, 0.0) and close(p.z, 2.0, 0.0) and close(p.y, 10.0 - 0.050625, 0.0002) and close(v.vy, -1.0, 0.001) and p.qw == 1.0
}

# A sphere rests on a large static floor box (the large list), and a cube rests flat on it.
expect {
	(r0, b) = add(begin({ ..solid(4), out: { poses: All, velocities: Bool.True } }, opts3), ball3(1.0, 1.0, 0.0, 0.5))
	(r1, c) = add(r0, block(Dynamic, at3(-2.0, 0.8, 1.0), 0.5, 0.5, 0.5))
	(r2, _) = add(r1, floor3)
	s = view(ticks(r2, 80))
	pb = pose_of(s, b)
	pc = pose_of(s, c)
	vc = s.velocity(c) ?? still
	close(pb.y, 0.5, 0.01) and close(pc.y, 0.5, 0.01) and close(pc.x, -2.0, 0.001) and close(vc.vy, 0.0, 0.05) and up_of(pc, 1) > 0.9999
}

# A cube that falls on its corner turns, tips over its edge and comes to rest on a face.
expect {
	q = { ..at3(0.0, 1.5, 0.0), qx: 0.2, qy: 0.1, qz: 0.35, qw: 0.909 }
	(r0, c) = add(begin({ ..solid(4), out: { poses: All, velocities: Bool.True } }, opts3), block(Dynamic, q, 0.5, 0.5, 0.5))
	(r1, _) = add(r0, floor3)
	s = view(ticks(r1, 300))
	p = pose_of(s, c)
	v = s.velocity(c) ?? still
	level = up_of(p, 0).max(up_of(p, 1)).max(up_of(p, 2))
	level > 0.9999 and close(p.y, 0.5, 0.01) and (v.wx * v.wx + v.wy * v.wy + v.wz * v.wz) < 0.0001 and (v.vx * v.vx + v.vz * v.vz) < 0.00001
}

# A stack of 3 cubes stands.
expect {
	(r0, _) = add(begin(solid(4), opts3), floor3)
	(r1, _) = add(r0, block(Dynamic, at3(0.0, 0.5, 0.0), 0.5, 0.5, 0.5))
	(r2, _) = add(r1, block(Dynamic, at3(0.05, 1.5, 0.0), 0.5, 0.5, 0.5))
	(r3, top) = add(r2, block(Dynamic, at3(0.1, 2.5, 0.0), 0.5, 0.5, 0.5))
	p = pose_of(view(ticks(r3, 120)), top)
	close(p.y, 2.5, 0.05) and close(p.x, 0.1, 0.05) and up_of(p, 1) > 0.999
}

# A sphere kicked along x on the floor rolls: friction turns it about -z.
expect {
	(r0, b) = add(begin({ ..solid(4), out: { poses: All, velocities: Bool.True } }, opts3), ball3(-3.0, 0.5, 0.0, 0.5))
	(r1, _) = add(r0, floor3)
	m = 4.0 / 3.0 * pi * 0.125
	r2 = tick(ticks(r1, 2), |s| s.drive(b, Kick({ ix: 2.0 * m, iy: 0.0, iz: 0.0 })))
	v = view(ticks(r2, 30)).velocity(b) ?? still
	v.vx > 0.5 and v.wz < -1.0 and close(v.wz * 0.5, -v.vx, 0.15)
}

# Two spheres that overlap at the start, with no gravity, move apart along z by the same
# amount, at most at the push-out speed (3 m/s each), and stop touching.
expect {
	(r0, a) = add(begin(no_gravity, opts3), ball3(1.0, 1.0, 5.0, 0.5))
	(r1, b) = add(r0, ball3(1.0, 1.0, 5.6, 0.5))
	one = view(ticks(r1, 1))
	s = view(ticks(r1, 20))
	pa = pose_of(s, a)
	pb = pose_of(s, b)
	first = pose_of(one, b).z - pose_of(one, a).z
	first > 0.6 and first <= 0.6 + 2.0 * 3.0 * 0.01 + 0.0001 and pb.z - pa.z > 0.99 and close(5.3 - pa.z, pb.z - 5.3, 0.0001) and close(pa.x, 1.0, 0.0)
}

# Bodies in one wrapped cell but far apart on z do not touch.
expect {
	(r0, a) = add(begin(no_gravity, opts3), ball3(1.0, 1.0, 0.5, 0.5))
	(r1, b) = add(r0, ball3(1.0, 1.0, 16.6, 0.5))
	s = view(ticks(r1, 2))
	pose_of(s, a).z == 0.5 and pose_of(s, b).z == 16.6
}

# Kinematic rules: Place moves the body with the velocity of the move in that step only; Aim
# does nothing; a turn by Place gives the angular velocity of the turn.
expect {
	(r0, k) = add(begin(no_gravity, opts3), block(Kinematic, at3(1.0, 1.0, 1.0), 0.5, 0.5, 0.5))
	turned = { ..at3(2.0, 1.0, 1.0), qz: 0.0099998, qw: 0.99995 }
	r1 = tick(r0, |s| s.drive(k, Place(turned)))
	r2 = tick(r1, |s| s.drive(k, Aim({ vx: 0.0, vy: 2.0, vz: 0.0, max_force: 0.0 })))
	v1 = view(r1).velocity(k) ?? still
	v2 = view(r2).velocity(k) ?? still
	close(v1.vx, 100.0, 0.001) and close(v1.wz, 2.0, 0.01) and v2 == { vx: 0.0, vy: 0.0, vz: 0.0, wx: 0.0, wy: 0.0, wz: 0.0 } and pose_of(view(r2), k).x == 2.0
}

# Place stops a moving and turning dynamic body; a Kick of the same step stays.
expect {
	(r0, a) = add(begin(no_gravity, opts3), block(Dynamic, at3(1.0, 1.0, 1.0), 0.5, 0.25, 1.0))
	mass = 8.0 * 0.5 * 0.25 * 1.0
	r1 = tick(r0, |s| s.drive(a, Kick({ ix: mass, iy: 0.0, iz: 0.0 })))
	r2 = tick(r1, |s| s.drive(a, Place(at3(3.0, 1.0, 1.0))))
	r3 = tick(r1, |s| s.drive(a, Kick({ ix: 0.0, iy: 0.0, iz: mass })).drive(a, Place(at3(3.0, 1.0, 1.0))))
	v1 = view(r1).velocity(a) ?? still
	v2 = view(r2).velocity(a) ?? still
	v3 = view(r3).velocity(a) ?? still
	close(v1.vx, 1.0, 0.0001) and v2.vx == 0.0 and pose_of(view(r2), a).x == 3.0 and close(v3.vz, 1.0, 0.0001) and v3.vx == 0.0
}

# Asks in 3D: a ray hits a box turned by 30 degrees about y on its -x face; an overlap finds a
# sphere; a ray that passes above the box misses.
expect {
	(r0, bx) = add(begin(no_gravity, opts3), block(Static, { ..at3(5.0, 1.0, 0.0), qy: 0.25881905, qw: 0.96592583 }, 1.0, 1.0, 1.0))
	(r1, bl) = add(r0, { ..ball3(0.0, 1.0, 5.0, 0.5), kind: Static })
	ray = { what: Ray({ dx: 1.0, dy: 0.0, dz: 0.0, len: 20.0 }), from: at3(0.0, 1.0, 0.0), mask: 1, at: Now }
	(s1, i1) = r1.sim.ask(ray)
	(s2, i2) = s1.ask({ what: Overlap({ r: 0.5 }), from: at3(0.0, 1.0, 4.0), mask: 1, at: Now })
	(s3, i3) = s2.ask({ ..ray, from: at3(0.0, 2.5, 0.0) })
	(s4, i4) = s3.ask({ ..ray, what: Ray({ dx: 0.0, dy: 0.0, dz: 1.0, len: 20.0 }), from: at3(5.0, 1.0, -5.0) })
	s = view(tick({ ..r1, sim: s4 }, |x| x))
	match (s.answer(i1 ?? 99), s.answer(i2 ?? 99), s.answer(i3 ?? 99), s.answer(i4 ?? 99)) {
		(Ready(Hit(h1)), Ready(Hit(h2)), Ready(Miss), Ready(Hit(h4))) =>
			h4.body == bx and h4.z < -1.0 and h4.z > -1.5 and close(pose_of(s, bx).qy, 0.25881905, 0.000001) and
				h1.body == bx and close(h1.x, 3.8452995, 0.0001) and close(h1.nx, -0.8660254, 0.0001) and close(h1.nz, 0.5, 0.0001) and h2.body == bl and close(h2.z, 4.5, 0.0001) and close(h2.nz, -1.0, 0.0001)
		_ => Bool.False
	}
}

# Events in 3D: Begin when a reporting body touches (here a gap below the skin), End when the
# partner leaves.
expect {
	(r0, a) = add(begin(no_gravity, opts3), { ..block(Kinematic, at3(1.0, 1.0, 1.0), 0.5, 0.5, 0.5), report: Bool.True })
	(r1, b) = add(r0, { ..ball3(1.0, 1.0, 2.005, 0.5), kind: Kinematic })
	r2 = tick(r1, |s| s)
	r3 = tick(r2, |s| s.drive(b, Place(at3(1.0, 1.0, 3.0))))
	events_of(view(r2)) == [Begin({ a, b })] and events_of(view(r3)) == [End({ a, b })]
}

# A box weighs as its volume.
expect {
	(r0, a) = add(begin(no_gravity, opts3), block(Dynamic, at3(1.0, 1.0, 1.0), 0.5, 0.25, 2.0))
	v = view(tick(r0, |s| s.drive(a, Kick({ ix: 0.0, iy: 1.0, iz: 0.0 })))).velocity(a) ?? still
	close(v.vy, 0.5, 0.0001)
}

# Caps: a D3 plan declares dims3; a D2 plan does not.
expect {
	r3 = GpuBack.cpu(solid(4), opts3) ?? crash "cpu"
	r2 = GpuBack.cpu(flat(4), opts) ?? crash "cpu"
	r3.back.caps().dims3 and !r2.back.caps().dims3 and Sim.start(solid(4), r3.back).is_ok() and Sim.start(solid(4), r2.back).is_err()
}

# The graph of a big 3D world fits the default limits of WebGPU.
expect {
	pl = GpuBack.plan({ ..solid(50000), out: { poses: NoPoses, velocities: Bool.False } }, { ..opts3, grid: { w: 64, h: 64 }, depth: 64 }) ?? crash "plan"
	Rg.check(GpuBack.spec(pl), GpuBack.graph(pl), Rg.default_limits).is_ok()
}

# A 3D world gives the same bytes in two runs.
expect {
	go = |_| {
		(r0, _) = add(begin(solid(4), opts3), floor3)
		(r1, _) = add(r0, block(Dynamic, { ..at3(0.0, 1.2, 0.0), qx: 0.3, qw: 0.954 }, 0.5, 0.3, 0.4))
		(r2, _) = add(r1, ball3(0.2, 2.5, 0.1, 0.4))
		ticks(r2, 15).arrivals.bytes()
	}
	go(1) == go(2)
}

# Friction 0.5: a cube slides down a slope of 40 degrees; on one of 15 degrees it stays (less
# than 1 mm in 1 s).
slope_run : F32 -> (Phys.Pose, Phys.Pose)
slope_run = |deg| {
	a = deg * pi / 180.0
	(sn, cs) = (rocco_sin(a / 2.0), rocco_cos(a / 2.0))
	turn = |p| { ..p, qz: sn, qw: cs }
	# A cube resting on the slope: its centre 0.5 above the surface along the normal.
	(nx, ny) = (-(rocco_sin(a)), rocco_cos(a))
	(r0, c) = add(begin(solid(4), opts3), block(Dynamic, turn(at3(nx, 0.5 + ny, 0.0)), 0.5, 0.5, 0.5))
	(r1, _) = add(r0, block(Static, turn(at3(0.0, 0.5, 0.0)), 3.0, 0.5, 3.0))
	r2 = ticks(r1, 120)
	s1 = view(r2)
	s2 = view(ticks(r2, 100))
	(pose_of(s1, c), pose_of(s2, c))
}

rocco_sin : F32 -> F32
rocco_sin = |x| x - x * x * x / 6.0 + x * x * x * x * x / 120.0 - x * x * x * x * x * x * x / 5040.0

rocco_cos : F32 -> F32
rocco_cos = |x| 1.0 - x * x / 2.0 + x * x * x * x / 24.0 - x * x * x * x * x * x / 720.0

expect {
	(a1, a2) = slope_run(15.0)
	(b1, b2) = slope_run(40.0)
	moved = |p, q| ((q.x - p.x) * (q.x - p.x) + (q.y - p.y) * (q.y - p.y)).sqrt()
	moved(a1, a2) < 0.001 and moved(b1, b2) > 2.0
}

# A sphere that hits a box off its centre with no gravity sets it turning; the box keeps its
# angular velocity once the sphere is gone (no damping).
expect {
	(r0, bx) = add(begin(no_gravity, opts3), block(Dynamic, at3(4.0, 1.0, 0.0), 0.5, 0.5, 0.5))
	(r1, bl) = add(r0, ball3(2.0, 1.0, 0.4, 0.25))
	r2 = tick(r1, |s| s.drive(bl, Kick({ ix: 4.0 / 3.0 * pi * 0.015625 * 5.0, iy: 0.0, iz: 0.0 })))
	r3 = ticks(tick(ticks(r2, 30), |s| s.remove(bl)), 2)
	r4 = ticks(r3, 20)
	w3 = view(r3).velocity(bx) ?? still
	w4 = view(r4).velocity(bx) ?? still
	w3.wy.abs() > 0.05 and close(w3.wy, w4.wy, 0.0001) and close(w3.wx, 0.0, 0.0001)
}

# ------------------------------------------------------------ tests: restitution, damping, carry

bouncy : GpuBack.Options
bouncy = { ..opts3, restitution: 0.8 }

# The greatest y of a body in the steps after `skip`, over `n` steps.
peak_after : Run, Phys.Body, U64, U64 -> F32
peak_after = |r, body, skip, n| {
	var $r = ticks(r, skip)
	var $top = 0.0.F32
	var $i = 0.U64
	while $i < n {
		$r = tick($r, |s| s)
		$top = $top.max(pose_of(view($r), body).y)
		$i = $i + 1
	}
	$top
}

# A sphere and a cube fall 2.5 m: with restitution 0.8 they rise 0.64 of that (the fall takes 71
# steps), with 0 they stay on the floor.
drop_peak : GpuBack.Options, Phys.Spec -> F32
drop_peak = |o, spec| {
	(r0, b) = add(begin(solid(4), o), spec)
	(r1, _) = add(r0, floor3)
	peak_after(r1, b, 75, 75)
}

expect close(drop_peak(bouncy, ball3(0.0, 3.0, 0.0, 0.5)), 2.1, 0.08) and close(drop_peak(opts3, ball3(0.0, 3.0, 0.0, 0.5)), 0.5, 0.02)

expect close(drop_peak(bouncy, block(Dynamic, at3(0.0, 3.0, 0.0), 0.5, 0.5, 0.5)), 2.1, 0.1)

# With restitution a resting sphere and cube stay at rest (the threshold 2 |g| h), and so does a
# stack of 3 cubes.
expect {
	(r0, b) = add(begin({ ..solid(8), out: { poses: All, velocities: Bool.True } }, bouncy), ball3(3.0, 0.5, 0.0, 0.5))
	(r1, _) = add(r0, floor3)
	(r2, _) = add(r1, block(Dynamic, at3(0.0, 0.5, 0.0), 0.5, 0.5, 0.5))
	(r3, _) = add(r2, block(Dynamic, at3(0.0, 1.5, 0.0), 0.5, 0.5, 0.5))
	(r4, top) = add(r3, block(Dynamic, at3(0.0, 2.5, 0.0), 0.5, 0.5, 0.5))
	s = view(ticks(r4, 150))
	vb = s.velocity(b) ?? still
	vt = s.velocity(top) ?? still
	close(pose_of(s, b).y, 0.5, 0.01) and close(vb.vy, 0.0, 0.05) and close(pose_of(s, top).y, 2.5, 0.05) and close(vt.vy, 0.0, 0.1)
}

# Two equal balls meet head on at 2 m/s each with no gravity: with restitution r they part at
# 2 r m/s each (momentum is kept).
head_on : F32 -> (F32, F32)
head_on = |e| {
	(r0, a) = add(begin(no_gravity, { ..opts3, restitution: e }), ball3(-1.0, 1.0, 0.0, 0.25))
	(r1, b) = add(r0, ball3(1.0, 1.0, 0.0, 0.25))
	mass = 4.0 / 3.0 * pi * 0.015625
	r2 = tick(r1, |s| s.drive(a, Kick({ ix: 2.0 * mass, iy: 0.0, iz: 0.0 })).drive(b, Kick({ ix: -2.0 * mass, iy: 0.0, iz: 0.0 })))
	s = view(ticks(r2, 60))
	((s.velocity(a) ?? still).vx, (s.velocity(b) ?? still).vx)
}

expect {
	(a1, b1) = head_on(1.0)
	(a5, b5) = head_on(0.5)
	close(a1, -2.0, 0.05) and close(b1, 2.0, 0.05) and close(a5, -1.0, 0.05) and close(b5, 1.0, 0.05)
}

# Linear damping 1 per second: after 1 s the speed is 1 / (1 + h)^800 of it (h = 1.25 ms).
damped : F32, F32 -> Phys.Velocity
damped = |lin, ang| {
	(r0, b) = add(begin(no_gravity, { ..opts3, linear_damping: lin, angular_damping: ang }), ball3(0.0, 1.0, 0.0, 0.25))
	mass = 4.0 / 3.0 * pi * 0.015625
	r1 = tick(r0, |s| s.drive(b, Kick({ ix: 2.0 * mass, iy: 0.0, iz: 0.0 })))
	view(ticks(r1, 100)).velocity(b) ?? still
}

expect close(damped(1.0, 0.0).vx, 2.0 * 0.3636, 0.01) and close(damped(0.0, 5.0).vx, 2.0, 0.0001)

# Angular damping takes the spin of a box (given by a hit) and leaves its speed.
spun : F32 -> (Phys.Velocity, Phys.Velocity)
spun = |ang| {
	(r0, bx) = add(begin(no_gravity, { ..opts3, angular_damping: ang }), block(Dynamic, at3(4.0, 1.0, 0.0), 0.5, 0.5, 0.5))
	(r1, bl) = add(r0, ball3(2.0, 1.0, 0.4, 0.25))
	r2 = tick(r1, |s| s.drive(bl, Kick({ ix: 4.0 / 3.0 * pi * 0.015625 * 5.0, iy: 0.0, iz: 0.0 })))
	r3 = ticks(tick(ticks(r2, 30), |s| s.remove(bl)), 2)
	r4 = ticks(r3, 20)
	(view(r3).velocity(bx) ?? still, view(r4).velocity(bx) ?? still)
}

# 160 substeps at 2 per second: the spin is 1 / (1.0025)^160 = 0.670 of it.
expect {
	(a, b) = spun(2.0)
	a.wy.abs() > 0.05 and close(b.wy / a.wy, 0.6707, 0.005) and close(b.vx, a.vx, 0.0001)
}

expect GpuBack.plan(solid(4), { ..opts3, restitution: 1.5 }) == Err(Refused(["restitution: must be 0 to 1"]))
expect GpuBack.plan(solid(4), { ..opts3, restitution: -0.1 }) == Err(Refused(["restitution: must be 0 to 1"]))
expect GpuBack.plan(solid(4), { ..opts3, linear_damping: -1.0 }) == Err(Refused(["damping: must be 0 or more"]))
expect GpuBack.plan(solid(4), { ..opts3, angular_damping: -1.0 }) == Err(Refused(["damping: must be 0 or more"]))
expect GpuBack.plan(flat(4), { ..opts, restitution: 1.5 }).is_ok()

# A cube stands on a kinematic slab that a `Place` moves at 1 m/s along x for 1 s: friction
# carries it (it starts 0.1 m behind, as friction gives 5 m/s^2). Then the slab stops, and so
# does the cube.
carried : GpuBack.Options -> (F32, F32, F32, F32)
carried = |o| {
	(r0, deck) = add(begin({ ..solid(4), out: { poses: All, velocities: Bool.True } }, o), block(Kinematic, at3(0.0, -0.5, 0.0), 3.0, 0.5, 3.0))
	(r1, c) = add(r0, block(Dynamic, at3(0.0, 0.5, 0.0), 0.5, 0.5, 0.5))
	var $r = ticks(r1, 30)
	var $i = 1.U64
	while $i <= 100 {
		x = $i.to_f32() * 0.01
		$r = tick($r, |s| s.drive(deck, Place(at3(x, -0.5, 0.0))))
		$i = $i + 1
	}
	s = view($r)
	after = view(ticks($r, 60))
	(pose_of(s, c).x, (s.velocity(c) ?? still).vx, pose_of(after, c).x, (after.velocity(c) ?? still).vx)
}

expect {
	(x1, v1, x2, v2) = carried(opts3)
	close(x1, 0.9, 0.06) and close(v1, 1.0, 0.03) and x2 > x1 and x2 < 1.1 and close(v2, 0.0, 0.01)
}

expect {
	(x1, v1, _, _) = carried(bouncy)
	close(x1, 0.9, 0.08) and close(v1, 1.0, 0.1)
}

# A kinematic turntable: a cube at 1 m from the axis turns with it (0.5 rad/s for 2 s, 1 rad).
expect {
	(r0, table) = add(begin(solid(4), opts3), block(Kinematic, at3(0.0, -0.5, 0.0), 3.0, 0.5, 3.0))
	(r1, c) = add(r0, block(Dynamic, at3(1.0, 0.25, 0.0), 0.25, 0.25, 0.25))
	var $r = ticks(r1, 30)
	var $i = 1.U64
	while $i <= 200 {
		half = $i.to_f32() * 0.0025
		turned = { ..at3(0.0, -0.5, 0.0), qy: rocco_sin(half), qw: rocco_cos(half) }
		$r = tick($r, |s| s.drive(table, Place(turned)))
		$i = $i + 1
	}
	p = pose_of(view($r), c)
	close(p.x, 0.54, 0.06) and close(p.z, -0.84, 0.06) and close(p.y, 0.25, 0.01)
}

# ------------------------------------------------------------ tests: the solve of PG3F

# A kinematic box that a `Place` moves at 1 m/s pushes the sphere in front of it at 1 m/s (it
# moves to its place in the substeps), and ends each step at the place, to the bit.
expect {
	(r0, crate) = add(begin({ ..solid(4), out: { poses: All, velocities: Bool.True } }, opts3), block(Kinematic, at3(-1.0, 0.5, 0.0), 0.5, 0.5, 0.5))
	(r1, b) = add(r0, ball3(-0.2, 0.3, 0.0, 0.3))
	(r2, _) = add(r1, floor3)
	var $r = ticks(r2, 10)
	var $i = 1.U64
	while $i <= 40 {
		x = -1.0 + $i.to_f32() * 0.01 + 0.000123
		$r = tick($r, |s| s.drive(crate, Place(at3(x, 0.5, 0.0))))
		$i = $i + 1
	}
	s = view($r)
	v = s.velocity(b) ?? still
	close(v.vx, 1.0, 0.02) and pose_of(s, crate).x == -1.0 + 40.0 * 0.01 + 0.000123 and pose_of(s, b).x > pose_of(s, crate).x + 0.79
}

# A cube that falls 1 m flat on the floor with no restitution stays down: the 4 points of its
# face are solved together, so no depth is left to push it back up.
expect close(drop_peak(opts3, block(Dynamic, at3(0.0, 1.5, 0.0), 0.5, 0.5, 0.5)), 0.5, 0.005)

# A sphere that rolls on the floor keeps its speed: its contact point stays below it as it rolls.
expect {
	(r0, b) = add(begin({ ..solid(4), out: { poses: All, velocities: Bool.True } }, opts3), ball3(-4.0, 0.5, 0.0, 0.5))
	(r1, _) = add(r0, floor3)
	m = 4.0 / 3.0 * pi * 0.125
	r2 = ticks(tick(ticks(r1, 2), |s| s.drive(b, Kick({ ix: 2.0 * m, iy: 0.0, iz: 0.0 }))), 40)
	v1 = view(r2).velocity(b) ?? still
	v2 = view(ticks(r2, 100)).velocity(b) ?? still
	v1.vx > 1.3 and close(v2.vx, v1.vx, 0.005) and close(pose_of(view(r2), b).y, 0.5, 0.001)
}
