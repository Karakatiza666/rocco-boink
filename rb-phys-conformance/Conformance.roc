import phys.Phys
import Compare
import Rig
import Scenes

## The conformance expects: `Inline`, `Port` and `Auto` give the same bits; `GpuBack` (on its
## CPU executor) agrees with `Inline` within `Compare.tolerance` on the 2D scenes, except for the
## known differences of `Scenes.gaps`.
Conformance :: [].{}

inline : Scenes.Scene -> Rig.Run
inline = |scene| Rig.inline(Rig.plan(scene))

gpu : Scenes.Scene -> Rig.Run
gpu = |scene| Rig.gpu(Rig.plan(scene))

# The Worker gives the bits of the CPU world at every step, with no hold and no fault.
same_in_worker : Scenes.Scene -> Bool
same_in_worker = |scene| {
	here = inline(scene)
	there = Rig.port(Rig.plan(scene))
	here.log.len() == Scenes.steps(scene) and Compare.bits(here.log, there.log) and there.holds == 0 and there.lost == []
}

expect same_in_worker(Fall)
expect same_in_worker(Drives)
expect same_in_worker(Rest)
expect same_in_worker(Shove)
expect same_in_worker(Touch)
expect same_in_worker(Asks)
expect same_in_worker(Slots)
expect same_in_worker(Pile)
expect same_in_worker(Coast)
expect same_in_worker(Steer)
expect same_in_worker(Weight)
expect same_in_worker(Teleport)
expect same_in_worker(Solid)
expect same_in_worker(Walker)
expect same_in_worker(Bullet)
expect same_in_worker(Ground)
expect same_in_worker(Rewind)
expect Scenes.gaps.all(|s| same_in_worker(s))

# The GPU world on the same scenes, with no hold, no fault and no lost step.
ran : Rig.Run, Scenes.Scene -> Bool
ran = |run, scene| run.log.len() == Scenes.steps(scene) and run.faults == 0 and run.holds == 0 and run.lost == []

free_on_gpu : Scenes.Scene -> Bool
free_on_gpu = |scene| {
	there = gpu(scene)
	here = inline(scene)
	ran(there, scene) and Compare.free(here.log, there.log) and Compare.same_events(here.log, there.log)
}

expect free_on_gpu(Fall)
expect free_on_gpu(Drives)
expect free_on_gpu(Slots)
expect free_on_gpu(Asks)
expect free_on_gpu(Coast)
expect free_on_gpu(Steer)
expect free_on_gpu(Weight)
expect free_on_gpu(Teleport)
# Two kinematic bodies: no solver, and the events may move by one step.
expect free_on_gpu(Touch)

expect {
	there = gpu(Rest)
	here = inline(Rest)
	ran(there, Rest) and Compare.contact(here.log, there.log) and Compare.same_events(here.log, there.log)
}

expect {
	there = gpu(Shove)
	here = inline(Shove)
	ran(there, Shove) and Compare.contact(here.log, there.log)
}

# The same scenes in a D3 world (`Rig.plan3`): the 3D GPU world agrees with the 3D CPU world
# where no solver acts. The scenes with contacts in 3D are for a later row.
free_in_3d_with : Scenes.Scene, U32 -> Bool
free_in_3d_with = |scene, substeps| {
	p = Rig.plan3(scene)
	there = Rig.gpu_with(p, { ..Rig.options_of(p.config), substeps })
	here = Rig.inline(p)
	ran(there, scene) and Compare.free(here.log, there.log) and Compare.same_events(here.log, there.log)
}

free_in_3d : Scenes.Scene -> Bool
free_in_3d = |scene| free_in_3d_with(scene, 8)

# Under gravity the substeps move a body less far than one step does: by g dt^2 (n - 1) / 2n
# a step for n substeps, 3.5 cm after the 30 steps of Fall at 8 substeps. With 1 substep the
# path is that of the CPU world.
expect free_in_3d_with(Fall, 1)
expect {
	p = Rig.plan3(Fall)
	g = Compare.gap(Rig.inline(p).log, Rig.gpu(p).log)
	g.pos > 0.03 and g.pos < 0.04 and g.vel < Compare.tolerance.free_vel
}
expect free_in_3d(Drives)
expect free_in_3d(Asks)
expect free_in_3d(Coast)
expect free_in_3d(Steer)
expect free_in_3d(Weight)
expect free_in_3d(Teleport)
expect free_in_3d(Touch)

# A pile is chaotic, so only its bounds are checked, on every backend.
in_bin : Rig.Run -> Bool
in_bin = |run|
	run.log.all(|seen| seen.bodies.all(|b| b.pose.x >= 0.4 and b.pose.x <= 9.6 and b.pose.y >= -0.1 and b.pose.y <= 4.5))

expect {
	there = gpu(Pile)
	ran(there, Pile) and in_bin(there) and in_bin(inline(Pile)) and Compare.pose(there.log, 89, 0).map_ok(|p| p.y < 1.5) == Ok(Bool.True)
}

# The claims: each scene does what it says, so equal runs are not empty ones.

last : Rig.Run, U32 -> Phys.Pose
last = |run, slot| Compare.pose(run.log, run.log.len() - 1, slot) ?? { ..Phys.identity, x: -999.0, y: -999.0 }

near : F32, F32, F32 -> Bool
near = |a, b, eps| (a - b).abs() <= eps

answers : Rig.Run -> List([Pending, Ready(Phys.Answer), Gone])
answers = |run| run.log.get(3).map_ok(|s| s.answers) ?? []

