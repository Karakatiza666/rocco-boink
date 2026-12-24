## One frame of a game with physics (doc 3 section 3.3, the physics frame order). The game part
## of the model is `{ game, draw, .. }` (`Loop.State`): the `Game.State` of rb-core beside the
## `Draw` of rb-draw. In each turn:
##
## 1. `turn` of every world (`Link.turn`), then the view uniform of the frame.
## 2. For each owed fixed step: `ready` of every gameplay world; when one says False this step
##    and the later ones wait. Then `gate` (which gathers the events of the new view),
##    `react_contacts` on each, the systems, `react`, `seal` (mirrors, the batches, the
##    cosmetic worlds) and `react_fx` on each event of the cosmetic worlds.
## 3. The app draws with `Draw.batch` and `Draw.finish`.
##
## Input of `rb-input` stays beside the game part in the model: call its `eval` each turn and
## give its first and later actions as `first` and `later`; `Actions.merge` is the spec's
## `merge`.
##
## An arrival turn runs the steps that waited and draws nothing (`Draw.quiet`): the app writes
## the same calls, and its list has no render pass.
##
## ```roc
## frame_step = |play, i| {
## 	s = Loop.advance(spec, physics, play, { now_ns: i.now_ns, turn: i.turn, mail: i.mail, first, later, size })
## 	{ game, draw, contacts, effects, held } = s
## 	d = draw.batch(game.user.balls, Game.alpha(game), 100).finish()
## 	{ game, draw: d, contacts, effects, held }
## }
## ```
import cpu.Inline
import draw.Draw
import draw.Pen
import phys.Phys
import phys.Sim
import rb.Game
import rb.Store
import Link

Loop :: [].{

	## `contacts` and `effects`: the buffers of the events of gameplay and cosmetic worlds.
	## `held`: a step waits, so ask for an arrival turn.
	State(w, i) : {
		game : Game.State(w, i),
		draw : Draw,
		contacts : List(Phys.Event),
		effects : List(Phys.Event),
		held : Bool,
	}

	## The physics of the user record `w`, with the frame's mail `m`. Every function takes and
	## gives the whole record, so a world is never held twice.
	##
	## `ready`: `Link.ready` of every gameplay world. `gate`: `Link.gate` of each, into the
	## events list. `seal`: mirrors, `Link.seal` of each gameplay world, `Link.fx` of each
	## cosmetic world into the events list. `react_contacts` gets the events of gameplay worlds;
	## `react_fx` those of cosmetic worlds, for paints and sounds only. `held`: a gameplay world
	## waits (`Sim.held`).
	Physics(w, i, m) : {
		turn : w, [Vsync, Arrival(U32)], m -> w,
		ready : w -> (w, Bool),
		gate : w, List(Phys.Event) -> (w, List(Phys.Event)),
		seal : w, Draw, m, List(Phys.Event) -> (w, Draw, List(Phys.Event)),
		react_contacts : w, Game.Ctx(i), Phys.Event -> w,
		react_fx : w, Game.Ctx(i), Phys.Event -> w,
		held : w -> Bool,
	}

	## The game part at the start (`init!` or a load task).
	start : Game.Spec(w, i), w, Draw -> Loop.State(w, i)
	start = |spec, user, draw| {
		game: Game.start(spec, user),
		draw,
		contacts: List.with_capacity(64),
		effects: List.with_capacity(64),
		held: False,
	}

	## One turn up to the draw calls. `size`: the field of the view uniform in pixels.
	advance : Game.Spec(w, i), Loop.Physics(w, i, m), Loop.State(w, i), { now_ns : U64, turn : [Vsync, Arrival(U32)], mail : m, first : i, later : i, size : { width : U32, height : U32 } } -> Loop.State(w, i)
	advance = |spec, physics, state, input| {
		{ game, draw, contacts, effects, held: _ } = state
		{ now_ns, turn, mail, first, later, size } = input
		{ user, engine } = game
		turned = { user: (physics.turn)(user, turn, mail), engine }
		extra = { physics, mail, draw: draw.begin(size), contacts, effects }
		(next, after_steps) = Game.step_with(spec, turned, { now_ns, first, later }, extra, { ready, before, after })
		{ physics: _, mail: _, draw: drawn, contacts: c, effects: e } = after_steps
		held = (physics.held)(next.user)
		{ game: next, draw: drawn.quiet(turn != Vsync), contacts: c, effects: e, held }
	}

	## The frame's result (`Frame.Out`).
	out : Loop.State(w, i) -> { commands : List(U8), changed : U64, run : [Continue, Idle], on_arrival : Bool }
	out = |state| {
		commands: state.draw.commands(),
		changed: Game.changed(state.game),
		run: Continue,
		on_arrival: state.held,
	}
}

# What the hooks of a turn carry.
Extra(w, i, m) : {
	physics : Loop.Physics(w, i, m),
	mail : m,
	draw : Draw,
	contacts : List(Phys.Event),
	effects : List(Phys.Event),
}

ready : w, Extra(w, i, m) -> (w, Extra(w, i, m), Bool)
ready = |w, x| {
	(w2, go) = (x.physics.ready)(w)
	(w2, x, go)
}

# The gate, then `react_contacts` for each event.
before : w, Extra(w, i, m), Game.Ctx(i) -> (w, Extra(w, i, m))
before = |w, x, ctx| {
	{ physics, mail, draw, contacts, effects } = x
	(w2, found) = (physics.gate)(w, contacts.clear())
	w3 = react_all(w2, physics.react_contacts, ctx, found, 0)
	(w3, { physics, mail, draw, contacts: found, effects })
}

