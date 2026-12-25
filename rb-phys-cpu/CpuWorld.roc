## The CPU world of rb-phys: a 3D world of spheres, boxes, capsules and static meshes, with
## characters (move and slide), continuous collision for `bullet` bodies, a history of
## batches and poses, snapshots and corrections. `run` is a pure function of the world and
## one batch, with a fixed order of operations, so it gives the same bits on every target.
##
## | Part | How |
## | --- | --- |
## | broad phase | the bounds of each body, sorted by their low x, then a sweep |
## | contacts | `Collide`, with a margin: a gap below it is a contact, so a contact at rest stays |
## | solver | sequential impulses, 8 passes, friction 0.5, no bounce |
## | sleep | a dynamic body that is slow for 60 steps; a contact with a moving body wakes it |
## | `Move` | (dx, dz): the speed of a character in m/s; dy: the speed of a jump from the ground |
## | `Mesh` | static: a mesh body never moves, whatever its kind |
## | `correct` | restore step n, run the kept batches of n + 1 to now - 1, then the batch of now |
import math.Math
import math.Quat
import math.Vec3
import phys.Cast
import phys.Hash
import phys.Phys
import phys.Snapshot
import phys.Wire
import Collide
import Mesh

CpuWorld :: {
	setup : Wire.Setup,
	meshes : Mesh.Table,
	step : U64,
	bodies : List(CpuWorld.Slot),
	order : List(CpuWorld.Entry),
	solv : List(CpuWorld.Solv),
	contacts : List(CpuWorld.Contact),
	scratch : List(Collide.Contact),
	touch : List(CpuWorld.Touch),
	fresh : List(CpuWorld.Touch),
	asks : List({ id : U32, ask : Phys.Ask }),
	kept : List({ step : U64, batch : List(U8) }),
	past : List({ step : U64, bodies : List(CpuWorld.Past) }),
	kicks : List(CpuWorld.Kick),
}.{

	## A `Kick` drive of a batch, applied after its other records.
	Kick : { slot : U32, gen : U32, drive : Phys.Drive }

	## One body slot. `kind`: 0 static, 1 kinematic, 2 dynamic, 3 character (as on the wire).
	## `act`: the body moves in this step (set before the contacts). The fields from `force`
	## to `cut_n` hold the drives of one step.
	Slot : {
		live : Bool,
		gen : U32,
		kind : U32,
		shape : Phys.Shape,
		material : U32,
		layer : U32,
		mask : U32,
		report : Bool,
		bullet : Bool,
		p : Vec3.Vec3,
		q : Quat.Quat,
		v : Vec3.Vec3,
		w : Vec3.Vec3,
		inv_m : F32,
		inv_i : Vec3.Vec3,
		asleep : Bool,
		still : U32,
		act : Bool,
		ground : Bool,
		fall : F32,
		lo : Vec3.Vec3,
		hi : Vec3.Vec3,
		force : Vec3.Vec3,
		aim : Vec3.Vec3,
		aim_force : F32,
		aiming : Bool,
		walk : Vec3.Vec3,
		jump : Bool,
		placed : Bool,
		goal_p : Vec3.Vec3,
		goal_q : Quat.Quat,
		cut : F32,
		cut_n : Vec3.Vec3,
	}

	## A body in the broad phase: its bounds and what the sweep tests before it reads the body.
	Entry : { slot : U32, x : F32, lo : Vec3.Vec3, hi : Vec3.Vec3, act : Bool, layer : U32, mask : U32 }

	## The velocities of a body in the solver, and its inverse mass and world inertia.
	Solv : { v : Vec3.Vec3, w : Vec3.Vec3, inv_m : F32, ii : CpuWorld.Sym }

	## A symmetric 3 by 3 matrix.
	Sym : { xx : F32, xy : F32, xz : F32, yy : F32, yz : F32, zz : F32 }

	Contact : {
		a : U32,
		b : U32,
		ra : Vec3.Vec3,
		rb : Vec3.Vec3,
		n : Vec3.Vec3,
		t1 : Vec3.Vec3,
		t2 : Vec3.Vec3,
		mn : F32,
		mt1 : F32,
		mt2 : F32,
		vmin : F32,
		jn : F32,
		jt1 : F32,
		jt2 : F32,
	}

	## Two bodies in contact, a below b, for events. `first`, `count`: their solver contacts.
	Touch : { a : U32, ga : U32, b : U32, gb : U32, first : U32, count : U32, impulse : F32 }

	## A body in the pose history, for `Past` asks.
	Past : { slot : U32, gen : U32, layer : U32, shape : Phys.Shape, pose : Phys.Pose }

	name : Str
	name = "rb-phys-cpu"

	## Counts changes of results; part of a lockstep handshake and of the private block.
	version : U32
	version = 1

	caps : Phys.Caps
	caps = {
		name: CpuWorld.name,
		version: CpuWorld.version,
		determinism: Exact,
		dims3: True,
		shapes: [Sphere, Box, Capsule, Mesh],
		character: True,
		bullet: True,
		history: 64,
		min_latency: 1,
		capacity: 4096,
		restore: True,
		readback_bytes: 0,
	}

	## An empty world with these meshes. The Setup record of batch 1 gives its size.
	new : List(Mesh.Source) -> CpuWorld
	new = |sources| {
		setup: {
			capacity: 0,
			dims: D3,
			step_ns: 16666667,
			gravity: { x: 0.0, y: -9.81, z: 0.0 },
			history: 0,
			hash_every: 0,
			out: { poses: All, velocities: False },
			events: PerSlot,
			events_cap: 256,
			asks_cap: 64,
		},
		meshes: Mesh.table(sources),
		step: 0,
		bodies: [],
		order: [],
		solv: [],
		contacts: List.with_capacity(1024),
		scratch: List.with_capacity(64),
		touch: List.with_capacity(256),
		fresh: List.with_capacity(256),
		asks: List.with_capacity(64),
		kept: [],
		past: [],
		kicks: List.with_capacity(64),
	}

	## The last step that ran.
	now : CpuWorld -> U64
	now = |w| w.step

	## Run the batch of one step and append its result to `out`. A batch with a `Correct`
	## record appends the results of every step that runs again, then that of this step.
	run : CpuWorld, List(U8), Wire.Writer -> (CpuWorld, Wire.Writer)
	run = |world, batch, out|
		match Wire.batch_head(batch) {
			Err(_) => (world, out)
			Ok(head) => {
				(w1, o1) =
					match correction(batch) {
						Ok(c) => CpuWorld.again(world, batch.sublist({ start: c.at, len: c.len }), c.step, head.step, head.epoch, out)
						Err(_) => (world, out)
					}
				CpuWorld.once(w1, batch, head.step, head.epoch, False, o1)
			}
		}

	## Restore the snapshot of step n, then run the kept batches of n + 1 to `now` - 1.
	again : CpuWorld, List(U8), U64, U64, U32, Wire.Writer -> (CpuWorld, Wire.Writer)
	again = |world, data, n, upto, epoch, out|
		match CpuWorld.restore(world, data) {
			Err(_) => (world, out)
			Ok(restored) => {
				var $w = restored
				var $out = out
				var $k = n + 1
				var $more = True
				while $more and $k < upto {
					{ setup, meshes, step, bodies, order, solv, contacts, scratch, touch, fresh, asks, kept, past, kicks } = $w
					rows = kept.len()
					row = if (rows == 0) 0 else $k % rows
					match kept.replace(row, { step: 0, batch: [] }) {
						Ok({ list, prev }) =>
							if prev.step == $k {
								w2 = { setup, meshes, step, bodies, order, solv, contacts, scratch, touch, fresh, asks, kept: list, past, kicks }
								(w3, o3) = CpuWorld.once(w2, prev.batch, $k, epoch, True, $out)
								$w = w3
								$out = o3
								$k = $k + 1
							} else {
								$w = { setup, meshes, step, bodies, order, solv, contacts, scratch, touch, fresh, asks, kept: list.set(row, prev) ?? [], past, kicks }
								$more = False
							}
						Err(_) => {
							$w = { setup, meshes, step, bodies, order, solv, contacts, scratch, touch, fresh, asks, kept: [], past, kicks }
							$more = False
						}
					}
				}
				($w, $out)
			}
		}

	## One step: the records, characters, velocities, contacts, the solver, bullets, positions,
	## sleep; then the result. `replay`: a step that runs again (no snapshot is written).
	once : CpuWorld, List(U8), U64, U32, Bool, Wire.Writer -> (CpuWorld, Wire.Writer)
	once = |world, batch, n, epoch, replay, out| {
		{ setup: setup0, meshes, step: _, bodies: bodies0, order: order0, solv: solv0, contacts: contacts0, scratch: scratch0, touch, fresh: fresh0, asks: asks0, kept: kept0, past: past0, kicks: kicks0 } = world
		read = read_batch({ setup: setup0, bodies: bodies0, order: order0, solv: solv0, kept: kept0, past: past0, asks: asks0.clear(), kicks: kicks0.clear(), meshes }, batch, replay)
		{ setup, bodies: bodies1, order: order1, solv: solv1, kept: kept1, past: past1, asks, kicks, ticket } = read
		dt = setup.step_ns.to_f32() / 1000000000.0
		lock = setup.dims == D2
		(bodies2, scratch1) = characters(bodies1, scratch0, meshes, setup.gravity, dt, lock)
		bodies3 = prepare(bodies2, meshes, setup.gravity, dt, lock)
		order2 = sort_order(order1, bodies3)
		swept = sweep({ bodies: bodies3, order: order2, contacts: contacts0.clear(), scratch: scratch1, fresh: fresh0.clear(), meshes, dt })
		{ bodies: bodies4, order: order3, contacts: contacts1, scratch: scratch2, fresh: fresh1 } = swept
		fresh2 = carry(fresh1, touch, bodies4)
		(solv2, contacts2) = solve(build_solv(solv1, bodies4), contacts1, lock)
		bodies5 = bullets(take_velocities(bodies4, solv2), meshes, dt)
		bodies6 = integrate(bodies5, dt)
		fresh3 = sorted(impulses(fresh2, contacts2))
		# The result.
		hash = if (Hash.due(n, setup.hash_every)) hash_of(bodies6) else 0
		o1 = write_poses(out.begin(n, epoch, hash), bodies6, setup.out)
		o2 = write_events(o1, touch, fresh3, setup.events_cap.to_u64())
		o3 = write_answers(o2, asks, bodies6, past1, meshes)
		kept2 = keep_batch(kept1, n, batch)
		past2 = keep_poses(past1, n, bodies6)
		world2 = { setup, meshes, step: n, bodies: bodies6, order: order3, solv: solv2, contacts: contacts2, scratch: scratch2, touch: fresh3, fresh: touch, asks, kept: kept2, past: past2, kicks }
		if ticket != 0 and !replay {
			snap = CpuWorld.snapshot(world2)
			(world2, o3.snapshot(ticket, snap).end())
		} else {
			(world2, o3.end())
		}
	}

	## The state after the last step, as a snapshot with the private block of this backend.
	snapshot : CpuWorld -> List(U8)
	snapshot = |w| {
		var $list = []
		var $private = Wire.put([], 0)
		var $count = 0.U32
		var $i = 0.U64
		while $i < w.bodies.len() {
			b = w.bodies.get($i) ?? vacant
			if b.live {
				kind = if (b.kind == 0) Static else if (b.kind == 1) Kinematic else if (b.kind == 2) Dynamic else Character
				$list = $list.append({
					slot: $i.to_u32_wrap(),
					gen: b.gen,
					kind,
					shape: b.shape,
					material: b.material,
					layer: b.layer,
					mask: b.mask,
					report: b.report,
					bullet: b.bullet,
					pose: pose_of(b),
					velocity: velocity_of(b),
					asleep: b.asleep,
				})
				$private = Wire.put_f32(Wire.put(Wire.put(Wire.put($private, $i.to_u32_wrap()), b.still), if (b.ground) 1 else 0), b.fall)
				$count = $count + 1
			}
			$i = $i + 1
		}
		var $p = Wire.patch($private, 0, $count)
		$p = Wire.put($p, w.touch.len().to_u32_wrap())
		for t in w.touch {
			$p = Wire.put(Wire.put(Wire.put(Wire.put($p, t.a), t.ga), t.b), t.gb)
		}
		Snapshot.encode({ step: w.step, bodies: $list, private: Private({ backend: CpuWorld.name, version: CpuWorld.version, bytes: $p }) })
	}

	## The world of a snapshot, with the meshes and config of `w`. The private block of
	## another backend or version is ignored: then the next contacts start new.
	restore : CpuWorld, List(U8) -> Try(CpuWorld, [BadSnapshot])
	restore = |w, data| {
		s = Snapshot.decode(data)?
		{ setup, meshes, step: _, bodies: _, order, solv, contacts, scratch, touch: _, fresh, asks, kept, past, kicks } = w
		var $bodies = List.repeat(vacant, setup.capacity.to_u64())
		for sb in s.bodies {
			kind = match sb.kind {
				Static => 0
				Kinematic => 1
				Dynamic => 2
				Character => 3
			}
			spec = { kind: sb.kind, shape: sb.shape, material: sb.material, layer: sb.layer, mask: sb.mask, report: sb.report, bullet: sb.bullet, at: sb.pose }
			b0 = spawned(meshes, spec, sb.gen, setup.dims == D2)
			v = sb.velocity
			b = { ..b0, kind, v: { x: v.vx, y: v.vy, z: v.vz }, w: { x: v.wx, y: v.wy, z: v.wz }, asleep: sb.asleep }
			$bodies = $bodies.set(sb.slot.to_u64(), b) ?? []
		}
		var $touch = []
		match Snapshot.private_for(s, CpuWorld.name, CpuWorld.version) {
			Ok(p) => {
				count = Wire.word_at(p, 0).to_u64()
				var $i = 0.U64
				while $i < count {
					at = 4 + $i * 16
					slot = Wire.word_at(p, at).to_u64()
					match $bodies.get(slot) {
						Ok(b) => {
							$bodies = $bodies.set(slot, { ..b, still: Wire.word_at(p, at + 4), ground: Wire.word_at(p, at + 8) != 0, fall: Wire.f32_at(p, at + 12) }) ?? []
						}
						Err(_) => {}
					}
					$i = $i + 1
				}
				t_at = 4 + count * 16
				pairs = Wire.word_at(p, t_at).to_u64()
				$i = 0
				while $i < pairs {
					at = t_at + 4 + $i * 16
					$touch = $touch.append({ a: Wire.word_at(p, at), ga: Wire.word_at(p, at + 4), b: Wire.word_at(p, at + 8), gb: Wire.word_at(p, at + 12), first: 0, count: 0, impulse: 0.0 })
					$i = $i + 1
				}
			}
			Err(_) => {}
		}
		Ok({ setup, meshes, step: s.step, bodies: $bodies, order, solv, contacts, scratch, touch: $touch, fresh, asks, kept, past, kicks })
	}
}

