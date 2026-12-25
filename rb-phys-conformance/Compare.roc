import phys.Phys
import phys.Sim

## What gameplay reads after a gate, and when two runs agree.
Compare :: [].{

	Body : { id : U64, pose : Phys.Pose, vel : Phys.Velocity }

	## `view`: the step of the result that is read. `hash`: 0 where the world gives none.
	Seen : {
		view : U64,
		hash : U64,
		bodies : List(Compare.Body),
		events : List(Phys.Event),
		answers : List([Pending, Ready(Phys.Answer), Gone]),
	}

	## The first four asks of a world are read.
	seen : Sim(b) -> Compare.Seen
	seen = |s| {
		view: s.view_step(),
		hash: s.hash(s.view_step()) ?? 0,
		bodies: s.fold_bodies(
			[],
			|list, handle, at| {
				vel = s.velocity(handle) ?? still
				list.append({ id: handle_word(handle), pose: at, vel })
			},
		),
		events: s.fold_events([], |list, e| list.append(e)),
		answers: [0, 1, 2, 3].map(|i| s.answer(i)),
	}

	## Every number of a step as words, so that equal words are equal bits.
	words : Compare.Seen -> List(U64)
	words = |step| {
		var $w = [step.view, step.hash, step.bodies.len(), step.events.len()]
		for b in step.bodies {
			p = b.pose
			v = b.vel
			$w = floats($w.append(b.id), [p.x, p.y, p.z, p.qx, p.qy, p.qz, p.qw, v.vx, v.vy, v.vz, v.wx, v.wy, v.wz])
		}
		for e in step.events {
			$w = event_words($w, e)
		}
		for a in step.answers {
			$w = answer_words($w, a)
		}
		$w
	}

	## The same steps with the same bits.
	bits : List(Compare.Seen), List(Compare.Seen) -> Bool
	bits = |a, b| a.len() == b.len() and Compare.first_difference(a, b) == None

	## The index of the first step that differs.
	first_difference : List(Compare.Seen), List(Compare.Seen) -> [None, At(U64)]
	first_difference = |a, b| {
		var $i = 0.U64
		while $i < a.len() or $i < b.len() {
			same =
				match (a.get($i), b.get($i)) {
					(Ok(x), Ok(y)) => Compare.words(x) == Compare.words(y)
					_ => Bool.False
				}
			if !same {
				return At($i)
			}
			$i = $i + 1
		}
		None
	}

	## The largest differences between two runs.
	## `pos`: metres, over x, y and z of every body. `vel`: m/s. `turn`: the parts of the rotation
	## quaternion (q and -q are the same turn). `spin`: rad/s. `ask`: metres over the point and
	## normal of the answers. `shape`: False when the runs do not have the same steps, views,
	## bodies and answers (kind and body hit).
	Gap : { pos : F32, vel : F32, turn : F32, spin : F32, ask : F32, shape : Bool }

	gap : List(Compare.Seen), List(Compare.Seen) -> Compare.Gap
	gap = |a, b| {
		var $g = { pos: 0.0, vel: 0.0, turn: 0.0, spin: 0.0, ask: 0.0, shape: a.len() == b.len() }
		var $i = 0.U64
		while $i < a.len() {
			match (a.get($i), b.get($i)) {
				(Ok(x), Ok(y)) => {
					$g = step_gap($g, x, y)
				}
				_ => {
					$g = { ..$g, shape: Bool.False }
				}
			}
			$i = $i + 1
		}
		$g
	}

	## What `GpuBack` may differ from `Inline` by. The designs give no numbers; these are the
	## suite's own. `free_pos` (m) and `free_vel` (m/s): scenes with no solver contact, at every
	## step. `contact_pos`: bodies in contact, at every step; `rest_vel`: their speed at the last
	## step. `ask`: points and normals. `event_steps`: how many steps an event may move.
	## On a GPU (AMD RDNA3, web host) the 2D scenes of `Scenes.flat` differ from the CPU executor
	## by at most 0.000024 m, 0.0005 m/s and nothing in events and asks, so the same numbers hold
	## there. A pile of many bodies with contacts is chaotic: two runs can end 0.7 m apart.
	## `turn` and `rest_spin`: for `D3` scenes with contacts (`rigid`), where bodies turn: the parts
	## of the quaternion at every step, and rad/s at the last step. In the 3D scenes of
	## `Scenes.deep` the CPU world and the CPU executor of the GPU world differ by at most 0.024 m
	## and 0.016 in a turn where they agree at all (stack, slope, rays). Scenes with a kinematic
	## push or a hard landing differ by more: see the known differences in `Conformance`. The
	## device differs from the executor by far less (0.000023 m in 2D on a GPU; equal words in 3D on
	## SwiftShader), so the same numbers hold there.
	tolerance : { free_pos : F32, free_vel : F32, contact_pos : F32, rest_vel : F32, turn : F32, rest_spin : F32, ask : F32, event_steps : U64 }
	tolerance = { free_pos: 0.001, free_vel: 0.01, contact_pos: 0.05, rest_vel: 0.05, turn: 0.03, rest_spin: 0.05, ask: 0.001, event_steps: 1 }

	## Two runs of a scene with no solver contact agree.
	free : List(Compare.Seen), List(Compare.Seen) -> Bool
	free = |a, b| {
		g = Compare.gap(a, b)
		t = Compare.tolerance
		g.shape and g.pos <= t.free_pos and g.vel <= t.free_vel and g.ask <= t.ask
	}

	## Two runs with contacts agree: the path within `contact_pos`, the end within `rest_vel`.
	contact : List(Compare.Seen), List(Compare.Seen) -> Bool
	contact = |a, b| {
		g = Compare.gap(a, b)
		t = Compare.tolerance
		last = Compare.gap(a.drop_first(if (a.is_empty()) 0 else a.len() - 1), b.drop_first(if (b.is_empty()) 0 else b.len() - 1))
		g.shape and g.pos <= t.contact_pos and last.vel <= t.rest_vel and g.ask <= t.ask
	}

	## Two `D3` runs with contacts agree: `contact`, turns within `turn`, and the angular speeds at
	## the end within `rest_spin`.
	rigid : List(Compare.Seen), List(Compare.Seen) -> Bool
	rigid = |a, b| {
		g = Compare.gap(a, b)
		t = Compare.tolerance
		last = Compare.gap(a.drop_first(if (a.is_empty()) 0 else a.len() - 1), b.drop_first(if (b.is_empty()) 0 else b.len() - 1))
		Compare.contact(a, b) and g.turn <= t.turn and last.spin <= t.rest_spin
	}

	## The same events in the same order, each at most `event_steps` steps apart.
	same_events : List(Compare.Seen), List(Compare.Seen) -> Bool
	same_events = |a, b| {
		x = Compare.events(a)
		y = Compare.events(b)
		var $same = x.len() == y.len()
		var $i = 0.U64
		while $i < x.len() {
			match (x.get($i), y.get($i)) {
				(Ok(e), Ok(f)) => {
					apart = if (e.step > f.step) e.step - f.step else f.step - e.step
					$same = $same and e.kind == f.kind and e.a == f.a and e.b == f.b and apart <= Compare.tolerance.event_steps
				}
				_ => {}
			}
			$i = $i + 1
		}
		$same
	}

	## The events of a run in step order, with no `Hit` (the GPU world gives none) and the step
	## of each.
	events : List(Compare.Seen) -> List({ step : U64, kind : U64, a : U64, b : U64 })
	events = |log| {
		var $out = []
		var $step = 0.U64
		for step_seen in log {
			$step = $step + 1
			for e in step_seen.events {
				match e {
					Begin(p) => {
						$out = $out.append({ step: $step, kind: 1, a: handle_word(p.a), b: handle_word(p.b) })
					}
					End(p) => {
						$out = $out.append({ step: $step, kind: 2, a: handle_word(p.a), b: handle_word(p.b) })
					}
					Hit(_) => {}
				}
			}
		}
		$out
	}

	## The pose of a body in the step `i` (from 0) of a run.
	pose : List(Compare.Seen), U64, U32 -> Try(Phys.Pose, [Absent])
	pose = |log, i, slot| {
		found = log.get(i).map_err(|_| Absent)?
		for b in found.bodies {
			if b.id // 0x1_0000_0000 == slot.to_u64() {
				return Ok(b.pose)
			}
		}
		Err(Absent)
	}
}

