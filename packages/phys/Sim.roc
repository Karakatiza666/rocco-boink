## The main-side handle of one physics world: the same type and functions for every backend
## `b`. The backend is a value with three methods; the game never sees where the world runs.
##
## | Method | Meaning |
## | --- | --- |
## | `caps : b -> Phys.Caps` | what it can do |
## | `send : b, p, U64, List(U8) -> (b, p)` | hand over the batch of a step (`p`: the frame's encoder) |
## | `take : b, m, a, (a, Wire.Arrival, src -> a) -> (b, a)` | fold the answers that arrived (`m`: the frame's input); `src` has `u32_at` |
##
## In each frame-loop turn: `turn`, then `take`; then for each owed step `gate`, and unless it
## holds, gameplay (`add`, `drive`, `ask`, reads) and `seal`. With several worlds, call
## `can_run` on all of them before the first `gate`: a gate gives out its events only once.
##
## `add` gives the handle at once, and a backend never refuses a record inside a step.
import core.Late
import math.Vec3
import Bodies
import Cast
import Fake
import Phys
import Ring
import Wire

Sim(b) :: {
	world : Sim.World(b),
	build : Sim.Build,
	seen : Sim.Seen,
}.{

	World(b) : { backend : b, limits : Phys.Config, able : Phys.Caps }

	## The step being built. `ids`: the next ask id. `asks`: the asks of this step.
	Build : { step : U64, epoch : U32, out : List(U8), bodies : Bodies, ids : U32, asks : U32, tickets : U32 }

	## The results. `done`: the last step whose events the gate gave out.
	Seen : {
		late : Late,
		ring : Ring,
		asked : List({ step : U64, first : U32, count : U32 }),
		view : U64,
		from : U64,
		done : U64,
		snapshot : Sim.Stored,
	}

	Stored : [NoSnapshot, Snapshot({ ticket : U32, step : U64, bytes : List(U8) })]

	## `Ready(n)`: run the step on the view of result n. `Lost`: a result does not come; run
	## the step on the older `view`. `Hold`: do not run it in this turn.
	Gate : [Ready(U64), Lost({ step : U64, view : U64 }), Hold]

	## Refused when the backend cannot meet the config (`Phys.admit`).
	start : Phys.Config, b -> Try(Sim(b), [Refused(List(Str))]) where [b.caps : b -> Phys.Caps]
	start = |wanted, backend| {
		able = backend.caps()
		Phys.admit(wanted, able)?
		late = Late.new({ latency: wanted.latency, max_steps: wanted.max_steps, stall_frames: wanted.stall_frames }).map_err(|_| Refused(["latency: k or max must be 1 or 2"]))?
		rows = late.capacity() + wanted.keep.to_u64()
		out = Wire.put_setup(Wire.put_batch_head(List.with_capacity(4096), 1, 0), wanted)
		Ok({
			world: { backend, limits: wanted, able },
			build: { step: 1, epoch: 0, out, bodies: Bodies.new(wanted.capacity, wanted.keep), ids: 0, asks: 0, tickets: 0 },
			seen: {
				late,
				ring: Ring.new(rows, wanted),
				asked: List.repeat({ step: 0, first: 0, count: 0 }, rows),
				view: 0,
				from: 1,
				done: 0,
				snapshot: NoSnapshot,
			},
		})
	}

	caps : Sim(b) -> Phys.Caps
	caps = |s| s.world.able

	config : Sim(b) -> Phys.Config
	config = |s| s.world.limits

	## The step being built: the stamp of every add, drive and ask.
	now : Sim(b) -> U64
	now = |s| s.build.step

	## Spawn a body in this step. On `Err` nothing changes.
	add : Sim(b), Phys.Spec -> (Sim(b), Try(Phys.Body, [Unsupported(Str), Full]))
	add = |s, spec|
		match Phys.admit_body(spec, s.world.able) {
			Err(Unsupported(why)) => (s, Err(Unsupported(why)))
			Ok(_) => {
				{ world, build, seen } = s
				{ step, epoch, out, bodies, ids, asks, tickets } = build
				(bodies2, got) = bodies.add(spec, step)
				match got {
					Ok(body) => ({ world, build: { step, epoch, out: Wire.put_spawn(out, body.slot(), body.gen(), spec), bodies: bodies2, ids, asks, tickets }, seen }, Ok(body))
					Err(Full) => ({ world, build: { step, epoch, out, bodies: bodies2, ids, asks, tickets }, seen }, Err(Full))
				}
			}
		}

	## Remove a body in this step. A stale handle does nothing.
	remove : Sim(b), Phys.Body -> Sim(b)
	remove = |s, body| {
		{ world, build, seen } = s
		{ step, epoch, out, bodies, ids, asks, tickets } = build
		(bodies2, removed) = bodies.remove(body, step)
		out2 = if (removed) Wire.put_remove(out, body.slot(), body.gen()) else out
		{ world, build: { step, epoch, out: out2, bodies: bodies2, ids, asks, tickets }, seen }
	}

	## Put a drive on a body for this step. A stale handle does nothing.
	drive : Sim(b), Phys.Body, Phys.Drive -> Sim(b)
	drive = |s, body, what| {
		{ world, build, seen } = s
		{ step, epoch, out, bodies, ids, asks, tickets } = build
		out2 = if (bodies.live(body)) Wire.put_drive(out, body.slot(), body.gen(), what) else out
		{ world, build: { step, epoch, out: out2, bodies, ids, asks, tickets }, seen }
	}

	## Ask a query in this step; the id finds the answer in a later view. `Full`: the step has
	## `asks_cap` asks. `Past(n)` needs a world with history, and n in it.
	ask : Sim(b), Phys.Ask -> (Sim(b), Try(U32, [Unsupported(Str), Full]))
	ask = |s, query| {
		history = s.world.limits.history.to_u64()
		past_ok =
			match query.at {
				Now => True
				Past(n) => n >= 1 and n < s.build.step and n + history >= s.build.step
			}
		if !past_ok {
			(s, Err(Unsupported("past: the step is not in the history of the world")))
		} else if s.build.asks >= s.world.limits.asks_cap {
			(s, Err(Full))
		} else {
			{ world, build, seen } = s
			{ step, epoch, out, bodies, ids, asks, tickets } = build
			out2 = Wire.put_ask(out, ids, query)
			({ world, build: { step, epoch, out: out2, bodies, ids: ids.plus_wrap(1), asks: asks + 1, tickets }, seen }, Ok(ids))
		}
	}

	## Ask for a snapshot of this step. It comes in a later turn (`take_snapshot`).
	snapshot : Sim(b) -> (Sim(b), U32)
	snapshot = |s| {
		{ world, build, seen } = s
		{ step, epoch, out, bodies, ids, asks, tickets } = build
		ticket = tickets.plus_wrap(1)
		({ world, build: { step, epoch, out: Wire.put_snapshot(out, ticket), bodies, ids, asks, tickets: ticket }, seen }, ticket)
	}

	## Net: restore `snapshot` of step n and run again from n + 1. The results come again with
	## a higher epoch and replace the old ones. It does nothing for a step not yet sealed or a
	## backend that cannot restore. The body handles of the main side do not change.
	correct : Sim(b), U64, List(U8) -> Sim(b)
	correct = |s, n, data| {
		if n >= s.build.step or !s.world.able.restore {
			return s
		}
		{ world, build, seen } = s
		{ step, epoch, out, bodies, ids, asks, tickets } = build
		epoch2 = epoch.plus_wrap(1)
		out2 = Wire.put_correct(Wire.patch(out, 12, epoch2), n, data)
		{ world, build: { step, epoch: epoch2, out: out2, bodies, ids, asks, tickets }, seen }
	}

	## End of gameplay step `now`: hand its batch to the backend.
	seal : Sim(b), p -> (Sim(b), p) where [b.send : b, p, U64, List(U8) -> (b, p)]
	seal = |s, pen| {
		{ world, build, seen } = s
		{ backend, limits, able } = world
		{ step, epoch, out, bodies, ids, asks, tickets } = build
		{ late, ring, asked, view, from, done, snapshot: stored } = seen
		# `Full` or `Stale` cannot come when each step has a gate; the result is then lost.
		late2 =
			match late.ask(step) {
				Ok(l) => l
				Err(_) => late
			}
		asked2 = asked.set(step % asked.len(), { step, first: ids.minus_wrap(asks), count: asks }) ?? []
		(backend2, pen2) = backend.send(pen, step, out)
		next = step + 1
		out2 = Wire.put_batch_head(out.clear(), next, epoch)
		(
			{
				world: { backend: backend2, limits, able },
				build: { step: next, epoch, out: out2, bodies, ids, asks: 0, tickets },
				seen: { late: late2, ring, asked: asked2, view, from, done, snapshot: stored },
			},
			pen2,
		)
	}

	## Start a turn of the frame loop.
	turn : Sim(b), [Vsync, Arrival(U32)] -> Sim(b)
	turn = |s, kind| {
		{ world, build, seen } = s
		{ late, ring, asked, view, from, done, snapshot: stored } = seen
		late2 = late.turn(if (kind == Vsync) Vsync else Arrival)
		{ world, build, seen: { late: late2, ring, asked, view, from, done, snapshot: stored } }
	}

	## Take the results that arrived.
	take : Sim(b), m -> Sim(b)
		where [
			b.take : b, m, Sim.Seen, (Sim.Seen, Wire.Arrival, src -> Sim.Seen) -> (b, Sim.Seen),
			src.u32_at : src, U64 -> U32,
		]
	take = |s, mail| {
		{ world, build, seen } = s
		{ backend, limits, able } = world
		sealed = build.step
		velocities = limits.out.velocities
		(backend2, seen2) = backend.take(mail, seen, |v, arrival, src| Sim.receive(v, arrival, src, sealed, velocities))
		{ world: { backend: backend2, limits, able }, build, seen: seen2 }
	}

	## One arrival. `sealed`: the step being built; only steps before it have results.
	receive : Sim.Seen, Wire.Arrival, src, U64, Bool -> Sim.Seen where [src.u32_at : src, U64 -> U32]
	receive = |seen, arrival, src, sealed, velocities| {
		{ late, ring, asked, view, from, done, snapshot: stored } = seen
		var $late = late
		var $ring = ring
		var $stored = stored
		var $at = arrival.at
		var $left = arrival.len.to_u64()
		var $last = 0.U64
		var $more = True
		if arrival.status != Late.status_done {
			(l, _) = $late.arrive(arrival.stamp, arrival.status)
			$late = l
			$more = False
		}
		while $more {
			match Wire.head(src, $at, $left, velocities) {
				Ok(h) => {
					rows = asked.len()
					if h.step > $last and h.step < sealed and h.step + rows >= sealed {
						(r, written) = $ring.write(src, $at, h)
						$ring = r
						if written == Written {
							(l, _) = $late.arrive(h.step, Late.status_done)
							$late = l
							if h.snapshot_at != 0 {
								$stored = Snapshot(Sim.read_snapshot(src, $at + h.snapshot_at.to_u64(), h.step))
							}
						}
					}
					end = Wire.result_end(src, $at, h, velocities)
					$more = h.step > $last and end < $left
					$last = h.step
					$at = $at + end
					$left = if (end < $left) $left - end else 0
				}
				Err(_) => {
					# A broken first result is a lost one. After a result, the rest is padding.
					if $last == 0 {
						(l, _) = $late.arrive(arrival.stamp, 0)
						$late = l
					}
					$more = False
				}
			}
		}
		{ late: $late, ring: $ring, asked, view, from, done, snapshot: $stored }
	}

	read_snapshot : src, U64, U64 -> { ticket : U32, step : U64, bytes : List(U8) } where [src.u32_at : src, U64 -> U32]
	read_snapshot = |src, at, step| {
		len = src.u32_at(at + 4).to_u64()
		var $bytes = List.with_capacity(len)
		var $i = 0.U64
		while $i < len {
			word = src.u32_at(at + 8 + $i / 4 * 4)
			shift = (($i % 4) * 8).to_u8_wrap()
			$bytes = $bytes.append(word.shr_zf_wrap(shift).to_u8_wrap())
			$i = $i + 1
		}
		{ ticket: src.u32_at(at), step, bytes: $bytes }
	}

	## The newest snapshot that came, once.
	take_snapshot : Sim(b) -> (Sim(b), Sim.Stored)
	take_snapshot = |s| {
		{ world, build, seen } = s
		{ late, ring, asked, view, from, done, snapshot: stored } = seen
		({ world, build, seen: { late, ring, asked, view, from, done, snapshot: NoSnapshot } }, stored)
	}

	## True when `gate` does not hold.
	can_run : Sim(b) -> Bool
	can_run = |s| s.seen.late.can_run(s.build.step)

	## Before gameplay step `now`. It never waits.
	gate : Sim(b) -> (Sim(b), Sim.Gate)
	gate = |s| {
		{ world, build, seen } = s
		{ late, ring, asked, view, from, done, snapshot: stored } = seen
		(late2, got) = late.gate(build.step)
		Sim.gated(world, build, { late: late2, ring, asked, view, from, done, snapshot: stored }, got)
	}

	# The views of a gate's answer.
	gated : Sim.World(b), Sim.Build, Sim.Seen, Late.Gate -> (Sim(b), Sim.Gate)
	gated = |world, build, seen, got| {
		{ late: late2, ring, asked, view, from, done, snapshot: stored } = seen
		match got {
			Ready(r) => ({ world, build, seen: { late: late2, ring, asked, view: r.view, from: r.from, done: r.to, snapshot: stored } }, Ready(r.view))
			Lost(r) => ({ world, build, seen: { late: late2, ring, asked, view: r.view, from: r.from, done: r.to, snapshot: stored } }, Lost({ step: r.step, view: r.view }))
			Hold => ({ world, build, seen: { late: late2, ring, asked, view, from, done, snapshot: stored } }, Hold)
		}
	}

	## True when `gate_view(v)` does not hold.
	can_run_view : Sim(b), U64 -> Bool
	can_run_view = |s, v| s.seen.late.can_run_view(v)

	## `gate` of a replay: the step reads result `v`, as the recorded run did (`Late.gate_view`).
	gate_view : Sim(b), U64 -> (Sim(b), Sim.Gate)
	gate_view = |s, v| {
		{ world, build, seen } = s
		{ late, ring, asked, view, from, done, snapshot: stored } = seen
		(late2, got) = late.gate_view(v)
		Sim.gated(world, build, { late: late2, ring, asked, view, from, done, snapshot: stored }, got)
	}

	## The shape of a body, as `add` got it.
	shape : Sim(b), Phys.Body -> Try(Phys.Shape, [Gone])
	shape = |s, body| {
		if !s.build.bodies.live(body) {
			return Err(Gone)
		}
		entry = s.build.bodies.entry(body.slot()).map_err(|_| Gone)?
		Ok(entry.shape)
	}

	## A step held in this turn: the frame asks for an arrival turn (`on_arrival`).
	held : Sim(b) -> Bool
	held = |s| s.seen.late.held()

	## Holds of vsync turns.
	hold_count : Sim(b) -> U64
	hold_count = |s| s.seen.late.hold_count()

	## Steps that ran in an arrival turn.
	late_count : Sim(b) -> U64
	late_count = |s| s.seen.late.late_count()

	## The step of the result that the running gameplay step reads (0: the start).
	view_step : Sim(b) -> U64
	view_step = |s| s.seen.view

	## The pose of a body in the view. Before the first result, a body added at load has the
	## pose of its spec. `NotInView`: added after the view, or not in the pose set.
	pose : Sim(b), Phys.Body -> Try(Phys.Pose, [Gone, NotInView])
	pose = |s, body| {
		if !s.build.bodies.live(body) {
			return Err(Gone)
		}
		entry = s.build.bodies.entry(body.slot()).map_err(|_| Gone)?
		view = s.seen.view
		if view == 0 and entry.born == 1 {
			Ok(entry.at)
		} else if view < entry.born {
			Err(NotInView)
		} else {
			s.seen.ring.pose(view, body.slot()).map_err(|_| NotInView)
		}
	}

	## The velocity of a body in the view, for a world with `out.velocities`.
	velocity : Sim(b), Phys.Body -> Try(Phys.Velocity, [Gone, NotInView])
	velocity = |s, body| {
		if !s.build.bodies.live(body) {
			return Err(Gone)
		}
		entry = s.build.bodies.entry(body.slot()).map_err(|_| Gone)?
		view = s.seen.view
		if view < entry.born {
			Err(NotInView)
		} else {
			s.seen.ring.velocity(view, body.slot()).map_err(|_| NotInView)
		}
	}

	## The bodies of the view that still have the same handle, in slot order.
	fold_bodies : Sim(b), a, (a, Phys.Body, Phys.Pose -> a) -> a
	fold_bodies = |s, acc, f| {
		view = s.seen.view
		s.seen.ring.fold_poses(
			view,
			acc,
			|a, slot, p|
				match s.build.bodies.entry(slot) {
					Ok(e) => if (e.born <= view and e.died == 0) f(a, Phys.Body.make(slot, e.gen), p) else a
					Err(_) => a
				},
		)
	}

	## Every event of the results since the last view, in step order. A lost result has none.
	fold_events : Sim(b), a, (a, Phys.Event -> a) -> a
	fold_events = |s, acc, f| {
		var $acc = acc
		var $n = s.seen.from
		while $n <= s.seen.done {
			$acc = s.seen.ring.fold_events($n, $acc, f)
			$n = $n + 1
		}
		$acc
	}

	## The answer of ask `id`: ready from the first view at or after its step.
	answer : Sim(b), U32 -> [Pending, Ready(Phys.Answer), Gone]
	answer = |s, id| {
		# Unsealed asks of this step.
		if id.minus_wrap(s.build.ids.minus_wrap(s.build.asks)) < s.build.asks {
			return Pending
		}
		var $i = 0.U64
		while $i < s.seen.asked.len() {
			match s.seen.asked.get($i) {
				Ok(a) =>
					if id.minus_wrap(a.first) < a.count {
						return
							if a.step > s.seen.done {
								Pending
							} else {
								match s.seen.ring.answer(a.step, id) {
									Ok(found) => Ready(found)
									Err(_) => Gone
								}
							}
					}
				Err(_) => {}
			}
			$i = $i + 1
		}
		Gone
	}

	## A query on the main thread against view n, one of the last `keep` before the current
	## one or the current one. It sees the bodies in the poses of that view (not `Hull` or
	## `Mesh`), and ignores `at` of the ask.
	ray_at : Sim(b), U64, Phys.Ask -> Try(Phys.Answer, [Gone])
	ray_at = |s, n, query| {
		view = s.seen.view
		if n == 0 or n > view or n + s.world.limits.keep.to_u64() < view or !s.seen.ring.holds(n) {
			return Err(Gone)
		}
		origin = { x: query.from.x, y: query.from.y, z: query.from.z }
		best =
			s.seen.ring.fold_poses(
				n,
				Miss,
				|acc, slot, p|
					match s.build.bodies.entry(slot) {
						Ok(e) => {
							there = e.born <= n and (e.died == 0 or n < e.died) and query.mask.bitwise_and(e.layer) != 0
							if !there {
								acc
							} else {
								got =
									match query.what {
										Ray(r) => {
											dir = Vec3.normalize({ x: r.dx, y: r.dy, z: r.dz })
											if (dir == Vec3.zero) Miss else Cast.ray(e.shape, p, origin, dir, r.len)
										}
										Overlap(o) => Cast.overlap(e.shape, p, origin, o.r)
									}
								nearer =
									match (got, acc) {
										(Hit(h), Found(f)) => h.t < f.t
										(Hit(_), Miss) => True
										(Miss, _) => False
									}
								match got {
									Hit(h) => if (nearer) Found({ t: h.t, body: Phys.Body.make(slot, e.gen), point: h.point, normal: h.normal }) else acc
									Miss => acc
								}
							}
						}
						Err(_) => acc
					},
			)
		match best {
			Miss => Ok(Miss)
			Found(f) => Ok(Hit({ body: f.body, x: f.point.x, y: f.point.y, z: f.point.z, nx: f.normal.x, ny: f.normal.y, nz: f.normal.z }))
		}
	}

	## The state hash of result n, for lockstep checks.
	hash : Sim(b), U64 -> Try(U64, [Gone, NotHashed])
	hash = |s, n|
		match s.seen.ring.row(n) {
			Ok(r) => {
				every = s.world.limits.hash_every.to_u64()
				if (every != 0 and n % every == 0) Ok(r.hash) else Err(NotHashed)
			}
			Err(_) => Err(Gone)
		}
}

