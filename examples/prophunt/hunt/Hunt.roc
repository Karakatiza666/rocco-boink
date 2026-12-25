## The rules of the prop hunt demo on a 2D side view (a `D2` world: x right, y up). A hunter
## (a character capsule) looks for a hider (a dynamic box that looks like a crate) among real
## props. The hunter shoots a hitscan ray: a hit on the hider counts as found and puts the hider
## at a new place; a hit on a real prop costs the hunter one point. The hider moves with kicks,
## hops, and locks in place (`Place` stops it).
##
## Gameplay reads only the view of the world and the pads, so every peer that gets the same
## pads in the same steps makes the same batches.
import math.Math
import phys.Phys
import phys.Sim
import phys.Snapshot
import phys.Wire
import cpu.Inline

Hunt :: [].{

	## The input of one role for one step. `move`, `aim`: -1 to 1. `face`: -1 or 1, the side
	## that the hunter looks to. `fire` is held; the cooldown makes the shots.
	Pad : { move : F32, aim : F32, face : F32, jump : Bool, fire : Bool, lock : Bool }

	## The bodies of the two roles. Real props are the bodies from slot `first_prop`.
	Roles : { hunter : Phys.Body, hider : Phys.Body, first_prop : U32 }

	## What a shot hit.
	Shot : [NoShot, Missed, Found({ x : F32, y : F32 }), Wrong({ x : F32, y : F32 })]

	## `burst`: a hit in this step, at (`hit_x`, `hit_y`), for the debris of the effects world.
	Score : { shots : U64, found : U64, wrong : U64, hunter_hp : U64, rounds : U64, cool : U64, burst : Bool, hit_x : F32, hit_y : F32 }

	## The pads of one step of a lockstep peer, as they came.
	Entry : { step : U64, hunter : Hunt.Pad, hider : Hunt.Pad, got_hunter : Bool, got_hider : Bool }

	idle : Hunt.Pad
	idle = { move: 0, aim: 0, face: 1, jump: False, fire: False, lock: False }

	## Layers: 1 props and the hider, 2 the hunter, 4 the room. A shot sees props and the room.
	shot_mask : U32
	shot_mask = 5

	## Steps between two shots.
	cooldown : U64
	cooldown = 20

	hunter_hp : U64
	hunter_hp = 10

	start_score : Hunt.Score
	start_score = { shots: 0, found: 0, wrong: 0, hunter_hp: Hunt.hunter_hp, rounds: 0, cool: 0, burst: False, hit_x: 0, hit_y: 0 }

	## The bodies that the arena adds, in order: the floor, two walls, the hider, the hunter,
	## then the props.
	specs : List(Phys.Spec)
	specs = [
		fixed(Box({ hx: 13.0, hy: 1.0, hz: 1.0 }), 0.0, -1.0),
		fixed(Box({ hx: 1.0, hy: 9.0, hz: 1.0 }), -13.0, 8.0),
		fixed(Box({ hx: 1.0, hy: 9.0, hz: 1.0 }), 13.0, 8.0),
		Hunt.hider_spec,
		{ kind: Character, shape: Capsule({ r: 0.35, half: 0.45 }), material: 0, layer: 2, mask: 7, report: True, bullet: False, at: { ..Phys.identity, x: -8.0, y: 0.85 } },
		prop(Box({ hx: 0.5, hy: 0.5, hz: 0.5 }), -10.5, 0.5),
		prop(Box({ hx: 0.7, hy: 0.4, hz: 0.5 }), -6.0, 0.4),
		prop(Box({ hx: 0.5, hy: 0.5, hz: 0.5 }), -3.0, 0.5),
		prop(Box({ hx: 0.4, hy: 0.4, hz: 0.4 }), -3.0, 1.4),
		prop(Sphere({ r: 0.45 }), -0.5, 0.45),
		prop(Box({ hx: 0.5, hy: 0.5, hz: 0.5 }), 1.5, 0.5),
		prop(Sphere({ r: 0.5 }), 3.5, 0.5),
		prop(Box({ hx: 0.6, hy: 0.3, hz: 0.5 }), 9.0, 0.3),
		prop(Box({ hx: 0.5, hy: 0.5, hz: 0.5 }), 10.5, 0.5),
		prop(Sphere({ r: 0.4 }), 11.5, 0.4),
	]

	hider_spec : Phys.Spec
	hider_spec = prop(Box({ hx: 0.5, hy: 0.5, hz: 0.5 }), 6.0, 0.5)

	## Add the arena in this step. Every peer and the server add it in the same order, so the
	## handles are the same in each world.
	arena : Sim(b) -> (Sim(b), Hunt.Roles)
	arena = |s| {
		(add_from(s, 0), { hunter: Phys.Body.make(4, 0), hider: Phys.Body.make(3, 0), first_prop: 5 })
	}

	## The drives of one step: the hunter walks and jumps; the hider kicks toward its speed,
	## hops, or locks in place. A shot that found the hider puts it at a new place.
	drive : Sim(b), Hunt.Roles, Hunt.Pad, Hunt.Pad, Hunt.Shot, U64 -> Sim(b)
	drive = |s, roles, h, d, shot, found| {
		# Read the view before `walk`: a later read keeps `s` alive and the walk copies the batch.
		hider = hider_drive(s, roles.hider, d, shot, found)
		walk(s, roles, h).drive(roles.hider, hider)
	}

	## One step of both roles on view `view`: the shot of the hunter, the drives, the score.
	play_at : Sim(b), U64, Hunt.Roles, Hunt.Score, Hunt.Pad, Hunt.Pad -> (Sim(b), Hunt.Score)
	play_at = |s, view, roles, sc, h, d| {
		shot = if (Hunt.can_fire(sc, h)) Hunt.shoot(s, view, roles, h, s.pose(roles.hunter) ?? Phys.identity) else NoShot
		(Hunt.drive(s, roles, h, d, shot, sc.found), Hunt.score(sc, h, shot))
	}

	## `play_at` on the view of the step.
	play : Sim(b), Hunt.Roles, Hunt.Score, Hunt.Pad, Hunt.Pad -> (Sim(b), Hunt.Score)
	play = |s, roles, sc, h, d| Hunt.play_at(s, s.view_step(), roles, sc, h, d)

	## A predicted step of a client: its own hunter from its pad, the hider placed where the
	## server last said. The score is the client's guess; the server's verdict counts.
	predict : Sim(b), Hunt.Roles, Hunt.Score, Hunt.Pad, Phys.Pose -> (Sim(b), Hunt.Score)
	predict = |s, roles, sc, h, there| {
		shot = if (Hunt.can_fire(sc, h)) Hunt.shoot(s, s.view_step(), roles, h, s.pose(roles.hunter) ?? Phys.identity) else NoShot
		(walk(s, roles, h).drive(roles.hider, Place(there)), Hunt.score(sc, h, shot))
	}

	## May the hunter fire in this step.
	can_fire : Hunt.Score, Hunt.Pad -> Bool
	can_fire = |sc, pad| pad.fire and sc.cool == 0

	## The hitscan ray of the hunter from `from` against view `view` (`Sim.ray_at`).
	shoot : Sim(b), U64, Hunt.Roles, Hunt.Pad, Phys.Pose -> Hunt.Shot
	shoot = |s, view, roles, pad, from| {
		len = Math.sqrt(pad.face * pad.face + pad.aim * pad.aim)
		ask = { what: Ray({ dx: pad.face / len, dy: pad.aim / len, dz: 0.0, len: 30.0 }), from: { ..Phys.identity, x: from.x, y: from.y + 0.3 }, mask: Hunt.shot_mask, at: Now }
		match s.ray_at(view, ask) {
			Ok(answer) => Hunt.classify(answer, roles)
			Err(_) => Missed
		}
	}

	## What a ray answer means in the game.
	classify : Phys.Answer, Hunt.Roles -> Hunt.Shot
	classify = |answer, roles|
		match answer {
			Miss => Missed
			Hit(h) =>
				if h.body == roles.hider {
					Found({ x: h.x, y: h.y })
				} else if h.body.slot() >= roles.first_prop {
					Wrong({ x: h.x, y: h.y })
				} else {
					Missed
				}
		}

	## The score after one step with this pad and shot.
	score : Hunt.Score, Hunt.Pad, Hunt.Shot -> Hunt.Score
	score = |sc, pad, shot| {
		fired = Hunt.can_fire(sc, pad)
		cool = if (fired) Hunt.cooldown else if (sc.cool > 0) sc.cool - 1 else 0
		shots = if (fired) sc.shots + 1 else sc.shots
		match shot {
			Found(at) => { ..sc, shots, cool, found: sc.found + 1, burst: True, hit_x: at.x, hit_y: at.y }
			Wrong(at) => {
				hp = if (sc.hunter_hp > 1) sc.hunter_hp - 1 else Hunt.hunter_hp
				rounds = if (sc.hunter_hp > 1) sc.rounds else sc.rounds + 1
				{ ..sc, shots, cool, wrong: sc.wrong + 1, hunter_hp: hp, rounds, burst: True, hit_x: at.x, hit_y: at.y }
			}
			_ => { ..sc, shots, cool, burst: False }
		}
	}

	## Where the hider goes after it is found the `n`-th time.
	respawn : U64 -> Phys.Pose
	respawn = |n| { ..Phys.identity, x: (n * 7 % 19).to_f32() - 9.0, y: 2.5 }

	## The hider bot: it walks to a place that changes every 240 steps, hops now and then, and
	## locks in place at the place in every second period.
	bot : U64, Sim(b), Hunt.Roles -> Hunt.Pad
	bot = |tick, s, roles| {
		phase = tick // 240
		target = 20.0 * noise(phase) - 10.0
		p = s.pose(roles.hider) ?? Hunt.hider_spec.at
		dx = target - p.x
		near = dx < 0.5 and dx > -0.5
		{ move: if (dx > 0.5) 1 else if (dx < -0.5) -1 else 0, aim: 0, face: 1, jump: tick % 83 == 0 and !near, fire: False, lock: near and phase % 2 == 0 }
	}

	## The pose of `body` in the bytes of a snapshot (`Snapshot` words).
	snapshot_pose : List(U8), Phys.Body -> Try(Phys.Pose, [Missing])
	snapshot_pose = |bytes, body| find_body(bytes, body, 0, Wire.word_at(bytes, 12).to_u64())

	## The step of a snapshot.
	snapshot_step : List(U8) -> U64
	snapshot_step = |bytes| Wire.u64_at(bytes, 4)

	## The distance of two poses in the plane.
	distance : Phys.Pose, Phys.Pose -> F32
	distance = |a, b| {
		dx = a.x - b.x
		dy = a.y - b.y
		Math.sqrt(dx * dx + dy * dy)
	}

	## A book of the pads of `capacity` steps, by step.
	book : U64 -> List(Hunt.Entry)
	book = |capacity| List.repeat({ step: 0, hunter: Hunt.idle, hider: Hunt.idle, got_hunter: False, got_hider: False }, capacity.max(1))

	## Put the pad of one role for `step`. An entry of an older step is cleared first.
	put : List(Hunt.Entry), U64, [Hunter, Hider], Hunt.Pad -> List(Hunt.Entry)
	put = |b, step, role, pad| {
		i = step % b.len()
		old = b.get(i) ?? { step, hunter: Hunt.idle, hider: Hunt.idle, got_hunter: False, got_hider: False }
		e = if (old.step == step) old else { step, hunter: Hunt.idle, hider: Hunt.idle, got_hunter: False, got_hider: False }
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
	entry : List(Hunt.Entry), U64 -> (Hunt.Entry, Bool)
	entry = |b, step| {
		e = b.get(step % b.len()) ?? { step: 0, hunter: Hunt.idle, hider: Hunt.idle, got_hunter: False, got_hider: False }
		if (e.step == step) (e, e.got_hunter and e.got_hider) else ({ step, hunter: Hunt.idle, hider: Hunt.idle, got_hunter: False, got_hider: False }, False)
	}
}

fixed : Phys.Shape, F32, F32 -> Phys.Spec
fixed = |shape, x, y| { kind: Static, shape, material: 0, layer: 4, mask: 7, report: False, bullet: False, at: { ..Phys.identity, x, y } }

prop : Phys.Shape, F32, F32 -> Phys.Spec
prop = |shape, x, y| { kind: Dynamic, shape, material: 0, layer: 1, mask: 7, report: True, bullet: False, at: { ..Phys.identity, x, y } }

add_from : Sim(b), U64 -> Sim(b)
add_from = |s, i|
	match Hunt.specs.get(i) {
		Ok(spec) => {
			(s1, _) = s.add(spec)
			add_from(s1, i + 1)
		}
		Err(_) => s
	}

walk : Sim(b), Hunt.Roles, Hunt.Pad -> Sim(b)
walk = |s, roles, h| s.drive(roles.hunter, Move({ dx: h.move * 4.5, dy: 6.0, dz: 0.0, jump: h.jump }))

hider_drive : Sim(b), Phys.Body, Hunt.Pad, Hunt.Shot, U64 -> Phys.Drive
hider_drive = |s, hider, d, shot, found|
	match shot {
		Found(_) => Place(Hunt.respawn(found))
		_ =>
			if d.lock {
				Place(s.pose(hider) ?? Hunt.hider_spec.at)
			} else {
				v = s.velocity(hider) ?? { vx: 0, vy: 0, vz: 0, wx: 0, wy: 0, wz: 0 }
				dvx = (d.move * 3.5 - v.vx).max(-0.4).min(0.4)
				hop = if (d.jump and v.vy < 0.3 and v.vy > -0.3) 6.0 else 0.0
				Kick({ ix: dvx, iy: hop, iz: 0.0 })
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

# Tests: the arena in an inline CPU world of the demo's config.

config : Phys.Config
config = { ..Phys.config(32), dims: D2, keep: 4, out: { poses: All, velocities: True } }

# One step: gate, the drives, seal, take.
one : Sim(b), (Sim(b) -> Sim(b)) -> Sim(b) where [b.send : b, {}, U64, List(U8) -> (b, {}), b.take : b, {}, Sim.Seen, (Sim.Seen, Wire.Arrival, src -> Sim.Seen) -> (b, Sim.Seen), src.u32_at : src, U64 -> U32]
one = |s, f| {
	(g, _) = s.gate()
	(sealed, _) = f(g).seal({})
	sealed.take({})
}

steps : Sim(b), U64, (Sim(b) -> Sim(b)) -> Sim(b) where [b.send : b, {}, U64, List(U8) -> (b, {}), b.take : b, {}, Sim.Seen, (Sim.Seen, Wire.Arrival, src -> Sim.Seen) -> (b, Sim.Seen), src.u32_at : src, U64 -> U32]
steps = |s, n, f| if (n == 0) s else steps(one(s, f), n - 1, f)

started : (Sim(Inline), Hunt.Roles)
started = {
	s = Sim.start(config, Inline.new([])) ?? crash "refused"
	(s1, roles) = Hunt.arena(s)
	(one(s1, |x| x), roles)
}

# The arena gives the handles that `arena` names, at the poses of the specs.
expect {
	(s, roles) = started
	hunter = s.pose(roles.hunter) ?? Phys.identity
	hider = s.pose(roles.hider) ?? Phys.identity
	first = s.pose(Phys.Body.make(roles.first_prop, 0)) ?? Phys.identity
	hunter.x == -8.0 and hider.x == 6.0 and first.x == -10.5 and s.shape(roles.hunter) == Ok(Capsule({ r: 0.35, half: 0.45 }))
}

roles0 : Hunt.Roles
roles0 = { hunter: Phys.Body.make(4, 0), hider: Phys.Body.make(3, 0), first_prop: 5 }

expect Hunt.classify(Hit({ body: Phys.Body.make(3, 0), x: 1, y: 2, z: 0, nx: 0, ny: 0, nz: 0 }), roles0) == Found({ x: 1, y: 2 })
expect Hunt.classify(Hit({ body: Phys.Body.make(5, 0), x: 1, y: 2, z: 0, nx: 0, ny: 0, nz: 0 }), roles0) == Wrong({ x: 1, y: 2 })
expect Hunt.classify(Hit({ body: Phys.Body.make(2, 0), x: 1, y: 2, z: 0, nx: 0, ny: 0, nz: 0 }), roles0) == Missed
expect Hunt.classify(Hit({ body: Phys.Body.make(3, 1), x: 1, y: 2, z: 0, nx: 0, ny: 0, nz: 0 }), roles0) == Missed
expect Hunt.classify(Miss, roles0) == Missed

fire : Hunt.Pad
fire = { ..Hunt.idle, fire: True }

# A shot starts the cooldown; the cooldown counts down; a found hider makes a burst.
expect {
	a = Hunt.score(Hunt.start_score, fire, Found({ x: 1, y: 2 }))
	b = Hunt.score(a, fire, NoShot)
	c = Hunt.score(b, Hunt.idle, NoShot)
	a.shots == 1 and a.cool == Hunt.cooldown and a.found == 1 and a.burst and a.hit_x == 1 and a.hit_y == 2
		and b.shots == 1 and b.cool == Hunt.cooldown - 1 and !b.burst and !Hunt.can_fire(b, fire)
		and c.cool == Hunt.cooldown - 2 and Hunt.can_fire(Hunt.start_score, fire) and !Hunt.can_fire(Hunt.start_score, Hunt.idle)
}

# A wrong hit costs a point; the last point starts a new round.
expect {
	a = Hunt.score(Hunt.start_score, fire, Wrong({ x: 0, y: 0 }))
	b = Hunt.score({ ..Hunt.start_score, hunter_hp: 1 }, fire, Wrong({ x: 0, y: 0 }))
	a.hunter_hp == Hunt.hunter_hp - 1 and a.wrong == 1 and a.rounds == 0 and a.burst
		and b.hunter_hp == Hunt.hunter_hp and b.rounds == 1
}

# To the right the ray hits the stacked crate at x -3; to the left the wall; a gone view misses.
expect {
	(s0, roles) = started
	s = steps(s0, 3, |x| x)
	from = s.pose(roles.hunter) ?? Phys.identity
	right = Hunt.shoot(s, s.view_step(), roles, { ..fire, face: 1 }, from)
	left = Hunt.shoot(s, s.view_step(), roles, { ..fire, face: -1 }, from)
	gone = Hunt.shoot(s, 0, roles, { ..fire, face: 1 }, from)
	hit_x = match right {
		Wrong(at) => at.x
		_ => 0
	}
	hit_x > -3.5 and hit_x < -3.3 and left == Missed and gone == Missed
}

# The ray up and to the right over every prop hits nothing that counts.
expect {
	(s0, roles) = started
	s = steps(s0, 3, |x| x)
	from = s.pose(roles.hunter) ?? Phys.identity
	Hunt.shoot(s, s.view_step(), roles, { ..fire, face: 1, aim: 1 }, from) == Missed
}

# The hider kicks to the right; a lock keeps it in place; a found hider goes to its new place.
expect {
	(s0, roles) = started
	right = { ..Hunt.idle, move: 1 }
	moved = steps(s0, 30, |s| Hunt.drive(s, roles, Hunt.idle, right, NoShot, 0))
	locked = steps(moved, 30, |s| Hunt.drive(s, roles, Hunt.idle, { ..right, lock: True }, NoShot, 0))
	a = moved.pose(roles.hider) ?? Phys.identity
	b = locked.pose(roles.hider) ?? Phys.identity
	found = steps(locked, 3, |s| Hunt.drive(s, roles, Hunt.idle, Hunt.idle, if (s.now() == locked.now()) Found({ x: 0, y: 0 }) else NoShot, 4))
	c = found.pose(roles.hider) ?? Phys.identity
	v = locked.velocity(roles.hider) ?? { vx: 9, vy: 9, vz: 9, wx: 9, wy: 9, wz: 9 }
	a.x > 7.0 and (b.x - a.x).abs() < 0.2 and v.vx.abs() < 0.01 and (c.x - Hunt.respawn(4).x).abs() < 0.05
}

# The hunter walks to the right and jumps from the ground.
expect {
	(s0, roles) = started
	walked = steps(s0, 30, |s| Hunt.drive(s, roles, { ..Hunt.idle, move: 1 }, Hunt.idle, NoShot, 0))
	jumped = steps(walked, 10, |s| Hunt.drive(s, roles, { ..Hunt.idle, jump: True }, Hunt.idle, NoShot, 0))
	a = walked.pose(roles.hunter) ?? Phys.identity
	b = jumped.pose(roles.hunter) ?? Phys.identity
	a.x > -6.5 and b.y > a.y + 0.5
}

# The bot depends on the step and view only; it walks to its target and locks in even periods.
expect {
	(s, roles) = started
	a = Hunt.bot(1, s, roles)
	b = Hunt.bot(1, s, roles)
	target = 20.0 * noise(0) - 10.0
	a == b and a.move == (if (target > 6.5) 1 else -1) and !a.lock and Hunt.bot(83, s, roles).jump
}

inside : U64 -> Bool
inside = |n| if (n == 0) True else Hunt.respawn(n).x >= -9 and Hunt.respawn(n).x <= 9 and inside(n - 1)

expect inside(60) and Hunt.respawn(1).x != Hunt.respawn(2).x

# The book: a step is ready when both roles came; a newer step clears an old entry.
expect {
	b0 = Hunt.book(8)
	b1 = Hunt.put(b0, 5, Hunter, fire)
	(_, half) = Hunt.entry(b1, 5)
	b2 = Hunt.put(b1, 5, Hider, { ..Hunt.idle, move: 1 })
	(e, both) = Hunt.entry(b2, 5)
	b3 = Hunt.put(b2, 13, Hider, Hunt.idle)
	(_, after) = Hunt.entry(b3, 13)
	(_, old) = Hunt.entry(b3, 5)
	# Step 13 shares the place of step 5: the full entry of step 5 is not the one of 13.
	(late, early) = Hunt.entry(b2, 13)
	!half and both and e.hunter == fire and e.hider.move == 1 and !after and !old and !early and late.step == 13
}

# A shot from behind goes through the hunter (no hunter layer in the mask) to the stacked crate.
expect {
	(s0, roles) = started
	s = steps(s0, 3, |x| x)
	hunter = s.pose(roles.hunter) ?? Phys.identity
	shot = Hunt.shoot(s, s.view_step(), roles, { ..fire, face: 1 }, { ..hunter, x: hunter.x - 1.5 })
	hit_x = match shot {
		Wrong(at) => at.x
		_ => 0
	}
	hit_x > -3.5 and hit_x < -3.3
}

# A held jump hops once: in the air the hider does not hop again.
expect {
	(s0, roles) = started
	settled = steps(s0, 20, |x| x)
	jumped = steps(settled, 20, |s| Hunt.drive(s, roles, Hunt.idle, { ..Hunt.idle, jump: True }, NoShot, 0))
	a = settled.pose(roles.hider) ?? Phys.identity
	b = jumped.pose(roles.hider) ?? Phys.identity
	b.y > a.y + 0.5 and b.y < a.y + 3.0
}

# At its target in an even period, the bot locks.
expect {
	(s0, roles) = started
	target = 20.0 * noise(0) - 10.0
	there = steps(s0, 2, |s| s.drive(roles.hider, Place({ ..Phys.identity, x: target, y: 0.5 })))
	Hunt.bot(1, there, roles).lock and Hunt.bot(1, there, roles).move == 0
}

# The pose of a body in a snapshot of the world, and the step of the snapshot.
expect {
	(s0, roles) = started
	s1 = steps(s0, 2, |x| x)
	(g, _) = s1.gate()
	(asked, _) = g.snapshot()
	(sealed, _) = asked.seal({})
	taken = sealed.take({})
	(_, stored) = taken.take_snapshot()
	match stored {
		Snapshot(snap) => {
			p = Hunt.snapshot_pose(snap.bytes, roles.hider) ?? { ..Phys.identity, x: 99 }
			(next, _) = taken.gate()
			q = next.pose(roles.hider) ?? Phys.identity
			Hunt.snapshot_step(snap.bytes) == snap.step and p.x == q.x and p.y == q.y
				and Hunt.snapshot_pose(snap.bytes, Phys.Body.make(3, 7)) == Err(Missing)
		}
		NoSnapshot => False
	}
}

expect Hunt.distance({ ..Phys.identity, x: 3, y: 0 }, { ..Phys.identity, x: 0, y: 4 }) == 5

# play: a held fire shoots once in the cooldown; the shot from the start hits the stacked crate.
expect {
	(s0, roles) = started
	s1 = steps(s0, 3, |x| x)
	(s2, a) = Hunt.play(s1, roles, Hunt.start_score, fire, Hunt.idle)
	(_, b) = Hunt.play(s2, roles, a, fire, Hunt.idle)
	a.shots == 1 and a.wrong == 1 and a.hunter_hp == Hunt.hunter_hp - 1 and b.shots == 1 and !b.burst
}

# play_at a view that is gone misses.
expect {
	(s0, roles) = started
	s1 = steps(s0, 3, |x| x)
	(_, a) = Hunt.play_at(s1, 0, roles, Hunt.start_score, fire, Hunt.idle)
	a.shots == 1 and a.wrong == 0 and !a.burst
}

# predict places the hider where the server said and walks the hunter.
expect {
	(s0, roles) = started
	there = { ..Phys.identity, x: -2.0, y: 3.0 }
	s1 = steps(s0, 4, |s| Hunt.predict(s, roles, Hunt.start_score, { ..Hunt.idle, move: 1 }, there).0)
	p = s1.pose(roles.hider) ?? Phys.identity
	h = s1.pose(roles.hunter) ?? Phys.identity
	(p.x - -2.0).abs() < 0.01 and p.y < 3.0 and p.y > 2.8 and h.x > -8.0
}
