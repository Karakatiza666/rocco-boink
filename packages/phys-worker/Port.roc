## The backend of a world in a Worker service (`Service`). `send` puts a `Post` record into
## the command list of the frame, so the batch goes out after the frame and nothing waits.
## `take` reads the answers of this port from the frame's mail (`Sim.take(input.mail)`); they
## arrive in a later turn. The pen needs `post` and the mail needs `fold` and `u32_at`, as
## `core.Encoder` and `core.Frame.Arrivals` have them.
##
## A lost or closed service gives lost steps, so the game reads `Lost` from `Sim.gate` and can
## open a new service.
import cpu.CpuWorld
import cpu.Inline
import math.Vec3
import phys.Phys
import phys.Sim
import phys.Snapshot
import phys.Wire
import Fake
import Service

Port :: { id : U32 }.{

	## One record of the mail, as `Frame.Arrival`: `tag` is the port and `stamp` the step.
	Mail : { tag : U32, stamp : U64, frame : U64, status : U32, at : U64, len : U32 }

	## The backend of the service with this port number (`Worker.port_id`).
	new : U32 -> Port
	new = |id| { id: id }

	## The port number.
	port_id : Port -> U32
	port_id = |p| p.id

	## The service runs the CPU world, so the promises are the same.
	caps : Port -> Phys.Caps
	caps = |_| CpuWorld.caps

	## Post the batch of `step` with the step as its stamp.
	send : Port, p, U64, List(U8) -> (Port, p) where [p.post : p, U32, U64, List(U8) -> p]
	send = |port, pen, step, batch| (port, pen.post(port.id, step, batch))

	## The answers of this port in the mail, in order. Other ports are left alone.
	take : Port, m, a, (a, Wire.Arrival, m -> a) -> (Port, a) where [m.fold : m, a, (a, Port.Mail -> a) -> a]
	take = |port, mail, acc, f| {
		id = port.id
		got = mail.fold(
			acc,
			|a, r|
				if r.tag == id {
					f(a, { stamp: r.stamp, status: r.status, at: r.at, len: r.len }, mail)
				} else {
					a
				},
		)
		(port, got)
	}
}

# Tests: a fake service loop runs `Service` on the posted bytes and returns the answers as
# mail after `delay` turns. `Inline` is the reference; the views must be the same bits.

conf : Phys.Config
conf = { ..Phys.config(8), hash_every: 1, history: 16, keep: 4, out: { poses: All, velocities: True } }

ball : Phys.Spec
ball = { kind: Dynamic, shape: Sphere({ r: 0.5 }), material: 0, layer: 1, mask: 1, report: True, bullet: False, at: { ..Phys.identity, y: 2.0 } }

slab : Phys.Spec
slab = { ..ball, kind: Static, shape: Box({ hx: 10.0, hy: 1.0, hz: 10.0 }), report: False, at: { ..Phys.identity, y: -1.0 } }

floor : { id : U32, points : List(Vec3.Vec3), triangles : List(U32) }
floor = {
	id: 3,
	points: [{ x: -10.0, y: 0.0, z: -10.0 }, { x: 10.0, y: 0.0, z: -10.0 }, { x: 10.0, y: 0.0, z: 10.0 }, { x: -10.0, y: 0.0, z: 10.0 }],
	triangles: [0, 2, 1, 0, 3, 2],
}

## The script of a game, by gameplay step only. `ground` is the static body of step 1.
play : Sim(b), Phys.Shape -> Sim(b)
play = |s, ground| {
	step = s.now()
	if step == 1 {
		(s1, _) = s.add({ ..slab, shape: ground, at: if (ground == Mesh(3)) Phys.identity else slab.at })
		(s2, _) = s1.add(ball)
		(s3, _) = s2.add({ ..ball, at: { ..Phys.identity, x: 0.3, y: 3.5 } })
		s3
	} else if step == 6 {
		s.drive(Phys.Body.make(1, 0), Kick({ ix: 1.0, iy: 4.0, iz: 0.5 }))
	} else if step == 9 {
		(s1, _) = s.ask({ what: Ray({ dx: 0.0, dy: -1.0, dz: 0.0, len: 20.0 }), from: { ..Phys.identity, y: 10.0 }, mask: 1, at: Now })
		(s2, _) = s1.ask({ what: Overlap({ r: 3.0 }), from: Phys.identity, mask: 1, at: Past(5) })
		s2
	} else if step == 14 {
		s.remove(Phys.Body.make(2, 0))
	} else if step == 20 {
		(s1, _) = s.add({ ..ball, shape: Box({ hx: 0.4, hy: 0.4, hz: 0.4 }), at: { ..Phys.identity, x: -1.0, y: 1.0 } })
		s1
	} else {
		s
	}
}