V : Vec3.Vec3

Q : Quat.Quat

ex : V
ex = { x: 1.0, y: 0.0, z: 0.0 }

ey : V
ey = { x: 0.0, y: 1.0, z: 0.0 }

ez : V
ez = { x: 0.0, y: 0.0, z: 1.0 }

zero : V
zero = Vec3.zero

kind_static : U32
kind_static = 0

kind_kinematic : U32
kind_kinematic = 1

kind_dynamic : U32
kind_dynamic = 2

kind_character : U32
kind_character = 3

## Solver passes, friction, and the share of a penetration that one step removes.
passes : U64
passes = 8

friction : F32
friction = 0.5

push_back : F32
push_back = 0.2

slop : F32
slop = 0.005

## The most speculative gap of a contact, in m.
ahead : F32
ahead = 0.1

## A dynamic body slower than this (squared, m/s and rad/s) for `sleep_steps` steps sleeps.
slow : F32
slow = 0.0025

sleep_steps : U32
sleep_steps = 60

vacant : CpuWorld.Slot
vacant = {
	live: False,
	gen: 0,
	kind: 0,
	shape: Sphere({ r: 0.0 }),
	material: 0,
	layer: 0,
	mask: 0,
	report: False,
	bullet: False,
	p: zero,
	q: Quat.identity,
	v: zero,
	w: zero,
	inv_m: 0.0,
	inv_i: zero,
	asleep: False,
	still: 0,
	act: False,
	ground: False,
	fall: 0.0,
	lo: zero,
	hi: zero,
	force: zero,
	aim: zero,
	aim_force: 0.0,
	aiming: False,
	walk: zero,
	jump: False,
	placed: False,
	goal_p: zero,
	goal_q: Quat.identity,
	cut: 1.0,
	cut_n: zero,
}

no_entry : CpuWorld.Entry
no_entry = { slot: 0, x: F32.infinity, lo: zero, hi: zero, act: False, layer: 0, mask: 0 }

no_solv : CpuWorld.Solv
no_solv = { v: zero, w: zero, inv_m: 0.0, ii: { xx: 0.0, xy: 0.0, xz: 0.0, yy: 0.0, yz: 0.0, zz: 0.0 } }

pose_of : CpuWorld.Slot -> Phys.Pose
pose_of = |b| { x: b.p.x, y: b.p.y, z: b.p.z, qx: b.q.x, qy: b.q.y, qz: b.q.z, qw: b.q.w }

velocity_of : CpuWorld.Slot -> Phys.Velocity
velocity_of = |b| { vx: b.v.x, vy: b.v.y, vz: b.v.z, wx: b.w.x, wy: b.w.y, wz: b.w.z }

## The last `Correct` record of a batch.
correction : List(U8) -> Try({ step : U64, at : U64, len : U64 }, [NoCorrection])
correction = |batch| {
	var $found = Err(NoCorrection)
	var $at = Wire.first_record
	var $more = True
	while $more {
		match Wire.next(batch, $at) {
			Next(Correct(c), end) => {
				$found = Ok(c)
				$at = end
			}
			Next(_, end) => {
				$at = end
			}
			_ => {
				$more = False
			}
		}
	}
	$found
}

## Mass is the volume of the 3D shape (density 1); in 2D (`flat`) a box has depth 1. Static,
## kinematic and character bodies and meshes do not move by impulses.
mass_of : Phys.Shape, U32, Bool -> (F32, V)
mass_of = |shape, kind, flat| {
	pi = 3.1415927
	(m, ix, iy, iz) =
		match shape {
			Sphere(s) => {
				mass = 4.0 / 3.0 * pi * s.r * s.r * s.r
				i = 0.4 * mass * s.r * s.r
				(mass, i, i, i)
			}
			Box(h) => {
				hz = if (flat) 0.5 else h.hz
				mass = 8.0 * h.hx * h.hy * hz
				(mass, mass / 3.0 * (h.hy * h.hy + hz * hz), mass / 3.0 * (h.hx * h.hx + hz * hz), mass / 3.0 * (h.hx * h.hx + h.hy * h.hy))
			}
			Capsule(c) => {
				r2 = c.r * c.r
				m_cyl = pi * r2 * 2.0 * c.half
				m_cap = 4.0 / 3.0 * pi * r2 * c.r
				side = m_cyl * (3.0 * r2 + 4.0 * c.half * c.half) / 12.0 + m_cap * (0.4 * r2 + c.half * c.half)
				(m_cyl + m_cap, side, 0.5 * m_cyl * r2 + 0.4 * m_cap * r2, side)
			}
			_ => (0.0, 0.0, 0.0, 0.0)
		}
	inv = |x| if (x > 0.0) 1.0 / x else 0.0
	if kind != kind_dynamic or m <= 0.0 {
		(0.0, zero)
	} else {
		(inv(m), { x: inv(ix), y: inv(iy), z: inv(iz) })
	}
}

is_mesh : Phys.Shape -> Bool
is_mesh = |s|
	match s {
		Mesh(_) => True
		_ => False
	}

## A new body from its spec.
spawned : Mesh.Table, Phys.Spec, U32, Bool -> CpuWorld.Slot
spawned = |meshes, spec, gen, flat| {
	kind0 = match spec.kind {
		Static => kind_static
		Kinematic => kind_kinematic
		Dynamic => kind_dynamic
		Character => kind_character
	}
	kind = if (is_mesh(spec.shape)) kind_static else kind0
	(inv_m, inv_i) = mass_of(spec.shape, kind, flat)
	p = { x: spec.at.x, y: spec.at.y, z: spec.at.z }
	q = { x: spec.at.qx, y: spec.at.qy, z: spec.at.qz, w: spec.at.qw }
	(lo, hi) = Collide.bounds(meshes, spec.shape, p, q)
	{ ..vacant, live: True, gen, kind, shape: spec.shape, material: spec.material, layer: spec.layer, mask: spec.mask, report: spec.report, bullet: spec.bullet, p, q, inv_m, inv_i, lo, hi }
}

overlaps : V, V, V, V -> Bool
overlaps = |lo_a, hi_a, lo_b, hi_b| lo_a.x <= hi_b.x and hi_a.x >= lo_b.x and lo_a.y <= hi_b.y and hi_a.y >= lo_b.y and lo_a.z <= hi_b.z and hi_a.z >= lo_b.z

## Wake the sleeping dynamic bodies whose bounds touch these, as their support may be gone.
wake_around : List(CpuWorld.Slot), V, V -> List(CpuWorld.Slot)
wake_around = |bodies, lo0, hi0| {
	m = { x: Collide.margin, y: Collide.margin, z: Collide.margin }
	lo = Vec3.sub(lo0, m)
	hi = Vec3.add(hi0, m)
	var $bodies = bodies
	var $i = 0.U64
	while $i < $bodies.len() {
		b = $bodies.get($i) ?? vacant
		if b.live and b.asleep and overlaps(lo, hi, b.lo, b.hi) {
			$bodies = $bodies.set($i, { ..b, asleep: False, still: 0 }) ?? []
		}
		$i = $i + 1
	}
	$bodies
}

Read : {
	setup : Wire.Setup,
	bodies : List(CpuWorld.Slot),
	order : List(CpuWorld.Entry),
	solv : List(CpuWorld.Solv),
	kept : List({ step : U64, batch : List(U8) }),
	past : List({ step : U64, bodies : List(CpuWorld.Past) }),
	asks : List({ id : U32, ask : Phys.Ask }),
	kicks : List(CpuWorld.Kick),
	meshes : Mesh.Table,
}

## Apply the records of a batch. `Setup` sizes the tables (a second one keeps the bodies).
read_batch : Read, List(U8), Bool -> { setup : Wire.Setup, bodies : List(CpuWorld.Slot), order : List(CpuWorld.Entry), solv : List(CpuWorld.Solv), kept : List({ step : U64, batch : List(U8) }), past : List({ step : U64, bodies : List(CpuWorld.Past) }), asks : List({ id : U32, ask : Phys.Ask }), kicks : List(CpuWorld.Kick), ticket : U32 }
read_batch = |r, batch, replay| {
	{ setup: setup0, bodies: bodies0, order: order0, solv: solv0, kept: kept0, past: past0, asks: asks0, kicks: kicks0, meshes } = r
	var $setup = setup0
	var $bodies = bodies0
	var $order = order0
	var $solv = solv0
	var $kept = kept0
	var $past = past0
	var $asks = asks0
	var $ticket = 0.U32
	# Kicks come after the other records, so a `Place` of the same step does not stop them. The
	# list of the world keeps its room from step to step.
	var $kicks = kicks0
	var $at = Wire.first_record
	var $more = True
	while $more {
		match Wire.next(batch, $at) {
			Next(record, end) => {
				$at = end
				match record {
					Setup(s) => {
						$setup = s
						cap = s.capacity.to_u64()
						if $bodies.len() != cap {
							$bodies = List.repeat(vacant, cap)
							$order = List.repeat(no_entry, cap).map_with_index(|e, i| { ..e, slot: i.to_u32_wrap() })
							$solv = List.repeat(no_solv, cap)
						}
						rows = s.history.to_u64()
						if $kept.len() != rows {
							$kept = List.repeat({ step: 0, batch: [] }, rows)
							$past = List.repeat({ step: 0, bodies: [] }, rows)
						}
					}
					Spawn(s) => {
						slot = s.slot.to_u64()
						if slot < $bodies.len() {
							$bodies = $bodies.set(slot, spawned(meshes, s.spec, s.gen, $setup.dims == D2)) ?? []
						}
					}
					Remove(x) => {
						b = $bodies.get(x.slot.to_u64()) ?? vacant
						if b.live and b.gen == x.gen {
							$bodies = wake_around($bodies.set(x.slot.to_u64(), { ..b, live: False }) ?? [], b.lo, b.hi)
						}
					}
					Drive(d) => {
						b = $bodies.get(d.slot.to_u64()) ?? vacant
						if b.live and b.gen == d.gen {
							match d.drive {
								Kick(_) => {
									$kicks = $kicks.append(d)
								}
								_ => {
									$bodies = drive($bodies, d.slot.to_u64(), b, d.drive, meshes)
								}
							}
						}
					}
					Ask(a) => {
						if $asks.len() < $setup.asks_cap.to_u64() {
							$asks = $asks.append(a)
						}
					}
					Snapshot(ticket) => {
						if !replay {
							$ticket = ticket
						}
					}
					Correct(_) => {}
					Unknown(_) => {}
				}
			}
			_ => {
				$more = False
			}
		}
	}
	for d in $kicks {
		b = $bodies.get(d.slot.to_u64()) ?? vacant
		if b.live and b.gen == d.gen {
			$bodies = drive($bodies, d.slot.to_u64(), b, d.drive, meshes)
		}
	}
	{ setup: $setup, bodies: $bodies, order: $order, solv: $solv, kept: $kept, past: $past, asks: $asks, kicks: $kicks, ticket: $ticket }
}

