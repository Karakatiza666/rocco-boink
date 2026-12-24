## The backend that runs the CPU world on the main thread, in `send`. For tests, for hosts
## with no Worker service, and for rollback lockstep. The results of `send` arrive at the next
## `take`; call `take` again after `seal`, so a `Fixed(1)` world never holds.
import phys.Phys
import phys.Sim
import phys.Snapshot
import phys.Wire
import CpuWorld
import Mesh

Inline :: { world : CpuWorld, out : Wire.Writer, arrivals : List(Wire.Arrival) }.{

	## A backend with these meshes for `Mesh(id)` shapes.
	new : List(Mesh.Source) -> Inline
	new = |meshes| { world: CpuWorld.new(meshes), out: Wire.Writer.new(65536), arrivals: List.with_capacity(8) }

	caps : Inline -> Phys.Caps
	caps = |_| CpuWorld.caps

	## Run the batch of `step` at once. The pen is not used.
	send : Inline, p, U64, List(U8) -> (Inline, p)
	send = |b, pen, step, batch| {
		{ world, out, arrivals } = b
		start = out.bytes().len()
		(world2, out2) = world.run(batch, out)
		len = out2.bytes().len() - start
		({ world: world2, out: out2, arrivals: arrivals.append({ stamp: step, status: 200, at: start, len: len.to_u32_wrap() }) }, pen)
	}

	## The results of every `send` since the last `take`, in step order. The frame input `m`
	## is not used.
	take : Inline, m, a, (a, Wire.Arrival, Wire.Bytes -> a) -> (Inline, a)
	take = |b, _mail, acc, f| {
		{ world, out, arrivals } = b
		if arrivals.is_empty() {
			return ({ world, out, arrivals }, acc)
		}
		src = Wire.Bytes.new(out.bytes())
		acc2 = arrivals.fold(acc, |a, arrival| f(a, arrival, src))
		({ world, out: out.clear(), arrivals: arrivals.clear() }, acc2)
	}

	## The world, for a snapshot or a check.
	cpu : Inline -> CpuWorld
	cpu = |b| b.world
}

# Tests.

conf : Phys.Config
conf = { ..Phys.config(8), hash_every: 1, history: 8, keep: 4 }

ball : Phys.Spec
ball = { kind: Dynamic, shape: Sphere({ r: 0.5 }), material: 0, layer: 1, mask: 1, report: True, bullet: False, at: { ..Phys.identity, y: 2.0 } }

slab : Phys.Spec
slab = { ..ball, kind: Static, shape: Box({ hx: 10.0, hy: 1.0, hz: 10.0 }), report: False, at: { ..Phys.identity, y: -1.0 } }

started : Phys.Config -> Sim(Inline)
started = |c| Sim.start(c, Inline.new([])) ?? crash "refused"

## One frame turn as rb-game runs it: turn, take, gate, seal, and take again.
frame : Sim(Inline) -> (Sim(Inline), Sim.Gate)
frame = |s| {
	(s1, g) = s.turn(Vsync).take({}).gate()
	(s2, _) = s1.seal({})
	(s2.take({}), g)
}

frames : Sim(Inline), U64 -> (Sim(Inline), List(Sim.Gate))
frames = |s, n| {
	var $s = s
	var $log = []
	var $i = 0.U64
	while $i < n {
		(s1, g) = frame($s)
		$s = s1
		$log = $log.append(g)
		$i = $i + 1
	}
	($s, $log)
}

# Admission: the caps of the CPU world.
expect Sim.start({ ..conf, capacity: 4097 }, Inline.new([])).is_err() and Sim.start({ ..conf, history: 65 }, Inline.new([])).is_err()
expect Sim.start({ ..conf, sync: Lockstep }, Inline.new([])).is_ok() and Sim.start({ ..conf, latency: Fixed(2) }, Inline.new([])).is_ok()
expect {
	(s, got) = started(conf).add({ ..ball, shape: Hull(1) })
	got == Err(Unsupported("shape")) and s.now() == 1
}