# Tests.

ball : Phys.Spec
ball = { kind: Dynamic, shape: Sphere({ r: 1.0 }), material: 0, layer: 1, mask: 1, report: True, bullet: False, at: Phys.identity }

posed : F32 -> Phys.Pose
posed = |z| { ..Phys.identity, z }

ball_at : F32 -> Phys.Spec
ball_at = |z| { ..ball, at: posed(z) }

cfg : Phys.Config
cfg = { ..Phys.config(8), history: 16, keep: 4, hash_every: 2, events_cap: 4, asks_cap: 2, stall_frames: 2 }

new_sim : Phys.Config -> Sim(Fake)
new_sim = |c| Sim.start(c, Fake.new(Fake.cpu)) ?? crash "refused"

spawn : Sim(Fake), Phys.Spec -> (Sim(Fake), Phys.Body)
spawn = |s, spec| {
	(s2, got) = s.add(spec)
	(s2, got ?? Phys.Body.make(99, 99))
}

## One whole turn: gate, then when it runs, seal; the answers arrive as `mail` says.
frame : Sim(Fake), Fake.Mail -> (Sim(Fake), Sim.Gate)
frame = |s, mail| {
	(s1, g) = s.turn(Vsync).take(mail).gate()
	if g == Hold {
		(s1, g)
	} else {
		(s2, _) = s1.seal([])
		(s2, g)
	}
}

