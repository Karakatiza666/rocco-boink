## The results that the main side holds, one row per step, allocated once. The row of step n
## is n modulo the row count. The sections are copied out of the arrived bytes in place.
import Layout
import Phys
import Wire

Ring :: {
	rows : U64,
	pose_cap : U64,
	event_cap : U64,
	ask_cap : U64,
	pose_words : U64,
	row_words : U64,
	words : List(U32),
	heads : List(Ring.Row),
}.{

	Row : { step : U64, epoch : U32, hash : U64, poses : U32, events : U32, answers : U32 }

	new : U64, Phys.Config -> Ring
	new = |rows, config| {
		pose_cap = Phys.pose_capacity(config)
		pose_words = Layout.pose_words(config.out.velocities)
		event_cap = config.events_cap.to_u64()
		ask_cap = config.asks_cap.to_u64()
		row_words = pose_cap * pose_words + event_cap * Layout.event_words + ask_cap * Layout.answer_words
		none = { step: 0, epoch: 0, hash: 0, poses: 0, events: 0, answers: 0 }
		{ rows, pose_cap, event_cap, ask_cap, pose_words, row_words, words: List.repeat(0, rows * row_words), heads: List.repeat(none, rows) }
	}

	## The header of step `step`, when its result is held.
	row : Ring, U64 -> Try(Ring.Row, [Gone])
	row = |ring, step|
		match ring.heads.get(step % ring.rows) {
			Ok(r) => if (step != 0 and r.step == step) Ok(r) else Err(Gone)
			Err(_) => Err(Gone)
		}

	holds : Ring, U64 -> Bool
	holds = |ring, step| ring.row(step).is_ok()

	## Copy the result at byte `at` of `src` into its row. `Stale`: the row holds a later
	## step, or this step of this epoch (a second take of one mail) or a later one. Records above the capacities are left out.
	write : Ring, src, U64, Wire.Head -> (Ring, [Written, Stale]) where [src.u32_at : src, U64 -> U32]
	write = |ring, src, at, h| {
		{ rows, pose_cap, event_cap, ask_cap, pose_words, row_words, words, heads } = ring
		index = h.step % rows
		stale =
			match heads.get(index) {
				Ok(old) => old.step > h.step or (old.step == h.step and old.epoch >= h.epoch)
				Err(_) => True
			}
		if stale {
			({ rows, pose_cap, event_cap, ask_cap, pose_words, row_words, words, heads }, Stale)
		} else {
			np = h.poses.to_u64().min(pose_cap)
			ne = h.events.to_u64().min(event_cap)
			na = h.answers.to_u64().min(ask_cap)
			base = index * row_words
			events_at = base + pose_cap * pose_words
			answers_at = events_at + event_cap * Layout.event_words
			w1 = Ring.copy(words, base, src, at + h.pose_at.to_u64(), np * pose_words)
			w2 = Ring.copy(w1, events_at, src, at + h.event_at.to_u64(), ne * Layout.event_words)
			w3 = Ring.copy(w2, answers_at, src, at + h.answer_at.to_u64(), na * Layout.answer_words)
			head = { step: h.step, epoch: h.epoch, hash: h.hash, poses: np.to_u32_wrap(), events: ne.to_u32_wrap(), answers: na.to_u32_wrap() }
			heads2 = heads.set(index, head) ?? []
			({ rows, pose_cap, event_cap, ask_cap, pose_words, row_words, words: w3, heads: heads2 }, Written)
		}
	}

	## Copy `n` words from byte `from` of `src` to word `to`, in place.
	copy : List(U32), U64, src, U64, U64 -> List(U32) where [src.u32_at : src, U64 -> U32]
	copy = |words, to, src, from, n| {
		var $words = words
		var $i = 0.U64
		while $i < n {
			$words = $words.set(to + $i, src.u32_at(from + $i * 4)) ?? []
			$i = $i + 1
		}
		$words
	}

	word : Ring, U64 -> U32
	word = |ring, i| ring.words.get(i) ?? 0

	f32 : Ring, U64 -> F32
	f32 = |ring, i| F32.from_bits(ring.word(i))

	pose_of : Ring, U64 -> Phys.Pose
	pose_of = |ring, i| {
		f = |k| ring.f32(i + 1 + k)
		{ x: f(0), y: f(1), z: f(2), qx: f(3), qy: f(4), qz: f(5), qw: f(6) }
	}

	## The word where the pose record of `slot` starts. The records are in slot order.
	find_pose : Ring, U64, U32 -> Try(U64, [NotInView])
	find_pose = |ring, step, slot|
		match ring.row(step) {
			Ok(r) => {
				base = (step % ring.rows) * ring.row_words
				var $lo = 0.U64
				var $hi = r.poses.to_u64()
				while $lo < $hi {
					mid = ($lo + $hi) // 2
					if ring.word(base + mid * ring.pose_words) < slot {
						$lo = mid + 1
					} else {
						$hi = mid
					}
				}
				i = base + $lo * ring.pose_words
				if ($lo < r.poses.to_u64() and ring.word(i) == slot) Ok(i) else Err(NotInView)
			}
			Err(_) => Err(NotInView)
		}

	pose : Ring, U64, U32 -> Try(Phys.Pose, [NotInView])
	pose = |ring, step, slot| {
		i = ring.find_pose(step, slot)?
		Ok(ring.pose_of(i))
	}

	## Only for a world with `out.velocities`.
	velocity : Ring, U64, U32 -> Try(Phys.Velocity, [NotInView])
	velocity = |ring, step, slot| {
		i = ring.find_pose(step, slot)?
		f = |k| ring.f32(i + 8 + k)
		if (ring.pose_words == 14) Ok({ vx: f(0), vy: f(1), vz: f(2), wx: f(3), wy: f(4), wz: f(5) }) else Err(NotInView)
	}

	## The poses of a step in slot order.
	fold_poses : Ring, U64, a, (a, U32, Phys.Pose -> a) -> a
	fold_poses = |ring, step, acc, f| {
		var $acc = acc
		match ring.row(step) {
			Ok(r) => {
				base = (step % ring.rows) * ring.row_words
				var $i = 0.U64
				while $i < r.poses.to_u64() {
					at = base + $i * ring.pose_words
					$acc = f($acc, ring.word(at), ring.pose_of(at))
					$i = $i + 1
				}
			}
			Err(_) => {}
		}
		$acc
	}

	## The events of a step. A record of kind 0 is no event.
	fold_events : Ring, U64, a, (a, Phys.Event -> a) -> a
	fold_events = |ring, step, acc, f| {
		var $acc = acc
		match ring.row(step) {
			Ok(r) => {
				base = (step % ring.rows) * ring.row_words + ring.pose_cap * ring.pose_words
				var $i = 0.U64
				while $i < r.events.to_u64() {
					at = base + $i * Layout.event_words
					a = Phys.Body.make(ring.word(at + 1), ring.word(at + 2))
					b = Phys.Body.make(ring.word(at + 3), ring.word(at + 4))
					kind = ring.word(at)
					if kind == 1 {
						$acc = f($acc, Begin({ a, b }))
					} else if kind == 2 {
						$acc = f($acc, End({ a, b }))
					} else if kind == 3 {
						$acc = f($acc, Hit({ a, b, impulse: ring.f32(at + 5) }))
					}
					$i = $i + 1
				}
			}
			Err(_) => {}
		}
		$acc
	}

	## The answer to ask `id` in the result of a step.
	answer : Ring, U64, U32 -> Try(Phys.Answer, [Gone])
	answer = |ring, step, id| {
		r = ring.row(step)?
		base = (step % ring.rows) * ring.row_words + ring.pose_cap * ring.pose_words + ring.event_cap * Layout.event_words
		var $i = 0.U64
		while $i < r.answers.to_u64() {
			at = base + $i * Layout.answer_words
			if ring.word(at) == id {
				f = |k| ring.f32(at + 4 + k)
				found =
					if ring.word(at + 1) == 1 {
						Hit({ body: Phys.Body.make(ring.word(at + 2), ring.word(at + 3)), x: f(0), y: f(1), z: f(2), nx: f(3), ny: f(4), nz: f(5) })
					} else {
						Miss
					}
				return Ok(found)
			}
			$i = $i + 1
		}
		Err(Gone)
	}
}

