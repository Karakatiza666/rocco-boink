import cpu.Mesh
import math.Quat
import phys.Phys
import phys.Sim
import phys.Snapshot

## The scripted games of the suite. A script reads only the step number (and, for `Rewind`, the
## snapshot of an earlier step), so every backend and every latency gets the same batches.
Scenes :: [].{

	## The 2D scenes of `flat` run on every backend; those of `solid` only on the CPU world
	## (`Inline`, `Port`). `gaps` shows where the GPU world differs from the CPU world today.
	Scene : [Fall, Drives, Rest, Shove, Touch, Asks, Slots, Pile, Coast, Steer, Solid, Walker, Bullet, Ground, Rewind, Weight, Teleport, Crowd]

	## The 2D scenes of circles and boxes.
	flat : List(Scenes.Scene)
	flat = [Fall, Drives, Rest, Shove, Touch, Asks, Slots, Pile, Coast, Steer, Weight, Teleport]

	## The scenes that need the CPU world: 3D, characters, bullets, meshes, snapshots.
	solid : List(Scenes.Scene)
	solid = [Solid, Walker, Bullet, Ground, Rewind]

	## The known differences of the GPU world: each one is pinned by an expect.
	gaps : List(Scenes.Scene)
	gaps = [Crowd]

	name : Scenes.Scene -> Str
	name = |scene|
		match scene {
			Fall => "fall"
			Drives => "drives"
			Rest => "rest"
			Shove => "shove"
			Touch => "touch"
			Asks => "asks"
			Slots => "slots"
			Pile => "pile"
			Solid => "solid"
			Walker => "walker"
			Bullet => "bullet"
			Ground => "ground"
			Rewind => "rewind"
			Weight => "weight"
			Coast => "coast"
			Steer => "steer"
			Teleport => "teleport"
			Crowd => "crowd"
		}

	## What the scene checks.
	claim : Scenes.Scene -> Str
	claim = |scene|
		match scene {
			Fall => "free flight under gravity gives the same path"
			Drives => "Push, Kick, Aim and Place act the same"
			Rest => "a circle and a box fall on a floor and stay there"
			Shove => "a kinematic body pushes a circle aside"
			Touch => "Begin and End events of a body that comes and goes"
			Asks => "rays and overlaps find the same body and point"
			Slots => "a removed body leaves the view and its slot is used again"
			Pile => "a pile in a bin stays in the bin"
			Solid => "a 3D pile with a capsule, events with impulses, past asks and state hashes"
			Walker => "a character walks, climbs and jumps"
			Bullet => "a fast bullet does not pass through a thin wall"
			Ground => "bodies rest on a static mesh"
			Rewind => "a snapshot restores a step and the world runs again from it"
			Weight => "one Kick gives a circle and a box the same speed: mass is the volume"
			Coast => "a kinematic body with no Place stays where it is"
			Steer => "Aim does nothing to a kinematic body"
			Teleport => "Place stops a moving dynamic body; a Kick of the same step stays"
			Crowd => "the GPU gives one contact per step to the lower slot of a pair"
		}

	steps : Scenes.Scene -> U64
	steps = |scene|
		match scene {
			Fall => 30
			Drives => 20
			Rest => 90
			Shove => 40
			Touch => 24
			Asks => 8
			Slots => 16
			Pile => 90
			Solid => 40
			Walker => 60
			Bullet => 20
			Ground => 60
			Rewind => 24
			Weight | Coast | Steer | Teleport => 8
			Crowd => 6
		}

	## The config of the scene at `Fixed(1)`.
	config : Scenes.Scene -> Phys.Config
	config = |scene| {
		base = { ..Phys.config(16), events_cap: 32, asks_cap: 4, out: { poses: All, velocities: Bool.True } }
		level = { ..base, dims: D2, gravity: { x: 0.0, y: -10.0, z: 0.0 } }
		match scene {
			Fall | Rest | Pile | Slots => level
			Drives | Shove | Touch | Asks | Weight | Coast | Steer | Teleport | Crowd => { ..level, gravity: { x: 0.0, y: 0.0, z: 0.0 } }
			Solid => { ..base, hash_every: 1, history: 16, keep: 4 }
			Walker | Bullet | Ground => base
			Rewind => { ..base, hash_every: 1, history: 16, keep: 4 }
		}
	}

	meshes : Scenes.Scene -> List(Mesh.Source)
	meshes = |scene|
		match scene {
			Ground => [
				{
					id: 3,
					points: [{ x: -10.0, y: 0.0, z: -10.0 }, { x: 10.0, y: 0.0, z: -10.0 }, { x: 10.0, y: 0.0, z: 10.0 }, { x: -10.0, y: 0.0, z: 10.0 }],
					triangles: [0, 2, 1, 0, 3, 2],
				},
			]
			_ => []
		}

	## The gameplay of the step being built.
	play : Sim(b), Scenes.Scene -> Sim(b)
	play = |s, scene|
		match scene {
			Fall => fall(s)
			Drives => drives(s)
			Rest => rest(s)
			Shove => shove(s)
			Touch => touch(s)
			Asks => asks(s)
			Slots => slots(s)
			Pile => pile(s)
			Solid => stack(s)
			Walker => walker(s)
			Bullet => bullet(s)
			Ground => ground(s)
			Rewind => rewind(s)
			Weight => weight(s)
			Coast => coast(s)
			Steer => steer(s)
			Teleport => teleport(s)
			Crowd => crowd(s)
		}
}