run : Sim(Fake), List(Fake.Mail) -> (Sim(Fake), List(Sim.Gate))
run = |s, mails| {
	var $s = s
	var $log = []
	for mail in mails {
		(s1, g) = frame($s, mail)
		$s = s1
		$log = $log.append(g)
	}
	($s, $log)
}

all : U64 -> List(Fake.Mail)
all = |n| List.repeat(All, n)

# Admission comes from the backend's caps.
expect Sim.start({ ..cfg, capacity: 17 }, Fake.new(Fake.cpu)).is_err()
expect Sim.start({ ..cfg, latency: Fixed(3) }, Fake.new(Fake.cpu)).is_err()
expect Sim.start(cfg, Fake.new(Fake.cpu)).is_ok()

# The first batch starts with the config; a record of each call follows.
expect {
	(s1, a) = spawn(new_sim(cfg), ball)
	s2 = s1.drive(a, Place(posed(2.0))).remove(a)
	(_, pen) = s2.seal([])
	match pen {
		[(1, batch)] => Wire.batch_head(batch) == Ok({ step: 1, epoch: 0 }) and ops(batch) == [8, 1, 3, 2]
		_ => False
	}
}

# A drive or remove of a stale handle writes nothing.
expect {
	(s1, a) = spawn(new_sim(cfg), ball)
	s2 = s1.remove(a).remove(a).drive(a, Place(posed(2.0)))
	(_, pen) = s2.seal([])
	pen.map(|(_, batch)| ops(batch)) == [[8, 1, 2]]
}