small : Phys.Config
small = { ..Phys.config(2), events_cap: 1, asks_cap: 2 }

posed : F32 -> Phys.Pose
posed = |x| { ..Phys.identity, x }

result : U64, U32, F32 -> Wire.Bytes
result = |step, epoch, x|
	Wire.Bytes.new(
		Wire.Writer.new(256)
			.begin(step, epoch, 11)
			.pose(1, posed(x))
			.pose(3, posed(x + 1.0))
			.pose(5, posed(x + 2.0))
			.event(Begin({ a: Phys.Body.make(1, 0), b: Phys.Body.make(3, 2) }))
			.event(End({ a: Phys.Body.make(1, 0), b: Phys.Body.make(3, 2) }))
			.answer(8, Miss)
			.answer(9, Hit({ body: Phys.Body.make(3, 2), x: 1.0, y: 2.0, z: 3.0, nx: 4.0, ny: 5.0, nz: 6.0 }))
			.end()
			.bytes(),
	)

store : Ring, U64, U32, F32 -> (Ring, [Written, Stale])
store = |ring, step, epoch, x| {
	src = result(step, epoch, x)
	bytes = src.u32_at(36)
	h = { step, epoch, hash: 11, poses: 3, events: 2, answers: 2, pose_at: bytes, event_at: src.u32_at(40), answer_at: src.u32_at(44), snapshot_at: 0 }
	ring.write(src, 0, h)
}

