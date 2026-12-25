## The body slots of a world on the main thread. The same calls in the same order give the
## same handles on every peer. A removed slot is used again in the order of removal, after
## the kept views that show its old body are gone.
import Phys

Bodies :: {
	slots : List(Bodies.Entry),
	ring : List(U32),
	head : U64,
	count : U64,
	used : U64,
	delay : U64,
}.{

	## `born`: the step of the `add`. `died`: the step of the `remove`, 0 while it lives.
	Entry : { gen : U32, born : U64, died : U64, shape : Phys.Shape, layer : U32, at : Phys.Pose }

	new : U32, U32 -> Bodies
	new = |capacity, keep| {
		cap = capacity.to_u64()
		none = { gen: 0, born: 0, died: 0, shape: Sphere({ r: 0.0 }), layer: 0, at: Phys.identity }
		{ slots: List.repeat(none, cap), ring: List.repeat(0, cap), head: 0, count: 0, used: 0, delay: if (keep == 0) 0 else keep.to_u64() + 2 }
	}

	## The entry of a slot that was used.
	entry : Bodies, U32 -> Try(Bodies.Entry, [Gone])
	entry = |b, slot|
		if slot.to_u64() < b.used {
			match b.slots.get(slot.to_u64()) {
				Ok(e) => Ok(e)
				Err(_) => Err(Gone)
			}
		} else {
			Err(Gone)
		}

	## True for the handle of a body that was not removed.
	live : Bodies, Phys.Body -> Bool
	live = |b, body|
		match b.entry(body.slot()) {
			Ok(e) => e.gen == body.gen() and e.died == 0
			Err(_) => False
		}

	add : Bodies, Phys.Spec, U64 -> (Bodies, Try(Phys.Body, [Full]))
	add = |bodies, spec, step| {
		{ slots, ring, head, count, used, delay } = bodies
		cap = slots.len()
		oldest = (ring.get(head) ?? 0).to_u64()
		reuse =
			count > 0 and match slots.get(oldest) {
				Ok(e) => e.died + delay <= step
				Err(_) => False
			}
		if !reuse and used >= cap {
			({ slots, ring, head, count, used, delay }, Err(Full))
		} else {
			slot = if (reuse) oldest else used
			gen =
				match slots.get(slot) {
					Ok(e) => if (reuse) e.gen.plus_wrap(1) else e.gen
					Err(_) => 0
				}
			slots2 = slots.set(slot, { gen, born: step, died: 0, shape: spec.shape, layer: spec.layer, at: spec.at }) ?? []
			head2 = if (reuse) (head + 1) % cap else head
			count2 = if (reuse) count - 1 else count
			used2 = if (reuse) used else used + 1
			({ slots: slots2, ring, head: head2, count: count2, used: used2, delay }, Ok(Phys.Body.make(slot.to_u32_wrap(), gen)))
		}
	}

	## Remove a live body; a stale handle does nothing and gives False.
	remove : Bodies, Phys.Body, U64 -> (Bodies, Bool)
	remove = |bodies, body, step|
		if !bodies.live(body) {
			(bodies, False)
		} else {
			{ slots, ring, head, count, used, delay } = bodies
			slot = body.slot().to_u64()
			match slots.get(slot) {
				Ok(e) => {
					slots2 = slots.set(slot, { ..e, died: step }) ?? []
					ring2 = ring.set((head + count) % slots2.len(), body.slot()) ?? []
					({ slots: slots2, ring: ring2, head, count: count + 1, used, delay }, True)
				}
				Err(_) => ({ slots, ring, head, count, used, delay }, False)
			}
		}
}

ball : Phys.Spec
ball = { kind: Dynamic, shape: Sphere({ r: 1.0 }), material: 0, layer: 1, mask: 1, report: False, bullet: False, at: Phys.identity }

put : Bodies, U64 -> (Bodies, Try(Phys.Body, [Full]))
put = |b, step| b.add(ball, step)

drop : Bodies, Phys.Body, U64 -> Bodies
drop = |b, body, step| {
	(b2, _) = b.remove(body, step)
	b2
}

h : U32, U32 -> Try(Phys.Body, [Full])
h = |slot, gen| Ok(Phys.Body.make(slot, gen))

# Slots count up to the capacity, then Full.
expect {
	(a, x) = put(Bodies.new(2, 0), 1)
	(b, y) = put(a, 1)
	(_, z) = put(b, 1)
	x == h(0, 0) and y == h(1, 0) and z == Err(Full)
}

# With no kept views a removed slot is used at once, with a new generation, oldest first.
expect {
	(a, _) = put(Bodies.new(3, 0), 1)
	(b, _) = put(a, 1)
	(c, _) = put(b, 1)
	d = drop(drop(c, Phys.Body.make(2, 0), 2), Phys.Body.make(0, 0), 2)
	(e, x) = put(d, 2)
	(f, y) = put(e, 2)
	(_, z) = put(f, 2)
	x == h(2, 1) and y == h(0, 1) and z == Err(Full)
}

# With 4 kept views the slot of a body removed at step 10 is free at step 16.
expect {
	(a, _) = put(Bodies.new(2, 4), 1)
	b = drop(a, Phys.Body.make(0, 0), 10)
	(c, x) = put(b, 15)
	(_, y) = put(c, 15)
	(_, z) = put(b, 16)
	x == h(1, 0) and y == Err(Full) and z == h(0, 1)
}

# A stale or unknown handle removes nothing.
expect {
	(a, _) = put(Bodies.new(2, 0), 1)
	b = drop(a, Phys.Body.make(0, 0), 2)
	(c, again) = b.remove(Phys.Body.make(0, 0), 3)
	(d, x) = put(c, 3)
	(_, old) = d.remove(Phys.Body.make(0, 0), 4)
	(_, unknown) = d.remove(Phys.Body.make(1, 0), 4)
	!again and !old and !unknown and x == h(0, 1) and d.live(Phys.Body.make(0, 1)) and !d.live(Phys.Body.make(0, 0))
}

# The free ring goes round.
expect {
	var $b = Bodies.new(2, 0)
	var $last = Err(Full)
	var $i = 0.U32
	while $i < 7 {
		(b1, x) = put($b, 1)
		$last = x
		$b = match x {
			Ok(body) => drop(b1, body, 1)
			Err(_) => b1
		}
		$i = $i + 1
	}
	$last == h(0, 6)
}