# Mirrors, the seals and the cosmetic worlds, then `react_fx` for each of their events.
after : w, Extra(w, i, m), Game.Ctx(i) -> (w, Extra(w, i, m))
after = |w, x, ctx| {
	{ physics, mail, draw, contacts, effects } = x
	(w2, drawn, found) = (physics.seal)(w, draw, mail, effects.clear())
	w3 = react_all(w2, physics.react_fx, ctx, found, 0)
	(w3, { physics, mail, draw: drawn, contacts, effects: found })
}

react_all : w, (w, Game.Ctx(i), Phys.Event -> w), Game.Ctx(i), List(Phys.Event), U64 -> w
react_all = |w, f, ctx, events, i|
	match events.get(i) {
		Ok(event) => react_all(f(w, ctx, event), f, ctx, events, i + 1)
		Err(_) => w
	}

# Tests: a world of two touching balls, a cosmetic world with a mirror, and a counter of each
# event kind.

W : { sim : Sim(Inline), fx : Sim(Inline), turns : U64, stuck : Bool, contacts : U64, sparks : U64, order : List(U64) }

ball : F32 -> Phys.Spec
ball = |x| { kind: Dynamic, shape: Sphere({ r: 0.5 }), material: 0, layer: 1, mask: 1, report: True, bullet: False, at: { ..Phys.identity, x, y: 0.5 } }

world : {} -> Sim(Inline)
world = |_| {
	(s1, _) = (Sim.start(Phys.config(8), Inline.new([])) ?? crash "refused").add(ball(0))
	(s2, _) = s1.add(ball(0.6))
	s2
}

note : W, U64 -> W
note = |w, n| { ..w, order: w.order.append(n) }

test_physics : Loop.Physics(W, {}, {})
test_physics = {
	turn: |w, kind, mail| { ..w, turns: w.turns + 1, sim: Link.turn(w.sim, kind, mail), fx: Link.turn(w.fx, kind, mail) },
	ready: |w| {
		(sim, go) = Link.ready(w.sim)
		({ ..w, sim }, go and !w.stuck)
	},
	gate: |w, events| {
		(sim, found, _) = Link.gate(w.sim, events)
		(note({ ..w, sim }, 1), found)
	},
	seal: |w, pen, mail, events| {
		(sim, pen2) = Link.seal(w.sim, pen, mail)
		(fx, pen3, found) = Link.fx(w.fx, pen2, mail, events)
		(note({ ..w, sim, fx }, 4), pen3, found)
	},
	react_contacts: |w, _, _| note({ ..w, contacts: w.contacts + 1 }, 2),
	react_fx: |w, _, _| note({ ..w, sparks: w.sparks + 1 }, 5),
	held: |w| w.stuck,
}

react : W, Game.Ctx({}) -> W
react = |w, _| note(w, 3)

test_spec : Game.Spec(W, {})
test_spec = { step_ns: 10000000, max_steps: 4, stores: [], systems: [], huds: [], react, merge: |a, _| a }

fresh : Loop.State(W, {})
fresh = Loop.start(test_spec, { sim: world({}), fx: world({}), turns: 0, stuck: False, contacts: 0, sparks: 0, order: [] }, Draw.new(256))

frame : Loop.State(W, {}), U64, [Vsync, Arrival(U32)] -> Loop.State(W, {})
frame = |s, ms, turn| Loop.advance(test_spec, test_physics, s, { now_ns: ms * 1000000, turn, mail: {}, first: {}, later: {}, size: { width: 8, height: 8 } })

# The order of one step: gate, contacts, react, seal, effects. The events of step 1 reach the
# gate of step 2.
expect {
	s = frame(frame(fresh, 10, Vsync), 30, Vsync)
	s.game.user.order == [1, 3, 4, 1, 2, 2, 3, 4, 5, 5] and s.game.user.contacts == 2 and s.game.user.sparks == 2
		and !s.held and s.game.user.sim.now() == 3 and s.game.user.turns == 2
}

# The buffers hold the events of the last step only.
expect {
	s = frame(frame(frame(fresh, 10, Vsync), 30, Vsync), 40, Vsync)
	s.contacts == [] and s.effects == [] and s.game.user.contacts == 2 and s.game.user.sparks == 2
}

# A world that is not ready holds the step; the frame asks for an arrival turn, and it says so.
expect {
	s0 = frame(fresh, 10, Vsync)
	stuck = { ..s0, game: { ..s0.game, user: { ..s0.game.user, stuck: True } } }
	s1 = frame(stuck, 20, Vsync)
	free = { ..s1, game: { ..s1.game, user: { ..s1.game.user, stuck: False } } }
	s2 = frame(free, 21, Arrival(1))
	Loop.out(s1).on_arrival and s1.game.user.sim.now() == 1 and !s2.held and s2.game.user.sim.now() == 2
}

expect Loop.out(frame(fresh, 10, Vsync)) == { commands: [], changed: 0, run: Continue, on_arrival: False }

# An arrival turn draws nothing; the next vsync turn draws again.
expect {
	scene = { target: 1, pipeline: 2, group: 3, view: 4, instances: 5, cells: 1, clear: { r: 0, g: 0, b: 0, a: 1 } }
	s0 = { ..fresh, draw: Draw.new(256).ready(scene) }
	s1 = frame(s0, 10, Arrival(1))
	s2 = frame(s1, 20, Vsync)
	s1.draw.finish().commands().len() == 40 and s2.draw.finish().commands().len() > 40
}
