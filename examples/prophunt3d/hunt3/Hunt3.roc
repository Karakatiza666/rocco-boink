## The rules of the 3D prop hunt demo (a `D3` world: x left, y up, z forward at yaw 0). A hunter
## (a character capsule) looks for a hider (a dynamic box that looks like a large crate) among
## real props in a room of static boxes. The hunter shoots a hitscan ray along its look: a hit on
## the hider counts as found and puts the hider at a new place; a hit on a real prop costs the
## hunter one point. The hider moves with kicks, hops, and locks in place (`Place` stops it).
##
## Gameplay reads only the view of the world and the pads. A pad holds the absolute yaw and
## pitch of the look, not the mouse motion, so every peer that gets the same pads in the same
## steps makes the same batches.
import math.Camera
import math.Math
import math.Vec3
import phys.Phys
import phys.Sim
import phys.Snapshot
import phys.Wire
import cpu.Inline

Hunt3 :: [].{

	## The input of one role for one step. `fwd`, `side`: -1 to 1, the walk along the look and to
	## its right. `yaw`, `pitch`: the look in radians (`Camera.forward`). `fire` is held; the
	## cooldown makes the shots.
	Pad : { fwd : F32, side : F32, yaw : F32, pitch : F32, jump : Bool, fire : Bool, lock : Bool }

	## The bodies of the two roles. Real props are the bodies from slot `first_prop`.
	Roles : { hunter : Phys.Body, hider : Phys.Body, first_prop : U32 }

	## What a shot hit.
	Shot : [NoShot, Missed, Found(Vec3.Vec3), Wrong(Vec3.Vec3)]

	## `burst`: a hit in this step, at `hit`; `hit_found`: the hit was the hider.
	Score : { shots : U64, found : U64, wrong : U64, hunter_hp : U64, rounds : U64, cool : U64, burst : Bool, hit_found : Bool, hit : Vec3.Vec3 }

	## The pads of one step, and which of them came (`book`).
	Entry : { step : U64, hunter : Hunt3.Pad, hider : Hunt3.Pad, got_hunter : Bool, got_hider : Bool }

	idle : Hunt3.Pad
	idle = { fwd: 0, side: 0, yaw: 0, pitch: 0, jump: False, fire: False, lock: False }

	## Layers: 1 props and the hider, 2 the hunter, 4 the room. A shot sees props and the room.
	shot_mask : U32
	shot_mask = 5

	## Steps between two shots.
	cooldown : U64
	cooldown = 20

	hunter_hp : U64
	hunter_hp = 10

	## The eye over the centre of the hunter's capsule, and the reach of a shot.
	eye_height : F32
	eye_height = 0.55

	reach : F32
	reach = 40

	## Radians of look for one CSS pixel of mouse motion, and the largest pitch.
	sensitivity : F32
	sensitivity = 0.0025

	max_pitch : F32
	max_pitch = 1.4

	## Walk speed of the hunter and its jump speed (m/s), the speed of the hider bot.
	walk_speed : F32
	walk_speed = 4.5

	jump_speed : F32
	jump_speed = 5.5

	hider_speed : F32
	hider_speed = 3.0

	start_score : Hunt3.Score
	start_score = { shots: 0, found: 0, wrong: 0, hunter_hp: Hunt3.hunter_hp, rounds: 0, cool: 0, burst: False, hit_found: False, hit: { x: 0, y: 0, z: 0 } }

	## The room, then the hider, the hunter and the props, in the order that the arena adds
	## them. The room: the floor, four walls, the lamp and the divider in front of the hunter's
	## start (the depth probe of tests/prophunt3d: the near lamp comes first, so a frame with no
	## depth test would let the divider cover it), two tables and two pillars.
	specs : List(Phys.Spec)
	specs = add_props(
		[
			fixed(0.0, -0.5, 0.0, 12.0, 0.5, 12.0),
			fixed(0.0, 1.5, 12.25, 12.5, 1.5, 0.25),
			fixed(0.0, 1.5, -12.25, 12.5, 1.5, 0.25),
			fixed(12.25, 1.5, 0.0, 0.25, 1.5, 12.0),
			fixed(-12.25, 1.5, 0.0, 0.25, 1.5, 12.0),
			fixed(0.0, 1.45, -4.5, 0.25, 0.25, 0.25),
			fixed(0.0, 1.45, 0.0, 1.5, 1.45, 0.2),
			fixed(-6.0, 0.5, 6.0, 1.2, 0.5, 0.9),
			fixed(6.0, 0.5, -6.0, 1.2, 0.5, 0.9),
			fixed(-4.0, 1.5, -4.0, 0.4, 1.5, 0.4),
			fixed(4.0, 1.5, 4.0, 0.4, 1.5, 0.4),
			Hunt3.hider_spec,
			{ kind: Character, shape: Capsule({ r: 0.35, half: 0.5 }), material: 0, layer: 2, mask: 7, report: True, bullet: False, at: { ..Phys.identity, x: 0.0, y: 0.9, z: -8.0 } },
		],
		0,
	)

	## The bodies of the room: the first `room` specs.
	room : U64
	room = 11

	## Props: 36, on a grid of 6 by 6 with 4 m between places.
	prop_count : U64
	prop_count = 36

	## The hider looks like a large crate. Its mass (density 1) scales its kicks.
	hider_spec : Phys.Spec
	hider_spec = prop(Box({ hx: 0.55, hy: 0.55, hz: 0.55 }), 8.0, 0.55, 8.0)

	hider_mass : F32
	hider_mass = 1.331

	## Add the arena in this step. Every peer and the server add it in the same order, so the
	## handles are the same in each world.
	arena : Sim(b) -> (Sim(b), Hunt3.Roles)
	arena = |s| (add_from(s, 0), Hunt3.roles)

	roles : Hunt3.Roles
	roles = { hunter: Phys.Body.make(12, 0), hider: Phys.Body.make(11, 0), first_prop: 13 }

	## The look after a mouse motion of (`dx`, `dy`) CSS pixels: a motion to the right lowers
	## the yaw, a motion down lowers the pitch. The yaw stays within -pi to pi, the pitch within
	## `max_pitch`.
	look : F32, F32, F32, F32 -> (F32, F32)
	look = |yaw, pitch, dx, dy| {
		y = yaw - dx * Hunt3.sensitivity
		wrapped = if (y > pi) y - 2 * pi else if (y < -pi) y + 2 * pi else y
		(wrapped, (pitch - dy * Hunt3.sensitivity).max(-Hunt3.max_pitch).min(Hunt3.max_pitch))
	}

	## The eye of the hunter at the pose of its body.
	eye : Phys.Pose -> Vec3.Vec3
	eye = |p| { x: p.x, y: p.y + Hunt3.eye_height, z: p.z }

	## The camera at the hunter: first person at the eye, or third person 3.5 m behind it.
	camera : Phys.Pose, F32, F32, [First, Third] -> Camera.Camera
	camera = |p, yaw, pitch, view| {
		at = Hunt3.eye(p)
		match view {
			First => Camera.fly(at, yaw, pitch)
			Third => {
				back = Vec3.scale(Camera.forward(yaw, pitch), -3.5)
				Camera.look_at({ x: at.x + back.x, y: at.y + back.y + 0.8, z: at.z + back.z }, at)
			}
		}
	}

	## The drives of one step: the hunter walks and jumps; the hider kicks toward its speed,
	## hops, or locks in place. A shot that found the hider puts it at a new place.
	drive : Sim(b), Hunt3.Roles, Hunt3.Pad, Hunt3.Pad, Hunt3.Shot, U64 -> Sim(b)
	drive = |s, rs, h, d, shot, found| {
		# Read the view before `walk`: a later read keeps `s` alive and the walk copies the batch.
		hider = hider_drive(s, rs.hider, d, shot, found)
		walk(s, rs, h).drive(rs.hider, hider)
	}

	## One step of both roles on view `view`: the shot of the hunter, the drives, the score.
	play_at : Sim(b), U64, Hunt3.Roles, Hunt3.Score, Hunt3.Pad, Hunt3.Pad -> (Sim(b), Hunt3.Score)
	play_at = |s, view, rs, sc, h, d| {
		shot = if (Hunt3.can_fire(sc, h)) Hunt3.shoot(s, view, rs, h, s.pose(rs.hunter) ?? Phys.identity) else NoShot
		(Hunt3.drive(s, rs, h, d, shot, sc.found), Hunt3.score(sc, h, shot))
	}

	## `play_at` on the view of the step.
	play : Sim(b), Hunt3.Roles, Hunt3.Score, Hunt3.Pad, Hunt3.Pad -> (Sim(b), Hunt3.Score)
	play = |s, rs, sc, h, d| Hunt3.play_at(s, s.view_step(), rs, sc, h, d)

	## A predicted step of a client: its own hunter from its pad, the hider placed where the
	## server last said. The score is the client's guess; the server's verdict counts.
	predict : Sim(b), Hunt3.Roles, Hunt3.Score, Hunt3.Pad, Phys.Pose -> (Sim(b), Hunt3.Score)
	predict = |s, rs, sc, h, there| {
		shot = if (Hunt3.can_fire(sc, h)) Hunt3.shoot(s, s.view_step(), rs, h, s.pose(rs.hunter) ?? Phys.identity) else NoShot
		(walk(s, rs, h).drive(rs.hider, Place(there)), Hunt3.score(sc, h, shot))
	}

	## May the hunter fire in this step.
	can_fire : Hunt3.Score, Hunt3.Pad -> Bool
	can_fire = |sc, pad| pad.fire and sc.cool == 0

	## The hitscan ray of the hunter from the eye over `from`, along the look of the pad,
	## against view `view` (`Sim.ray_at`).
	shoot : Sim(b), U64, Hunt3.Roles, Hunt3.Pad, Phys.Pose -> Hunt3.Shot
	shoot = |s, view, rs, pad, from| {
		dir = Camera.forward(pad.yaw, pad.pitch)
		at = Hunt3.eye(from)
		ask = { what: Ray({ dx: dir.x, dy: dir.y, dz: dir.z, len: Hunt3.reach }), from: { ..Phys.identity, x: at.x, y: at.y, z: at.z }, mask: Hunt3.shot_mask, at: Now }
		match s.ray_at(view, ask) {
			Ok(answer) => Hunt3.classify(answer, rs)
			Err(_) => Missed
		}
	}

	## What a ray answer means in the game.
	classify : Phys.Answer, Hunt3.Roles -> Hunt3.Shot
	classify = |answer, rs|
		match answer {
			Miss => Missed
			Hit(h) =>
				if h.body == rs.hider {
					Found({ x: h.x, y: h.y, z: h.z })
				} else if h.body.slot() >= rs.first_prop {
					Wrong({ x: h.x, y: h.y, z: h.z })
				} else {
					Missed
				}
		}

	## The score after one step with this pad and shot.
	score : Hunt3.Score, Hunt3.Pad, Hunt3.Shot -> Hunt3.Score
	score = |sc, pad, shot| {
		fired = Hunt3.can_fire(sc, pad)
		cool = if (fired) Hunt3.cooldown else if (sc.cool > 0) sc.cool - 1 else 0
		shots = if (fired) sc.shots + 1 else sc.shots
		match shot {
			Found(at) => { ..sc, shots, cool, found: sc.found + 1, burst: True, hit_found: True, hit: at }
			Wrong(at) => {
				hp = if (sc.hunter_hp > 1) sc.hunter_hp - 1 else Hunt3.hunter_hp
				rounds = if (sc.hunter_hp > 1) sc.rounds else sc.rounds + 1
				{ ..sc, shots, cool, wrong: sc.wrong + 1, hunter_hp: hp, rounds, burst: True, hit_found: False, hit: at }
			}
			_ => { ..sc, shots, cool, burst: False }
		}
	}

	## Where the hider goes after it is found the `n`-th time: over the floor, inside the walls.
	respawn : U64 -> Phys.Pose
	respawn = |n| { ..Phys.identity, x: (n * 7 % 19).to_f32() - 9.0, y: 2.5, z: (n * 11 % 17).to_f32() - 8.0 }

	## The target of the hider bot in period `phase` (240 steps each).
	target : U64 -> { x : F32, z : F32 }
	target = |phase| { x: 18.0 * noise(2 * phase + 1) - 9.0, z: 18.0 * noise(2 * phase + 2) - 9.0 }

	## The hider bot: it walks to a place that changes every 240 steps, hops now and then, and
	## locks in place at the place in every second period.
	bot : U64, Sim(b), Hunt3.Roles -> Hunt3.Pad
	bot = |tick, s, rs| {
		phase = tick // 240
		goal = Hunt3.target(phase)
		p = s.pose(rs.hider) ?? Hunt3.hider_spec.at
		dx = goal.x - p.x
		dz = goal.z - p.z
		near = dx * dx + dz * dz < 0.36
		{ ..Hunt3.idle, fwd: if (near) 0 else 1, yaw: Math.atan2({ x: dz, y: dx }), jump: tick % 83 == 0 and !near, lock: near and phase % 2 == 0 }
	}

	## The pose of `body` in the bytes of a snapshot (`Snapshot` words).
	snapshot_pose : List(U8), Phys.Body -> Try(Phys.Pose, [Missing])
	snapshot_pose = |bytes, body| find_body(bytes, body, 0, Wire.word_at(bytes, 12).to_u64())

	## A book of the pads of `capacity` steps, by step.
	book : U64 -> List(Hunt3.Entry)
	book = |capacity| List.repeat(empty_entry(0), capacity.max(1))

	## Put the pad of one role for `step`. An entry of an older step is cleared first.
	put : List(Hunt3.Entry), U64, [Hunter, Hider], Hunt3.Pad -> List(Hunt3.Entry)
	put = |b, step, role, pad| {
		i = step % b.len()
		old = b.get(i) ?? empty_entry(step)
		e = if (old.step == step) old else empty_entry(step)
		next =
			match role {
				Hunter => { ..e, hunter: pad, got_hunter: True }
				Hider => { ..e, hider: pad, got_hider: True }
			}
		if i < b.len() {
			b.set(i, next) ?? []
		} else {
			b
		}
	}

	## The pads of `step`, and whether both came.
	entry : List(Hunt3.Entry), U64 -> (Hunt3.Entry, Bool)
	entry = |b, step| {
		e = b.get(step % b.len()) ?? empty_entry(0)
		if (e.step == step) (e, e.got_hunter and e.got_hider) else (empty_entry(step), False)
	}

	## The distance of two poses.
	distance : Phys.Pose, Phys.Pose -> F32
	distance = |a, b| {
		dx = a.x - b.x
		dy = a.y - b.y
		dz = a.z - b.z
		Math.sqrt(dx * dx + dy * dy + dz * dz)
	}
}