## One drive on a live body. A dynamic body wakes.
drive : List(CpuWorld.Slot), U64, CpuWorld.Slot, Phys.Drive, Mesh.Table -> List(CpuWorld.Slot)
drive = |bodies, slot, b0, what, meshes| {
	b = if (b0.kind == kind_dynamic) { ..b0, asleep: False, still: 0 } else b0
	match what {
		Push(f) => bodies.set(slot, { ..b, force: Vec3.add(b.force, { x: f.fx, y: f.fy, z: f.fz }) }) ?? []
		Kick(i) => bodies.set(slot, { ..b, v: Vec3.add(b.v, Vec3.scale({ x: i.ix, y: i.iy, z: i.iz }, b.inv_m)) }) ?? []
		Aim(a) => bodies.set(slot, { ..b, aim: { x: a.vx, y: a.vy, z: a.vz }, aim_force: a.max_force, aiming: True }) ?? []
		Move(m) => bodies.set(slot, { ..b, walk: { x: m.dx, y: m.dy, z: m.dz }, jump: m.jump }) ?? []
		Place(pose) => {
			p = { x: pose.x, y: pose.y, z: pose.z }
			q = { x: pose.qx, y: pose.qy, z: pose.qz, w: pose.qw }
			if b.kind == kind_kinematic {
				bodies.set(slot, { ..b, placed: True, goal_p: p, goal_q: q }) ?? []
			} else if is_mesh(b.shape) and b.kind == kind_static {
				# A mesh moves only as a static body: at once.
				(lo, hi) = Collide.bounds(meshes, b.shape, p, q)
				wake_around(bodies.set(slot, { ..b, p, q, lo, hi }) ?? [], b.lo, b.hi)
			} else {
				(lo, hi) = Collide.bounds(meshes, b.shape, p, q)
				fall = if (b.kind == kind_character) 0.0 else b.fall
				wake_around(bodies.set(slot, { ..b, p, q, v: zero, w: zero, lo, hi, fall }) ?? [], b.lo, b.hi)
			}
		}
	}
}

## The radius that a body cannot pass in one move: for steps of characters and bullets.
thin : Phys.Shape -> F32
thin = |s|
	match s {
		Sphere(x) => x.r
		Capsule(c) => c.r
		Box(h) => h.hx.min(h.hy).min(h.hz)
		_ => 0.0
	}

## Move and slide: each character moves by its walk, its fall and its jump in steps of at
## most half its radius, and after each step leaves the bodies that it is in. A dynamic
## body is also pushed by the contact solver. A contact whose normal points up (more than 0.7) is ground.
characters : List(CpuWorld.Slot), List(Collide.Contact), Mesh.Table, V, F32, Bool -> (List(CpuWorld.Slot), List(Collide.Contact))
characters = |bodies, scratch, meshes, gravity, dt, lock| {
	var $bodies = bodies
	var $scratch = scratch
	var $i = 0.U64
	while $i < $bodies.len() {
		b = $bodies.get($i) ?? vacant
		if b.live and b.kind == kind_character {
			vy = if (b.jump and b.ground) b.walk.y else b.fall + gravity.y * dt
			motion = { x: b.walk.x * dt, y: vy * dt, z: if (lock) 0.0 else b.walk.z * dt }
			r = thin(b.shape).max(0.01)
			len = Vec3.length(motion)
			var $parts = 1.U64
			while $parts < 8 and $parts.to_f32() * r * 0.5 < len {
				$parts = $parts + 1
			}
			part = Vec3.scale(motion, 1.0 / $parts.to_f32())
			var $p = b.p
			var $ground = False
			var $roof = False
			var $k = 0.U64
			while $k < $parts {
				$p = Vec3.add($p, part)
				var $pass = 0.U64
				while $pass < 3 {
					got = slide($bodies, $i, b, $p, $scratch, meshes)
					$p = got.p
					$scratch = got.scratch
					$ground = $ground or got.ground
					$roof = $roof or got.roof
					$pass = $pass + 1
				}
				$k = $k + 1
			}
			fall =
				if $ground {
					if (vy < 0.0) 0.0 else vy
				} else if $roof {
					vy.min(0.0)
				} else {
					vy
				}
			v = Vec3.scale(Vec3.sub($p, b.p), 1.0 / dt)
			(lo, hi) = Collide.bounds(meshes, b.shape, $p, b.q)
			$bodies = $bodies.set($i, { ..b, p: $p, v, w: zero, ground: $ground, fall, lo, hi }) ?? []
		}
		$i = $i + 1
	}
	($bodies, $scratch)
}

## One pass out of the bodies that character i at p is in: the deepest contact of each body.
slide : List(CpuWorld.Slot), U64, CpuWorld.Slot, V, List(Collide.Contact), Mesh.Table -> { p : V, scratch : List(Collide.Contact), ground : Bool, roof : Bool }
slide = |bodies, i, c, p0, scratch, meshes| {
	(lo0, hi0) = Collide.bounds(meshes, c.shape, p0, c.q)
	m = { x: Collide.margin, y: Collide.margin, z: Collide.margin }
	lo = Vec3.sub(lo0, m)
	hi = Vec3.add(hi0, m)
	var $p = p0
	var $scratch = scratch
	var $ground = False
	var $roof = False
	var $j = 0.U64
	while $j < bodies.len() {
		o = bodies.get($j) ?? vacant
		if $j != i and o.live and filter(c, o) and overlaps(lo, hi, o.lo, o.hi) {
			$scratch = Collide.pair($scratch.clear(), meshes, Collide.margin, c.shape, $p, c.q, o.shape, o.p, o.q)
			var $deep = { point: zero, normal: ey, depth: -F32.infinity }
			for x in $scratch {
				if x.depth > $deep.depth {
					$deep = x
				}
			}
			if $deep.depth > -Collide.margin {
				# The normal points from the character into the body.
				up = -$deep.normal.y
				$ground = $ground or up > 0.7
				$roof = $roof or up < -0.7
				if $deep.depth > 0.0 {
					$p = Vec3.sub($p, Vec3.scale($deep.normal, $deep.depth))
				}
			}
		}
		$j = $j + 1
	}
	{ p: $p, scratch: $scratch, ground: $ground, roof: $roof }
}

## The two bodies may touch: each one's mask has a bit of the other's layer.
filter : CpuWorld.Slot, CpuWorld.Slot -> Bool
filter = |a, b| a.mask.bitwise_and(b.layer) != 0 and b.mask.bitwise_and(a.layer) != 0

locked : V, Bool -> V
locked = |v, lock| if (lock) { ..v, z: 0.0 } else v

spin_locked : V, Bool -> V
spin_locked = |w, lock| if (lock) { x: 0.0, y: 0.0, z: w.z } else w

## Velocities from gravity and drives, the velocity of a placed kinematic body, the bounds
## (with the margin and the motion of this step), and `act`.
prepare : List(CpuWorld.Slot), Mesh.Table, V, F32, Bool -> List(CpuWorld.Slot)
prepare = |bodies, meshes, gravity, dt, lock| {
	var $bodies = bodies
	var $i = 0.U64
	while $i < $bodies.len() {
		b0 = $bodies.get($i) ?? vacant
		if b0.live {
			b =
				if b0.kind == kind_kinematic {
					if b0.placed {
						v = Vec3.scale(Vec3.sub(b0.goal_p, b0.p), 1.0 / dt)
						d0 = Quat.mul(b0.goal_q, Quat.conjugate(b0.q))
						d = if (d0.w < 0.0) { x: -d0.x, y: -d0.y, z: -d0.z, w: -d0.w } else d0
						{ ..b0, v, w: Vec3.scale({ x: d.x, y: d.y, z: d.z }, 2.0 / dt) }
					} else {
						{ ..b0, v: zero, w: zero }
					}
				} else if b0.kind == kind_dynamic and !b0.asleep {
					accel = Vec3.add(gravity, Vec3.scale(b0.force, b0.inv_m))
					v1 = Vec3.add(b0.v, Vec3.scale(accel, dt))
					v2 =
						if b0.aiming {
							dv = Vec3.sub(b0.aim, v1)
							len = Vec3.length(dv)
							most = b0.aim_force * dt * b0.inv_m
							Vec3.add(v1, if (len > most and len > 0.0) Vec3.scale(dv, most / len) else dv)
						} else {
							v1
						}
					{ ..b0, v: locked(v2, lock), w: spin_locked(b0.w, lock) }
				} else {
					b0
				}
			(lo0, hi0) = Collide.bounds(meshes, b.shape, b.p, b.q)
			step = Vec3.scale(b.v, dt)
			m = Collide.margin
			lo = { x: lo0.x - m + step.x.min(0.0), y: lo0.y - m + step.y.min(0.0), z: lo0.z - m + step.z.min(0.0) }
			hi = { x: hi0.x + m + step.x.max(0.0), y: hi0.y + m + step.y.max(0.0), z: hi0.z + m + step.z.max(0.0) }
			act =
				if b.kind == kind_dynamic {
					!b.asleep
				} else if b.kind == kind_character {
					True
				} else if b.kind == kind_kinematic {
					b.placed
				} else {
					False
				}
			$bodies = $bodies.set($i, { ..b, lo, hi, act }) ?? []
		}
		$i = $i + 1
	}
	$bodies
}

## Insertion sort of the slots by (low x, slot); dead slots go last. In place, and fast for
## the order of the step before.
sort_order : List(CpuWorld.Entry), List(CpuWorld.Slot) -> List(CpuWorld.Entry)
sort_order = |order, bodies| {
	var $order = order
	var $i = 0.U64
	while $i < $order.len() {
		e = $order.get($i) ?? no_entry
		b = bodies.get(e.slot.to_u64()) ?? vacant
		$order = $order.set($i, { slot: e.slot, x: if (b.live) b.lo.x else F32.infinity, lo: b.lo, hi: b.hi, act: b.act, layer: b.layer, mask: b.mask }) ?? []
		$i = $i + 1
	}
	before = |a, b| a.x < b.x or (a.x == b.x and a.slot < b.slot)
	$i = 1
	while $i < $order.len() {
		e = $order.get($i) ?? no_entry
		var $j = $i
		var $moving = True
		while $moving and $j > 0 {
			prev = $order.get($j - 1) ?? e
			if before(e, prev) {
				$order = $order.set($j, prev) ?? []
				$j = $j - 1
			} else {
				$moving = False
			}
		}
		if $j != $i {
			$order = $order.set($j, e) ?? []
		}
		$i = $i + 1
	}
	$order
}

Sweep : {
	bodies : List(CpuWorld.Slot),
	order : List(CpuWorld.Entry),
	contacts : List(CpuWorld.Contact),
	scratch : List(Collide.Contact),
	fresh : List(CpuWorld.Touch),
	meshes : Mesh.Table,
	dt : F32,
}

## The pairs whose bounds overlap, by the sorted low x; their contacts.
sweep : Sweep -> { bodies : List(CpuWorld.Slot), order : List(CpuWorld.Entry), contacts : List(CpuWorld.Contact), scratch : List(Collide.Contact), fresh : List(CpuWorld.Touch) }
sweep = |s| {
	{ bodies, order, contacts, scratch, fresh, meshes, dt } = s
	var $bodies = bodies
	var $contacts = contacts
	var $scratch = scratch
	var $fresh = fresh
	count = order.len()
	var $i = 0.U64
	var $more = True
	while $more and $i < count {
		ei = order.get($i) ?? no_entry
		if ei.x == F32.infinity {
			$more = False
		} else {
			var $j = $i + 1
			var $inner = True
			while $inner and $j < count {
				ej = order.get($j) ?? no_entry
				if ej.x > ei.hi.x {
					$inner = False
				} else {
					if (ei.act or ej.act) and overlaps(ei.lo, ei.hi, ej.lo, ej.hi) and ei.mask.bitwise_and(ej.layer) != 0 and ej.mask.bitwise_and(ei.layer) != 0 {
						bi = $bodies.get(ei.slot.to_u64()) ?? vacant
						bj = $bodies.get(ej.slot.to_u64()) ?? vacant
						got =
							if ei.slot < ej.slot {
								meet({ bodies: $bodies, contacts: $contacts, scratch: $scratch, fresh: $fresh }, ei.slot, bi, ej.slot, bj, meshes, dt)
							} else {
								meet({ bodies: $bodies, contacts: $contacts, scratch: $scratch, fresh: $fresh }, ej.slot, bj, ei.slot, bi, meshes, dt)
							}
						{ bodies: b2, contacts: c2, scratch: s2, fresh: f2 } = got
						$bodies = b2
						$contacts = c2
						$scratch = s2
						$fresh = f2
					}
					$j = $j + 1
				}
			}
			$i = $i + 1
		}
	}
	{ bodies: $bodies, order, contacts: $contacts, scratch: $scratch, fresh: $fresh }
}

Meet : { bodies : List(CpuWorld.Slot), contacts : List(CpuWorld.Contact), scratch : List(Collide.Contact), fresh : List(CpuWorld.Touch) }

