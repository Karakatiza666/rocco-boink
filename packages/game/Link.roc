## The steps of one physics world in the frame order, for the functions of a `Loop.Physics`.
## A game with several worlds calls them for each one. `m` is the frame's mail (`input.mail`)
## and `p` the frame's command encoder (the `Draw`); an `Inline` world ignores both.
##
## A gameplay world uses `turn`, `ready`, `gate` and `seal`. A cosmetic world uses `turn` and
## `fx`: it never holds the game.
import cpu.Inline
import phys.Phys
import phys.Sim
import phys.Wire
import rb.Store
import Replay

Link :: [].{

	## Start a turn and take the results that arrived.
	turn : Sim(b), [Vsync, Arrival(U32)], m -> Sim(b)
		where [
			b.take : b, m, Sim.Seen, (Sim.Seen, Wire.Arrival, src -> Sim.Seen) -> (b, Sim.Seen),
			src.u32_at : src, U64 -> U32,
		]
	turn = |sim, kind, mail| sim.turn(kind).take(mail)

	## True when the step can run. A world that cannot is gated, which holds it: call `ready`
	## on every gameplay world, also after one said False.
	ready : Sim(b) -> (Sim(b), Bool)
	ready = |sim|
		if sim.can_run() {
			(sim, True)
		} else {
			(held, _) = sim.gate()
			(held, False)
		}

	## Gate a world whose `ready` was True, and append the events of its new view. The flag is
	## True when a result is lost: the step runs on the older view.
	gate : Sim(b), List(Phys.Event) -> (Sim(b), List(Phys.Event), Bool)
	gate = |sim, events| {
		(gated, got) = sim.gate()
		(gated, gathered(gated, events), lost(got))
	}

	## `gate` with a replay note of the view that the step reads (`WhenReady` worlds).
	gate_noted : Sim(b), Replay, List(Phys.Event) -> (Sim(b), Replay, List(Phys.Event), Bool)
	gate_noted = |sim, note, events| {
		(gated, got) = sim.gate()
		dropped = lost(got)
		(gated, note.push(gated.view_step(), dropped), gathered(gated, events), dropped)
	}

	## `ready` of a replay: the step needs the view that the note names.
	ready_replay : Sim(b), Replay -> (Sim(b), Bool)
	ready_replay = |sim, note|
		match note.view_at(sim.now()) {
			Free => Link.ready(sim)
			At(v) =>
				if sim.can_run_view(v) {
					(sim, True)
				} else {
					(held, _) = sim.gate_view(v)
					(held, False)
				}
		}

	## `gate` of a replay: the step reads the view that the note names.
	gate_replay : Sim(b), Replay, List(Phys.Event) -> (Sim(b), List(Phys.Event), Bool)
	gate_replay = |sim, note, events| {
		(gated, got) =
			match note.view_at(sim.now()) {
				Free => sim.gate()
				At(v) => sim.gate_view(v)
			}
		(gated, gathered(gated, events), lost(got))
	}

	## End the step of a world: hand over its batch, then take again, so an `Inline` world has
	## its result at once. A `Port` world finds the same mail again, which writes nothing.
	seal : Sim(b), p, m -> (Sim(b), p)
		where [
			b.send : b, p, U64, List(U8) -> (b, p),
			b.take : b, m, Sim.Seen, (Sim.Seen, Wire.Arrival, src -> Sim.Seen) -> (b, Sim.Seen),
			src.u32_at : src, U64 -> U32,
		]
	seal = |sim, pen, mail| {
		(sealed, out) = sim.seal(pen)
		(sealed.take(mail), out)
	}

	## The whole step of a cosmetic world: gate it, append its events (for `react_fx`) and seal.
	## When its result is not there it does nothing: the step of the game runs all the same, and
	## the drives of the next step join the same batch.
	fx : Sim(b), p, m, List(Phys.Event) -> (Sim(b), p, List(Phys.Event))
		where [
			b.send : b, p, U64, List(U8) -> (b, p),
			b.take : b, m, Sim.Seen, (Sim.Seen, Wire.Arrival, src -> Sim.Seen) -> (b, Sim.Seen),
			src.u32_at : src, U64 -> U32,
		]
	fx = |sim, pen, mail, events| {
		(gated, got) = sim.gate()
		if got == Hold {
			(gated, pen, events)
		} else {
			found = gathered(gated, events)
			(sealed, out) = Link.seal(gated, pen, mail)
			(sealed, out, found)
		}
	}

	## Set each entity to the pose of its body in the view. An entity whose body is not in the
	## view (added or removed) stays as it is.
	follow : Store(e), Sim(b) -> Store(e) where [e.body : e -> Phys.Body, e.follow : e, Phys.Pose -> e]
	follow = |store, sim| store.each(sim, follow_one)
}

follow_one : e, Sim(b) -> e where [e.body : e -> Phys.Body, e.follow : e, Phys.Pose -> e]
follow_one = |item, sim|
	match sim.pose(item.body()) {
		Ok(pose) => item.follow(pose)
		Err(_) => item
	}

