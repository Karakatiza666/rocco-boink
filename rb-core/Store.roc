## A store of entities of one type `e`: a dense list of items, the pose of each item at the start
## of the fixed step (for drawing between two steps), and the tables of stable ids.
##
## User code never gets a list of a store: the engine runs per-entity functions over it in place
## (`each`), removes the items whose `alive` is False (`sweep`) and appends new ones (`spawn`).
## Every list keeps its capacity, and a removed slot is used again, so a store in steady state
## allocates nothing. A store is made at run time (`with_capacity` in a load task or `init!`),
## never as a top-level constant: a constant is static, and its first write copies it.
##
## An entity type is a nominal type with the methods `pose : e -> Store.Pose` and
## `alive : e -> Bool`.
Store(e) :: {
	items : List(e),
	prev : List(Store.Pose),
	slot_of : List(U32),
	dense_of : List(U32),
	gens : List(U32),
	free : List(U32),
}.{

	## The place and the turn of an entity in the plane, for drawing.
	Pose : { x : F32, y : F32, angle : F32 }

	## A stable handle of an entity. It stays valid while other entities move in the dense list.
	## After the sweep removes the entity, `get` answers `Gone`.
	Id :: { slot : U32, gen : U32 }.{

		## The slot and the generation, for logs and tests.
		parts : Store.Id -> { slot : U32, gen : U32 }
		parts = |id| { slot: id.slot, gen: id.gen }
	}

	## An empty store with room for `n` entities.
	with_capacity : U64 -> Store(e)
	with_capacity = |n| {
		items: List.with_capacity(n),
		prev: List.with_capacity(n),
		slot_of: List.with_capacity(n),
		dense_of: List.with_capacity(n),
		gens: List.with_capacity(n),
		free: List.with_capacity(n),
	}

	## The number of entities, alive or not yet swept.
	len : Store(e) -> U64
	len = |s| s.items.len()

	## Apply `f` with `c` to each entity, in dense order, in place.
	each : Store(e), c, (e, c -> e) -> Store(e)
	each = |s, c, f| {
		{ items, prev, slot_of, dense_of, gens, free } = s
		g = |x| f(x, c)
		n = items.len()
		var $items = items
		var $i = 0.U64
		while $i < n {
			$items = $items.update($i, g) ?? []
			$i = $i + 1
		}
		{ items: $items, prev, slot_of, dense_of, gens, free }
	}

	## Engine: keep the pose of each entity as the pose at the start of the step.
	snapshot : Store(e) -> Store(e) where [e.pose : e -> Store.Pose]
	snapshot = |s| {
		{ items, prev, slot_of, dense_of, gens, free } = s
		n = items.len()
		var $prev = prev
		var $i = 0.U64
		while $i < n {
			pose = match items.get($i) {
				Ok(item) => item.pose()
				Err(_) => origin
			}
			$prev = $prev.set($i, pose) ?? []
			$i = $i + 1
		}
		{ items, prev: $prev, slot_of, dense_of, gens, free }
	}

	## Engine: remove each entity whose `alive` is False. The last entity takes its place in the
	## dense list, and its slot gets a new generation, so an old id answers `Gone`.
	sweep : Store(e) -> Store(e) where [e.alive : e -> Bool]
	sweep = |s| {
		var $s = s
		var $i = s.items.len()
		while $i > 0 {
			$i = $i - 1
			dead = match $s.items.get($i) {
				Ok(item) => !item.alive()
				Err(_) => False
			}
			if dead {
				$s = remove($s, $i)
			}
		}
		$s
	}

	## Engine: append an entity. A slot that the sweep freed is used again.
	spawn : Store(e), e -> (Store(e), Store.Id) where [e.pose : e -> Store.Pose]
	spawn = |s, item| {
		{ items, prev, slot_of, dense_of, gens, free } = s
		dense = items.len().to_u32_wrap()
		pose = item.pose()
		match free.last() {
			Ok(slot) => {
				gen = gens.get(slot.to_u64()) ?? 0
				(
					{
						items: items.append(item),
						prev: prev.append(pose),
						slot_of: slot_of.append(slot),
						dense_of: dense_of.set(slot.to_u64(), dense) ?? [],
						gens,
						free: pop(free),
					},
					{ slot, gen },
				)
			}
			Err(_) => {
				slot = dense_of.len().to_u32_wrap()
				(
					{
						items: items.append(item),
						prev: prev.append(pose),
						slot_of: slot_of.append(slot),
						dense_of: dense_of.append(dense),
						gens: gens.append(0),
						free,
					},
					{ slot, gen: 0 },
				)
			}
		}
	}

	## The entity of `id`, or `Gone` when the sweep removed it.
	get : Store(e), Store.Id -> Try(e, [Gone])
	get = |s, id| {
		slot = id.slot.to_u64()
		if (s.gens.get(slot) ?? 0) == id.gen and slot < s.gens.len() {
			match s.items.get((s.dense_of.get(slot) ?? 0).to_u64()) {
				Ok(item) => Ok(item)
				Err(_) => Err(Gone)
			}
		} else {
			Err(Gone)
		}
	}

	## Engine: fold over the entities in dense order, with each pose between the pose at the
	## start of the step and the pose now: `alpha` 0 is the start, 1 is now.
	fold_poses : Store(e), F32, a, (a, e, Store.Pose -> a) -> a where [e.pose : e -> Store.Pose]
	fold_poses = |s, alpha, init, f| {
		n = s.items.len()
		var $acc = init
		var $i = 0.U64
		while $i < n {
			match s.items.get($i) {
				Ok(item) => {
					now = item.pose()
					before = s.prev.get($i) ?? now
					$acc = f($acc, item, { x: mix(before.x, now.x, alpha), y: mix(before.y, now.y, alpha), angle: mix(before.angle, now.angle, alpha) })
				}
				Err(_) => {}
			}
			$i = $i + 1
		}
		$acc
	}

	## Escape hatch: `f` gets the dense list itself, for a pass that has no method (a sort for
	## the draw order). If `f` changes the length, every id of the store answers `Gone` after it,
	## and the start poses are the poses now. Inside `f`, a copy of the list costs a copy.
	dangerous_with_items : Store(e), (List(e) -> List(e)) -> Store(e) where [e.pose : e -> Store.Pose]
	dangerous_with_items = |s, f| {
		{ items, prev, slot_of, dense_of, gens, free } = s
		n = items.len()
		after = f(items)
		if after.len() == n {
			{ items: after, prev, slot_of, dense_of, gens, free }
		} else {
			rebuild(after, gens)
		}
	}
}