## The contacts of bodies a and b (slot a below slot b). A sleeping body in contact wakes.
## Solver contacts only when one of them is dynamic; a touch for events when one reports.
meet : Meet, U32, CpuWorld.Slot, U32, CpuWorld.Slot, Mesh.Table, F32 -> Meet
meet = |m, sa, a, sb, b, meshes, dt| {
	{ bodies, contacts, scratch, fresh } = m
	dyn_a = a.kind == kind_dynamic
	dyn_b = b.kind == kind_dynamic
	if !dyn_a and !dyn_b and !a.report and !b.report {
		return { bodies, contacts, scratch, fresh }
	}
	# A speculative gap: the bodies may close in by their relative motion in this step, up
	# to `ahead` (a faster body needs `bullet`).
	gap = Collide.margin + (Vec3.length(Vec3.sub(b.v, a.v)) * dt).min(ahead)
	got = Collide.pair(scratch.clear(), meshes, gap, a.shape, a.p, a.q, b.shape, b.p, b.q)
	if got.is_empty() {
		return { bodies, contacts, scratch: got, fresh }
	}
	touching = got.any(|c| c.depth > -Collide.margin)
	wake = |list, slot, x| if (touching and x.kind == kind_dynamic and x.asleep) list.set(slot.to_u64(), { ..x, asleep: False, still: 0 }) ?? [] else list
	bodies2 = wake(wake(bodies, sa, a), sb, b)
	first = contacts.len()
	var $contacts = contacts
	if dyn_a or dyn_b {
		for c in got {
			n = c.normal
			t1 = Vec3.normalize(if (n.x.abs() < 0.57735) Vec3.cross(n, ex) else Vec3.cross(n, ey))
			vmin = if (c.depth < 0.0) c.depth / dt else push_back * (c.depth - slop).max(0.0) / dt
			$contacts = $contacts.append({
				a: sa,
				b: sb,
				ra: Vec3.sub(c.point, a.p),
				rb: Vec3.sub(c.point, b.p),
				n,
				t1,
				t2: Vec3.cross(n, t1),
				mn: 0.0,
				mt1: 0.0,
				mt2: 0.0,
				vmin,
				jn: 0.0,
				jt1: 0.0,
				jt2: 0.0,
			})
		}
	}
	fresh2 =
		if touching and (a.report or b.report) {
			fresh.append({ a: sa, ga: a.gen, b: sb, gb: b.gen, first: first.to_u32_wrap(), count: ($contacts.len() - first).to_u32_wrap(), impulse: 0.0 })
		} else {
			fresh
		}
	{ bodies: bodies2, contacts: $contacts, scratch: got, fresh: fresh2 }
}

## The touches of the step before whose bodies both rest: no pair of them was tested.
carry : List(CpuWorld.Touch), List(CpuWorld.Touch), List(CpuWorld.Slot) -> List(CpuWorld.Touch)
carry = |fresh, touch, bodies| {
	var $fresh = fresh
	for t in touch {
		a = bodies.get(t.a.to_u64()) ?? vacant
		b = bodies.get(t.b.to_u64()) ?? vacant
		if a.live and b.live and a.gen == t.ga and b.gen == t.gb and !a.act and !b.act {
			$fresh = $fresh.append({ ..t, first: 0, count: 0, impulse: 0.0 })
		}
	}
	$fresh
}

## The solver velocities: a moving dynamic body has mass; any other body moves at its own
## velocity, as if it had no end of mass.
build_solv : List(CpuWorld.Solv), List(CpuWorld.Slot) -> List(CpuWorld.Solv)
build_solv = |solv, bodies| {
	var $solv = solv
	var $i = 0.U64
	while $i < bodies.len() {
		b = bodies.get($i) ?? vacant
		s =
			if !b.live {
				no_solv
			} else if b.kind == kind_dynamic and !b.asleep {
				{ v: b.v, w: b.w, inv_m: b.inv_m, ii: world_inertia(b.q, b.inv_i) }
			} else if b.kind == kind_dynamic {
				no_solv
			} else {
				{ ..no_solv, v: b.v, w: b.w }
			}
		$solv = $solv.set($i, s) ?? []
		$i = $i + 1
	}
	$solv
}

## R diag(d) R^T, R the rotation of q.
world_inertia : Q, V -> CpuWorld.Sym
world_inertia = |q, d| {
	c0 = Quat.rotate(ex, q)
	c1 = Quat.rotate(ey, q)
	c2 = Quat.rotate(ez, q)
	{
		xx: d.x * c0.x * c0.x + d.y * c1.x * c1.x + d.z * c2.x * c2.x,
		xy: d.x * c0.x * c0.y + d.y * c1.x * c1.y + d.z * c2.x * c2.y,
		xz: d.x * c0.x * c0.z + d.y * c1.x * c1.z + d.z * c2.x * c2.z,
		yy: d.x * c0.y * c0.y + d.y * c1.y * c1.y + d.z * c2.y * c2.y,
		yz: d.x * c0.y * c0.z + d.y * c1.y * c1.z + d.z * c2.y * c2.z,
		zz: d.x * c0.z * c0.z + d.y * c1.z * c1.z + d.z * c2.z * c2.z,
	}
}

times : CpuWorld.Sym, V -> V
times = |m, v| {
	x: m.xx * v.x + m.xy * v.y + m.xz * v.z,
	y: m.xy * v.x + m.yy * v.y + m.yz * v.z,
	z: m.xz * v.x + m.yz * v.y + m.zz * v.z,
}

## The mass of a contact along `dir`.
mass_along : CpuWorld.Solv, CpuWorld.Solv, V, V, V -> F32
mass_along = |sa, sb, ra, rb, dir| {
	ka = Vec3.dot(dir, Vec3.cross(times(sa.ii, Vec3.cross(ra, dir)), ra))
	kb = Vec3.dot(dir, Vec3.cross(times(sb.ii, Vec3.cross(rb, dir)), rb))
	k = sa.inv_m + sb.inv_m + ka + kb
	if (k > 0.0) 1.0 / k else 0.0
}

## The velocity of b against a at the contact.
relative : CpuWorld.Solv, CpuWorld.Solv, V, V -> V
relative = |sa, sb, ra, rb| Vec3.sub(Vec3.add(sb.v, Vec3.cross(sb.w, rb)), Vec3.add(sa.v, Vec3.cross(sa.w, ra)))

## Impulse p on b at rb, and -p on a at ra.
apply : CpuWorld.Solv, CpuWorld.Solv, V, V, V, Bool -> (CpuWorld.Solv, CpuWorld.Solv)
apply = |sa, sb, ra, rb, p, lock| {
	a = {
		..sa,
		v: locked(Vec3.sub(sa.v, Vec3.scale(p, sa.inv_m)), lock),
		w: spin_locked(Vec3.sub(sa.w, times(sa.ii, Vec3.cross(ra, p))), lock),
	}
	b = {
		..sb,
		v: locked(Vec3.add(sb.v, Vec3.scale(p, sb.inv_m)), lock),
		w: spin_locked(Vec3.add(sb.w, times(sb.ii, Vec3.cross(rb, p))), lock),
	}
	(a, b)
}

## Sequential impulses: the masses of each contact, then `passes` passes over the contacts
## in their order.
solve : List(CpuWorld.Solv), List(CpuWorld.Contact), Bool -> (List(CpuWorld.Solv), List(CpuWorld.Contact))
solve = |solv, contacts, lock| {
	var $contacts = contacts
	var $k = 0.U64
	while $k < $contacts.len() {
		c = $contacts.get($k) ?? no_contact
		sa = solv.get(c.a.to_u64()) ?? no_solv
		sb = solv.get(c.b.to_u64()) ?? no_solv
		$contacts = $contacts.set($k, { ..c, mn: mass_along(sa, sb, c.ra, c.rb, c.n), mt1: mass_along(sa, sb, c.ra, c.rb, c.t1), mt2: mass_along(sa, sb, c.ra, c.rb, c.t2) }) ?? []
		$k = $k + 1
	}
	var $solv = solv
	var $pass = 0.U64
	while $pass < passes {
		$k = 0
		while $k < $contacts.len() {
			c = $contacts.get($k) ?? no_contact
			ia = c.a.to_u64()
			ib = c.b.to_u64()
			sa0 = $solv.get(ia) ?? no_solv
			sb0 = $solv.get(ib) ?? no_solv
			vn = Vec3.dot(relative(sa0, sb0, c.ra, c.rb), c.n)
			jn = (c.jn + c.mn * (c.vmin - vn)).max(0.0)
			(sa1, sb1) = apply(sa0, sb0, c.ra, c.rb, Vec3.scale(c.n, jn - c.jn), lock)
			limit = friction * jn
			v1 = relative(sa1, sb1, c.ra, c.rb)
			jt1 = (c.jt1 - c.mt1 * Vec3.dot(v1, c.t1)).max(-limit).min(limit)
			(sa2, sb2) = apply(sa1, sb1, c.ra, c.rb, Vec3.scale(c.t1, jt1 - c.jt1), lock)
			v2 = relative(sa2, sb2, c.ra, c.rb)
			jt2 = (c.jt2 - c.mt2 * Vec3.dot(v2, c.t2)).max(-limit).min(limit)
			(sa3, sb3) = apply(sa2, sb2, c.ra, c.rb, Vec3.scale(c.t2, jt2 - c.jt2), lock)
			$solv = $solv.set(ia, sa3) ?? []
			$solv = $solv.set(ib, sb3) ?? []
			$contacts = $contacts.set($k, { ..c, jn, jt1, jt2 }) ?? []
			$k = $k + 1
		}
		$pass = $pass + 1
	}
	($solv, $contacts)
}

no_contact : CpuWorld.Contact
no_contact = { a: 0, b: 0, ra: zero, rb: zero, n: ey, t1: ex, t2: ez, mn: 0.0, mt1: 0.0, mt2: 0.0, vmin: 0.0, jn: 0.0, jt1: 0.0, jt2: 0.0 }

## The solved velocities back into the moving dynamic bodies.
take_velocities : List(CpuWorld.Slot), List(CpuWorld.Solv) -> List(CpuWorld.Slot)
take_velocities = |bodies, solv| {
	var $bodies = bodies
	var $i = 0.U64
	while $i < $bodies.len() {
		b = $bodies.get($i) ?? vacant
		if b.live and b.kind == kind_dynamic and !b.asleep {
			s = solv.get($i) ?? no_solv
			$bodies = $bodies.set($i, { ..b, v: s.v, w: s.w }) ?? []
		}
		$i = $i + 1
	}
	$bodies
}

## Continuous collision: a moving `bullet` body that would pass more than half its radius in
## this step casts a sphere of its radius along its motion. It stops at the first body that
## the sphere hits (`cut`), and loses its speed into that body (`integrate`).
bullets : List(CpuWorld.Slot), Mesh.Table, F32 -> List(CpuWorld.Slot)
bullets = |bodies, meshes, dt| {
	var $bodies = bodies
	var $i = 0.U64
	while $i < $bodies.len() {
		b = $bodies.get($i) ?? vacant
		r = thin(b.shape)
		motion = Vec3.scale(b.v, dt)
		len = Vec3.length(motion)
		if b.live and b.bullet and b.kind == kind_dynamic and !b.asleep and len > r * 0.5 {
			dir = Vec3.scale(motion, 1.0 / len)
			var $best = len
			var $normal = zero
			var $j = 0.U64
			while $j < $bodies.len() {
				o = $bodies.get($j) ?? vacant
				if $j != $i and o.live and !o.bullet and filter(b, o) {
					got = sphere_cast(meshes, o, b.p, dir, $best, r)
					match got {
						Hit(h) =>
							if h.t < $best {
								$best = h.t
								$normal = h.normal
							}
						Miss => {}
					}
				}
				$j = $j + 1
			}
			if $best < len {
				$bodies = $bodies.set($i, { ..b, cut: $best / len, cut_n: $normal }) ?? []
			}
		}
		$i = $i + 1
	}
	$bodies
}

## A sphere of radius r from `from` along `dir` against body o: a ray against o grown by r.
sphere_cast : Mesh.Table, CpuWorld.Slot, V, V, F32, F32 -> Cast.Hit
sphere_cast = |meshes, o, from, dir, len, r| {
	pose = pose_of(o)
	match o.shape {
		Sphere(s) => Cast.ray(Sphere({ r: s.r + r }), pose, from, dir, len)
		Capsule(c) => Cast.ray(Capsule({ r: c.r + r, half: c.half }), pose, from, dir, len)
		Box(h) => Cast.ray(Box({ hx: h.hx + r, hy: h.hy + r, hz: h.hz + r }), pose, from, dir, len)
		Mesh(id) =>
			match mesh_ray(meshes, id, o.p, o.q, from, dir, len + r) {
				Hit(h) => {
					back = r / Vec3.dot(dir, h.normal).abs().max(0.1)
					t = (h.t - back).max(0.0)
					Hit({ ..h, t, point: Vec3.add(from, Vec3.scale(dir, t)) })
				}
				Miss => Miss
			}
		Hull(_) => Miss
	}
}