floats : List(U64), List(F32) -> List(U64)
floats = |l, xs| xs.fold(l, |a, x| a.append(x.to_bits().to_u64()))

body_word : Phys.Body -> U64
body_word = |b| b.slot().to_u64() * 0x1_0000_0000 + b.gen().to_u64()

event_words : List(U64), Phys.Event -> List(U64)
event_words = |l, e|
	match e {
		Begin(p) => l.append(1).append(body_word(p.a)).append(body_word(p.b))
		End(p) => l.append(2).append(body_word(p.a)).append(body_word(p.b))
		Hit(p) => floats(l.append(3).append(body_word(p.a)).append(body_word(p.b)), [p.impulse])
	}

answer_words : List(U64), [Pending, Ready(Phys.Answer), Gone] -> List(U64)
answer_words = |l, a|
	match a {
		Pending => l.append(10)
		Gone => l.append(11)
		Ready(Miss) => l.append(12)
		Ready(Hit(h)) => floats(l.append(13).append(body_word(h.body)), [h.x, h.y, h.z, h.nx, h.ny, h.nz])
	}

## Everything that gameplay can read after a gate, as words.
view_words : Sim(b) -> List(U64)
view_words = |s| {
	head = [s.now(), s.view_step(), s.hash(s.view_step()) ?? 0]
	posed = s.fold_bodies(
		head,
		|l, body, p| {
			v = s.velocity(body) ?? { vx: 0.0, vy: 0.0, vz: 0.0, wx: 0.0, wy: 0.0, wz: 0.0 }
			floats(l.append(body_word(body)), [p.x, p.y, p.z, p.qx, p.qy, p.qz, p.qw, v.vx, v.vy, v.vz, v.wx, v.wy, v.wz])
		},
	)
	s.fold_events(posed, event_words) |> answer_words(s.answer(0)) |> answer_words(s.answer(1))
}

steps : U64
steps = 40

## The reference: the same script with `Inline`.
reference : Phys.Config, Phys.Shape -> List(List(U64))
reference = |c, ground| {
	var $s = Sim.start(c, Inline.new([floor])) ?? crash "refused"
	var $log = List.with_capacity(steps)
	while $s.now() <= steps {
		(s1, _) = $s.turn(Vsync).take({}).gate()
		$log = $log.append(view_words(s1))
		(s2, _) = play(s1, ground).seal({})
		$s = s2.take({})
	}
	$log
}

## One world in a fake host: a service, its mail in flight and the game's handle.
Run : {
	sim : Sim(Port),
	state : Service,
	flight : List(Fake.Sent),
	log : List(List(U64)),
	turn : U64,
	posts : U64,
}

opened : Phys.Config, U32 -> Run
opened = |c, id| {
	sim: Sim.start(c, Port.new(id)) ?? crash "refused",
	state: Service.start(Service.start_bytes([floor])) ?? crash "no start",
	flight: [],
	log: [],
	turn: 0,
	posts: 0,
}

## One turn of the frame loop: the answers due now, at most one gameplay step, then the host
## runs the service on what the frame posted. `others`: mail of other ports.
turn : Run, Phys.Shape, U64, List(Fake.Sent) -> Run
turn = |r, ground, delay, others| {
	t = r.turn + 1
	due = r.flight.keep_if(|m| m.due <= t)
	later = r.flight.keep_if(|m| m.due > t)
	sim = r.sim.turn(Vsync).take(Fake.Mail.new(others.concat(due)))
	if !sim.can_run() {
		(held, _) = sim.gate()
		{ sim: held, state: r.state, flight: later, log: r.log, turn: t, posts: r.posts }
	} else {
		(s1, _) = sim.gate()
		log = r.log.append(view_words(s1))
		(s2, pen) = play(s1, ground).seal(Fake.Pen.new({}))
		var $state = r.state
		var $flight = later
		var $posts = r.posts
		for p in pen.posts() {
			(state, bytes) = $state.step(p.bytes)
			$state = state
			$flight = $flight.append({ due: t + delay, tag: p.port, stamp: p.stamp, status: 200, bytes })
			$posts = $posts + 1
		}
		{ sim: s2, state: $state, flight: $flight, log, turn: t, posts: $posts }
	}
}