filled : Ring
filled = store(Ring.new(4, small), 6, 1, 10.0).0

# Records above the capacities are left out: 2 poses, 1 event, 2 answers.
expect filled.row(6) == Ok({ step: 6, epoch: 1, hash: 11, poses: 2, events: 1, answers: 2 })
expect filled.pose(6, 1) == Ok(posed(10.0)) and filled.pose(6, 3) == Ok(posed(11.0))
expect filled.pose(6, 5) == Err(NotInView) and filled.pose(6, 2) == Err(NotInView) and filled.pose(6, 0) == Err(NotInView)
expect filled.fold_poses(6, [], |acc, slot, p| acc.append((slot, p.x))) == [(1, 10.0), (3, 11.0)]
expect filled.fold_events(6, [], |acc, e| acc.append(e)) == [Begin({ a: Phys.Body.make(1, 0), b: Phys.Body.make(3, 2) })]
expect filled.answer(6, 8) == Ok(Miss)
expect filled.answer(6, 9) == Ok(Hit({ body: Phys.Body.make(3, 2), x: 1.0, y: 2.0, z: 3.0, nx: 4.0, ny: 5.0, nz: 6.0 }))
expect filled.answer(6, 10) == Err(Gone)

# Step 2 shares the row of step 6 and is older; so is an earlier epoch of step 6.
expect !filled.holds(2) and !filled.holds(10) and !Ring.new(4, small).holds(0)
expect store(filled, 2, 9, 0.0).1 == Stale
expect store(filled, 6, 0, 0.0).1 == Stale
# The same step of the same epoch again (a second take of one mail) writes nothing.
expect store(filled, 6, 1, 20.0).1 == Stale and store(filled, 6, 1, 20.0).0.pose(6, 1) == Ok(posed(10.0))
expect store(filled, 6, 2, 30.0).0.pose(6, 1) == Ok(posed(30.0))
expect store(filled, 10, 0, 40.0).0.pose(10, 1) == Ok(posed(40.0)) and !store(filled, 10, 0, 40.0).0.holds(6)

# Another row does not touch step 6.
expect store(filled, 7, 0, 50.0).0.pose(6, 1) == Ok(posed(10.0))

expect filled.velocity(6, 1) == Err(NotInView)
expect {
	c = { ..small, out: { poses: All, velocities: True } }
	v = { vx: 1.0, vy: 2.0, vz: 3.0, wx: 4.0, wy: 5.0, wz: 6.0 }
	b = Wire.Writer.new(256).begin(1, 0, 0).moving(0, posed(1.0), v).end().bytes()
	h = Wire.head(Wire.Bytes.new(b), 0, b.len(), True)
	match h {
		Ok(head) => Ring.new(2, c).write(Wire.Bytes.new(b), 0, head).0.velocity(1, 0) == Ok(v)
		Err(_) => False
	}
}