## A ray against the triangles of a mesh body (Moller-Trumbore); the normal faces the ray.
mesh_ray : Mesh.Table, U32, V, Q, V, V, F32 -> Cast.Hit
mesh_ray = |meshes, id, pm, qm, origin, dir, len|
	match Mesh.find(meshes, id) {
		Err(_) => Miss
		Ok(d) => {
			back = Quat.conjugate(qm)
			o = Quat.rotate(Vec3.sub(origin, pm), back)
			l = Quat.rotate(dir, back)
			var $best = len
			var $normal = zero
			var $found = False
			for tri in d.tris {
				e1 = Vec3.sub(tri.b, tri.a)
				e2 = Vec3.sub(tri.c, tri.a)
				h = Vec3.cross(l, e2)
				det = Vec3.dot(e1, h)
				if det.abs() > 0.0000001 {
					f = 1.0 / det
					s = Vec3.sub(o, tri.a)
					u = f * Vec3.dot(s, h)
					qv = Vec3.cross(s, e1)
					v = f * Vec3.dot(l, qv)
					t = f * Vec3.dot(e2, qv)
					if u >= 0.0 and v >= 0.0 and u + v <= 1.0 and t >= 0.0 and t <= $best {
						$best = t
						$normal = if (Vec3.dot(tri.n, l) > 0.0) Vec3.neg(tri.n) else tri.n
						$found = True
					}
				}
			}
			if $found {
				Hit({ t: $best, point: Vec3.add(origin, Vec3.scale(dir, $best)), normal: Quat.rotate($normal, qm) })
			} else {
				Miss
			}
		}
	}

## The nearest point of a mesh body to `centre`, when it is within r.
mesh_overlap : Mesh.Table, U32, V, Q, V, F32 -> Cast.Hit
mesh_overlap = |meshes, id, pm, qm, centre, r|
	match Mesh.find(meshes, id) {
		Err(_) => Miss
		Ok(d) => {
			c = Quat.rotate(Vec3.sub(centre, pm), Quat.conjugate(qm))
			var $best = F32.infinity
			var $point = zero
			var $normal = zero
			for tri in d.tris {
				q = Collide.on_triangle(c, tri.a, tri.b, tri.c)
				dist = Vec3.length(Vec3.sub(c, q))
				if dist < $best {
					$best = dist
					$point = q
					$normal = if (dist > 0.0) Vec3.scale(Vec3.sub(c, q), 1.0 / dist) else tri.n
				}
			}
			if $best <= r {
				Hit({ t: $best, point: Vec3.add(pm, Quat.rotate($point, qm)), normal: Quat.rotate($normal, qm) })
			} else {
				Miss
			}
		}
	}

## Positions from velocities; a placed kinematic body goes to its pose; a dynamic body that
## stays slow falls asleep. The drives of the step end.
integrate : List(CpuWorld.Slot), F32 -> List(CpuWorld.Slot)
integrate = |bodies, dt| {
	var $bodies = bodies
	var $i = 0.U64
	while $i < $bodies.len() {
		b = $bodies.get($i) ?? vacant
		if b.live {
			moved =
				if b.kind == kind_dynamic and !b.asleep {
					p = Vec3.add(b.p, Vec3.scale(b.v, dt * b.cut))
					# A bullet that hit loses its speed into the body.
					into = Vec3.dot(b.v, b.cut_n)
					v = if (b.cut < 1.0 and into < 0.0) Vec3.sub(b.v, Vec3.scale(b.cut_n, into)) else b.v
					spin = Quat.mul({ x: b.w.x, y: b.w.y, z: b.w.z, w: 0.0 }, b.q)
					h = 0.5 * dt
					q = Quat.normalize({ x: b.q.x + spin.x * h, y: b.q.y + spin.y * h, z: b.q.z + spin.z * h, w: b.q.w + spin.w * h })
					still = if (Vec3.dot(v, v) < slow and Vec3.dot(b.w, b.w) < slow) b.still + 1 else 0
					if still >= sleep_steps {
						{ ..b, p, q, v: zero, w: zero, still, asleep: True }
					} else {
						{ ..b, p, q, v, still }
					}
				} else if b.kind == kind_kinematic and b.placed {
					{ ..b, p: b.goal_p, q: b.goal_q }
				} else {
					b
				}
			$bodies = $bodies.set($i, { ..moved, force: zero, aim: zero, aim_force: 0.0, aiming: False, walk: zero, jump: False, placed: False, goal_p: zero, goal_q: Quat.identity, cut: 1.0, cut_n: zero }) ?? []
		}
		$i = $i + 1
	}
	$bodies
}

## The normal impulse of each touch, from its solver contacts.
impulses : List(CpuWorld.Touch), List(CpuWorld.Contact) -> List(CpuWorld.Touch)
impulses = |fresh, contacts| {
	var $fresh = fresh
	var $i = 0.U64
	while $i < $fresh.len() {
		t = $fresh.get($i) ?? { a: 0, ga: 0, b: 0, gb: 0, first: 0, count: 0, impulse: 0.0 }
		if t.count > 0 {
			var $sum = 0.0
			var $k = t.first.to_u64()
			while $k < t.first.to_u64() + t.count.to_u64() {
				$sum = $sum + (contacts.get($k) ?? no_contact).jn
				$k = $k + 1
			}
			$fresh = $fresh.set($i, { ..t, impulse: $sum }) ?? []
		}
		$i = $i + 1
	}
	$fresh
}

before_touch : CpuWorld.Touch, CpuWorld.Touch -> Bool
before_touch = |x, y| x.a < y.a or (x.a == y.a and x.b < y.b)

## By (slot a, slot b); in place for the order that is almost there.
sorted : List(CpuWorld.Touch) -> List(CpuWorld.Touch)
sorted = |list| {
	var $list = list
	var $i = 1.U64
	while $i < $list.len() {
		e = $list.get($i) ?? { a: 0, ga: 0, b: 0, gb: 0, first: 0, count: 0, impulse: 0.0 }
		var $j = $i
		var $moving = True
		while $moving and $j > 0 {
			prev = $list.get($j - 1) ?? e
			if before_touch(e, prev) {
				$list = $list.set($j, prev) ?? []
				$j = $j - 1
			} else {
				$moving = False
			}
		}
		if $j != $i {
			$list = $list.set($j, e) ?? []
		}
		$i = $i + 1
	}
	$list
}

hash_of : List(CpuWorld.Slot) -> U64
hash_of = |bodies| {
	var $h = Hash.start
	var $i = 0.U64
	while $i < bodies.len() {
		b = bodies.get($i) ?? vacant
		if b.live {
			$h = Hash.body($h, $i.to_u32_wrap(), b.gen, pose_of(b), velocity_of(b))
		}
		$i = $i + 1
	}
	$h
}

## Every body of the view set, sleeping ones too, in slot order.
write_poses : Wire.Writer, List(CpuWorld.Slot), Phys.Out -> Wire.Writer
write_poses = |out, bodies, set| {
	if set.poses == NoPoses {
		return out
	}
	only_report = set.poses == Reporting
	var $out = out
	var $i = 0.U64
	while $i < bodies.len() {
		b = bodies.get($i) ?? vacant
		if b.live and (b.report or !only_report) {
			$out = if (set.velocities) $out.moving($i.to_u32_wrap(), pose_of(b), velocity_of(b)) else $out.pose($i.to_u32_wrap(), pose_of(b))
		}
		$i = $i + 1
	}
	$out
}

## Begin, End and Hit from the touches before and now, both sorted, by (slot a, slot b,
## kind). Hit: the first step of a touch with a normal impulse. The first `cap` only.
write_events : Wire.Writer, List(CpuWorld.Touch), List(CpuWorld.Touch), U64 -> Wire.Writer
write_events = |out, old, new, cap| {
	var $out = out
	var $count = 0.U64
	var $i = 0.U64
	var $j = 0.U64
	none = { a: 0, ga: 0, b: 0, gb: 0, first: 0, count: 0, impulse: 0.0 }
	put = |o, c, e| if (c < cap) (o.event(e), c + 1) else (o, c)
	body = |slot, gen| Phys.Body.make(slot, gen)
	while $i < old.len() or $j < new.len() {
		x = old.get($i) ?? none
		y = new.get($j) ?? none
		take_old = $j >= new.len() or ($i < old.len() and before_touch(x, y))
		take_new = $i >= old.len() or ($j < new.len() and before_touch(y, x))
		if take_old {
			(o, c) = put($out, $count, End({ a: body(x.a, x.ga), b: body(x.b, x.gb) }))
			$out = o
			$count = c
			$i = $i + 1
		} else if take_new {
			(o1, c1) = put($out, $count, Begin({ a: body(y.a, y.ga), b: body(y.b, y.gb) }))
			(o2, c2) = if (y.impulse > 0.0) put(o1, c1, Hit({ a: body(y.a, y.ga), b: body(y.b, y.gb), impulse: y.impulse })) else (o1, c1)
			$out = o2
			$count = c2
			$j = $j + 1
		} else {
			# The same two slots: the same bodies go on; new bodies in old slots are a new touch.
			if x.ga != y.ga or x.gb != y.gb {
				(o1, c1) = put($out, $count, Begin({ a: body(y.a, y.ga), b: body(y.b, y.gb) }))
				(o2, c2) = put(o1, c1, End({ a: body(x.a, x.ga), b: body(x.b, x.gb) }))
				(o3, c3) = if (y.impulse > 0.0) put(o2, c2, Hit({ a: body(y.a, y.ga), b: body(y.b, y.gb), impulse: y.impulse })) else (o2, c2)
				$out = o3
				$count = c3
			}
			$i = $i + 1
			$j = $j + 1
		}
	}
	$out
}

## The answers of the asks of this step, in their order, against the state after the step
## (`Now`) or the pose history (`Past(n)`; a step out of it gives `Miss`).
write_answers : Wire.Writer, List({ id : U32, ask : Phys.Ask }), List(CpuWorld.Slot), List({ step : U64, bodies : List(CpuWorld.Past) }), Mesh.Table -> Wire.Writer
write_answers = |out, asks, bodies, past, meshes| {
	var $out = out
	for a in asks {
		answer =
			match a.ask.at {
				Now => {
					var $best = Nothing
					var $i = 0.U64
					while $i < bodies.len() {
						b = bodies.get($i) ?? vacant
						if b.live {
							$best = nearest($best, a.ask, $i.to_u32_wrap(), b.gen, b.layer, b.shape, pose_of(b), meshes)
						}
						$i = $i + 1
					}
					$best
				}
				Past(n) => {
					rows = past.len()
					row = if (rows == 0) { step: 0, bodies: [] } else past.get(n % rows) ?? { step: 0, bodies: [] }
					if row.step == n and n != 0 {
						row.bodies.fold(Nothing, |best, x| nearest(best, a.ask, x.slot, x.gen, x.layer, x.shape, x.pose, meshes))
					} else {
						Nothing
					}
				}
			}
		$out =
			match answer {
				Nothing => $out.answer(a.id, Miss)
				Found(f) => $out.answer(a.id, Hit({ body: Phys.Body.make(f.slot, f.gen), x: f.point.x, y: f.point.y, z: f.point.z, nx: f.normal.x, ny: f.normal.y, nz: f.normal.z }))
			}
	}
	$out
}

Nearest : [Nothing, Found({ t : F32, slot : U32, gen : U32, point : V, normal : V })]

## The nearer of `best` and the body; the lower slot when they are equal.
nearest : Nearest, Phys.Ask, U32, U32, U32, Phys.Shape, Phys.Pose, Mesh.Table -> Nearest
nearest = |best, ask, slot, gen, layer, shape, pose, meshes| {
	if ask.mask.bitwise_and(layer) == 0 {
		return best
	}
	origin = { x: ask.from.x, y: ask.from.y, z: ask.from.z }
	p = { x: pose.x, y: pose.y, z: pose.z }
	q = { x: pose.qx, y: pose.qy, z: pose.qz, w: pose.qw }
	got =
		match ask.what {
			Ray(r) => {
				dir = Vec3.normalize({ x: r.dx, y: r.dy, z: r.dz })
				if dir == zero {
					Miss
				} else {
					match shape {
						Mesh(id) => mesh_ray(meshes, id, p, q, origin, dir, r.len)
						_ => Cast.ray(shape, pose, origin, dir, r.len)
					}
				}
			}
			Overlap(o) =>
				match shape {
					Mesh(id) => mesh_overlap(meshes, id, p, q, origin, o.r)
					_ => Cast.overlap(shape, pose, origin, o.r)
				}
		}
	match got {
		Miss => best
		Hit(h) =>
			match best {
				Found(f) => if (h.t < f.t) Found({ t: h.t, slot, gen, point: h.point, normal: h.normal }) else best
				Nothing => Found({ t: h.t, slot, gen, point: h.point, normal: h.normal })
			}
	}
}

## A copy of the batch of step n, for corrections.
keep_batch : List({ step : U64, batch : List(U8) }), U64, List(U8) -> List({ step : U64, batch : List(U8) })
keep_batch = |kept, n, batch| {
	rows = kept.len()
	if rows == 0 {
		return kept
	}
	row = n % rows
	match kept.replace(row, { step: 0, batch: [] }) {
		Ok({ list, prev }) => list.set(row, { step: n, batch: prev.batch.clear().concat(batch) }) ?? []
		# Not taken: `row` is in range. Naming `kept` here would copy it on each step.
		Err(_) => []
	}
}