# The batch of the next step is empty, and `now` counts.
expect {
	(s1, pen1) = spawn(new_sim(cfg), ball).0.seal([])
	(s2, pen2) = s1.seal(pen1)
	s2.now() == 3 and pen2.map(|(n, batch)| (n, ops(batch))) == [(1, [8, 1]), (2, [])]
}

# add refuses a shape the backend has not, and a full world, and then changes nothing.
expect {
	s = new_sim({ ..cfg, capacity: 1 })
	(s1, hull) = s.add({ ..ball, shape: Hull(1) })
	(s2, a) = s1.add(ball)
	(s3, b) = s2.add(ball)
	(_, pen) = s3.seal([])
	hull == Err(Unsupported("shape")) and a == Ok(Phys.Body.make(0, 0)) and b == Err(Full) and pen.map(|(_, x)| ops(x)) == [[8, 1]]
}

# Fixed(1): step m reads m - 1; the pose and events are those of that step.
expect {
	(s1, a) = spawn(new_sim(cfg), ball_at(5.0))
	(s2, b) = spawn(s1, ball_at(9.0))
	before = s2.pose(a)
	(s3, g1) = frame(s2, All)
	s4 = s3.drive(a, Place(posed(6.0)))
	(s5, g2) = frame(s4, All)
	(s6, g3) = s5.turn(Vsync).take(All).gate()
	g1 == Ready(0) and g2 == Ready(1) and g3 == Ready(2) and s6.view_step() == 2
		and before == Ok(posed(5.0)) and s6.pose(a) == Ok(posed(6.0)) and s6.pose(b) == Ok(posed(9.0))
		and impulses(s6) == [2.0]
}

