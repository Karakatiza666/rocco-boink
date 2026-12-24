## For the tests of `Sim` only, not exposed: a backend whose world moves a body only by
## `Place`. It gives one result for each batch and holds it until `take` asks for mail.
import Hash
import Phys
import Wire

Fake :: {
	caps : Phys.Caps,
	bodies : List(Fake.Body),
	queued : List((U64, List(U8))),
	hash_every : U32,
	velocities : Bool,
}.{

	Body : { slot : U32, gen : U32, pose : Phys.Pose, shape : Phys.Shape }

	## `All`: every result arrives. `Nothing`: none. `Fail(status)`: each is lost with it.
	## `Twice`: each arrives, then arrives again.
	Mail : [All, Nothing, Fail(U32), Twice]

	new : Phys.Caps -> Fake
	new = |what| { caps: what, bodies: [], queued: [], hash_every: 0, velocities: False }

	## What a CPU world in a Worker promises.
	cpu : Phys.Caps
	cpu = {
		name: "fake",
		version: 1,
		determinism: Exact,
		dims3: True,
		shapes: [Sphere, Box, Capsule],
		character: True,
		bullet: True,
		history: 64,
		min_latency: 1,
		capacity: 16,
		restore: True,
		readback_bytes: 0,
	}

	caps : Fake -> Phys.Caps
	caps = |b| b.caps

	send : Fake, List((U64, List(U8))), U64, List(U8) -> (Fake, List((U64, List(U8))))
	send = |b, pen, step, batch| (b.run(step, batch), pen.append((step, batch)))

	run : Fake, U64, List(U8) -> Fake
	run = |b, step, batch| {
		var $bodies = b.bodies
		var $asks = []
		var $snapshot = 0
		var $correct = step
		var $hash_every = b.hash_every
		var $velocities = b.velocities
		var $at = Wire.first_record
		var $more = True
		while $more {
			match Wire.next(batch, $at) {
				Next(record, end) => {
					$at = end
					match record {
						Setup(s) => {
							$hash_every = s.hash_every
							$velocities = s.out.velocities
						}
						Spawn(s) => {
							body = { slot: s.slot, gen: s.gen, pose: s.spec.at, shape: s.spec.shape }
							below = $bodies.keep_if(|x| x.slot < s.slot)
							above = $bodies.keep_if(|x| x.slot > s.slot)
							$bodies = below.append(body).concat(above)
						}
						Remove(r) => {
							$bodies = $bodies.keep_if(|x| x.slot != r.slot)
						}
						Drive(d) =>
							match d.drive {
								Place(pose) => {
									$bodies = $bodies.map(|x| if (x.slot == d.slot) { ..x, pose } else x)
								}
								_ => {}
							}
						Ask(a) => {
							$asks = $asks.append(a.id)
						}
						Snapshot(ticket) => {
							$snapshot = ticket
						}
						Correct(c) => {
							$correct = c.step + 1
						}
						Unknown(_) => {}
					}
				}
				End => {
					$more = False
				}
				Bad => {
					$more = False
				}
			}
		}
		epoch =
			match Wire.batch_head(batch) {
				Ok(h) => h.epoch
				Err(_) => 0
			}
		# A correction sends the steps after the corrected one again, in one answer.
		var $w = Wire.Writer.new(1024)
		var $n = $correct.min(step)
		while $n <= step {
			hash = if (Hash.due($n, $hash_every)) $n * 1000 + $bodies.len() else 0
			$w = $w.begin($n, epoch, hash)
			for x in $bodies {
				$w = if ($velocities) $w.moving(x.slot, x.pose, { vx: x.pose.x, vy: 0.0, vz: 0.0, wx: 0.0, wy: 0.0, wz: 0.0 }) else $w.pose(x.slot, x.pose)
			}
			match $bodies {
				[first, second, ..] => {
					$w = $w.event(Hit({ a: Phys.Body.make(first.slot, first.gen), b: Phys.Body.make(second.slot, second.gen), impulse: $n.to_f32() }))
				}
				_ => {}
			}
			for id in $asks {
				$w =
					match $bodies {
						[first, ..] => $w.answer(id, Hit({ body: Phys.Body.make(first.slot, first.gen), x: $n.to_f32(), y: 0.0, z: 0.0, nx: 0.0, ny: 1.0, nz: 0.0 }))
						[] => $w.answer(id, Miss)
					}
			}
			if $snapshot != 0 {
				$w = $w.snapshot($snapshot, [1, 2, 3, 4, $n.to_u8_wrap()])
			}
			$w = $w.end()
			$n = $n + 1
		}
		{ caps: b.caps, bodies: $bodies, queued: b.queued.append((step, $w.bytes())), hash_every: $hash_every, velocities: $velocities }
	}

	take : Fake, Fake.Mail, a, (a, Wire.Arrival, Wire.Bytes -> a) -> (Fake, a)
	take = |b, mail, acc, f| {
		if mail == Nothing {
			return (b, acc)
		}
		var $acc = acc
		for (step, bytes) in b.queued {
			status = match mail {
				Fail(s) => s
				_ => 200
			}
			arrival = { stamp: step, status, at: 0, len: bytes.len().to_u32_wrap() }
			$acc = f($acc, arrival, Wire.Bytes.new(bytes))
			if mail == Twice {
				$acc = f($acc, arrival, Wire.Bytes.new(bytes))
			}
		}
		({ ..b, queued: [] }, $acc)
	}
}