## The poses of step n, for `Past` asks.
keep_poses : List({ step : U64, bodies : List(CpuWorld.Past) }), U64, List(CpuWorld.Slot) -> List({ step : U64, bodies : List(CpuWorld.Past) })
keep_poses = |past, n, bodies| {
	rows = past.len()
	if rows == 0 {
		return past
	}
	row = n % rows
	match past.replace(row, { step: 0, bodies: [] }) {
		Ok({ list, prev }) => {
			var $kept = prev.bodies.clear()
			var $i = 0.U64
			while $i < bodies.len() {
				b = bodies.get($i) ?? vacant
				if b.live {
					$kept = $kept.append({ slot: $i.to_u32_wrap(), gen: b.gen, layer: b.layer, shape: b.shape, pose: pose_of(b) })
				}
				$i = $i + 1
			}
			list.set(row, { step: n, bodies: $kept }) ?? []
		}
		# Not taken: `row` is in range. Naming `past` here would copy it on each step.
		Err(_) => []
	}
}

# Tests.

conf : Phys.Config
conf = { ..Phys.config(16), history: 8, hash_every: 1, out: { poses: All, velocities: True } }

thing : Phys.Kind, Phys.Shape, F32, F32, F32 -> Phys.Spec
thing = |kind, shape, x, y, z| { kind, shape, material: 0, layer: 1, mask: 1, report: False, bullet: False, at: { ..Phys.identity, x, y, z } }

slab : Phys.Spec
slab = thing(Static, Box({ hx: 20.0, hy: 1.0, hz: 20.0 }), 0.0, -1.0, 0.0)

## Batch 1: the config and these bodies in slots 0, 1, ...
opening : Phys.Config, List(Phys.Spec) -> List(U8)
opening = |c, specs| {
	var $b = Wire.put_setup(Wire.put_batch_head([], 1, 0), c)
	var $slot = 0.U32
	for s in specs {
		$b = Wire.put_spawn($b, $slot, 0, s)
		$slot = $slot + 1
	}
	$b
}

## The world after batch 1 and `more` empty steps.
world_of : Phys.Config, List(Phys.Spec), U64 -> CpuWorld
world_of = |c, specs, more| idle(CpuWorld.new([mesh_floor]).run(opening(c, specs), Wire.Writer.new(4096)).0, more)

idle : CpuWorld, U64 -> CpuWorld
idle = |w, more| {
	var $w = w
	var $i = 0.U64
	while $i < more {
		n = $w.step + 1
		$w = $w.run(Wire.put_batch_head([], n, 0), Wire.Writer.new(4096)).0
		$i = $i + 1
	}
	$w
}

## The world after one step with these records (a function of the batch so far).
stepped : CpuWorld, (List(U8) -> List(U8)) -> CpuWorld
stepped = |w, records| w.run(records(Wire.put_batch_head([], w.step + 1, 0)), Wire.Writer.new(4096)).0

body_of : CpuWorld, U64 -> CpuWorld.Slot
body_of = |w, i| w.bodies.get(i) ?? vacant

about : F32, F32, F32 -> Bool
about = |a, b, tol| (a - b).abs() <= tol

mesh_floor : Mesh.Source
mesh_floor = {
	id: 1,
	points: [{ x: -20.0, y: 0.0, z: -20.0 }, { x: 20.0, y: 0.0, z: -20.0 }, { x: 20.0, y: 0.0, z: 20.0 }, { x: -20.0, y: 0.0, z: 20.0 }],
	triangles: [0, 2, 1, 0, 3, 2],
}

## The result bytes of one step with these records.
result_of : CpuWorld, (List(U8) -> List(U8)) -> (CpuWorld, List(U8))
result_of = |w, records| {
	(w2, o) = w.run(records(Wire.put_batch_head([], w.step + 1, 0)), Wire.Writer.new(4096))
	(w2, o.bytes())
}

head_of : List(U8) -> Wire.Head
head_of = |b| Wire.head(Wire.Bytes.new(b), 0, b.len(), Wire.word_at(b, 36) != 0 and (Wire.word_at(b, 40) - Wire.word_at(b, 36)) == Wire.word_at(b, 24) * 56) ?? { step: 0, epoch: 0, hash: 0, poses: 0, events: 0, answers: 0, pose_at: 0, event_at: 0, answer_at: 0, snapshot_at: 0 }

indices : U64 -> List(U64)
indices = |n| List.repeat(0, n).map_with_index(|_, i| i)

## The events of a result: (kind, slot a, slot b, impulse).
events_in : List(U8) -> List((U32, U32, U32, F32))
events_in = |b| {
	count = Wire.word_at(b, 28).to_u64()
	at = Wire.word_at(b, 40).to_u64()
	indices(count).map(|i| (Wire.word_at(b, at + i * 24), Wire.word_at(b, at + i * 24 + 4), Wire.word_at(b, at + i * 24 + 12), Wire.f32_at(b, at + i * 24 + 20)))
}

## The answers of a result: (id, hit, slot, point, normal).
answers_in : List(U8) -> List((U32, U32, U32, V, V))
answers_in = |b| {
	count = Wire.word_at(b, 32).to_u64()
	at = Wire.word_at(b, 44).to_u64()
	v = |k| { x: Wire.f32_at(b, k), y: Wire.f32_at(b, k + 4), z: Wire.f32_at(b, k + 8) }
	indices(count).map(|i| (Wire.word_at(b, at + i * 40), Wire.word_at(b, at + i * 40 + 4), Wire.word_at(b, at + i * 40 + 8), v(at + i * 40 + 16), v(at + i * 40 + 28)))
}

## The slots of the poses of a result, with pose records of `words` words.
slots_in : List(U8), U64 -> List(U32)
slots_in = |b, words| {
	count = Wire.word_at(b, 24).to_u64()
	at = Wire.word_at(b, 36).to_u64()
	indices(count).map(|i| Wire.word_at(b, at + i * words * 4))
}

kick : U32, F32, F32, F32 -> (List(U8) -> List(U8))
kick = |s, x, y, z| |b| Wire.put_drive(b, s, 0, Kick({ ix: x, iy: y, iz: z }))

nothing : List(U8) -> List(U8)
nothing = |b| b

ball : F32, F32, F32, F32 -> Phys.Spec
ball = |r, x, y, z| thing(Dynamic, Sphere({ r: r }), x, y, z)

cube : F32, F32, F32, F32 -> Phys.Spec
cube = |h, x, y, z| thing(Dynamic, Box({ hx: h, hy: h, hz: h }), x, y, z)

# A quarter turn about z: the axis of a capsule lies along x.
lying : Phys.Pose -> Phys.Pose
lying = |p| { ..p, qz: 0.70710677, qw: 0.70710677 }

weightless : Phys.Config
weightless = { ..conf, gravity: { x: 0.0, y: 0.0, z: 0.0 } }

# Sphere on a box: it falls and rests on the top face.
expect {
	b = body_of(world_of(conf, [slab, ball(0.5, 0.0, 3.0, 0.0)], 180), 1)
	about(b.p.y, 0.5, 0.03) and about(b.p.x, 0.0, 0.001) and Vec3.length(b.v) < 0.05
}

# Box on a box: it rests flat.
expect {
	b = body_of(world_of(conf, [slab, cube(0.5, 1.0, 2.0, -1.0)], 180), 1)
	about(b.p.y, 0.5, 0.03) and b.q.w.abs() > 0.9999 and about(b.p.x, 1.0, 0.01)
}

# Capsule on a box: lying, it rests on its side; standing, on its lower end.
expect {
	c = thing(Dynamic, Capsule({ r: 0.3, half: 1.0 }), 0.0, 2.0, 0.0)
	b = body_of(world_of(conf, [slab, { ..c, at: lying(c.at) }], 180), 1)
	about(b.p.y, 0.3, 0.03) and Quat.rotate(ey, b.q).x.abs() > 0.99
}
expect {
	b = body_of(world_of(conf, [slab, thing(Dynamic, Capsule({ r: 0.3, half: 1.0 }), 0.0, 1.5, 0.0)], 60), 1)
	about(b.p.y, 1.3, 0.03)
}

# On a static mesh: a sphere, a box, a lying capsule.
expect {
	w = world_of(conf, [thing(Static, Mesh(1), 0.0, 0.0, 0.0), ball(0.5, 0.0, 2.0, 0.0), cube(0.5, 3.0, 2.0, 0.0), { ..thing(Dynamic, Capsule({ r: 0.3, half: 1.0 }), -3.0, 2.0, 2.0), at: lying({ ..Phys.identity, x: -3.0, y: 2.0, z: 2.0 }) }], 180)
	about(body_of(w, 1).p.y, 0.5, 0.03) and about(body_of(w, 2).p.y, 0.5, 0.03) and about(body_of(w, 3).p.y, 0.3, 0.03)
}

# A stack: a sphere on a box on the floor; a capsule on a box.
expect {
	w = world_of(conf, [slab, cube(0.5, 0.0, 0.5, 0.0), ball(0.5, 0.0, 1.6, 0.0), cube(0.5, 4.0, 0.5, 0.0), { ..thing(Dynamic, Capsule({ r: 0.3, half: 0.4 }), 4.0, 1.4, 0.0), at: lying({ ..Phys.identity, x: 4.0, y: 1.4, z: 0.0 }) }], 120)
	about(body_of(w, 1).p.y, 0.5, 0.03) and about(body_of(w, 2).p.y, 1.5, 0.05) and about(body_of(w, 4).p.y, 1.3, 0.05)
}

# Two capsules crossed on the floor.
expect {
	low_pill = { ..thing(Dynamic, Capsule({ r: 0.3, half: 1.0 }), 0.0, 0.3, 0.0), at: lying({ ..Phys.identity, y: 0.3 }) }
	high_pill = { ..thing(Dynamic, Capsule({ r: 0.3, half: 1.0 }), 0.0, 1.0, 0.0), at: { ..Phys.identity, y: 1.0, qx: 0.70710677, qw: 0.70710677 } }
	w = world_of(conf, [slab, low_pill, high_pill], 120)
	about(body_of(w, 2).p.y, 0.9, 0.05)
}

# Two equal spheres meet head on with no gravity: no bounce, so both stop, and they do not
# pass into each other.
expect {
	w0 = world_of(weightless, [ball(0.5, -2.0, 0.0, 0.0), ball(0.5, 2.0, 0.0, 0.0)], 0)
	w = idle(stepped(w0, |b| kick(1, -1.0, 0.0, 0.0)(kick(0, 1.0, 0.0, 0.0)(b))), 60)
	a = body_of(w, 0)
	b = body_of(w, 1)
	Vec3.length(a.v) < 0.05 and Vec3.length(b.v) < 0.05 and b.p.x - a.p.x >= 0.98 and about(a.p.x, -b.p.x, 0.001)
}

# A sphere hits the side of a capsule: the capsule moves away.
expect {
	w0 = world_of(weightless, [ball(0.5, -2.0, 0.0, 0.0), thing(Dynamic, Capsule({ r: 0.5, half: 1.0 }), 0.0, 0.0, 0.0)], 0)
	m = 1.0 / body_of(w0, 0).inv_m
	w = idle(stepped(w0, kick(0, 3.0 * m, 0.0, 0.0)), 60)
	body_of(w, 1).v.x > 0.1 and body_of(w, 1).p.x > 0.2
}

# Sleep: a body at rest stops exactly and keeps its pose; a removed support wakes it.
expect {
	w = world_of(conf, [slab, cube(0.5, 0.0, 0.5, 0.0), cube(0.5, 0.0, 1.5, 0.0)], 200)
	top = body_of(w, 2)
	w2 = idle(w, 5)
	asleep = top.asleep and top.v == zero and body_of(w2, 2).p == top.p
	w3 = idle(stepped(w2, |b| Wire.put_remove(b, 1, 0)), 30)
	asleep and !body_of(w3, 2).asleep and body_of(w3, 2).p.y < 1.0
}

# Characters.

hunter : F32, F32, F32 -> Phys.Spec
hunter = |x, y, z| thing(Character, Capsule({ r: 0.4, half: 0.5 }), x, y, z)

walk : F32, F32, F32, Bool -> (List(U8) -> List(U8))
walk = |dx, dy, dz, jump| |b| Wire.put_drive(b, 1, 0, Move({ dx, dy, dz, jump }))

walking : CpuWorld, U64, (List(U8) -> List(U8)) -> CpuWorld
walking = |w, steps, move| {
	var $w = w
	var $i = 0.U64
	while $i < steps {
		$w = stepped($w, move)
		$i = $i + 1
	}
	$w
}

# A character stands on the floor and walks at its speed.
expect {
	w = walking(world_of(conf, [slab, hunter(0.0, 0.9, 0.0)], 10), 60, walk(2.0, 0.0, 0.0, False))
	c = body_of(w, 1)
	about(c.p.x, 2.0, 0.05) and about(c.p.y, 0.9, 0.03) and c.ground and about(c.v.x, 2.0, 0.01)
}