# Fixed(2): step m reads m - 2, also when a newer result is there.
expect {
	s = new_sim({ ..cfg, latency: Fixed(2) })
	(_, log) = run(s, all(4))
	log == [Ready(0), Ready(0), Ready(1), Ready(2)]
}

# With no answer the step holds, does not wait, and runs when it arrives.
expect {
	(s1, _) = frame(spawn(new_sim(cfg), ball).0, Nothing)
	(s2, g1) = frame(s1, Nothing)
	held = s2.held()
	can = s2.can_run()
	(s3, g2) = frame(s2, All)
	g1 == Hold and held and !can and s2.hold_count() == 1 and s2.now() == 2 and g2 == Ready(1) and !s3.held()
}

# A hold that ends in an arrival turn counts as late, not as a new hold.
expect {
	(s1, _) = frame(new_sim(cfg), Nothing)
	(s2, g1) = frame(s1, Nothing)
	(s3, g2) = s2.turn(Arrival(1)).take(All).gate()
	g1 == Hold and g2 == Ready(1) and s3.hold_count() == 1 and s3.late_count() == 1
}

# A lost result: the step runs on the older view, with no events of the lost step.
expect {
	(s1, a) = spawn(spawn(new_sim(cfg), ball).0, ball)
	(s2, log) = run(s1, [All, All, Fail(11)])
	(s3, g) = s2.turn(Vsync).take(All).gate()
	log == [Ready(0), Ready(1), Lost({ step: 2, view: 1 })] and s3.pose(a).is_ok() and g == Ready(3) and impulses(s3) == [3.0]
}