pi : F32
pi = 3.14159265

empty_entry : U64 -> Hunt3.Entry
empty_entry = |step| { step, hunter: Hunt3.idle, hider: Hunt3.idle, got_hunter: False, got_hider: False }

find_body : List(U8), Phys.Body, U64, U64 -> Try(Phys.Pose, [Missing])
find_body = |bytes, body, i, count|
	if i >= count {
		Err(Missing)
	} else {
		match Snapshot.body_at(bytes, 16 + i * Snapshot.body_words * 4) {
			Ok(b) => if (b.slot == body.slot() and b.gen == body.gen()) Ok(b.pose) else find_body(bytes, body, i + 1, count)
			Err(_) => Err(Missing)
		}
	}

fixed : F32, F32, F32, F32, F32, F32 -> Phys.Spec
fixed = |x, y, z, hx, hy, hz| { kind: Static, shape: Box({ hx, hy, hz }), material: 0, layer: 4, mask: 7, report: False, bullet: False, at: { ..Phys.identity, x, y, z } }

prop : Phys.Shape, F32, F32, F32 -> Phys.Spec
prop = |shape, x, y, z| { kind: Dynamic, shape, material: 0, layer: 1, mask: 7, report: True, bullet: False, at: { ..Phys.identity, x, y, z } }