# A wall stops it; it slides along the wall.
expect {
	wall = thing(Static, Box({ hx: 0.1, hy: 2.0, hz: 5.0 }), 2.0, 2.0, 0.0)
	w = walking(world_of(conf, [slab, hunter(0.0, 0.9, 0.0), wall], 10), 120, walk(3.0, 0.0, 1.0, False))
	c = body_of(w, 1)
	c.p.x <= 1.5 + 0.02 and c.p.x > 1.4 and c.p.z > 1.5
}

# A jump from the ground goes up, and the character lands again.
expect {
	w0 = world_of(conf, [slab, hunter(0.0, 0.9, 0.0)], 10)
	up = walking(stepped(w0, walk(0.0, 5.0, 0.0, True)), 10, nothing)
	down = idle(up, 120)
	body_of(up, 1).p.y > 1.5 and !body_of(up, 1).ground and about(body_of(down, 1).p.y, 0.9, 0.03) and body_of(down, 1).ground
}

# A jump in the air does nothing.
expect {
	w0 = world_of(conf, [slab, hunter(0.0, 5.0, 0.0)], 2)
	w = stepped(w0, walk(0.0, 5.0, 0.0, True))
	body_of(w, 1).v.y < 0.0
}

# A character falls to the floor, then stands on a static mesh too.
expect {
	w = world_of(conf, [slab, hunter(0.0, 4.0, 0.0), thing(Static, Mesh(1), 30.0, 1.0, 30.0), hunter(30.0, 3.0, 30.0)], 120)
	about(body_of(w, 1).p.y, 0.9, 0.03) and about(body_of(w, 3).p.y, 1.9, 0.03)
}

# A character pushes a dynamic box out of its way.
expect {
	w = walking(world_of(conf, [slab, hunter(0.0, 0.9, 0.0), cube(0.4, 1.5, 0.4, 0.0)], 30), 60, walk(2.0, 0.0, 0.0, False))
	body_of(w, 2).p.x > 2.0 and body_of(w, 1).p.x > 1.5
}

# Bullets: a fast small sphere stops at a thin wall; without `bullet` it passes through.
expect {
	wall = thing(Static, Box({ hx: 0.05, hy: 5.0, hz: 5.0 }), 5.0, 0.0, 0.0)
	shot = { ..ball(0.1, 0.0, 0.0, 0.0), bullet: True }
	m = 1.0 / body_of(world_of(weightless, [shot], 0), 0).inv_m
	fly = |s| idle(stepped(world_of(weightless, [s, wall], 0), kick(0, 300.0 * m, 0.0, 0.0)), 3)
	stopped = body_of(fly(shot), 0)
	passed = body_of(fly({ ..shot, bullet: False }), 0)
	stopped.p.x < 4.95 and stopped.p.x > 4.5 and passed.p.x > 5.05
}

# A bullet falling fast onto a mesh stops above it.
expect {
	shot = { ..ball(0.1, 0.0, 5.0, 0.0), bullet: True }
	w0 = world_of(conf, [thing(Static, Mesh(1), 0.0, 0.0, 0.0), shot], 0)
	m = 1.0 / body_of(w0, 1).inv_m
	w = idle(stepped(w0, kick(1, 0.0, -600.0 * m, 0.0)), 2)
	body_of(w, 1).p.y > 0.0
}

# Asks.

ray : F32, F32, F32, U32 -> Phys.Ask
ray = |dx, dy, dz, mask| { what: Ray({ dx, dy, dz, len: 100.0 }), from: Phys.identity, mask, at: Now }

asked : CpuWorld, List(Phys.Ask) -> List((U32, U32, U32, V, V))
asked = |w, asks| {
	(_, bytes) = result_of(w, |b| asks.fold((b, 0.U32), |(acc, id), a| (Wire.put_ask(acc, id, a), id + 1)).0)
	answers_in(bytes)
}

# A ray hits the nearest body that its mask sees; a ray along nothing misses.
expect {
	far = { ..ball(0.5, 0.0, 0.0, 9.0), layer: 2 }
	w = world_of(weightless, [ball(0.5, 0.0, 0.0, 5.0), far, thing(Static, Mesh(1), 0.0, -3.0, 0.0)], 0)
	got = asked(w, [ray(0.0, 0.0, 1.0, 3), ray(0.0, 0.0, 1.0, 2), ray(0.0, 0.0, 1.0, 4), ray(0.0, -1.0, 0.0, 1), ray(0.0, 0.0, 0.0, 1)])
	match got {
		[(0, 1, 0, p0, n0), (1, 1, 1, p1, _), (2, 0, _, _, _), (3, 1, 2, p3, n3), (4, 0, _, _, _)] =>
			about(p0.z, 4.5, 0.001) and about(n0.z, -1.0, 0.001) and about(p1.z, 8.5, 0.001) and about(p3.y, -3.0, 0.001) and about(n3.y, 1.0, 0.001)
		_ => False
	}
}

# Overlap: the nearest body within r, a box and a mesh included.
expect {
	w = world_of(weightless, [cube(1.0, 3.0, 0.0, 0.0), thing(Static, Mesh(1), 0.0, -5.0, 0.0)], 0)
	near_box = { what: Overlap({ r: 2.5 }), from: Phys.identity, mask: 1, at: Now }
	near_floor = { ..near_box, from: { ..Phys.identity, x: -10.0, y: -4.0 } }
	match asked(w, [near_box, near_floor, { ..near_box, what: Overlap({ r: 0.5 }) }]) {
		[(0, 1, 0, p0, _), (1, 1, 1, p1, n1), (2, 0, _, _, _)] => about(p0.x, 2.0, 0.001) and about(p1.y, -5.0, 0.001) and about(n1.y, 1.0, 0.001)
		_ => False
	}
}

# Past asks read the pose history; a step out of it gives Miss.
expect {
	place = |b, x| Wire.put_drive(b, 0, 0, Place({ ..Phys.identity, x }))
	w0 = world_of(weightless, [thing(Kinematic, Sphere({ r: 0.5 }), 0.0, 0.0, 0.0)], 0)
	w = indices(10).fold(w0, |acc, i| stepped(acc, |b| place(b, (i + 2).to_f32())))
	along = { what: Ray({ dx: 1.0, dy: 0.0, dz: 0.0, len: 100.0 }), from: { ..Phys.identity, x: -10.0 }, mask: 1, at: Past(6) }
	got = asked(w, [along, { ..along, at: Past(2) }, { ..along, at: Now }])
	match got {
		[(0, 1, 0, p0, _), (1, 0, _, _, _), (2, 1, 0, p2, _)] => w.step == 11 and about(p0.x, 5.5, 0.001) and about(p2.x, 10.5, 0.001)
		_ => False
	}
}

## Step 1: a floor, three balls, a box, a character; then kicks, walks and a snapshot at 4.
script : U64 -> List(U8)
script = |n| {
	b = Wire.put_batch_head([], n, 0)
	if n == 1 {
		[slab, ball(0.5, 0.0, 2.0, 0.0), ball(0.5, 0.3, 3.2, 0.1), ball(0.3, 2.0, 1.0, 0.0), cube(0.5, -2.0, 1.0, 0.5), hunter(4.0, 0.9, 0.0)]
			.map_with_index(|s, i| (s, i))
			.fold(Wire.put_setup(b, { ..conf, history: 16, out: { poses: All, velocities: True } }), |acc, (s, i)| Wire.put_spawn(acc, i.to_u32_wrap(), 0, { ..s, report: True }))
	} else if n == 3 {
		Wire.put_drive(b, 3, 0, Kick({ ix: 0.0, iy: 0.0, iz: 1.0 }))
	} else if n == 4 {
		Wire.put_snapshot(b, 7)
	} else if n >= 5 and n <= 8 {
		Wire.put_drive(Wire.put_drive(b, 5, 0, Move({ dx: -1.0, dy: 0.0, dz: 0.5, jump: False })), 4, 0, Push({ fx: 1.0, fy: 0.0, fz: 0.0 }))
	} else {
		b
	}
}

## Run batches from..to (each a function of the step), each result in its own list.
script_run : CpuWorld, U64, U64, (U64 -> List(U8)) -> (CpuWorld, List(List(U8)))
script_run = |w, from, to, batch_of| {
	var $w = w
	var $out = []
	var $n = from
	while $n <= to {
		(w2, o) = $w.run(batch_of($n), Wire.Writer.new(4096))
		$w = w2
		$out = $out.append(o.bytes())
		$n = $n + 1
	}
	($w, $out)
}

## The snapshot bytes in a result.
snapshot_in : List(U8) -> List(U8)
snapshot_in = |b| {
	at = Wire.word_at(b, 48).to_u64()
	b.sublist({ start: at + 8, len: Wire.word_at(b, at + 4).to_u64() })
}

## The step and hash of each result in a run of results, one after the other.
heads_in : List(U8) -> List((U64, U32, U64))
heads_in = |b| {
	src = Wire.Bytes.new(b)
	var $at = 0.U64
	var $out = []
	var $more = True
	while $more and $at < b.len() {
		match Wire.head(src, $at, b.len() - $at, True) {
			Ok(h) => {
				$out = $out.append((h.step, h.epoch, h.hash))
				$at = $at + Wire.result_end(src, $at, h, True)
			}
			Err(_) => {
				$more = False
			}
		}
	}
	$out
}

# correct: restore the snapshot of step 4 and run 5 to 9 again. A world that took other
# batches before step 5 then has the same bits as the world that made the snapshot.
expect {
	(a, results) = script_run(CpuWorld.new([]), 1, 9, script)
	snap = snapshot_in(results.get(3) ?? [])
	other = |n| if (n == 2) Wire.put_drive(script(n), 1, 0, Kick({ ix: 3.0, iy: 0.0, iz: 0.0 })) else script(n)
	(b0, _) = script_run(CpuWorld.new([]), 1, 8, other)
	(b, out) = b0.run(Wire.put_correct(Wire.patch(script(9), 12, 1), 4, snap), Wire.Writer.new(4096))
	hashes_a = results.drop_first(4).map(|r| (heads_in(r).get(0) ?? (0, 0, 0)).2)
	heads = heads_in(out.bytes())
	b0.bodies != a.bodies and b.bodies == a.bodies and heads.map(|(n, e, _)| (n, e)) == [(5, 1), (6, 1), (7, 1), (8, 1), (9, 1)] and heads.map(|(_, _, h)| h) == hashes_a
}

# Beyond the history: the snapshot is restored and only the step of the batch runs.
expect {
	short = |n| if (n == 1) Wire.put_setup(script(1), { ..conf, history: 2, out: { poses: All, velocities: True } }) else script(n)
	(a, results) = script_run(CpuWorld.new([]), 1, 9, short)
	snap = snapshot_in(results.get(3) ?? [])
	(b, out) = a.run(Wire.put_correct(Wire.patch(script(10), 12, 1), 4, snap), Wire.Writer.new(4096))
	heads_in(out.bytes()).map(|(n, e, _)| (n, e)) == [(10, 1)] and b.step == 10
}

# A broken snapshot changes nothing; a broken batch gives no result.
expect {
	(a, _) = script_run(CpuWorld.new([]), 1, 6, script)
	(b, out) = a.run(Wire.put_correct(script(7), 4, [1, 2, 3]), Wire.Writer.new(4096))
	(c, out2) = a.run([1, 2, 3], Wire.Writer.new(4096))
	(d, _) = a.run(script(7), Wire.Writer.new(4096))
	heads_in(out.bytes()).map(|(n, _, _)| n) == [7] and b.bodies == d.bodies and out2.bytes() == [] and c.step == 6
}

# A snapshot restores to the same bits: the next step gives the same result.
expect {
	(a, _) = script_run(CpuWorld.new([]), 1, 30, script)
	snap = CpuWorld.snapshot(a)
	b = CpuWorld.restore(a, snap) ?? a
	(_, ra) = a.run(script(31), Wire.Writer.new(4096))
	(_, rb) = b.run(script(31), Wire.Writer.new(4096))
	CpuWorld.snapshot(b) == snap and ra.bytes() == rb.bytes() and !a.touch.is_empty() and b.touch == a.touch.map(|t| { ..t, first: 0, count: 0, impulse: 0.0 })
}

# A snapshot with the private block of another backend restores the bodies, not the contacts.
expect {
	(a, _) = script_run(CpuWorld.new([]), 1, 30, script)
	world = Snapshot.decode(CpuWorld.snapshot(a)) ?? { step: 0, bodies: [], private: NoPrivate }
	b = CpuWorld.restore(a, Snapshot.encode({ ..world, private: Private({ backend: "other", version: 1, bytes: [] }) })) ?? a
	b.touch == [] and b.bodies.map(|x| x.p) == a.bodies.map(|x| x.p) and b.step == 30
}

# The same batches give the same bytes.
expect {
	(_, r1) = script_run(CpuWorld.new([]), 1, 40, script)
	(_, r2) = script_run(CpuWorld.new([]), 1, 40, script)
	r1 == r2 and r1.len() == 40
}