# An answer that never comes gives Lost after stall_frames.
expect {
	(_, log) = run(new_sim(cfg), [Nothing, Nothing, Nothing, Nothing, Nothing])
	log == [Ready(0), Hold, Hold, Hold, Lost({ step: 1, view: 0 })]
}

# A broken result is a lost one: no stall.
expect {
	(s1, _) = new_sim(cfg).seal([])
	bytes = Wire.Bytes.new([1, 2, 3, 4])
	seen = Sim.receive(s1.seen, { stamp: 1, status: 200, at: 0, len: 4 }, bytes, s1.now(), False)
	(_, g) = seen.late.gate(2)
	g == Lost({ step: 1, view: 0, from: 1, to: 1 })
}

# A result of a step that is not sealed is ignored.
expect {
	s = new_sim(cfg)
	bytes = Wire.Writer.new(64).begin(5, 0, 0).end().bytes()
	seen = Sim.receive(s.seen, { stamp: 5, status: 200, at: 0, len: bytes.len().to_u32_wrap() }, Wire.Bytes.new(bytes), 2, False)
	!seen.ring.holds(5)
}

# The same answer twice does nothing more.
expect {
	(s1, _) = spawn(spawn(new_sim(cfg), ball).0, ball)
	(s2, log) = run(s1, [Twice, Twice, Twice])
	log == [Ready(0), Ready(1), Ready(2)] and impulses(s2) == [2.0]
}

# WhenReady: the events of two results that come together are folded once, in step order.
expect {
	c = { ..cfg, latency: WhenReady({ max: 2 }) }
	(s1, _) = spawn(spawn(new_sim(c), ball).0, ball)
	(s2, log) = run(s1, [Nothing, Nothing])
	(s3, g) = s2.turn(Vsync).take(All).gate()
	both = impulses(s3)
	(s4, _) = s3.seal([])
	(s5, _) = s4.turn(Vsync).take(Nothing).gate()
	log == [Ready(0), Ready(0)] and g == Ready(2) and both == [1.0, 2.0] and impulses(s5) == []
}

# An answer is Pending until the view of its step, then Ready, and Gone for an id never given.
expect {
	(s1, a) = spawn(new_sim(cfg), ball)
	(s2, id) = s1.ask(ray)
	unsealed = s2.answer(0)
	(s3, _) = s2.seal([])
	(s4, _) = s3.turn(Vsync).take(All).gate()
	id == Ok(0) and unsealed == Pending and s3.answer(0) == Pending
		and s4.answer(0) == Ready(Hit({ body: a, x: 1.0, y: 0.0, z: 0.0, nx: 0.0, ny: 1.0, nz: 0.0 }))
		and s4.answer(1) == Gone
}

# Fixed(2): the answer of step 1 shows at step 3, though it arrived before.
expect {
	(s1, _) = new_sim({ ..cfg, latency: Fixed(2) }).ask(ray)
	(s2, _) = frame(s1, All)
	(s3, _) = frame(s2, All)
	early = s3.answer(0)
	(s4, _) = s3.turn(Vsync).take(All).gate()
	early == Pending and s4.answer(0) == Ready(Miss)
}

# asks_cap asks a step, and the count starts again in the next step.
expect {
	(s1, a) = new_sim(cfg).ask(ray)
	(s2, b) = s1.ask(ray)
	(s3, c) = s2.ask(ray)
	(s4, _) = s3.seal([])
	(_, d) = s4.ask(ray)
	a == Ok(0) and b == Ok(1) and c == Err(Full) and d == Ok(2)
}