# Fixed(1) inline never holds: step m reads the result of m - 1, the pose of the world.
expect {
	(s1, a) = started(conf).add(ball)
	(s2, _) = s1.add(slab)
	body = a ?? Phys.Body.make(9, 9)
	(s3, log) = frames(s2, 30)
	view = s3.turn(Vsync).take({}).gate()
	pose = view.0.pose(body) ?? Phys.identity
	log == List.repeat(0, 30).map_with_index(|_, i| Ready(i)) and view.1 == Ready(30) and s3.hold_count() == 0 and s3.now() == 31
		and pose.y < 2.0 and pose.y > 0.4
}

# An ask is answered in the view of the next step; the hash is that of the result.
expect {
	(s1, _) = started(conf).add(slab)
	(s2, _) = frames(s1, 2)
	(s3, id) = s2.turn(Vsync).take({}).gate().0.ask({ what: Ray({ dx: 0.0, dy: -1.0, dz: 0.0, len: 10.0 }), from: { ..Phys.identity, y: 5.0 }, mask: 1, at: Now })
	(s4, _) = s3.seal({})
	(s5, _) = s4.take({}).turn(Vsync).gate()
	match (id, s5.answer(id ?? 99)) {
		(Ok(_), Ready(Hit(h))) => h.y == 0.0 and h.ny == 1.0 and s5.hash(3).is_ok()
		_ => False
	}
}

hashes : Sim(Inline) -> List(U64)
hashes = |s| [5, 6, 7].map(|n| s.hash(n) ?? 0)

height : Sim(Inline), Phys.Body -> F32
height = |s, body| (s.pose(body) ?? Phys.identity).y

## A turn whose step corrects from step 4, then the next turn.
again : Sim(Inline), List(U8) -> Sim(Inline)
again = |s, bytes| {
	(x, _) = s.turn(Vsync).take({}).gate()
	(y, _) = x.correct(4, bytes).seal({})
	(z, _) = y.take({}).turn(Vsync).take({}).gate()
	z
}

# A snapshot comes back. A correction from it runs the steps again: from the same snapshot
# with the same hashes, from a changed one with new results that replace the old ones.
expect {
	(s1, a) = started(conf).add(ball)
	(s2, _) = s1.add(slab)
	body = a ?? Phys.Body.make(9, 9)
	(s3, _) = frames(s2, 3)
	(s4, ticket) = s3.turn(Vsync).take({}).gate().0.snapshot()
	(s5, _) = s4.seal({})
	(s6, got) = s5.take({}).take_snapshot()
	(s7, _) = frames(s6, 3)
	old = hashes(s7)
	match got {
		Snapshot(snap) => {
			same = again(s7, snap.bytes)
			world = Snapshot.decode(snap.bytes) ?? { step: 0, bodies: [], private: NoPrivate }
			lifted = Snapshot.encode({ ..world, bodies: world.bodies.map(|b| if (b.slot == 0) { ..b, pose: { ..b.pose, y: b.pose.y + 1.0 } } else b) })
			moved = again(s7, lifted)
			y = |s| height(s, body)
			ticket == 1 and snap.step == 4 and hashes(same) == old and old.all(|h| h != 0) and hashes(moved) != old and y(moved) > y(same) + 0.5
		}
		NoSnapshot => False
	}
}

# Two sends before one take: each result is found at its own offset.
expect {
	(s1, _) = started({ ..conf, latency: Fixed(2) }).add(slab)
	(s2, _) = s1.turn(Vsync).take({}).gate().0.seal({})
	(s3, _) = s2.turn(Vsync).gate().0.seal({})
	(s4, g) = s3.turn(Vsync).take({}).gate()
	(s5, g2) = s4.seal({}).0.turn(Vsync).take({}).gate()
	g == Ready(1) and g2 == Ready(2) and s5.hash(2).is_ok()
}