still : Phys.Velocity
still = { vx: 0.0, vy: 0.0, vz: 0.0, wx: 0.0, wy: 0.0, wz: 0.0 }

handle_word : Phys.Body -> U64
handle_word = |b| b.slot().to_u64() * 0x1_0000_0000 + b.gen().to_u64()

floats : List(U64), List(F32) -> List(U64)
floats = |l, xs| xs.fold(l, |a, x| a.append(x.to_bits().to_u64()))

event_words : List(U64), Phys.Event -> List(U64)
event_words = |l, e|
	match e {
		Begin(p) => l.append(1).append(handle_word(p.a)).append(handle_word(p.b))
		End(p) => l.append(2).append(handle_word(p.a)).append(handle_word(p.b))
		Hit(p) => floats(l.append(3).append(handle_word(p.a)).append(handle_word(p.b)), [p.impulse])
	}

answer_words : List(U64), [Pending, Ready(Phys.Answer), Gone] -> List(U64)
answer_words = |l, a|
	match a {
		Pending => l.append(10)
		Gone => l.append(11)
		Ready(Miss) => l.append(12)
		Ready(Hit(h)) => floats(l.append(13).append(handle_word(h.body)), [h.x, h.y, h.z, h.nx, h.ny, h.nz])
	}

largest : F32, List(F32) -> F32
largest = |start, list|
	list.fold(
		start,
		|m, d| {
			size = d.abs()
			# A NaN is never near.
			if (size > m or size.is_nan()) size else m
		},
	)