gathered : Sim(b), List(Phys.Event) -> List(Phys.Event)
gathered = |sim, events| sim.fold_events(events, |l, e| l.append(e))

lost : Sim.Gate -> Bool
lost = |got|
	match got {
		Lost(_) => True
		_ => False
	}

# Tests.

ball : F32 -> Phys.Spec
ball = |x| { kind: Dynamic, shape: Sphere({ r: 0.5 }), material: 0, layer: 1, mask: 1, report: True, bullet: False, at: { ..Phys.identity, x, y: 0.5 } }

world : Phys.Config -> Sim(Inline)
world = |c| Sim.start(c, Inline.new([])) ?? crash "refused"

two : Sim(Inline)
two = {
	(s1, _) = world(Phys.config(8)).add(ball(0))
	(s2, _) = s1.add(ball(0.6))
	s2
}

# gate: ready first, then the events of the view; a world with no result holds.
expect {
	(s1, ok) = Link.ready(Link.turn(two, Vsync, {}))
	(s2, first, none) = Link.gate(s1, [])
	(s3, _) = Link.seal(s2, {}, {})
	(s4, second, _) = Link.gate(Link.turn(s3, Vsync, {}), [])
	ok and first == [] and !none and s4.view_step() == 1 and second.len() == 2
}

# A sealed world with no `take` cannot run: `ready` says so and holds it.
expect {
	(s1, _) = two.seal({})
	(s2, _) = s1.gate()
	(s3, _) = s2.seal({})
	(s4, ok) = Link.ready(s3.turn(Vsync))
	!ok and s4.held()
}

# `turn` takes the results that wait, so a world that was not taken can run.
expect {
	(s1, _) = two.seal({})
	!s1.turn(Vsync).can_run() and Link.turn(s1, Vsync, {}).can_run()
}

# A result that does not come is told as lost after `stall_frames`.
expect {
	(s1, _) = world({ ..Phys.config(8), stall_frames: 1 }).seal({})
	(s2, _) = s1.turn(Vsync).gate()
	(s3, _) = s2.turn(Vsync).gate()
	(s4, _, dropped) = Link.gate(s3.turn(Vsync), [])
	(_, _, fine) = Link.gate(two, [])
	dropped and !fine and s4.view_step() == 0
}

# A cosmetic world seals a step and gives its events; a held one does nothing.
expect {
	(s1, _, none) = Link.fx(two, {}, {}, [])
	(s2, _, some) = Link.fx(s1, {}, {}, [])
	(s3, _) = s2.seal({})
	(s4, _) = s3.gate()
	(s5, _) = s4.seal({})
	(s6, _, held) = Link.fx(s5.turn(Vsync), {}, {}, [])
	none == [] and some.len() == 2 and s2.now() == 3 and held == [] and s6.now() == s5.now()
}

# A note of the views, and a replay that reads the same ones.
expect {
	c = { ..Phys.config(8), latency: WhenReady({ max: 2 }) }
	(w1, note, _, _) = Link.gate_noted(world(c), Replay.new(8), [])
	(w2, _) = w1.seal({})
	(w3, note2, _, _) = Link.gate_noted(w2, note, [])
	(r1, ok) = Link.ready_replay(world(c), note2)
	(r2, _, _) = Link.gate_replay(r1, note2, [])
	(r3, _) = r2.seal({})
	(r4, stuck) = Link.ready_replay(r3, note2)
	(r5, _, _) = Link.gate_replay(Link.turn(r4, Vsync, {}), note2, [])
	(w4, _) = Link.seal(w3, {}, {})
	(w5, note3, _, _) = Link.gate_noted(w4, note2, [])
	note2.len() == 2 and w3.view_step() == 0 and ok and stuck and r5.view_step() == 0
		and w5.view_step() == 2 and note3.view_at(3) == At(2)
}

# The note asks for view 1 at step 2: without it the step waits, though the world alone
# could run.
expect {
	c = { ..Phys.config(8), latency: WhenReady({ max: 2 }) }
	note = Replay.new(8).push(0, False).push(1, False)
	(s1, _) = world(c).seal({})
	(_, alone) = Link.ready(s1.turn(Vsync))
	(_, replayed) = Link.ready_replay(s1.turn(Vsync), note)
	alone and !replayed
}

Dot := { at : Phys.Body, y : F32 }.{
	pose : Dot -> Store.Pose
	pose = |d| { x: 0, y: d.y, angle: 0 }

	body : Dot -> Phys.Body
	body = |d| d.at

	follow : Dot, Phys.Pose -> Dot
	follow = |d, p| { ..d, y: p.y }
}

expect {
	(s1, a) = world(Phys.config(8)).add(ball(0))
	body = a ?? Phys.Body.make(9, 9)
	first : Dot
	first = { at: body, y: 0 }
	gone : Dot
	gone = { at: Phys.Body.make(5, 0), y: 7 }
	(store, _) = Store.with_capacity(2).spawn(first)
	(with_gone, _) = store.spawn(gone)
	ys = Link.follow(with_gone, s1).fold_poses(1, [], |l, _d, p| l.append(p.y))
	ys == [0.5, 7]
}