is_hit : [Pending, Ready(Phys.Answer), Gone] -> Bool
is_hit = |a|
	match a {
		Ready(Hit(_)) => Bool.True
		_ => Bool.False
	}

expect {
	r = inline(Fall)
	last(r, 0).y < 9.0 and last(r, 2).x > 10.05
}

expect {
	r = inline(Drives)
	last(r, 0).x > 2.02 and last(r, 1).x > 6.05 and near(last(r, 2).y, 2.95, 0.001) and last(r, 3).x > 2.05 and near(last(r, 4).x, 12.0, 0.001)
}

expect {
	r = inline(Rest)
	near(last(r, 0).y, 1.0, 0.02) and near(last(r, 1).y, 0.9, 0.02) and Compare.events(r.log).len() == 2
}

expect {
	r = inline(Shove)
	last(r, 1).x > 5.7 and near(last(r, 0).x, 4.5, 0.001)
}

expect Compare.events(inline(Touch).log).map(|e| e.kind) == [1, 2, 1, 2]

expect {
	got = answers(inline(Asks))
	got.len() == 4 and got.map(|a| is_hit(a)) == [Bool.True, Bool.True, Bool.False, Bool.True]
}

expect {
	r = inline(Slots)
	r.log.get(10).map_ok(|s| s.bodies.map(|b| b.id)) == Ok([0, 0x2_0000_0000, 0x1_0000_0001]) or r.log.get(10).map_ok(|s| s.bodies.map(|b| b.id)) == Ok([0, 0x1_0000_0001, 0x2_0000_0000])
}

# The 3D pile has hit events with an impulse, hashes and both answers.
expect {
	r = inline(Solid)
	impulse =
		r.log.any(
			|s|
				s.events.any(
					|e|
						match e {
							Hit(h) => h.impulse > 0.0
							_ => Bool.False
						},
				),
		)
	asked = r.log.get(22).map_ok(|s| s.answers.map(|a| is_hit(a))) ?? []
	impulse and r.log.drop_first(1).all(|s| s.hash != 0) and asked.take_first(2) == [Bool.True, Bool.True]
}

# Up the step of 0.3 m, then a jump.
expect {
	r = inline(Walker)
	heights = r.log.map_with_index(|_, i| Compare.pose(r.log, i, 2).map_ok(|p| p.y) ?? 0.0)
	high = heights.drop_first(40).fold(0.0.F32, |m, y| m.max(y))
	last(r, 2).x > 1.4 and high > (heights.get(39) ?? 99.0) + 0.3
}

expect {
	r = inline(Bullet)
	r.log.all(|s| s.bodies.all(|b| b.pose.x <= 5.0)) and last(r, 1).x > 4.5
}

expect {
	r = inline(Ground)
	near(last(r, 1).y, 0.5, 0.01) and near(last(r, 2).y, 0.4, 0.01)
}

# The correction of step 14 lifts a body: the run is the plain one before, and differs after.
expect {
	r = inline(Rewind)
	plain = inline(Solid)
	before = |run| Compare.pose(run.log, 7, 1).map_ok(|p| p.y) ?? 0.0
	after = |run| Compare.pose(run.log, 16, 1).map_ok(|p| p.y) ?? 0.0
	before(r) == before(plain) and after(r) > after(plain) + 1.0
}

# The body stops at the last Place (x 2.1); Aim leaves it at x 2.
expect near(last(inline(Coast), 0).x, 2.1, 0.001) and last(inline(Steer), 0).x == 2.0

# A circle of r 0.5 and a box of half size 0.3 have their volumes: pi / 6 and 0.36.
expect {
	r = inline(Weight)
	near(speed(r, 0), 1.9099, 0.001) and near(speed(r, 1), 2.7778, 0.001)
}

# Slot 0 stops where it is placed. Slot 1 keeps only the Kick of the step of the Place: the
# speed of a disc (mass 1.767) after an impulse of 1.
expect {
	r = inline(Teleport)
	speed(r, 0) == 0.0 and near(last(r, 0).x, 8.0, 0.001) and near(speed(r, 1), 0.5659, 0.001)
}

# `Auto` is each of its three backends: the same bits at every step.
auto_is : Scenes.Scene, [Gpu, Worker, Main] -> Bool
auto_is = |scene, arm| {
	p = Rig.plan(scene)
	direct =
		match arm {
			Gpu => Rig.gpu(p)
			Worker => Rig.port(p)
			Main => Rig.inline(p)
		}
	chosen = Rig.auto(p, arm)
	chosen.faults == 0 and chosen.holds == direct.holds and Compare.bits(direct.log, chosen.log)
}

expect Scenes.flat.all(|s| auto_is(s, Gpu))
expect Scenes.flat.concat(Scenes.solid).all(|s| auto_is(s, Worker))
expect Scenes.flat.concat(Scenes.solid).all(|s| auto_is(s, Main))

# The known difference of the GPU world. The expect pins today's behaviour: when the GPU world
# (or the CPU world) changes it, move the scene to the scenes that agree.

speed : Rig.Run, U32 -> F32
speed = |run, slot| {
	seen = run.log.get(run.log.len() - 1)
	match seen {
		Ok(s) => s.bodies.keep_if(|b| b.id // 0x1_0000_0000 == slot.to_u64()).map(|b| b.vel.vx).fold(0.0.F32, |_, v| v)
		Err(_) => -999.0
	}
}

# CPU: a Begin for each ball on the floor. GPU: one, as the floor is the lower slot of both.
expect Compare.events(inline(Crowd).log).len() == 2 and Compare.events(gpu(Crowd).log).len() == 1