# Past(n): n is a sealed step inside the history.
expect {
	(s, _) = run(new_sim({ ..cfg, history: 2 }), all(3))
	past = |n| s.ask({ ..ray, at: Past(n) }).1.is_ok()
	s.now() == 4 and !past(0) and !past(1) and past(2) and past(3) and !past(4)
}
expect !new_sim({ ..cfg, history: 0 }).ask({ ..ray, at: Past(1) }).1.is_ok()

# A removed body is Gone at once; a body added after the view is not in it.
expect {
	(s1, a) = spawn(new_sim(cfg), ball)
	(s2, _) = run(s1, all(3))
	(s3, b) = spawn(s2, ball_at(3.0))
	s4 = s3.remove(a)
	s3.pose(b) == Err(NotInView) and s4.pose(a) == Err(Gone) and s4.pose(Phys.Body.make(5, 0)) == Err(Gone)
}

# The handle of an old body does not read the new body of its slot, and fold_bodies skips it.
expect {
	(s1, a) = spawn(spawn(new_sim({ ..cfg, keep: 0 }), ball).0, ball_at(2.0))
	(s2, _) = run(s1, all(2))
	first = s2.fold_bodies([], |acc, body, p| acc.append((body.slot(), p.z)))
	s3 = s2.remove(Phys.Body.make(0, 0))
	(s4, b) = spawn(s3, ball)
	first == [(0, 0.0), (1, 2.0)] and b == Phys.Body.make(0, 1) and s4.pose(Phys.Body.make(0, 0)) == Err(Gone) and s4.pose(b) == Err(NotInView)
		and s4.fold_bodies([], |acc, body, _| acc.append(body.slot())) == [1] and a != Phys.Body.make(0, 0)
}

# hash: by the hash_every of the world.
expect {
	(s, _) = run(new_sim(cfg), all(4))
	s.hash(2) == Ok(2000) and s.hash(1) == Err(NotHashed) and s.hash(9) == Err(Gone) and s.hash(0) == Err(Gone)
}

# ray_at: the nearest body of a kept view, by mask; older than `keep` views is Gone.
expect {
	(s1, far) = spawn(new_sim(cfg), ball_at(9.0))
	(s2, near) = spawn(s1, ball_at(5.0))
	(s3, _) = run(s2, all(2))
	s4 = s3.drive(near, Place(posed(20.0)))
	(s5, _) = run(s4, all(3))
	old = s5.ray_at(1, ray)
	new = s5.ray_at(4, ray)
	s5.view_step() == 4 and hit_of(old) == Ok((near, 4.0)) and hit_of(new) == Ok((far, 8.0))
		and s5.ray_at(4, { ..ray, mask: 2 }) == Ok(Miss)
		and s5.ray_at(5, ray) == Err(Gone) and s5.ray_at(0, ray) == Err(Gone)
}

# keep views back are kept, one more is Gone.
expect {
	(s, _) = run(spawn(new_sim(cfg), ball_at(5.0)).0, all(8))
	s.view_step() == 7 and s.ray_at(3, ray).is_ok() and s.ray_at(2, ray) == Err(Gone)
}

# A body removed later is still hit in the views that have it; a new one is not.
expect {
	(s1, a) = spawn(new_sim(cfg), ball_at(5.0))
	(s2, _) = run(s1, all(3))
	(s3, _) = spawn(s2.remove(a), ball_at(3.0))
	(s4, _) = run(s3, all(2))
	(n, m) = (s4.ray_at(3, ray), s4.ray_at(4, ray))
	hit_of(n) == Ok((a, 4.0)) and hit_of(m).map_ok(|(_, t)| t) == Ok(2.0)
}

# Overlap: the nearest within r, the lower slot when two are equal.
expect {
	(s1, a) = spawn(new_sim(cfg), ball_at(3.0))
	(s2, _) = spawn(s1, ball_at(-3.0))
	(s3, _) = run(s2, all(2))
	got = s3.ray_at(1, { ..ray, what: Overlap({ r: 2.5 }) })
	none = s3.ray_at(1, { ..ray, what: Overlap({ r: 1.5 }) })
	still = s3.ray_at(1, { ..ray, what: Ray({ dx: 0.0, dy: 0.0, dz: 0.0, len: 9.0 }) })
	got == Ok(Hit({ body: a, x: 0.0, y: 0.0, z: 2.0, nx: 0.0, ny: 0.0, nz: -1.0 })) and none == Ok(Miss) and still == Ok(Miss)
}

# The velocities of a world that asks for them.
expect {
	(s1, a) = spawn(new_sim({ ..cfg, out: { poses: All, velocities: True } }), ball_at(5.0))
	(s2, _) = run(s1, all(2))
	s2.velocity(a) == Ok({ vx: 0.0, vy: 0.0, vz: 0.0, wx: 0.0, wy: 0.0, wz: 0.0 }) and s2.pose(a) == Ok(posed(5.0)) and new_sim(cfg).velocity(a) == Err(Gone)
}