# Prop i: kind i % 3 (box, sphere, capsule), size (i // 3) % 3 (small, middle, large), at grid
# place (i % 6, i // 6) with a small shift, at rest on the floor or on a table.
prop_spec : U64 -> Phys.Spec
prop_spec = |i| {
	col = i % 6
	row = i // 6
	x = -10.0 + 4.0 * col.to_f32() + noise(i + 100) * 0.5 - 0.25
	z = -10.0 + 4.0 * row.to_f32() + noise(i + 200) * 0.5 - 0.25
	on_table = (col == 1 and row == 4) or (col == 4 and row == 1)
	base = if (on_table) 1.0 else 0.0
	s = 0.25 + 0.15 * ((i // 3) % 3).to_f32()
	match i % 3 {
		0 => prop(Box({ hx: s, hy: s, hz: s }), x, base + s, z)
		1 => prop(Sphere({ r: s }), x, base + s, z)
		_ => prop(Capsule({ r: 0.6 * s, half: 0.8 * s }), x, base + 1.4 * s, z)
	}
}

add_props : List(Phys.Spec), U64 -> List(Phys.Spec)
add_props = |l, i| if (i < Hunt3.prop_count) add_props(l.append(prop_spec(i)), i + 1) else l

add_from : Sim(b), U64 -> Sim(b)
add_from = |s, i|
	match Hunt3.specs.get(i) {
		Ok(spec) => {
			(s1, _) = s.add(spec)
			add_from(s1, i + 1)
		}
		Err(_) => s
	}

# The walk of the hunter: along the look and to its right, at most `walk_speed`.
walk : Sim(b), Hunt3.Roles, Hunt3.Pad -> Sim(b)
walk = |s, rs, h| {
	f = Camera.forward(h.yaw, 0)
	r = Camera.right(h.yaw)
	vx = h.fwd * f.x + h.side * r.x
	vz = h.fwd * f.z + h.side * r.z
	len = Math.sqrt(vx * vx + vz * vz)
	k = if (len > 1) Hunt3.walk_speed / len else Hunt3.walk_speed
	s.drive(rs.hunter, Move({ dx: vx * k, dy: Hunt3.jump_speed, dz: vz * k, jump: h.jump }))
}

hider_drive : Sim(b), Phys.Body, Hunt3.Pad, Hunt3.Shot, U64 -> Phys.Drive
hider_drive = |s, hider, d, shot, found|
	match shot {
		Found(_) => Place(Hunt3.respawn(found))
		_ =>
			if d.lock {
				Place(s.pose(hider) ?? Hunt3.hider_spec.at)
			} else {
				v = s.velocity(hider) ?? { vx: 0, vy: 0, vz: 0, wx: 0, wy: 0, wz: 0 }
				f = Camera.forward(d.yaw, 0)
				want = d.fwd * Hunt3.hider_speed
				dvx = (want * f.x - v.vx).max(-0.4).min(0.4)
				dvz = (want * f.z - v.vz).max(-0.4).min(0.4)
				hop = if (d.jump and v.vy < 0.3 and v.vy > -0.3) 5.0 else 0.0
				Kick({ ix: dvx * Hunt3.hider_mass, iy: hop * Hunt3.hider_mass, iz: dvz * Hunt3.hider_mass })
			}
	}

# A number from 0 to 1 for `n`, the same on every target.
noise : U64 -> F32
noise = |n| {
	a = n.to_u32_wrap().times_wrap(2654435761).bitwise_xor(0x9E3779B9)
	b = a.bitwise_xor(a.shr_zf_wrap(15)).times_wrap(2246822519)
	c = b.bitwise_xor(b.shr_zf_wrap(13)).times_wrap(3266489917)
	c.bitwise_xor(c.shr_zf_wrap(16)).shr_zf_wrap(8).to_f32() / 16777216
}

# Tests: the arena in an inline CPU world of the demo's config.

config : Phys.Config
config = { ..Phys.config(64), keep: 4, out: { poses: All, velocities: True } }

# One step: gate, the drives, seal, take.
one : Sim(b), (Sim(b) -> Sim(b)) -> Sim(b) where [b.send : b, {}, U64, List(U8) -> (b, {}), b.take : b, {}, Sim.Seen, (Sim.Seen, Wire.Arrival, src -> Sim.Seen) -> (b, Sim.Seen), src.u32_at : src, U64 -> U32]
one = |s, f| {
	(g, _) = s.gate()
	(sealed, _) = f(g).seal({})
	sealed.take({})
}

steps : Sim(b), U64, (Sim(b) -> Sim(b)) -> Sim(b) where [b.send : b, {}, U64, List(U8) -> (b, {}), b.take : b, {}, Sim.Seen, (Sim.Seen, Wire.Arrival, src -> Sim.Seen) -> (b, Sim.Seen), src.u32_at : src, U64 -> U32]
steps = |s, n, f| if (n == 0) s else steps(one(s, f), n - 1, f)

started : (Sim(Inline), Hunt3.Roles)
started = {
	s = Sim.start(config, Inline.new([])) ?? crash "refused"
	(s1, rs) = Hunt3.arena(s)
	(one(s1, |x| x), rs)
}

settled : (Sim(Inline), Hunt3.Roles)
settled = {
	(s0, rs) = started
	(steps(s0, 20, |x| x), rs)
}

# The yaw that looks from `a` to `b` in the level plane.
yaw_to : Phys.Pose, Phys.Pose -> F32
yaw_to = |a, b| Math.atan2({ x: b.z - a.z, y: b.x - a.x })

# The pitch that looks from the eye over `a` to `b`.
pitch_to : Phys.Pose, Phys.Pose -> F32
pitch_to = |a, b| {
	e = Hunt3.eye(a)
	dx = b.x - e.x
	dz = b.z - e.z
	Math.atan2({ x: Math.sqrt(dx * dx + dz * dz), y: b.y - e.y })
}

aim_at : Phys.Pose, Phys.Pose -> Hunt3.Pad
aim_at = |a, b| { ..Hunt3.idle, fire: True, yaw: yaw_to(a, b), pitch: pitch_to(a, b) }

about : F32, F32, F32 -> Bool
about = |a, b, tol| (a - b).abs() <= tol

# 11 room bodies, the hider, the hunter and 36 props; the props are boxes, spheres and capsules.
expect Hunt3.specs.len() == 49 and Hunt3.room == 11 and Hunt3.roles.first_prop.to_u64() == Hunt3.room + 2

expect {
	shapes = Hunt3.specs.drop_first(13).fold(
		{ b: 0, s: 0, c: 0 },
		|n, sp| match sp.shape {
			Box(_) => { ..n, b: n.b + 1 }
			Sphere(_) => { ..n, s: n.s + 1 }
			_ => { ..n, c: n.c + 1 }
		},
	)
	shapes == { b: 12, s: 12, c: 12 }
}

# No prop stands in the lane between the hunter's start and the divider (the depth probe).
expect Hunt3.specs.drop_first(13).all(|sp| sp.at.x.abs() > 1.2 or sp.at.z > 1.0 or sp.at.z < -8.5)

# The arena gives the handles that `roles` names, at the poses of the specs.
expect {
	(s, rs) = started
	hunter = s.pose(rs.hunter) ?? Phys.identity
	hider = s.pose(rs.hider) ?? Phys.identity
	first = s.pose(Phys.Body.make(rs.first_prop, 0)) ?? Phys.identity
	want = (Hunt3.specs.get(13) ?? Hunt3.hider_spec).at
	hunter.z == -8.0 and hider.x == 8.0 and hider.z == 8.0 and first.x == want.x and first.z == want.z
		and s.shape(rs.hunter) == Ok(Capsule({ r: 0.35, half: 0.5 }))
}

# The props come to rest where they were put (on the floor or on a table).
expect {
	(s, rs) = settled
	still = |i| {
		p = s.pose(Phys.Body.make(rs.first_prop + i, 0)) ?? Phys.identity
		want = (Hunt3.specs.get(13 + i.to_u64()) ?? Hunt3.hider_spec).at
		about(p.x, want.x, 0.05) and about(p.y, want.y, 0.05) and about(p.z, want.z, 0.05)
	}
	# Props 10 and 25 stand on the tables.
	still(0) and still(1) and still(2) and still(7) and still(10) and still(16) and still(25) and still(35)
}

# A ray with the shot mask goes through the hunter: from behind, it hits the lamp.
expect {
	(s, rs) = settled
	h = s.pose(rs.hunter) ?? Phys.identity
	at = Hunt3.eye(h)
	ask = { what: Ray({ dx: 0, dy: 0, dz: 1, len: 10 }), from: { ..Phys.identity, x: at.x, y: at.y, z: at.z - 1.5 }, mask: Hunt3.shot_mask, at: Now }
	match s.ray_at(s.view_step(), ask) {
		Ok(Hit(hit)) => hit.body == Phys.Body.make(5, 0)
		_ => False
	}
}

expect Hunt3.classify(Hit({ body: Phys.Body.make(11, 0), x: 1, y: 2, z: 3, nx: 0, ny: 0, nz: 0 }), Hunt3.roles) == Found({ x: 1, y: 2, z: 3 })
expect Hunt3.classify(Hit({ body: Phys.Body.make(13, 0), x: 1, y: 2, z: 3, nx: 0, ny: 0, nz: 0 }), Hunt3.roles) == Wrong({ x: 1, y: 2, z: 3 })
expect Hunt3.classify(Hit({ body: Phys.Body.make(12, 0), x: 1, y: 2, z: 3, nx: 0, ny: 0, nz: 0 }), Hunt3.roles) == Missed
expect Hunt3.classify(Hit({ body: Phys.Body.make(6, 0), x: 1, y: 2, z: 3, nx: 0, ny: 0, nz: 0 }), Hunt3.roles) == Missed
expect Hunt3.classify(Hit({ body: Phys.Body.make(11, 1), x: 1, y: 2, z: 3, nx: 0, ny: 0, nz: 0 }), Hunt3.roles) == Missed
expect Hunt3.classify(Miss, Hunt3.roles) == Missed

fire : Hunt3.Pad
fire = { ..Hunt3.idle, fire: True }

# A shot starts the cooldown; the cooldown counts down; a found hider makes a burst there.
expect {
	a = Hunt3.score(Hunt3.start_score, fire, Found({ x: 1, y: 2, z: 3 }))
	b = Hunt3.score(a, fire, NoShot)
	c = Hunt3.score(b, Hunt3.idle, NoShot)
	a.shots == 1 and a.cool == Hunt3.cooldown and a.found == 1 and a.burst and a.hit_found and a.hit == { x: 1, y: 2, z: 3 }
		and b.shots == 1 and b.cool == Hunt3.cooldown - 1 and !b.burst and !Hunt3.can_fire(b, fire)
		and c.cool == Hunt3.cooldown - 2 and Hunt3.can_fire(Hunt3.start_score, fire) and !Hunt3.can_fire(Hunt3.start_score, Hunt3.idle)
}

# A wrong hit costs a point; the last point starts a new round.
expect {
	a = Hunt3.score(Hunt3.start_score, fire, Wrong({ x: 0, y: 0, z: 0 }))
	b = Hunt3.score({ ..Hunt3.start_score, hunter_hp: 1 }, fire, Wrong({ x: 0, y: 0, z: 0 }))
	a.hunter_hp == Hunt3.hunter_hp - 1 and a.wrong == 1 and a.rounds == 0 and a.burst and !a.hit_found
		and b.hunter_hp == Hunt3.hunter_hp and b.rounds == 1
}

# The look: a motion to the right lowers the yaw, a motion down lowers the pitch.
expect {
	(y1, p1) = Hunt3.look(0, 0, 100, 0)
	(y2, p2) = Hunt3.look(0, 0, 0, 100)
	(y3, p3) = Hunt3.look(0.5, 0.2, -40, -40)
	about(y1, -0.25, 0.0001) and p1 == 0 and y2 == 0 and about(p2, -0.25, 0.0001) and about(y3, 0.6, 0.0001) and about(p3, 0.3, 0.0001)
}

# The pitch stays within `max_pitch`; the yaw wraps to -pi to pi.
expect {
	(_, up) = Hunt3.look(0, 0, 0, -10000)
	(_, down) = Hunt3.look(0, 0, 0, 10000)
	(y, _) = Hunt3.look(3.0, 0, -200, 0)
	(z, _) = Hunt3.look(-3.0, 0, 200, 0)
	up == Hunt3.max_pitch and down == -Hunt3.max_pitch and about(y, 3.5 - 2 * pi, 0.0001) and about(z, -3.5 + 2 * pi, 0.0001)
}

# The first person camera is at the eye and looks along the look; the third is behind and over it.
expect {
	p = { ..Phys.identity, x: 1, y: 1, z: 2 }
	a = Hunt3.camera(p, 0, 0, First)
	b = Hunt3.camera(p, 0, 0, Third)
	a.eye == { x: 1, y: 1 + Hunt3.eye_height, z: 2 } and about(a.target.z - a.eye.z, 1, 0.0001)
		and about(b.eye.z, -1.5, 0.0001) and b.eye.y > a.eye.y and b.target == a.eye
}

# At the start the look hits the lamp, which is part of the room: no prop is hit.
expect {
	(s, rs) = settled
	from = s.pose(rs.hunter) ?? Phys.identity
	Hunt3.shoot(s, s.view_step(), rs, fire, from) == Missed
}

# A ray at a prop is wrong, at the hider found; a ray to the sky and a gone view miss.
expect {
	(s, rs) = settled
	from = s.pose(rs.hunter) ?? Phys.identity
	first = s.pose(Phys.Body.make(rs.first_prop, 0)) ?? Phys.identity
	hider = s.pose(rs.hider) ?? Phys.identity
	at_prop = Hunt3.shoot(s, s.view_step(), rs, aim_at(from, first), from)
	at_hider = Hunt3.shoot(s, s.view_step(), rs, aim_at(from, hider), from)
	sky = Hunt3.shoot(s, s.view_step(), rs, { ..fire, pitch: 1.3 }, from)
	gone = Hunt3.shoot(s, 0, rs, aim_at(from, first), from)
	near = match at_prop {
		Wrong(at) => about(at.x, first.x, 0.6) and about(at.z, first.z, 0.6)
		_ => False
	}
	found = match at_hider {
		Found(at) => about(at.x, hider.x, 0.6) and about(at.z, hider.z, 0.6)
		_ => False
	}
	near and found and sky == Missed and gone == Missed
}

# The hunter walks along its look at its speed; to the side it goes right; it jumps.
expect {
	(s0, rs) = settled
	ahead = steps(s0, 30, |s| Hunt3.drive(s, rs, { ..Hunt3.idle, fwd: 1 }, Hunt3.idle, NoShot, 0))
	left = steps(s0, 30, |s| Hunt3.drive(s, rs, { ..Hunt3.idle, fwd: 1, yaw: pi / 2 }, Hunt3.idle, NoShot, 0))
	right = steps(s0, 30, |s| Hunt3.drive(s, rs, { ..Hunt3.idle, side: 1 }, Hunt3.idle, NoShot, 0))
	jumped = steps(s0, 10, |s| Hunt3.drive(s, rs, { ..Hunt3.idle, jump: True }, Hunt3.idle, NoShot, 0))
	start = s0.pose(rs.hunter) ?? Phys.identity
	a = ahead.pose(rs.hunter) ?? Phys.identity
	b = left.pose(rs.hunter) ?? Phys.identity
	c = right.pose(rs.hunter) ?? Phys.identity
	d = jumped.pose(rs.hunter) ?? Phys.identity
	a.z > start.z + 1.8 and about(a.x, start.x, 0.05) and b.x > start.x + 1.8 and c.x < start.x - 1.8 and about(c.z, start.z, 0.05) and d.y > start.y + 0.5
}

# Fwd and side at once go no faster than the walk speed.
expect {
	(s0, rs) = settled
	moved = steps(s0, 30, |s| Hunt3.drive(s, rs, { ..Hunt3.idle, fwd: 1, side: 1 }, Hunt3.idle, NoShot, 0))
	start = s0.pose(rs.hunter) ?? Phys.identity
	p = moved.pose(rs.hunter) ?? Phys.identity
	dist = Math.sqrt((p.x - start.x) * (p.x - start.x) + (p.z - start.z) * (p.z - start.z))
	dist < 30.0 / 60.0 * Hunt3.walk_speed + 0.1 and dist > 1.8
}

# The hider kicks along its yaw; a lock keeps it in place; a found hider goes to its new place.
expect {
	(s0, rs) = settled
	go = { ..Hunt3.idle, fwd: 1, yaw: pi }
	moved = steps(s0, 30, |s| Hunt3.drive(s, rs, Hunt3.idle, go, NoShot, 0))
	locked = steps(moved, 30, |s| Hunt3.drive(s, rs, Hunt3.idle, { ..go, lock: True }, NoShot, 0))
	a = moved.pose(rs.hider) ?? Phys.identity
	b = locked.pose(rs.hider) ?? Phys.identity
	found = steps(locked, 3, |s| Hunt3.drive(s, rs, Hunt3.idle, Hunt3.idle, if (s.now() == locked.now()) Found({ x: 0, y: 0, z: 0 }) else NoShot, 4))
	c = found.pose(rs.hider) ?? Phys.identity
	v = locked.velocity(rs.hider) ?? { vx: 9, vy: 9, vz: 9, wx: 9, wy: 9, wz: 9 }
	a.z < 7.0 and about(a.x, 8.0, 0.3) and Hunt3.distance(a, b) < 0.2 and v.vz.abs() < 0.01
		and about(c.x, Hunt3.respawn(4).x, 0.05) and about(c.z, Hunt3.respawn(4).z, 0.05)
}

# A held jump hops once: in the air the hider does not hop again.
expect {
	(s0, rs) = settled
	jumped = steps(s0, 20, |s| Hunt3.drive(s, rs, Hunt3.idle, { ..Hunt3.idle, jump: True }, NoShot, 0))
	a = s0.pose(rs.hider) ?? Phys.identity
	b = jumped.pose(rs.hider) ?? Phys.identity
	b.y > a.y + 0.4 and b.y < a.y + 2.5
}

# The bot depends on the step and the view only; it walks toward its target.
expect {
	(s, rs) = settled
	a = Hunt3.bot(1, s, rs)
	b = Hunt3.bot(1, s, rs)
	goal = Hunt3.target(0)
	way = Camera.forward(a.yaw, 0)
	dx = goal.x - 8.0
	dz = goal.z - 8.0
	len = Math.sqrt(dx * dx + dz * dz)
	a == b and a.fwd == 1 and !a.lock and about(way.x, dx / len, 0.01) and about(way.z, dz / len, 0.01) and Hunt3.bot(83, s, rs).jump
}

# At its target in an even period, the bot locks; in an odd period it stands without a lock.
expect {
	(s0, rs) = settled
	goal = Hunt3.target(0)
	odd = Hunt3.target(1)
	there = steps(s0, 2, |s| s.drive(rs.hider, Place({ ..Phys.identity, x: goal.x, y: 0.55, z: goal.z })))
	there2 = steps(s0, 2, |s| s.drive(rs.hider, Place({ ..Phys.identity, x: odd.x, y: 0.55, z: odd.z })))
	Hunt3.bot(1, there, rs).lock and Hunt3.bot(1, there, rs).fwd == 0 and !Hunt3.bot(241, there2, rs).lock and Hunt3.bot(241, there2, rs).fwd == 0
}

inside : U64 -> Bool
inside = |n| {
	p = Hunt3.respawn(n)
	t = Hunt3.target(n)
	if (n == 0) True else p.x.abs() <= 11 and p.z.abs() <= 11 and t.x.abs() <= 11 and t.z.abs() <= 11 and inside(n - 1)
}

expect inside(60) and Hunt3.respawn(1).x != Hunt3.respawn(2).x

expect Hunt3.distance({ ..Phys.identity, x: 2, y: 3, z: 6 }, Phys.identity) == 7

# play: a held fire shoots once in the cooldown; the shot at a prop counts as wrong.
expect {
	(s0, rs) = settled
	from = s0.pose(rs.hunter) ?? Phys.identity
	first = s0.pose(Phys.Body.make(rs.first_prop, 0)) ?? Phys.identity
	pad = aim_at(from, first)
	(s2, a) = Hunt3.play(s0, rs, Hunt3.start_score, pad, Hunt3.idle)
	(_, b) = Hunt3.play(s2, rs, a, pad, Hunt3.idle)
	a.shots == 1 and a.wrong == 1 and a.hunter_hp == Hunt3.hunter_hp - 1 and b.shots == 1 and !b.burst
}

# play_at a view that is gone misses.
expect {
	(s0, rs) = settled
	from = s0.pose(rs.hunter) ?? Phys.identity
	first = s0.pose(Phys.Body.make(rs.first_prop, 0)) ?? Phys.identity
	(_, a) = Hunt3.play_at(s0, 0, rs, Hunt3.start_score, aim_at(from, first), Hunt3.idle)
	a.shots == 1 and a.wrong == 0 and !a.burst
}

# predict places the hider where the server said and walks the hunter.
expect {
	(s0, rs) = settled
	there = { ..Phys.identity, x: -2.0, y: 3.0, z: 5.0 }
	s1 = steps(s0, 4, |s| Hunt3.predict(s, rs, Hunt3.start_score, { ..Hunt3.idle, fwd: 1 }, there).0)
	p = s1.pose(rs.hider) ?? Phys.identity
	h = s1.pose(rs.hunter) ?? Phys.identity
	about(p.x, -2.0, 0.01) and about(p.z, 5.0, 0.01) and p.y < 3.0 and p.y > 2.8 and h.z > -8.0
}

# The book keeps the pads of a step; a later step of the same place clears the old one.
expect {
	b = Hunt3.put(Hunt3.book(4), 1, Hunter, { ..Hunt3.idle, fwd: 1 })
	(e1, both1) = Hunt3.entry(b, 1)
	b2 = Hunt3.put(b, 1, Hider, Hunt3.idle)
	(e2, both2) = Hunt3.entry(b2, 1)
	(e5, both5) = Hunt3.entry(Hunt3.put(b2, 5, Hunter, Hunt3.idle), 5)
	(e1b, _) = Hunt3.entry(b2, 5)
	e1.hunter.fwd == 1 and !both1 and both2 and e2.hunter.fwd == 1 and e5.hunter.fwd == 0 and !both5 and e1b.step == 5 and !e1b.got_hunter
}

# A snapshot gives the pose of a body; a body that is not in it is missing.
expect {
	pose = { ..Phys.identity, x: 1, y: 2, z: 3, qy: 0.6, qw: 0.8 }
	bytes = Snapshot.encode({ step: 7, bodies: [{ slot: 12, gen: 0, kind: Character, shape: Capsule({ r: 0.35, half: 0.5 }), material: 0, layer: 2, mask: 7, report: True, bullet: False, pose, velocity: { vx: 0, vy: 0, vz: 0, wx: 0, wy: 0, wz: 0 }, asleep: False }], private: NoPrivate })
	Hunt3.snapshot_pose(bytes, Hunt3.roles.hunter) == Ok(pose) and Hunt3.snapshot_pose(bytes, Hunt3.roles.hider) == Err(Missing)
}