# The hash of each due step is that of Hash.body over the live bodies in slot order.
expect {
	(a, results) = script_run(CpuWorld.new([]), 1, 3, |n| if (n == 1) Wire.put_setup(script(1), { ..conf, hash_every: 2 }) else script(n))
	hashes = results.map(|r| Wire.u64_at(r, 16))
	match hashes {
		[h1, h2, h3] => h1 == 0 and h3 == 0 and h2 != 0 and h2 != Hash.start and hash_of(a.bodies) != h2
		_ => False
	}
}
expect {
	(a, results) = script_run(CpuWorld.new([]), 1, 3, script)
	Wire.u64_at(results.get(2) ?? [], 16) == hash_of(a.bodies)
}

# The pose set: every body, the reporting ones, or none; with velocities 14 words a pose.
expect {
	specs = [slab, { ..ball(0.5, 0.0, 2.0, 0.0), report: True }, ball(0.5, 3.0, 2.0, 0.0)]
	poses = |out| {
		(_, results) = script_run(CpuWorld.new([]), 1, 1, |_| opening({ ..conf, out }, specs))
		r = results.get(0) ?? []
		slots_in(r, if (out.velocities) 14 else 8)
	}
	poses({ poses: All, velocities: True }) == [0, 1, 2] and poses({ poses: Reporting, velocities: False }) == [1] and poses({ poses: NoPoses, velocities: False }) == [] and poses({ poses: All, velocities: False }) == [0, 1, 2]
}

# Events: Begin and Hit when a reporting ball lands, nothing while it rests and sleeps, End
# when it leaves. events_cap keeps the first ones.
expect {
	specs = [slab, { ..ball(0.5, 0.0, 1.0, 0.0), report: True }]
	(w, fall) = script_run(CpuWorld.new([]), 1, 200, |n| if (n == 1) opening(conf, specs) else Wire.put_batch_head([], n, 0))
	landed = fall.map(events_in).keep_if(|e| !e.is_empty())
	asleep = body_of(w, 1).asleep
	(_, up) = script_run(w, 201, 260, |n| if (n == 201) kick(1, 0.0, 5.0, 0.0)(Wire.put_batch_head([], n, 0)) else Wire.put_batch_head([], n, 0))
	left = up.map(events_in).keep_if(|e| !e.is_empty())
	(_, capped) = script_run(CpuWorld.new([]), 1, 30, |n| if (n == 1) opening({ ..conf, events_cap: 1 }, specs) else Wire.put_batch_head([], n, 0))
	match (landed, left) {
		([[(1, 0, 1, _), (3, 0, 1, impulse)]], [[(2, 0, 1, _)]]) => impulse > 0.0 and asleep and capped.map(events_in).keep_if(|e| !e.is_empty()) == [[(1, 0, 1, 0.0)]]
		_ => False
	}
}

# A removed body ends its touches; a body that neither reports gives no events.
expect {
	specs = [slab, { ..ball(0.5, 0.0, 0.5, 0.0), report: True }, ball(0.5, 3.0, 0.5, 0.0)]
	(w, first_steps) = script_run(CpuWorld.new([]), 1, 5, |n| if (n == 1) opening(conf, specs) else Wire.put_batch_head([], n, 0))
	(_, gone) = result_of(w, |b| Wire.put_remove(b, 1, 0))
	first_steps.map(events_in).keep_if(|e| !e.is_empty()).map(|e| e.map(|(k, _, _, _)| k)) == [[1, 3]] and events_in(gone) == [(2, 0, 1, 0.0)]
}

# D2: z and the turns about x and y stay locked.
expect {
	flat = { ..conf, dims: D2, gravity: { x: 0.0, y: -9.81, z: 3.0 } }
	w = world_of(flat, [slab, cube(0.5, 0.0, 2.0, 1.0), ball(0.5, 0.3, 4.0, 1.2)], 120)
	a = body_of(w, 1)
	b = body_of(w, 2)
	a.p.z == 1.0 and b.p.z == 1.2 and a.w.x == 0.0 and a.w.y == 0.0 and b.v.z == 0.0
}

# A kinematic body goes to its placed pose and pushes a dynamic body.
expect {
	w0 = world_of(conf, [slab, thing(Kinematic, Box({ hx: 0.5, hy: 0.5, hz: 0.5 }), -2.0, 0.5, 0.0), ball(0.4, 0.0, 0.4, 0.0)], 10)
	w = indices(40).fold(w0, |acc, i| stepped(acc, |b| Wire.put_drive(b, 1, 0, Place({ ..Phys.identity, x: -2.0 + 0.05 * (i + 1).to_f32(), y: 0.5 }))))
	k = body_of(w, 1)
	k.p == { x: -2.0 + 0.05 * 40.0, y: 0.5, z: 0.0 } and body_of(w, 2).p.x > 0.85
}

# Drives: Kick changes the velocity by I / m, Push by F dt / m, Aim reaches its target
# within its force.
expect {
	w0 = world_of(weightless, [ball(0.5, 0.0, 0.0, 0.0), ball(0.5, 5.0, 0.0, 0.0), ball(0.5, 10.0, 0.0, 0.0), ball(0.5, 15.0, 0.0, 0.0)], 0)
	im = body_of(w0, 0).inv_m
	dt = conf.step_ns.to_f32() / 1000000000.0
	w = stepped(w0, |b| Wire.put_drive(Wire.put_drive(Wire.put_drive(Wire.put_drive(b, 0, 0, Kick({ ix: 2.0, iy: 0.0, iz: 0.0 })), 1, 0, Push({ fx: 0.0, fy: 6.0, fz: 0.0 })), 2, 0, Aim({ vx: 3.0, vy: 0.0, vz: 0.0, max_force: 100000.0 })), 3, 0, Aim({ vx: 3.0, vy: 0.0, vz: 0.0, max_force: 1.0 })))
	next = idle(w, 1)
	body_of(w, 0).v.x == 2.0 * im and body_of(w, 1).v.y == 6.0 * im * dt and body_of(w, 2).v.x == 3.0 and about(body_of(w, 3).v.x, dt * im, 0.00001) and body_of(next, 1).v.y == 6.0 * im * dt and body_of(next, 2).v.x == 3.0
}

# Place stops a moving, spinning dynamic body; a Kick of the same step, before or after it, stays.
expect {
	w0 = world_of(weightless, [ball(0.5, 0.0, 0.0, 0.0)], 0)
	m = 1.0 / body_of(w0, 0).inv_m
	spun = { ..body_of(w0, 0), v: { x: 3.0, y: 0.0, z: 1.0 }, w: { x: 0.0, y: 2.0, z: 5.0 } }
	w1 = { ..w0, bodies: w0.bodies.set(0, spun) ?? [] }
	place = |b| Wire.put_drive(b, 0, 0, Place({ ..Phys.identity, x: 8.0 }))
	still = body_of(stepped(w1, place), 0)
	before = body_of(stepped(w1, |b| place(kick(0, 2.0 * m, 0.0, 0.0)(b))), 0)
	after = body_of(stepped(w1, |b| kick(0, 2.0 * m, 0.0, 0.0)(place(b))), 0)
	still.v == zero and still.w == zero and still.p.x == 8.0 and about(before.v.x, 2.0, 0.00001) and before.v.z == 0.0 and after.v == before.v
}

# Mass is the volume: in 2D a box has depth 1, whatever its hz; in 3D it has its own depth.
expect {
	specs = [ball(0.5, 0.0, 0.0, 0.0), thing(Dynamic, Box({ hx: 0.5, hy: 0.25, hz: 2.0 }), 5.0, 0.0, 0.0)]
	flat = world_of({ ..weightless, dims: D2 }, specs, 0)
	deep = world_of(weightless, specs, 0)
	mass = |w, i| 1.0 / body_of(w, i).inv_m
	back = CpuWorld.restore(flat, CpuWorld.snapshot(flat)) ?? deep
	about(mass(flat, 0), 0.5235988, 0.00001) and mass(flat, 0) == mass(deep, 0) and about(mass(flat, 1), 0.5, 0.00001) and about(mass(deep, 1), 2.0, 0.00001) and mass(back, 1) == mass(flat, 1)
}

# A drive with a stale generation does nothing.
expect {
	w0 = world_of(weightless, [ball(0.5, 0.0, 0.0, 0.0)], 0)
	w = stepped(w0, |b| Wire.put_drive(b, 0, 1, Kick({ ix: 2.0, iy: 0.0, iz: 0.0 })))
	body_of(w, 0).v == zero
}

# asks_cap asks a step; a mesh that is not in the table holds nothing; a mesh body never
# moves, whatever its kind.
expect {
	w = world_of({ ..weightless, asks_cap: 1 }, [ball(0.5, 0.0, 0.0, 5.0)], 0)
	asked(w, [ray(0.0, 0.0, 1.0, 1), ray(0.0, 0.0, 1.0, 1)]).len() == 1
}
expect {
	w = world_of(conf, [thing(Static, Mesh(9), 0.0, 0.0, 0.0), ball(0.5, 0.0, 1.0, 0.0), thing(Dynamic, Mesh(1), 50.0, 0.0, 0.0)], 60)
	body_of(w, 1).p.y < -1.0 and body_of(w, 2).kind == kind_static and body_of(w, 2).p == { x: 50.0, y: 0.0, z: 0.0 }
}

# Friction: a box that slides on the floor stops, after it slid some way.
expect {
	w0 = world_of(conf, [slab, cube(0.5, 0.0, 0.5, 0.0)], 5)
	m = 1.0 / body_of(w0, 1).inv_m
	w = idle(stepped(w0, kick(1, 3.0 * m, 0.0, 0.0)), 90)
	b = body_of(w, 1)
	Vec3.length(b.v) < 0.01 and b.p.x > 0.5 and b.p.x < 1.5
}

# A body that falls for a long time does not sleep.
expect {
	b = body_of(world_of(conf, [ball(0.5, 0.0, 100.0, 0.0)], 90), 0)
	!b.asleep and b.v.y < -5.0
}

# A ball that falls onto a sleeping box wakes it.
expect {
	w = world_of(conf, [slab, cube(0.5, 0.0, 0.5, 0.0)], 100)
	slept = body_of(w, 1).asleep
	w2 = idle(stepped(w, |b| Wire.put_spawn(b, 2, 0, ball(0.3, 0.4, 2.0, 0.0))), 25)
	slept and !body_of(w2, 1).asleep
}

# A fast character does not pass a thin wall: it moves in steps of half its radius.
expect {
	wall = thing(Static, Box({ hx: 0.05, hy: 2.0, hz: 5.0 }), 2.0, 2.0, 0.0)
	w = walking(world_of(conf, [slab, hunter(0.0, 0.9, 0.0), wall], 5), 10, walk(60.0, 0.0, 0.0, False))
	body_of(w, 1).p.x < 2.0
}

# Bodies whose layers and masks do not meet pass through each other.
expect {
	ground_all = { ..slab, layer: 3, mask: 3 }
	low = { ..ball(0.5, 0.0, 0.5, 0.0), layer: 1, mask: 1 }
	high = { ..ball(0.5, 0.0, 3.0, 0.0), layer: 2, mask: 2 }
	w = world_of(conf, [ground_all, low, high], 120)
	about(body_of(w, 2).p.y, 0.5, 0.03) and about(body_of(w, 1).p.y, 0.5, 0.03)
}

# A box over the edge of the floor tips and turns as it falls.
expect {
	w = world_of(conf, [thing(Static, Box({ hx: 2.0, hy: 0.5, hz: 2.0 }), 0.0, -0.5, 0.0), cube(0.5, 2.3, 0.6, 0.0)], 60)
	body_of(w, 1).q.w < 0.99
}

# A ball that falls past a box 0.03 away gives no events: a speculative contact is no touch.
expect {
	w0 = world_of(conf, [thing(Static, Box({ hx: 0.5, hy: 3.0, hz: 0.5 }), 0.0, 0.0, 0.0), { ..ball(0.3, 0.83, 6.0, 0.0), report: True }], 40)
	var $w = w0
	var $seen = 0.U64
	var $i = 0.U64
	while $i < 30 {
		(w2, o) = result_of($w, |b| b)
		$seen = $seen + events_in(o).len()
		$w = w2
		$i = $i + 1
	}
	$seen == 0 and body_of($w, 1).p.y < 3.0
}

# A character stands on a dynamic box.
expect {
	w = walking(world_of(conf, [slab, hunter(0.0, 3.0, 0.0), cube(1.0, 0.0, 1.0, 0.0)], 30), 60, walk(0.0, 0.0, 0.0, False))
	c = body_of(w, 1)
	box = body_of(w, 2)
	c.ground and about(c.p.y, 2.84, 0.1) and about(box.p.y, 1.0, 0.1) and box.p.x.abs() < 0.3
}

# A character walks into a big dynamic box and pushes it.
expect {
	w = walking(world_of(conf, [slab, hunter(0.0, 0.9, 0.0), cube(1.0, 2.0, 1.0, 0.0)], 30), 60, walk(2.0, 0.0, 0.0, False))
	body_of(w, 2).p.x > 2.5
}