at : F32, F32, F32 -> Phys.Pose
at = |x, y, z| { ..Phys.identity, x, y, z }

body : Phys.Kind, Phys.Shape, F32, F32, Bool -> Phys.Spec
body = |kind, shape, x, y, report| { kind, shape, material: 0, layer: 1, mask: 1, report, bullet: Bool.False, at: at(x, y, 0.0) }

circle : F32, F32, F32 -> Phys.Spec
circle = |x, y, r| body(Dynamic, Sphere({ r: r }), x, y, Bool.True)

square : F32, F32, F32 -> Phys.Spec
square = |x, y, h| body(Dynamic, Box({ hx: h, hy: h, hz: h }), x, y, Bool.True)

# The circle and the box of the scenes with forces; the box has the 2D depth of 1.
disc : F32, F32 -> Phys.Spec
disc = |x, y| circle(x, y, 0.75)

slice : F32, F32, F32 -> Phys.Spec
slice = |x, y, h| body(Dynamic, Box({ hx: h, hy: h, hz: 0.5 }), x, y, Bool.True)

kinematic : F32, F32, Bool -> Phys.Spec
kinematic = |x, y, report| body(Kinematic, Sphere({ r: 0.5 }), x, y, report)

wall : F32, F32, F32, F32 -> Phys.Spec
wall = |x, y, hx, hy| body(Static, Box({ hx, hy, hz: 1.0 }), x, y, Bool.False)

spawn : Sim(b), List(Phys.Spec) -> Sim(b)
spawn = |s, specs| {
	var $s = s
	for spec in specs {
		(next, _) = $s.add(spec)
		$s = next
	}
	$s
}

ask_all : Sim(b), List(Phys.Ask) -> Sim(b)
ask_all = |s, list| {
	var $s = s
	for query in list {
		(next, _) = $s.ask(query)
		$s = next
	}
	$s
}

# The handle of a body of step 1.
nth : U32 -> Phys.Body
nth = |slot| Phys.Body.make(slot, 0)

fall : Sim(b) -> Sim(b)
fall = |s| {
	step = s.now()
	if step == 1 {
		spawn(s, [circle(2.0, 10.0, 0.5), square(6.0, 12.0, 0.4), disc(10.0, 8.0)])
	} else if step == 3 {
		s.drive(nth(2), Kick({ ix: 0.5, iy: 1.0, iz: 0.0 }))
	} else {
		s
	}
}

drives : Sim(b) -> Sim(b)
drives = |s| {
	step = s.now()
	if step == 1 {
		spawn(s, [disc(2.0, 2.0), disc(6.0, 2.0), kinematic(10.0, 2.0, Bool.False), disc(2.0, 8.0), disc(14.0, 8.0)])
	} else {
		pushed =
			if step <= 6 {
				s.drive(nth(0), Push({ fx: 4.0, fy: 1.0, fz: 0.0 })).drive(nth(3), Aim({ vx: 3.0, vy: 0.0, vz: 0.0, max_force: 6.0 }))
			} else if step == 8 {
				s.drive(nth(1), Kick({ ix: 1.0, iy: -0.5, iz: 0.0 }))
			} else if step == 12 {
				s.drive(nth(4), Place(at(12.0, 6.0, 0.0)))
			} else {
				s
			}
		# A kinematic body moves by a `Place` in each step.
		pushed.drive(nth(2), Place(at(10.0, 2.0 + step.to_f32() * 0.05, 0.0)))
	}
}

rest : Sim(b) -> Sim(b)
rest = |s|
	if s.now() == 1 {
		spawn(s, [circle(6.0, 2.0, 0.5), slice(10.0, 2.5, 0.4), wall(8.0, 0.0, 12.0, 0.5)])
	} else {
		s
	}