origin : Store.Pose
origin = { x: 0, y: 0, angle: 0 }

mix : F32, F32, F32 -> F32
mix = |a, b, t| a + (b - a) * t

# Drop the last item. The last item of all goes by `clear`, which keeps the capacity: `drop_last`
# of a list of one frees its memory, and the next append allocates again.
pop : List(a) -> List(a)
pop = |l| if (l.len() <= 1) l.clear() else l.drop_last(1)

# Remove the entity at dense index `i`: the last one moves into its place.
remove : Store(e), U64 -> Store(e)
remove = |s, i| {
	{ items, prev, slot_of, dense_of, gens, free } = s
	last = items.len() - 1
	slot = slot_of.get(i) ?? 0
	moved = slot_of.get(last) ?? 0
	{
		items: pop(items.swap(i, last) ?? []),
		prev: pop(prev.swap(i, last) ?? []),
		slot_of: pop(slot_of.swap(i, last) ?? []),
		dense_of: dense_of.set(moved.to_u64(), i.to_u32_wrap()) ?? [],
		gens: gens.update(slot.to_u64(), |g| g + 1) ?? [],
		free: free.append(slot),
	}
}

# A store of `items` whose old ids are all gone.
rebuild : List(e), List(U32) -> Store(e) where [e.pose : e -> Store.Pose]
rebuild = |items, old_gens| {
	n = items.len()
	var $prev = List.with_capacity(n)
	var $slot_of = List.with_capacity(n)
	var $dense_of = List.with_capacity(n)
	var $gens = List.with_capacity(n.max(old_gens.len()))
	var $i = 0.U64
	while $i < n {
		pose = match items.get($i) {
			Ok(item) => item.pose()
			Err(_) => origin
		}
		$prev = $prev.append(pose)
		$slot_of = $slot_of.append($i.to_u32_wrap())
		$dense_of = $dense_of.append($i.to_u32_wrap())
		$i = $i + 1
	}
	# Each old slot gets a new generation; the slots past `n` are free.
	var $free = []
	var $k = 0.U64
	while $k < old_gens.len().max(n) {
		$gens = $gens.append((old_gens.get($k) ?? 0) + 1)
		if $k >= n {
			$free = $free.append($k.to_u32_wrap())
			$dense_of = $dense_of.append(0)
		}
		$k = $k + 1
	}
	{ items, prev: $prev, slot_of: $slot_of, dense_of: $dense_of, gens: $gens, free: $free }
}

# ------------------------------------------------------------ tests

Dot := { x : F32, hp : U8 }.{
	pose : Dot -> Store.Pose
	pose = |d| { x: d.x, y: 2 * d.x, angle: 0 }

	alive : Dot -> Bool
	alive = |d| d.hp > 0
}

dot : F32, U8 -> Dot
dot = |x, hp| { x, hp }