## Turns until `steps` gameplay steps ran, at most 400.
ported : Phys.Config, Phys.Shape, U64 -> Run
ported = |c, ground, delay| {
	var $r = opened(c, 5)
	while $r.log.len() < steps and $r.turn < 400 {
		$r = turn($r, ground, delay, [])
	}
	$r
}

box : Phys.Shape
box = slab.shape

# The reference reads something: bodies move, events come and both asks hit.
expect {
	log = reference(conf, box)
	log.len() == steps and log.get(10) != log.get(30) and log.any(|w| w.contains(13)) and log.any(|w| w.len() > 45)
}

# The script's handles are live ones: the drive and the remove reach their bodies.
expect {
	r = ported(conf, box, 1)
	r.sim.pose(Phys.Body.make(1, 0)).is_ok() and r.sim.pose(Phys.Body.make(2, 0)) == Err(Gone)
}

# Port and Inline give the same bits, with no holds when the answer comes in the next turn.
expect {
	r = ported(conf, box, 1)
	r.log == reference(conf, box) and r.turn == steps and r.sim.hold_count() == 0 and r.posts == steps
}

# A later answer holds the step, never changes it.
expect {
	r = ported(conf, box, 3)
	r.log == reference(conf, box) and r.sim.hold_count() == 2 * (steps - 1)
}

# Fixed(2) holds nothing when the answer takes two turns.
expect {
	c = { ..conf, latency: Fixed(2) }
	r = ported(c, box, 2)
	r.log == reference(c, box) and r.sim.hold_count() == 0
}

# A mesh reaches the service in its start bytes.
expect ported(conf, Mesh(3), 1).log == reference(conf, Mesh(3))

# The mail of another port is not read, also when it comes first with the same stamp.
expect {
	var $r = opened(conf, 5)
	while $r.log.len() < steps and $r.turn < 400 {
		$r = turn($r, box, 1, [{ due: 0, tag: 6, stamp: $r.turn, status: 11, bytes: [] }])
	}
	$r.log == reference(conf, box)
}

# The frame gets the batch, the port and the step.
expect {
	s = opened(conf, 9).sim
	(s1, _) = s.turn(Vsync).take(Fake.Mail.new([])).gate()
	(_, pen) = s1.seal(Fake.Pen.new({}))
	pen.posts().map(|p| (p.port, p.stamp, Wire.batch_head(p.bytes))) == [(9, 1, Ok({ step: 1, epoch: 0 }))] and Port.new(9).port_id() == 9
}

# A lost answer: the step is `Lost`, not a hold forever. Its bytes, here a good result, are
# not read.
expect {
	r = turn(opened(conf, 5), box, 100, [])
	s = r.sim.turn(Vsync).take(Fake.Mail.new(r.flight.map(|m| { ..m, status: 11 })))
	s.gate().1 == Lost({ step: 1, view: 0 })
}

# Snapshot and correction through the mail: the same hashes as `Inline`.
expect {
	r = ported(conf, box, 1)
	(s1, ticket) = r.sim.turn(Vsync).take(Fake.Mail.new(r.flight)).gate().0.snapshot()
	(s2, pen) = s1.seal(Fake.Pen.new({}))
	(state, sent) = serve(r.state, pen)
	(s3, got) = s2.turn(Vsync).take(Fake.Mail.new(sent)).take_snapshot()
	match got {
		Snapshot(snap) => {
			(s4, pen2) = s3.gate().0.correct(steps - 2, snap.bytes).seal(Fake.Pen.new({}))
			(_, sent2) = serve(state, pen2)
			s5 = s4.turn(Vsync).take(Fake.Mail.new(sent2)).gate().0
			ticket == 1 and snap.step == steps + 1 and Snapshot.decode(snap.bytes).is_ok() and s5.view_step() == steps + 2 and s5.hash(steps + 2).is_ok()
		}
		NoSnapshot => False
	}
}

serve : Service, Fake.Pen -> (Service, List(Fake.Sent))
serve = |state, pen| {
	var $state = state
	var $sent = []
	for p in pen.posts() {
		(state2, bytes) = $state.step(p.bytes)
		$state = state2
		$sent = $sent.append({ due: 0, tag: p.port, stamp: p.stamp, status: 200, bytes })
	}
	($state, $sent)
}