step_gap : Compare.Gap, Compare.Seen, Compare.Seen -> Compare.Gap
step_gap = |start, x, y| {
	var $g = { ..start, shape: start.shape and x.view == y.view and x.bodies.len() == y.bodies.len() }
	var $i = 0.U64
	while $i < x.bodies.len() {
		match (x.bodies.get($i), y.bodies.get($i)) {
			(Ok(a), Ok(b)) => {
				{ pos, vel, turn, spin, ask, shape } = $g
				p = a.pose
				q = b.pose
				sign = if (p.qx * q.qx + p.qy * q.qy + p.qz * q.qz + p.qw * q.qw < 0.0) -1.0 else 1.0
				$g = {
					pos: largest(pos, [p.x - q.x, p.y - q.y, p.z - q.z]),
					vel: largest(vel, [a.vel.vx - b.vel.vx, a.vel.vy - b.vel.vy, a.vel.vz - b.vel.vz]),
					turn: largest(turn, [p.qx - sign * q.qx, p.qy - sign * q.qy, p.qz - sign * q.qz, p.qw - sign * q.qw]),
					spin: largest(spin, [a.vel.wx - b.vel.wx, a.vel.wy - b.vel.wy, a.vel.wz - b.vel.wz]),
					ask,
					shape: shape and a.id == b.id,
				}
			}
			_ => {}
		}
		$i = $i + 1
	}
	var $k = 0.U64
	while $k < x.answers.len() {
		match (x.answers.get($k), y.answers.get($k)) {
			(Ok(Ready(Hit(h))), Ok(Ready(Hit(o)))) => {
				{ ask, shape, .. } = $g
				$g = { ..$g, ask: largest(ask, [h.x - o.x, h.y - o.y, h.z - o.z, h.nx - o.nx, h.ny - o.ny, h.nz - o.nz]), shape: shape and h.body == o.body }
			}
			(Ok(a), Ok(b)) => {
				same =
					match (a, b) {
						(Pending, Pending) => Bool.True
						(Gone, Gone) => Bool.True
						(Ready(Miss), Ready(Miss)) => Bool.True
						_ => Bool.False
					}
				$g = { ..$g, shape: $g.shape and same }
			}
			_ => {}
		}
		$k = $k + 1
	}
	$g
}

# Tests.

one : Compare.Seen
one = {
	view: 1,
	hash: 5,
	bodies: [{ id: 0x1_0000_0000, pose: Phys.identity, vel: still }],
	events: [Begin({ a: Phys.Body.make(0, 0), b: Phys.Body.make(1, 0) })],
	answers: [Ready(Hit({ body: Phys.Body.make(0, 0), x: 1.0, y: 2.0, z: 3.0, nx: 0.0, ny: 1.0, nz: 0.0 })), Ready(Miss), Pending, Gone],
}

posed : (Phys.Pose -> Phys.Pose) -> Compare.Seen
posed = |f| { ..one, bodies: one.bodies.map(|b| { ..b, pose: f(b.pose) }) }

sped : (Phys.Velocity -> Phys.Velocity) -> Compare.Seen
sped = |f| { ..one, bodies: one.bodies.map(|b| { ..b, vel: f(b.vel) }) }