# A store of `n` dots at x 0, 1, 2, ... with `hp` 1, and their ids.
dots : U64 -> (Store(Dot), List(Store.Id))
dots = |n| {
	var $s = Store.with_capacity(4)
	var $ids = []
	var $i = 0.U64
	while $i < n {
		(s2, id) = $s.spawn(dot($i.to_f32(), 1))
		$s = s2
		$ids = $ids.append(id)
		$i = $i + 1
	}
	($s, $ids)
}

xs : Store(Dot) -> List(F32)
xs = |s| s.fold_poses(1, [], |l, _d, p| l.append(p.x))

# Set the hp of the dots at the dense indexes `kill` to 0.
kill : Store(Dot), List(F32) -> Store(Dot)
kill = |s, at| s.each(at, |d, xs_dead| if (xs_dead.contains(d.x)) { ..d, hp: 0 } else d)

expect {
	(s, ids) = dots(3)
	s.len() == 3 and xs(s) == [0, 1, 2] and ids.map(|id| id.parts()) == [{ slot: 0, gen: 0 }, { slot: 1, gen: 0 }, { slot: 2, gen: 0 }]
}

# `each` runs in dense order with the context.
expect {
	(s, _) = dots(3)
	xs(s.each(10, |d, c| { ..d, x: d.x + c })) == [10, 11, 12]
}

# The sweep moves the last entity into the place of a removed one.
expect {
	(s, _) = dots(4)
	xs(kill(s, [1]).sweep()) == [0, 3, 2]
}

expect {
	(s, _) = dots(4)
	xs(kill(s, [0, 3]).sweep()) == [2, 1]
}

expect {
	(s, _) = dots(3)
	kill(s, [0, 1, 2]).sweep().len() == 0
}

# An id stays valid while its entity moves; a removed one answers Gone.
expect {
	(s, ids) = dots(4)
	after = kill(s, [1]).sweep()
	got = ids.map(|id| after.get(id).map_ok(|d| d.x))
	got == [Ok(0), Err(Gone), Ok(2), Ok(3)]
}

# A freed slot is used again with a new generation; the old id stays Gone.
expect {
	(s, ids) = dots(3)
	(again, id) = kill(s, [1]).sweep().spawn(dot(7, 1))
	old = ids.get(1) ?? id
	id.parts() == { slot: 1, gen: 1 } and again.get(id).map_ok(|d| d.x) == Ok(7) and again.get(old).map_ok(|d| d.x) == Err(Gone)
}

# The slots go back in the order of the sweep, which runs from the end: slot 0 comes last.
expect {
	(s, _) = dots(2)
	(s2, a) = kill(s, [0, 1]).sweep().spawn(dot(5, 1))
	(_, b) = s2.spawn(dot(6, 1))
	a.parts() == { slot: 0, gen: 1 } and b.parts() == { slot: 1, gen: 1 }
}

# An id of a slot that this store never had.
expect {
	(small, _) = dots(1)
	(_, ids) = dots(5)
	far = ids.get(4) ?? crash "id"
	small.get(far).map_ok(|d| d.x) == Err(Gone)
}

# The poses between the start of the step and now.
expect {
	(s, _) = dots(2)
	moved = s.snapshot().each({}, |d, _| { ..d, x: d.x + 4 })
	half = moved.fold_poses(0.5, [], |l, _d, p| l.append((p.x, p.y)))
	half == [(2, 4), (3, 6)]
}

# Before any snapshot the start pose is the pose at the spawn.
expect {
	(s, _) = dots(2)
	s.each({}, |d, _| { ..d, x: d.x + 2 }).fold_poses(0, [], |l, _d, p| l.append(p.x)) == [0, 1]
}

# The start poses follow the sweep.
expect {
	(s, _) = dots(3)
	after = kill(s.snapshot().each({}, |d, _| { ..d, x: d.x + 10 }), [10]).sweep()
	after.fold_poses(0, [], |l, _d, p| l.append(p.x)) == [2, 1]
}

# The hatch: the same length keeps the ids; another length drops them all.
expect {
	(s, ids) = dots(3)
	same = s.dangerous_with_items(|l| l.swap(0, 2) ?? [])
	xs(same) == [2, 1, 0] and same.get(ids.get(0) ?? crash "id").map_ok(|d| d.x) == Ok(2)
}

expect {
	(s, ids) = dots(3)
	short = s.dangerous_with_items(|l| l.drop_last(1))
	(again, id) = short.spawn(dot(9, 1))
	xs(short) == [0, 1] and ids.all(|old| short.get(old).map_ok(|d| d.x) == Err(Gone)) and id.parts() == { slot: 2, gen: 1 } and xs(again) == [0, 1, 9]
}

# The start pose is the pose at the last snapshot, not at the spawn.
expect {
	(s, _) = dots(1)
	later = s.each({}, |d, _| { ..d, x: d.x + 2 }).snapshot().each({}, |d, _| { ..d, x: d.x + 2 })
	later.fold_poses(0.5, [], |l, _d, p| l.append(p.x)) == [3]
}
