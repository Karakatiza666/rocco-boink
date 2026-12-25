import Store

## The fixed-step game of rocco-boink. A game is a user record `w` with its stores, and a spec
## (a top-level constant, never written) that names the stores, the systems, the HUD numbers and
## `react`. The engine runs the fixed steps of a frame and computes which labels changed, so a
## game returns no mask and keeps no old world for a compare.
##
## Each fixed step: the pose of each entity is kept as its start pose, the systems run in spec
## order (one per-entity function each), `react` runs once, and the dead entities are swept.
## The input of the frame reaches the first step only (`first`); later steps of the same frame
## get `later`, so an edge (a key press) counts once.
##
## ```roc
## spec = { step_ns: 8333333, max_steps: 4, stores: [Game.store("rocks", rocks)], systems: [Game.system(rocks, Rock.step)], huds: [Game.hud("wave", |w| w.wave)], react }
## ```
Game :: [].{

	## A lens on a part of the user record: one record update in `over` (the in-place form).
	Lens(s, a) : { get : s -> a, over : s, (a -> a) -> s }

	## What a system and `react` get in a fixed step. `dt`: the step in seconds. `tick`: the
	## number of the step, from 1. `input`: the frame's `first` in its first step, else `later`.
	## The `first` of a frame that runs no step is kept for the next frame's first step, joined
	## with that frame's `first` by `merge` of the spec, so no press is lost.
	Ctx(i) : { dt : F32, tick : U64, input : i }

	## The game part of a model: the user record and the engine. Structural, so that a hole
	## reads `game.user.wave`.
	State(w, i) : { user : w, engine : Game.Engine(i) }

	## The clock, the step count, the kept input and the tables of the changed labels. Opaque.
	Engine(i) :: {
		carry : [Empty, Held(i)],
		step_ns : U64,
		max_steps : U64,
		acc_ns : U64,
		last_ns : U64,
		tick : U64,
		steps : U64,
		alpha : F32,
		counts : List(U64),
		huds : List(U64),
		changed : U64,
	}

	## A store of the user record, with its label.
	Part(w) :: { name : Str, snap : w -> w, sweep : w -> w, count : w -> U64 }

	## A per-entity function over one store.
	Sys(w, i) :: { run : w, Game.Ctx(i) -> w }

	## A number of the user record that the HUD shows, with its label.
	Hud(w) :: { name : Str, read : w -> U64 }

	## `step_ns`: the fixed step. `max_steps`: at most this many steps in one frame; whole steps
	## above it are dropped. Labels: the stores in order, then the HUD numbers. `merge`: join the
	## kept `first` of a frame with no step (first argument) and the next `first`.
	Spec(w, i) : {
		step_ns : U64,
		max_steps : U64,
		stores : List(Game.Part(w)),
		systems : List(Game.Sys(w, i)),
		huds : List(Game.Hud(w)),
		react : w, Game.Ctx(i) -> w,
		merge : i, i -> i,
	}

	## One frame: the time, the input of the first step and the input of the later steps.
	Input(i) : { now_ns : U64, first : i, later : i }

	## The store that `lens` names, with the label `user.<name>`. Its bit is set after each frame
	## that changed its count, and each frame that ran a step while the store had entities.
	store : Str, Game.Lens(w, Store(e)) -> Game.Part(w) where [e.pose : e -> Store.Pose, e.alive : e -> Bool]
	store = |name, lens| {
		name,
		snap: |w| (lens.over)(w, |s| s.snapshot()),
		sweep: |w| (lens.over)(w, |s| s.sweep()),
		count: |w| (lens.get)(w).len(),
	}

	## A store of entities in 3D (`pose3`), as `store`: its start poses are the 3D poses.
	store3 : Str, Game.Lens(w, Store(e)) -> Game.Part(w) where [e.pose3 : e -> Store.Pose3, e.alive : e -> Bool]
	store3 = |name, lens| {
		name,
		snap: |w| (lens.over)(w, |s| s.snapshot3()),
		sweep: |w| (lens.over)(w, |s| s.sweep()),
		count: |w| (lens.get)(w).len(),
	}

	## Run `f` on each entity of the store that `lens` names, in each fixed step.
	system : Game.Lens(w, Store(e)), (e, Game.Ctx(i) -> e) -> Game.Sys(w, i)
	system = |lens, f| { run: |w, ctx| (lens.over)(w, |s| s.each(ctx, f)) }

	## A HUD number with the label `user.<name>`: its bit is set in the first frame that sees
	## a new number, also a frame that runs no step.
	hud : Str, (w -> U64) -> Game.Hud(w)
	hud = |name, read| { name, read }

	## Append an entity to the store that `lens` names, through the lens, so the store stays
	## unique. Use it in `react`, never `w.store.spawn(e)` on a `w` that lives on (a copy).
	spawn : w, Game.Lens(w, Store(e)), e -> w where [e.pose : e -> Store.Pose]
	spawn = |w, lens, item|
		(lens.over)(
			w,
			|s| {
				(s2, _) = s.spawn(item)
				s2
			},
		)

	## Append an entity in 3D (`Store.spawn3`) to the store that `lens` names, as `spawn`.
	spawn3 : w, Game.Lens(w, Store(e)), e -> w where [e.pose3 : e -> Store.Pose3]
	spawn3 = |w, lens, item|
		(lens.over)(
			w,
			|s| {
				(s2, _) = s.spawn3(item)
				s2
			},
		)

	## The labels of the spec, for `Frame.Spec.labels`: `user.<name>` of the stores, then of the
	## HUD numbers. Bit i of `changed` is label i.
	labels : Game.Spec(w, i) -> List(Str)
	labels = |spec|
		spec.stores.map(|p| "user.${p.name}").concat(spec.huds.map(|h| "user.${h.name}"))

	## The game part at the start. Call it at run time (`init!` or a load task), not in a
	## top-level constant.
	start : Game.Spec(w, i), w -> Game.State(w, i)
	start = |spec, user| {
		user,
		engine: {
			carry: Empty,
			step_ns: spec.step_ns,
			max_steps: spec.max_steps,
			acc_ns: 0,
			last_ns: 0,
			tick: 0,
			steps: 0,
			alpha: 0,
			counts: List.repeat(0, spec.stores.len()),
			huds: List.repeat(0, spec.huds.len()),
			changed: 0,
		},
	}

	## One frame: the fixed steps that the time since the last frame owes, then the changed bits.
	step : Game.Spec(w, i), Game.State(w, i), Game.Input(i) -> Game.State(w, i)
	step = |spec, state, input| {
		(next, _) = Game.step_with(spec, state, input, {}, { ready: always, before: nothing, after: nothing })
		next
	}

	## Hooks around each fixed step, with a value `s` of the caller (an encoder, buffers).
	## `ready`: before a step; `False` holds it and the later steps of this frame. Their time
	## stays owed. `before`: after the start poses are kept, before the systems. `after`: after
	## `react`, before the sweep.
	Hooks(w, i, s) : {
		ready : w, s -> (w, s, Bool),
		before : w, s, Game.Ctx(i) -> (w, s),
		after : w, s, Game.Ctx(i) -> (w, s),
	}

	## `step` with hooks around each fixed step, for physics and other engines. A held frame
	## draws the newest state (`alpha` 1).
	step_with : Game.Spec(w, i), Game.State(w, i), Game.Input(i), s, Game.Hooks(w, i, s) -> (Game.State(w, i), s)
	step_with = |spec, state, input, extra, hooks| {
		{ user, engine } = state
		{ carry, step_ns, max_steps, acc_ns, last_ns, tick: done, steps: _, alpha: _, counts, huds, changed: _ } = engine
		first = match carry {
			Held(kept) => (spec.merge)(kept, input.first)
			Empty => input.first
		}
		gap = if (last_ns == 0 or input.now_ns < last_ns) 0 else input.now_ns - last_ns
		acc = acc_ns + gap
		(n, rest) = if (step_ns == 0) (0, 0) else ((acc // step_ns).min(max_steps), acc % step_ns)
		dt = step_ns.to_f32() / 1000000000
		(w_end, s_end, ran) = step_1(spec, user, extra, hooks, { dt, done, n, first, later: input.later })
		owed = rest + (n - ran) * step_ns
		(counts2, store_bits) = count_bits(spec.stores, w_end, counts, ran > 0)
		(huds2, hud_bits) = hud_bits_of(spec.huds, w_end, huds, spec.stores.len())
		(
			{
				user: w_end,
				engine: {
					carry: if (ran == 0) Held(first) else Empty,
					step_ns,
					max_steps,
					acc_ns: owed,
					last_ns: input.now_ns,
					tick: done + ran,
					steps: ran,
					alpha: if (step_ns == 0) 0 else if (ran < n) 1 else rest.to_f32() / step_ns.to_f32(),
					counts: counts2,
					huds: huds2,
					changed: store_bits.bitwise_or(hud_bits),
				},
			},
			s_end,
		)
	}

	## The bits of the labels that the last frame changed (`Frame.Out.changed`).
	changed : Game.State(w, i) -> U64
	changed = |state| state.engine.changed

	## Where the drawing is between the last two steps: 0 the step before, 1 the last step.
	alpha : Game.State(w, i) -> F32
	alpha = |state| state.engine.alpha

	## The fixed steps of the last frame.
	steps : Game.State(w, i) -> U64
	steps = |state| state.engine.steps

	## The fixed steps so far.
	tick : Game.State(w, i) -> U64
	tick = |state| state.engine.tick
}

# Bit `i` of a label; past 62 every label is bit 63 ("anything under `at`").
bit : U64 -> U64
bit = |i| (1.U64).shl_wrap(i.min(63).to_u8_wrap())

always : w, s -> (w, s, Bool)
always = |w, s| (w, s, True)

nothing : w, s, Game.Ctx(i) -> (w, s)
nothing = |w, s, _| (w, s)

# The owed steps of a frame. Steps 1 to 4 are each a function of its own, and the steps after
# them are a recursion: a second call of the same function in a frame (a loop over `var $w`, a
# recursion, a sequence of calls) copies each list of `w` that a step writes (PHINP2).
step_1 : Game.Spec(w, i), w, s, Game.Hooks(w, i, s), { dt : F32, done : U64, n : U64, first : i, later : i } -> (w, s, U64)
step_1 = |spec, w, s, hooks, at|
	if at.n < 1 {
		(w, s, 0)
	} else {
		(w1, s1, go) = (hooks.ready)(w, s)
		if go {
			(w2, s2) = fixed_step(spec, w1, s1, { dt: at.dt, tick: at.done + 1, input: at.first }, hooks)
			step_2(spec, w2, s2, hooks, at)
		} else {
			(w1, s1, 0)
		}
	}

step_2 : Game.Spec(w, i), w, s, Game.Hooks(w, i, s), { dt : F32, done : U64, n : U64, first : i, later : i } -> (w, s, U64)
step_2 = |spec, w, s, hooks, at|
	if at.n < 2 {
		(w, s, 1)
	} else {
		(w1, s1, go) = (hooks.ready)(w, s)
		if go {
			(w2, s2) = fixed_step(spec, w1, s1, { dt: at.dt, tick: at.done + 2, input: at.later }, hooks)
			step_3(spec, w2, s2, hooks, at)
		} else {
			(w1, s1, 1)
		}
	}

step_3 : Game.Spec(w, i), w, s, Game.Hooks(w, i, s), { dt : F32, done : U64, n : U64, first : i, later : i } -> (w, s, U64)
step_3 = |spec, w, s, hooks, at|
	if at.n < 3 {
		(w, s, 2)
	} else {
		(w1, s1, go) = (hooks.ready)(w, s)
		if go {
			(w2, s2) = fixed_step(spec, w1, s1, { dt: at.dt, tick: at.done + 3, input: at.later }, hooks)
			step_4(spec, w2, s2, hooks, at)
		} else {
			(w1, s1, 2)
		}
	}

step_4 : Game.Spec(w, i), w, s, Game.Hooks(w, i, s), { dt : F32, done : U64, n : U64, first : i, later : i } -> (w, s, U64)
step_4 = |spec, w, s, hooks, at|
	if at.n < 4 {
		(w, s, 3)
	} else {
		(w1, s1, go) = (hooks.ready)(w, s)
		if go {
			(w2, s2) = fixed_step(spec, w1, s1, { dt: at.dt, tick: at.done + 4, input: at.later }, hooks)
			steps_from(spec, w2, s2, hooks, at, 4)
		} else {
			(w1, s1, 3)
		}
	}

steps_from : Game.Spec(w, i), w, s, Game.Hooks(w, i, s), { dt : F32, done : U64, n : U64, first : i, later : i }, U64 -> (w, s, U64)
steps_from = |spec, w, s, hooks, at, k|
	if k >= at.n {
		(w, s, k)
	} else {
		(w1, s1, go) = (hooks.ready)(w, s)
		if go {
			(w2, s2) = fixed_step(spec, w1, s1, { dt: at.dt, tick: at.done + k + 1, input: at.later }, hooks)
			steps_from(spec, w2, s2, hooks, at, k + 1)
		} else {
			(w1, s1, k)
		}
	}

fixed_step : Game.Spec(w, i), w, s, Game.Ctx(i), Game.Hooks(w, i, s) -> (w, s)
fixed_step = |spec, user, extra, ctx, hooks| {
	var $w = user
	for p in spec.stores {
		$w = (p.snap)($w)
	}
	(w1, s1) = (hooks.before)($w, extra, ctx)
	$w = w1
	for s in spec.systems {
		$w = (s.run)($w, ctx)
	}
	$w = (spec.react)($w, ctx)
	(w2, s2) = (hooks.after)($w, s1, ctx)
	$w = w2
	for p in spec.stores {
		$w = (p.sweep)($w)
	}
	($w, s2)
}

# Write item `i`, or append it to a list that is too short (a spec that grew).
put : List(U64), U64, U64 -> List(U64)
put = |l, i, v| if (i < l.len()) (l.set(i, v) ?? []) else l.append(v)

# The bit of each store that changed its count, or has entities after a step, and the new counts.
count_bits : List(Game.Part(w)), w, List(U64), Bool -> (List(U64), U64)
count_bits = |parts, w, counts, stepped| {
	var $counts = counts
	var $bits = 0.U64
	var $i = 0.U64
	for p in parts {
		c = (p.count)(w)
		if (stepped and c > 0) or c != ($counts.get($i) ?? 0) {
			$bits = $bits.bitwise_or(bit($i))
		}
		$counts = put($counts, $i, c)
		$i = $i + 1
	}
	($counts, $bits)
}

# The bit of each HUD number that changed, and the new numbers. HUD labels follow the stores.
hud_bits_of : List(Game.Hud(w)), w, List(U64), U64 -> (List(U64), U64)
hud_bits_of = |all, w, last, first| {
	var $last = last
	var $bits = 0.U64
	var $i = 0.U64
	for h in all {
		v = (h.read)(w)
		if v != ($last.get($i) ?? 0) {
			$bits = $bits.bitwise_or(bit(first + $i))
		}
		$last = put($last, $i, v)
		$i = $i + 1
	}
	($last, $bits)
}

# ------------------------------------------------------------ tests

Ball := { x : F32, v : F32, life : U8 }.{
	pose : Ball -> Store.Pose
	pose = |b| { x: b.x, y: 0, angle: 0 }

	alive : Ball -> Bool
	alive = |b| b.life > 0

	## Moves by `v` a second.
	move : Ball, Game.Ctx(Bool) -> Ball
	move = |b, c| { ..b, x: b.x + b.v * c.dt }

	## Ages by one a step.
	age : Ball, Game.Ctx(Bool) -> Ball
	age = |b, _c| { ..b, life: if (b.life > 0) b.life - 1 else 0 }
}

W : { balls : Store(Ball), other : Store(Ball), presses : U64, steps : List(U64), waves : U64 }

balls : Game.Lens(W, Store(Ball))
balls = { get: |w| w.balls, over: |w, f| { ..w, balls: f(w.balls) } }

other : Game.Lens(W, Store(Ball))
other = { get: |w| w.other, over: |w, f| { ..w, other: f(w.other) } }

# Counts the steps that saw a press, logs the ticks, and starts a wave of two balls in an empty store.
react : W, Game.Ctx(Bool) -> W
react = |w, c| {
	pressed = { ..w, presses: w.presses + (if (c.input) 1 else 0), steps: w.steps.append(c.tick) }
	if pressed.balls.len() > 0 {
		pressed
	} else {
		two = Game.spawn(Game.spawn(pressed, balls, { x: 0, v: 100, life: 3 }), balls, { x: 10, v: 100, life: 3 })
		{ ..two, waves: two.waves + 1 }
	}
}

test_spec : Game.Spec(W, Bool)
test_spec = {
	step_ns: 10000000,
	max_steps: 3,
	stores: [Game.store("balls", balls), Game.store("other", other)],
	systems: [Game.system(balls, Ball.move), Game.system(balls, Ball.age)],
	huds: [Game.hud("presses", |w| w.presses), Game.hud("waves", |w| w.waves)],
	react,
	merge: |a, b| a or b,
}

new_game : {} -> Game.State(W, Bool)
new_game = |_| Game.start(test_spec, { balls: Store.with_capacity(4), other: Store.with_capacity(4), presses: 0, steps: [], waves: 0 })

# Frames at the times `ms`, with a press in each frame.
frames : List(U64) -> Game.State(W, Bool)
frames = |ms| ms.fold(new_game({}), |g, t| Game.step(test_spec, g, { now_ns: t * 1000000, first: True, later: False }))

positions : Game.State(W, Bool) -> List(F32)
positions = |g| g.user.balls.fold_poses(Game.alpha(g), [], |l, _b, p| l.append(p.x))

expect Game.labels(test_spec) == ["user.balls", "user.other", "user.presses", "user.waves"]

# The first frame runs no step; then 25 ms owe 2 steps and half a step.
expect {
	g = frames([1000])
	Game.steps(g) == 0 and Game.tick(g) == 0 and Game.changed(g) == 0 and g.user.steps == []
}

expect {
	g = frames([1000, 1025])
	Game.steps(g) == 2 and Game.tick(g) == 2 and Game.alpha(g) == 0.5 and g.user.steps == [1, 2]
}

# Whole steps above max_steps are dropped; the rest stays.
expect {
	g = frames([1000, 1057])
	Game.steps(g) == 3 and Game.alpha(g) == 0.7 and g.user.steps == [1, 2, 3]
}

# A press of the frame reaches its first step only.
expect frames([1000, 1030]).user.presses == 1

expect frames([1000, 1030, 1040]).user.presses == 2

# The wave starts in react of step 1 at 0 and 10; step 2 runs both systems: 1 and 11.
# With alpha 0 the draw is at the start of the last step.
expect {
	g = frames([1000, 1020])
	now = g.user.balls.fold_poses(1, [], |l, _b, p| l.append(p.x))
	g.user.waves == 1 and positions(g) == [0, 10] and now == [1, 11]
}

# The draw is between the start of the last step and its end, even with two systems.
expect {
	g = frames([1000, 1025])
	positions(g) == [0.5, 10.5]
}

# Life 3: steps 2, 3 and 4 age the balls; the sweep of step 4 removes them, and react of
# step 5 starts the next wave.
expect {
	g = frames([1000, 1030, 1040])
	g.user.balls.len() == 0 and g.user.waves == 1
}

expect frames([1000, 1030, 1050]).user.waves == 2

# Changed bits: balls (bit 0) has items; other (bit 1) is empty and kept its count; presses
# (bit 2) and waves (bit 3) changed in the first frame with steps.
expect Game.changed(frames([1000, 1010])) == 0b1101

# A frame with the same HUD numbers sets only the store bit.
expect {
	g0 = frames([1000, 1010])
	g = Game.step(test_spec, g0, { now_ns: 1020000000, first: False, later: False })
	Game.changed(g) == 0b0001
}

# A store whose count changed to 0 sets its bit once.
expect {
	g0 = frames([1000, 1030])
	g1 = Game.step(test_spec, g0, { now_ns: 1040000000, first: False, later: False })
	g2 = Game.step(test_spec, g1, { now_ns: 1040000001, first: False, later: False })
	g1.user.balls.len() == 0 and Game.changed(g1) == 0b0001 and Game.changed(g2) == 0
}

# A frame that runs no step changes nothing.
expect {
	g0 = frames([1000, 1030])
	Game.changed(Game.step(test_spec, g0, { now_ns: 1030000001, first: True, later: True })) == 0
}

# A frame with no step reports each HUD number that changed since the last frame (presses,
# bit 2) and each store that changed its count (other, bit 1), once.
expect {
	g0 = frames([1000, 1030])
	user = Game.spawn({ ..g0.user, presses: 7 }, other, { x: 0, v: 0, life: 9 })
	g1 = Game.step(test_spec, { ..g0, user }, { now_ns: 1030000001, first: False, later: False })
	g2 = Game.step(test_spec, g1, { now_ns: 1030000002, first: False, later: False })
	Game.steps(g1) == 0 and Game.changed(g1) == 0b0110 and Game.changed(g2) == 0
}

# A frame with no step and no change, held or not, reports none, also with entities in a store.
expect {
	g0 = frames([1000, 1010])
	g = Game.step(test_spec, g0, { now_ns: 1010000001, first: False, later: False })
	held : Game.Hooks(W, Bool, {})
	held = { ready: |w, s| (w, s, False), before: |w, s, _| (w, s), after: |w, s, _| (w, s) }
	(g2, _) = Game.step_with(test_spec, g, { now_ns: 1030000000, first: False, later: False }, {}, held)
	g.user.balls.len() == 2 and Game.steps(g) == 0 and Game.changed(g) == 0 and Game.steps(g2) == 0 and Game.changed(g2) == 0
}

# Past label 62, every label is bit 63.
expect bit(0) == 1 and bit(62) == 0x4000_0000_0000_0000 and bit(63) == 0x8000_0000_0000_0000 and bit(70) == 0x8000_0000_0000_0000

# A time that goes back runs no step.
expect {
	g = frames([1000, 1030, 900])
	Game.steps(g) == 0
}

# The start pose is taken once at the start of each step: step 3 draws from 1 to 2.
expect positions(frames([1000, 1035])) == [1.5, 11.5]

# A press in a frame that runs no step reaches the first step of the next frame, once.
expect {
	g0 = frames([1000, 1010])
	g1 = Game.step(test_spec, g0, { now_ns: 1010000001, first: True, later: False })
	g2 = Game.step(test_spec, g1, { now_ns: 1030000000, first: False, later: False })
	g3 = Game.step(test_spec, g2, { now_ns: 1040000000, first: False, later: False })
	p0 = g0.user.presses
	Game.steps(g1) == 0 and g1.user.presses == p0 and g2.user.presses == p0 + 1 and g3.user.presses == p0 + 1
}

# Hooks that log their order in the steps list, and hold once `presses` is 2.
logged : Game.Hooks(W, Bool, List(U64))
logged = {
	ready: |w, log| (w, log.append(1), w.presses < 2),
	before: |w, log, c| (w, log.append(100 + c.tick)),
	after: |w, log, c| (w, log.append(200 + c.tick)),
}

# `ready` runs before each step, `before` and `after` around it, in order.
expect {
	g0 = frames([1000])
	(g, log) = Game.step_with(test_spec, g0, { now_ns: 1010000000, first: True, later: False }, [], logged)
	log == [1, 101, 201] and Game.steps(g) == 1 and g.user.steps == [1]
}

# A held frame keeps the time of the steps it did not run, draws the newest state, and keeps
# the press of a frame with no step.
expect {
	g0 = frames([1000])
	g1 = Game.step(test_spec, g0, { now_ns: 1010000000, first: True, later: False })
	g2 = Game.step(test_spec, g1, { now_ns: 1020000000, first: True, later: False })
	(g3, log) = Game.step_with(test_spec, g2, { now_ns: 1045000000, first: True, later: False }, [], logged)
	g4 = Game.step(test_spec, g3, { now_ns: 1045000001, first: False, later: False })
	log == [1] and Game.steps(g3) == 0 and Game.alpha(g3) == 1 and Game.tick(g3) == 2 and Game.changed(g3) == 0
		and Game.steps(g4) == 2 and Game.tick(g4) == 4 and g4.user.presses == 3
}

# A hold after the first step of a frame.
expect {
	once : Game.Hooks(W, Bool, U64)
	once = { ready: |w, n| (w, n + 1, n == 0), before: |w, n, _| (w, n), after: |w, n, _| (w, n) }
	g0 = frames([1000])
	(g, asked) = Game.step_with(test_spec, g0, { now_ns: 1025000000, first: True, later: False }, 0, once)
	g2 = Game.step(test_spec, g, { now_ns: 1025000000, first: False, later: False })
	asked == 2 and Game.steps(g) == 1 and Game.alpha(g) == 1 and Game.steps(g2) == 1 and Game.alpha(g2) == 0.5
}

# Six steps in one frame (steps 1 to 4 and the steps after them run in other functions): each
# step has its tick, and only the first gets the press of the frame.
expect {
	spec6 : Game.Spec(W, Bool)
	spec6 = { ..test_spec, max_steps: 6 }
	g0 = Game.step(spec6, Game.start(spec6, new_game({}).user), { now_ns: 1000000000, first: False, later: False })
	g = Game.step(spec6, g0, { now_ns: 1065000000, first: True, later: False })
	Game.steps(g) == 6 and Game.tick(g) == 6 and Game.alpha(g) == 0.5 and g.user.steps == [1, 2, 3, 4, 5, 6] and g.user.presses == 1
}

# A hold before step k of six: the steps before k run; only the steps after the first get the
# later input.
expect {
	spec6 : Game.Spec(W, Bool)
	spec6 = { ..test_spec, max_steps: 6 }
	upto : U64 -> Game.Hooks(W, Bool, U64)
	upto = |k| { ready: |w, n| (w, n + 1, n + 1 < k), before: |w, n, _| (w, n), after: |w, n, _| (w, n) }
	g0 = Game.step(spec6, Game.start(spec6, new_game({}).user), { now_ns: 1000000000, first: False, later: False })
	ran = |k| {
		(g, asked) = Game.step_with(spec6, g0, { now_ns: 1060000000, first: False, later: True }, 0, upto(k))
		(Game.steps(g), asked, g.user.presses)
	}
	[2, 3, 4, 5, 6].map(ran) == [(1, 2, 0), (2, 3, 1), (3, 4, 2), (4, 5, 3), (5, 6, 4)]
}

# ------------------------------------------------------------ 3D

Orb := { z : F32, v : F32 }.{
	pose3 : Orb -> Store.Pose3
	pose3 = |o| { x: 0, y: 0, z: o.z, qx: 0, qy: 0, qz: 0, qw: 1 }

	alive : Orb -> Bool
	alive = |o| o.z < 3

	fall : Orb, Game.Ctx(Bool) -> Orb
	fall = |o, c| { ..o, z: o.z + o.v * c.dt }
}

W3 : { orbs : Store(Orb), n : U64 }

orbs : Game.Lens(W3, Store(Orb))
orbs = { get: |w| w.orbs, over: |w, f| { ..w, orbs: f(w.orbs) } }

spec3 : Game.Spec(W3, Bool)
spec3 = {
	step_ns: 10000000,
	max_steps: 3,
	stores: [Game.store3("orbs", orbs)],
	systems: [Game.system(orbs, Orb.fall)],
	huds: [],
	react: |w, _c| if (w.n == 0) { ..Game.spawn3(w, orbs, { z: 0, v: 100 }), n: 1 } else w,
	merge: |a, b| a or b,
}

# The 3D store keeps its start poses in each step: the draw is between the last two steps.
expect {
	g0 = Game.start(spec3, { orbs: Store.with_capacity3(4), n: 0 })
	g = [1000, 1010, 1020, 1035].fold(g0, |acc, t| Game.step(spec3, acc, { now_ns: t * 1000000, first: False, later: False }))
	zs = g.user.orbs.fold_poses3(Game.alpha(g), [], |l, _o, p| l.append(p.z))
	Game.alpha(g) == 0.5 and zs == [1.5] and Game.labels(spec3) == ["user.orbs"]
}

# The sweep of a 3D store: the orb at z 3 is gone after the step that took it there.
expect {
	g0 = Game.start(spec3, { orbs: Store.with_capacity3(4), n: 0 })
	g = [1000, 1010, 1020, 1030, 1035].fold(g0, |acc, t| Game.step(spec3, acc, { now_ns: t * 1000000, first: False, later: False }))
	g2 = Game.step(spec3, g, { now_ns: 1040 * 1000000, first: False, later: False })
	g.user.orbs.len() == 1 and g2.user.orbs.len() == 0
}