hit : F32, U32, F32 -> [Pending, Ready(Phys.Answer), Gone]
hit = |x, slot, nz| Ready(Hit({ body: Phys.Body.make(slot, 0), x, y: 2.0, z: 3.0, nx: 0.0, ny: 1.0, nz }))

answered : [Pending, Ready(Phys.Answer), Gone], U64 -> Compare.Seen
answered = |a, i| { ..one, answers: one.answers.set(i, a) ?? [] }

differs : Compare.Seen -> Bool
differs = |other| !Compare.bits([one], [other])

# Every field counts for the bits.
expect Compare.bits([one, one], [one, one]) and Compare.first_difference([one], [one]) == None
expect differs({ ..one, view: 2 }) and differs({ ..one, hash: 6 }) and differs({ ..one, bodies: [] }) and differs({ ..one, events: [] })
expect differs({ ..one, bodies: one.bodies.map(|b| { ..b, id: 1 }) })
expect differs(posed(|p| { ..p, x: 1.0 })) and differs(posed(|p| { ..p, y: 1.0 })) and differs(posed(|p| { ..p, z: 1.0 }))
expect differs(posed(|p| { ..p, qx: 1.0 })) and differs(posed(|p| { ..p, qy: 1.0 })) and differs(posed(|p| { ..p, qz: 1.0 })) and differs(posed(|p| { ..p, qw: 0.5 }))
expect differs(sped(|v| { ..v, vx: 1.0 })) and differs(sped(|v| { ..v, vy: 1.0 })) and differs(sped(|v| { ..v, vz: 1.0 }))
expect differs(sped(|v| { ..v, wx: 1.0 })) and differs(sped(|v| { ..v, wy: 1.0 })) and differs(sped(|v| { ..v, wz: 1.0 }))
# The sign of a zero is a bit.
expect differs(posed(|p| { ..p, x: -0.0 }))
expect differs({ ..one, events: [End({ a: Phys.Body.make(0, 0), b: Phys.Body.make(1, 0) })] })
expect differs({ ..one, events: [Begin({ a: Phys.Body.make(0, 1), b: Phys.Body.make(1, 0) })] })
expect differs({ ..one, events: [Begin({ a: Phys.Body.make(0, 0), b: Phys.Body.make(2, 0) })] })
expect !Compare.bits(
	[{ ..one, events: [Hit({ a: Phys.Body.make(0, 0), b: Phys.Body.make(1, 0), impulse: 1.0 })] }],
	[{ ..one, events: [Hit({ a: Phys.Body.make(0, 0), b: Phys.Body.make(1, 0), impulse: 2.0 })] }],
)
expect differs(answered(hit(1.5, 0, 0.0), 0)) and differs(answered(hit(1.0, 1, 0.0), 0)) and differs(answered(hit(1.0, 0, 0.5), 0))
expect differs(answered(Pending, 1)) and differs(answered(Ready(Miss), 2)) and differs(answered(Pending, 3))

# The first step that differs, also when a run is shorter.
expect Compare.first_difference([one, one], [one, { ..one, view: 2 }]) == At(1)
expect Compare.first_difference([one], [one, one]) == At(1) and Compare.first_difference([one, one], [one]) == At(1)

# The gap: the largest of each kind, and the shape.
expect {
	a = posed(|p| { ..p, x: 0.5, y: -2.0 })
	b = sped(|v| { ..v, vz: 3.0 })
	g = Compare.gap([one, one], [a, b])
	g == { pos: 2.0, vel: 3.0, turn: 0.0, spin: 0.0, ask: 0.0, shape: Bool.True }
}
expect Compare.gap([one], [posed(|p| { ..p, z: 4.0 })]).pos == 4.0
expect Compare.gap([one], [answered(hit(1.25, 0, 0.0), 0)]).ask == 0.25 and Compare.gap([one], [answered(hit(1.0, 0, -0.5), 0)]).ask == 0.5
expect !Compare.gap([one], [answered(hit(1.0, 1, 0.0), 0)]).shape
expect !Compare.gap([one], [answered(Ready(Miss), 0)]).shape and !Compare.gap([one], [answered(Pending, 1)]).shape and !Compare.gap([one], [answered(Gone, 2)]).shape
expect !Compare.gap([one], [{ ..one, view: 2 }]).shape and !Compare.gap([one], [{ ..one, bodies: [] }]).shape
expect !Compare.gap([one], [{ ..one, bodies: one.bodies.map(|b| { ..b, id: 1 }) }]).shape
expect !Compare.gap([one], [one, one]).shape and !Compare.gap([one, one], [one]).shape