# A snapshot comes with the result of its step, once.
expect {
	(s1, ticket) = new_sim(cfg).snapshot()
	(s2, _) = frame(s1, Nothing)
	(s3, early) = s2.take_snapshot()
	(s4, got) = s3.take(All).take_snapshot()
	(_, again) = s4.take_snapshot()
	ticket == 1 and early == NoSnapshot and got == Snapshot({ ticket: 1, step: 1, bytes: [1, 2, 3, 4, 1] }) and again == NoSnapshot
}

# correct: the batch carries the new epoch, and the re-run results replace the old ones.
expect {
	(s1, a) = spawn(new_sim(cfg), ball)
	(s2, _) = run(s1, all(3))
	s3 = s2.correct(1, [9, 9]).drive(a, Place(posed(7.0)))
	(s4, pen) = s3.seal([])
	s5 = s4.turn(Vsync).take(All)
	heads = pen.map(|(n, batch)| (Wire.batch_head(batch), n, ops(batch)))
	heads == [(Ok({ step: 4, epoch: 1 }), 4, [5, 3])]
		and s5.seen.ring.pose(2, a.slot()) == Ok(posed(7.0)) and s5.seen.ring.pose(4, a.slot()) == Ok(posed(7.0))
		and s5.seen.ring.row(2).map_ok(|r| r.epoch) == Ok(1)
}

# correct does nothing for a step that is not sealed, or a backend with no restore.
expect {
	(_, pen) = new_sim(cfg).correct(1, [1]).seal([])
	s = Sim.start(cfg, Fake.new({ ..Fake.cpu, restore: False })) ?? crash "refused"
	(s1, _) = s.seal([])
	(_, pen2) = s1.correct(1, [1]).seal([])
	pen.map(|(_, b)| ops(b)) == [[8]] and pen2.map(|(_, b)| ops(b)) == [[]]
}

# A hold keeps the view of the last step that ran.
expect {
	(s1, _) = run(new_sim(cfg), all(2))
	(s2, g1) = frame(s1, All)
	(s3, g2) = frame(s2, Nothing)
	g1 == Ready(2) and g2 == Hold and s3.view_step() == 2
}

# fold_bodies leaves out a removed body whose slot is still free.
expect {
	(s1, a) = spawn(spawn(new_sim(cfg), ball).0, ball)
	(s2, _) = run(s1, all(2))
	s2.remove(a).fold_bodies([], |acc, body, _| acc.append(body.slot())) == [0]
}

# A body that took a slot after the view is not hit in it.
expect {
	(s1, a) = spawn(new_sim({ ..cfg, keep: 0 }), ball_at(5.0))
	(s2, _) = run(s1, all(2))
	(s3, b) = spawn(s2.remove(a), ball_at(3.0))
	b.slot() == 0 and s2.ray_at(1, ray).map_ok(|x| x != Miss) == Ok(True) and s3.ray_at(1, ray) == Ok(Miss)
}

# Kept views have rows of their own, also when `keep` is above the steps in flight.
expect {
	(s, _) = run(spawn(new_sim({ ..cfg, keep: 10 }), ball_at(5.0)).0, all(14))
	s.view_step() == 13 and s.ray_at(3, ray).is_ok() and s.ray_at(2, ray) == Err(Gone)
}

ray : Phys.Ask
ray = { what: Ray({ dx: 0.0, dy: 0.0, dz: 2.0, len: 100.0 }), from: Phys.identity, mask: 1, at: Now }

ops : List(U8) -> List(U32)
ops = |batch| {
	var $at = Wire.first_record
	var $out = []
	var $more = True
	while $more {
		match Wire.next(batch, $at) {
			Next(_, end) => {
				$out = $out.append(Wire.word_at(batch, $at).bitwise_and(0xFFFF))
				$at = end
			}
			_ => {
				$more = False
			}
		}
	}
	$out
}

impulses : Sim(Fake) -> List(F32)
impulses = |s|
	s.fold_events(
		[],
		|acc, e|
			match e {
				Hit(h) => acc.append(h.impulse)
				_ => acc
			},
	)

hit_of : Try(Phys.Answer, [Gone]) -> Try((Phys.Body, F32), [NoHit])
hit_of = |got|
	match got {
		Ok(Hit(h)) => Ok((h.body, h.z))
		_ => Err(NoHit)
	}

# A replay forces the view of a step; `shape` reads what `add` got.
expect {
	(s0, a) = spawn(new_sim({ ..cfg, latency: WhenReady({ max: 2 }) }), ball)
	(s1, _) = s0.seal([])
	(s2, _) = s1.turn(Vsync).take(Nothing).gate()
	(s3, pen) = s2.seal([])
	held = s3.turn(Vsync).take(Nothing).gate_view(2)
	(s4, got) = s3.turn(Vsync).take(All).gate_view(1)
	answered = s3.turn(Vsync).take(All)
	held.1 == Hold and !s3.can_run_view(2) and answered.can_run_view(2) and !answered.can_run_view(3) and answered.can_run() and got == Ready(1) and s4.view_step() == 1
		and s4.shape(a) == Ok(Sphere({ r: 1.0 })) and s4.remove(a).shape(a) == Err(Gone) and pen.len() == 1
}