shove : Sim(b) -> Sim(b)
shove = |s| {
	step = s.now()
	if step == 1 {
		spawn(s, [kinematic(3.0, 5.0, Bool.True), disc(5.5, 5.0)])
	} else {
		# 3 m/s for 30 steps, then it stays.
		s.drive(nth(0), Place(at(3.0 + step.min(30).to_f32() * 0.05, 5.0, 0.0)))
	}
}

# A kinematic body goes to the other one, away, to it again, and then it is removed.
touch : Sim(b) -> Sim(b)
touch = |s| {
	step = s.now()
	if step == 1 {
		spawn(s, [kinematic(5.0, 5.0, Bool.True), kinematic(8.0, 5.0, Bool.False)])
	} else if step == 19 {
		s.remove(nth(1))
	} else {
		near = (step >= 4 and step < 9) or (step >= 14 and step < 19)
		s.drive(nth(1), Place(at(if (near) 5.9 else 8.0, 5.0, 0.0))).drive(nth(0), Place(at(5.0, 5.0, 0.0)))
	}
}

ray : F32, F32, F32, F32, F32 -> Phys.Ask
ray = |x, y, dx, dy, len| { what: Ray({ dx, dy, dz: 0.0, len }), from: at(x, y, 0.0), mask: 1, at: Now }

overlap : F32, F32, F32 -> Phys.Ask
overlap = |x, y, r| { what: Overlap({ r: r }), from: at(x, y, 0.0), mask: 1, at: Now }

asks : Sim(b) -> Sim(b)
asks = |s| {
	step = s.now()
	if step == 1 {
		spawn(s, [body(Static, Box({ hx: 1.0, hy: 1.0, hz: 1.0 }), 5.0, 5.0, Bool.False), body(Static, Sphere({ r: 0.5 }), 9.0, 5.0, Bool.False)])
	} else if step == 2 {
		ask_all(s, [ray(0.0, 5.0, 1.0, 0.0, 20.0), ray(9.0, 10.0, 0.0, -1.0, 20.0), ray(0.0, 8.0, 1.0, 0.0, 20.0), overlap(5.0, 6.25, 0.5)])
	} else {
		s
	}
}

slots : Sim(b) -> Sim(b)
slots = |s| {
	step = s.now()
	if step == 1 {
		spawn(s, [circle(2.0, 6.0, 0.5), circle(5.0, 6.0, 0.5), circle(8.0, 6.0, 0.5)])
	} else if step == 5 {
		s.remove(nth(1))
	} else if step == 8 {
		spawn(s, [circle(11.0, 6.0, 0.5)])
	} else {
		s
	}
}

pile : Sim(b) -> Sim(b)
pile = |s|
	if s.now() == 1 {
		spawn(
			s,
			[
				circle(2.0, 2.0, 0.4),
				circle(3.1, 3.0, 0.4),
				circle(2.3, 4.2, 0.4),
				square(5.0, 2.0, 0.35),
				square(5.1, 3.2, 0.35),
				circle(7.0, 2.5, 0.4),
				circle(7.3, 3.8, 0.4),
				wall(5.0, 0.0, 5.0, 0.5),
				wall(0.5, 3.0, 0.3, 3.0),
				wall(9.5, 3.0, 0.3, 3.0),
			],
		)
	} else {
		s
	}

slab : Phys.Spec
slab = wall(0.0, -1.0, 10.0, 1.0)

stack : Sim(b) -> Sim(b)
stack = |s| {
	step = s.now()
	if step == 1 {
		spawn(
			s,
			[
				{ ..slab, shape: Box({ hx: 10.0, hy: 1.0, hz: 10.0 }) },
				{ ..circle(0.0, 1.0, 0.5), at: at(0.0, 1.0, 0.0) },
				{ ..square(0.3, 2.2, 0.4), at: { ..at(0.3, 2.2, 0.2), qx: Quat.from_yaw(0.4).x, qy: Quat.from_yaw(0.4).y, qz: Quat.from_yaw(0.4).z, qw: Quat.from_yaw(0.4).w } },
				{ ..circle(0.0, 3.5, 0.5), shape: Capsule({ r: 0.3, half: 0.4 }), at: at(-0.2, 3.5, 0.1) },
			],
		)
	} else if step == 12 {
		s.drive(nth(1), Kick({ ix: 0.4, iy: 1.5, iz: -0.3 }))
	} else if step == 20 {
		ask_all(s, [ray(0.0, 10.0, 0.0, -1.0, 20.0), { ..overlap(0.0, 0.0, 3.0), at: Past(10) }])
	} else {
		s
	}
}