# A NaN is never near.
expect !Compare.free([one], [posed(|p| { ..p, x: F32.nan })])

# The tolerances: each bound holds and is passed just above.
expect Compare.free([one], [posed(|p| { ..p, x: 0.0009 })]) and !Compare.free([one], [posed(|p| { ..p, x: 0.0011 })])
expect Compare.free([one], [sped(|v| { ..v, vx: 0.009 })]) and !Compare.free([one], [sped(|v| { ..v, vx: 0.011 })])
expect !Compare.free([one], [answered(hit(1.002, 0, 0.0), 0)]) and !Compare.free([one], [{ ..one, view: 2 }])
expect Compare.contact([one], [posed(|p| { ..p, x: 0.049 })]) and !Compare.contact([one], [posed(|p| { ..p, x: 0.051 })])
# Speeds count at the last step only.
expect {
	fast = sped(|v| { ..v, vx: 1.0 })
	Compare.contact([one, one], [fast, one]) and !Compare.contact([one, one], [one, fast])
}
expect !Compare.contact([one], [answered(hit(1.002, 0, 0.0), 0)]) and !Compare.contact([one], [{ ..one, view: 2 }])

# Turns and angular speeds: the largest part, and q is the same turn as -q.
expect {
	g = Compare.gap([one], [posed(|p| { ..p, qx: 0.5 })])
	g.turn == 0.5 and g.spin == 0.0
}
expect Compare.gap([one], [posed(|p| { ..p, qy: 0.5 })]).turn == 0.5 and Compare.gap([one], [posed(|p| { ..p, qz: 0.5 })]).turn == 0.5 and Compare.gap([one], [posed(|p| { ..p, qw: 0.5 })]).turn == 0.5
expect Compare.gap([one], [posed(|p| { ..p, qw: -1.0 })]).turn == 0.0
expect Compare.gap([one], [posed(|p| { ..p, qw: -0.5, qy: -0.25 })]).turn == 0.5
expect Compare.gap([one], [sped(|v| { ..v, wy: -2.0 })]).spin == 2.0 and Compare.gap([one], [sped(|v| { ..v, wx: 3.0 })]).spin == 3.0 and Compare.gap([one], [sped(|v| { ..v, wz: 4.0 })]).spin == 4.0

# `rigid` is `contact` with the turns; angular speeds count at the last step only.
expect Compare.rigid([one], [posed(|p| { ..p, qx: 0.029 })]) and !Compare.rigid([one], [posed(|p| { ..p, qx: 0.031 })])
expect !Compare.rigid([one], [posed(|p| { ..p, x: 0.051 })])
expect {
	spinning = sped(|v| { ..v, wy: 0.051 })
	Compare.rigid([one, one], [spinning, one]) and !Compare.rigid([one, one], [one, spinning])
}

quiet : Compare.Seen
quiet = { ..one, events: [] }

# Events: the same pair and kind, at most one step apart; `Hit` is left out.
expect Compare.same_events([one, quiet], [quiet, one]) and Compare.same_events([quiet, one], [one, quiet])
expect !Compare.same_events([one, quiet, quiet], [quiet, quiet, one]) and !Compare.same_events([quiet, quiet, one], [one, quiet, quiet])
expect !Compare.same_events([one], [quiet]) and !Compare.same_events([quiet], [one])
expect !Compare.same_events([one], [{ ..one, events: [End({ a: Phys.Body.make(0, 0), b: Phys.Body.make(1, 0) })] }])
expect !Compare.same_events([one], [{ ..one, events: [Begin({ a: Phys.Body.make(2, 0), b: Phys.Body.make(1, 0) })] }])
expect !Compare.same_events([one], [{ ..one, events: [Begin({ a: Phys.Body.make(0, 0), b: Phys.Body.make(2, 0) })] }])
expect Compare.same_events([one], [{ ..one, events: one.events.append(Hit({ a: Phys.Body.make(0, 0), b: Phys.Body.make(1, 0), impulse: 1.0 })) }])

# A body of a step, by slot.
expect Compare.pose([one], 0, 1) == Ok(Phys.identity) and Compare.pose([one], 0, 0) == Err(Absent) and Compare.pose([one], 1, 1) == Err(Absent)