walker : Sim(b) -> Sim(b)
walker = |s| {
	step = s.now()
	if step == 1 {
		spawn(
			s,
			[
				{ ..slab, shape: Box({ hx: 10.0, hy: 1.0, hz: 10.0 }) },
				body(Static, Box({ hx: 1.0, hy: 0.15, hz: 2.0 }), 2.0, 0.15, Bool.False),
				body(Character, Capsule({ r: 0.3, half: 0.5 }), 0.0, 1.0, Bool.True),
			],
		)
	} else {
		jump = step == 40
		s.drive(nth(2), Move({ dx: 2.5, dy: if (jump) 5.0 else 0.0, dz: 0.5, jump }))
	}
}

bullet : Sim(b) -> Sim(b)
bullet = |s| {
	step = s.now()
	if step == 1 {
		spawn(
			s,
			[
				body(Static, Box({ hx: 0.05, hy: 3.0, hz: 3.0 }), 5.0, 2.0, Bool.True),
				{ ..circle(0.0, 2.0, 0.1), bullet: Bool.True },
			],
		)
	} else if step == 2 {
		s.drive(nth(1), Kick({ ix: 4.0, iy: 0.0, iz: 0.0 }))
	} else {
		s
	}
}

ground : Sim(b) -> Sim(b)
ground = |s|
	if s.now() == 1 {
		spawn(
			s,
			[
				body(Static, Mesh(3), 0.0, 0.0, Bool.False),
				{ ..circle(0.0, 1.5, 0.5), at: at(1.0, 1.5, 2.0) },
				{ ..square(0.0, 2.0, 0.4), at: at(-2.0, 2.0, -1.0) },
			],
		)
	} else {
		s
	}

## A body higher than it was, in a snapshot.
lifted : List(U8) -> List(U8)
lifted = |bytes|
	match Snapshot.decode(bytes) {
		Ok(world) => Snapshot.encode({ ..world, bodies: world.bodies.map(|b| if (b.slot == 1) { ..b, pose: { ..b.pose, y: b.pose.y + 2.0 } } else b) })
		Err(_) => bytes
	}

# A snapshot of step 8; at step 14 it is changed and used to correct step 8.
rewind : Sim(b) -> Sim(b)
rewind = |s| {
	step = s.now()
	if step == 1 {
		stack(s)
	} else if step == 8 {
		(next, _) = s.snapshot()
		next
	} else if step == 14 {
		(taken, got) = s.take_snapshot()
		match got {
			Snapshot(snap) => taken.correct(snap.step, lifted(snap.bytes))
			NoSnapshot => taken
		}
	} else {
		s
	}
}

weight : Sim(b) -> Sim(b)
weight = |s|
	if s.now() == 1 {
		spawn(s, [circle(2.0, 2.0, 0.5), square(2.0, 5.0, 0.3)])
	} else if s.now() == 2 {
		s.drive(nth(0), Kick({ ix: 1.0, iy: 0.0, iz: 0.0 })).drive(nth(1), Kick({ ix: 1.0, iy: 0.0, iz: 0.0 }))
	} else {
		s
	}

coast : Sim(b) -> Sim(b)
coast = |s|
	if s.now() == 1 {
		spawn(s, [kinematic(2.0, 2.0, Bool.False)])
	} else if s.now() == 2 {
		s.drive(nth(0), Place(at(2.1, 2.0, 0.0)))
	} else {
		s
	}

steer : Sim(b) -> Sim(b)
steer = |s|
	if s.now() == 1 {
		spawn(s, [kinematic(2.0, 2.0, Bool.False)])
	} else if s.now() == 2 {
		s.drive(nth(0), Aim({ vx: 1.0, vy: 0.0, vz: 0.0, max_force: 0.0 }))
	} else {
		s
	}

teleport : Sim(b) -> Sim(b)
teleport = |s|
	if s.now() == 1 {
		spawn(s, [disc(2.0, 2.0), disc(2.0, 6.0)])
	} else if s.now() == 2 {
		s.drive(nth(0), Kick({ ix: 3.0, iy: 0.0, iz: 0.0 })).drive(nth(1), Kick({ ix: 3.0, iy: 0.0, iz: 0.0 }))
	} else if s.now() == 5 {
		kicked = s.drive(nth(1), Kick({ ix: 1.0, iy: 0.0, iz: 0.0 }))
		kicked.drive(nth(0), Place(at(8.0, 2.0, 0.0))).drive(nth(1), Place(at(8.0, 6.0, 0.0)))
	} else {
		s
	}

# The floor, in slot 0, is the lower slot of both contacts.
crowd : Sim(b) -> Sim(b)
crowd = |s|
	if s.now() == 1 {
		spawn(s, [body(Static, Box({ hx: 8.0, hy: 0.5, hz: 1.0 }), 8.0, 0.0, Bool.True), disc(4.0, 1.25), disc(10.0, 1.25)])
	} else {
		s
	}
