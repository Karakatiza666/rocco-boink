app [Model, main] {
	core: "../../.tmp/roc-boink/packages/core/main.roc",
	cpu: "../../packages/phys-cpu/main.roc",
	draw: "../../packages/draw/main.roc",
	game: "../../packages/game/main.roc",
	html: "../../.tmp/roc-boink/packages/html/main.roc",
	pf: platform "../../.tmp/roc-boink/platforms/web/main.roc",
	phys: "../../packages/phys/main.roc",
	rb: "../../packages/core/main.roc",
	worker: "../../packages/phys-worker/main.roc",
}

import core.App
import core.Ctx
import core.Frame
import core.GpuDevice
import core.Io
import core.Lens
import core.Render
import core.View
import core.Worker
import cpu.Inline
import draw.Draw
import draw.Pen
import draw.Sprites
import game.Link
import game.Loop
import game.Mirror
import phys.Phys
import phys.Sim
import rb.Game
import rb.Store
import html.Html exposing [attr, el, text_of]
import worker.Port
import worker.Service

# Balls that drop into a box and pile up (README.md of this folder). The gameplay world runs in
# a Web Worker (`Port`); the same script runs in a world on the main thread (`Inline`) and each
# step compares what the two read. A cosmetic world holds chips that mirrors of the balls push.

field_w : F32
field_w = 800

field_h : F32
field_h = 600

# The most balls alive, and the steps between two new ones.
ball_cap : U64
ball_cap = 40

ball_every : U64
ball_every = 15

chip_count : U64
chip_count = 12

# Screen pixels of a world unit, and the screen height of the floor.
scale : F32
scale = 40

floor_px : F32
floor_px = 520

to_screen : Phys.Pose -> Store.Pose
to_screen = |p| { x: field_w / 2 + p.x * scale, y: floor_px - p.y * scale, angle: 0 }

Ball := { at : Phys.Body, serial : U64, x : F32, y : F32, gone : Bool }.{
	pose : Ball -> Store.Pose
	pose = |b| { x: b.x, y: b.y, angle: 0 }

	alive : Ball -> Bool
	alive = |b| !b.gone

	body : Ball -> Phys.Body
	body = |b| b.at

	follow : Ball, Phys.Pose -> Ball
	follow = |b, p| {
		s = to_screen(p)
		{ ..b, x: s.x, y: s.y }
	}

	draw : Ball, Pen, Store.Pose -> Pen
	draw = |_b, pen, at| pen.sprite(ball_sprite, at)
}

Chip := { at : Phys.Body, x : F32, y : F32 }.{
	pose : Chip -> Store.Pose
	pose = |c| { x: c.x, y: c.y, angle: 0 }

	alive : Chip -> Bool
	alive = |_c| True

	body : Chip -> Phys.Body
	body = |c| c.at

	follow : Chip, Phys.Pose -> Chip
	follow = |c, p| {
		s = to_screen(p)
		{ ..c, x: s.x, y: s.y }
	}

	draw : Chip, Pen, Store.Pose -> Pen
	draw = |_c, pen, at| pen.sprite(chip_sprite, at)
}

# The worlds, the mirrors and the ball handles by serial number (modulo `ball_cap`).
Worlds : {
	opened : Bool,
	sim : Sim(Port),
	reference : Sim(Inline),
	fx : Sim(Inline),
	mirror : Mirror,
	handles : List(Phys.Body),
	spawned : U64,
}

W : {
	phys : Worlds,
	balls : Store(Ball),
	chips : Store(Chip),
	contacts : U64,
	sparks : U64,
	lost : U64,
	different : U64,
	compared : U64,
}

balls : Game.Lens(W, Store(Ball))
balls = { get: |w| w.balls, over: |w, f| { ..w, balls: f(w.balls) } }

chips : Game.Lens(W, Store(Chip))
chips = { get: |w| w.chips, over: |w, f| { ..w, chips: f(w.chips) } }

ball_sprite : Pen.Sprite
ball_sprite = Pen.sprite_of({ cell: 0, size: 32 })

chip_sprite : Pen.Sprite
chip_sprite = Pen.sprite_of({ cell: 1, size: 14 })

config : Phys.Config
config = { ..Phys.config(64), dims: D2, hash_every: 1, events_cap: 128 }

fx_config : Phys.Config
fx_config = { ..Phys.config(80), dims: D2, class: Cosmetic, events_cap: 128 }

solid : Phys.Kind, Phys.Shape, F32, F32 -> Phys.Spec
solid = |kind, shape, x, y| { kind, shape, material: 0, layer: 1, mask: 1, report: True, bullet: False, at: { ..Phys.identity, x, y } }

# The floor and the two walls.
room : Sim(b) -> Sim(b)
room = |s| {
	(s1, _) = s.add(solid(Static, Box({ hx: 10.0, hy: 1.0, hz: 2.0 }), 0.0, -1.0))
	(s2, _) = s1.add(solid(Static, Box({ hx: 1.0, hy: 8.0, hz: 2.0 }), -6.0, 6.0))
	(s3, _) = s2.add(solid(Static, Box({ hx: 1.0, hy: 8.0, hz: 2.0 }), 6.0, 6.0))
	s3
}

# A handle that no body has.
none : Phys.Body
none = Phys.Body.make(0, 0xFFFFFFFF)

# Where ball `n` drops.
drop_x : U64 -> F32
drop_x = |n| (n * 7 % 17).to_f32() / 2 - 4

new_ball : Sim(b), U64 -> (Sim(b), Phys.Body)
new_ball = |s, n| {
	(s1, got) = s.add(solid(Dynamic, Sphere({ r: 0.4 }), drop_x(n), 8.0))
	(s1, got ?? Phys.Body.make(0, 0))
}

# The script of one gameplay world in step `tick`: the room, a new ball every `ball_every`
# steps in place of the oldest, and a kick now and then. Both worlds run it.
# A step with no kick or no oldest ball drives and removes `none`, which does nothing: an
# `if` that gives `s` or `s.remove(..)` copied the body table of the world.
script : Sim(b), U64, U64, List(Phys.Body) -> (Sim(b), Phys.Body)
script = |s, tick, spawned, handles| {
	s1 = if (tick == 1) room(s) else s
	kicked = if (tick % 90 == 45) handles.get((spawned + 3) % ball_cap) ?? none else none
	s2 = s1.drive(kicked, Kick({ ix: 1.0, iy: 6.0, iz: 0.0 }))
	if tick % ball_every == 1 {
		oldest = if (spawned >= ball_cap) handles.get(spawned % ball_cap) ?? none else none
		new_ball(s2.remove(oldest), spawned)
	} else {
		(s2, Phys.Body.make(0, 0))
	}
}

retire : Ball, U64 -> Ball
retire = |b, before| { ..b, gone: b.serial < before }

# Step 1 also fills the cosmetic world.
chips_from : W, U64 -> W
chips_from = |w, i|
	if i < chip_count {
		{ phys, balls: b, chips: c, contacts, sparks, lost, different, compared } = w
		{ opened, sim, reference, fx, mirror, handles, spawned } = phys
		x = i.to_f32() * 0.8 - 4.4
		(fx1, got) = fx.add(solid(Dynamic, Box({ hx: 0.17, hy: 0.17, hz: 0.17 }), x, 0.2))
		at = got ?? Phys.Body.make(0, 0)
		s = to_screen({ ..Phys.identity, x, y: 0.2 })
		chip : Chip
		chip = { at, x: s.x, y: s.y }
		(c1, _) = c.spawn(chip)
		chips_from({ phys: { opened, sim, reference, fx: fx1, mirror, handles, spawned }, balls: b, chips: c1, contacts, sparks, lost, different, compared }, i + 1)
	} else {
		w
	}

# `list` with `v` at `i`; past the end it is left out. `list.set(i, v) ?? list` would keep a
# second reference to the list, so that every write copied the whole list.
poke : List(a), U64, a -> List(a)
poke = |list, i, v|
	if i < list.len() {
		list.set(i, v) ?? []
	} else {
		list
	}

# A new ball every `ball_every` steps, the oldest goes; then every entity takes the pose of
# the view.
react : W, Game.Ctx({}) -> W
react = |w0, c| {
	w = if (c.tick == 1) chips_from({ ..w0, phys: fx_room(w0.phys) }, 0) else w0
	{ phys, balls: b, chips: ch, contacts, sparks, lost, different, compared } = w
	{ opened, sim, reference, fx, mirror, handles, spawned } = phys
	(sim1, body) = script(sim, c.tick, spawned, handles)
	(reference1, _) = script(reference, c.tick, spawned, handles)
	add = c.tick % ball_every == 1
	newest = if (add) body else handles.get(spawned % ball_cap) ?? body
	handles1 = poke(handles, spawned % ball_cap, newest)
	spawned1 = if (add) spawned + 1 else spawned
	oldest = if (spawned1 > ball_cap) spawned1 - ball_cap else 0
	retired = b.each(oldest, retire)
	ball : Ball
	ball = { at: body, serial: spawned, x: -100, y: -100, gone: !add }
	(grown, _) = retired.spawn(ball)
	b1 = Link.follow(grown, sim1)
	ch1 = Link.follow(ch, fx)
	{ phys: { opened, sim: sim1, reference: reference1, fx, mirror, handles: handles1, spawned: spawned1 }, balls: b1, chips: ch1, contacts, sparks, lost, different, compared }
}

fx_room : Worlds -> Worlds
fx_room = |p| {
	{ opened, sim, reference, fx, mirror, handles, spawned } = p
	{ opened, sim, reference, fx: room(fx), mirror, handles, spawned }
}

# A number of the events of a world, the same for two equal lists.
digest : Sim(b) -> U64
digest = |s|
	s.fold_events(
		0,
		|n, e|
			match e {
				Begin(p) => n.times_wrap(31).plus_wrap(1 + 7 * p.a.slot().to_u64() + 11 * p.b.slot().to_u64())
				End(p) => n.times_wrap(31).plus_wrap(2 + 7 * p.a.slot().to_u64() + 11 * p.b.slot().to_u64())
				Hit(p) => n.times_wrap(31).plus_wrap(3 + 7 * p.a.slot().to_u64() + 11 * p.b.slot().to_u64() + p.impulse.to_bits().to_u64())
			},
	)

same_pose : Sim(Port), Sim(Inline), List(Phys.Body), U64 -> Bool
same_pose = |a, b, handles, i|
	if i < handles.len() {
		body = handles.get(i) ?? Phys.Body.make(0, 0)
		p = a.pose(body) ?? Phys.identity
		q = b.pose(body) ?? Phys.identity
		p.x.to_bits() == q.x.to_bits() and p.y.to_bits() == q.y.to_bits() and p.qz.to_bits() == q.qz.to_bits() and same_pose(a, b, handles, i + 1)
	} else {
		True
	}

equal : Worlds -> Bool
equal = |p|
	p.sim.view_step() == p.reference.view_step()
		and (p.sim.hash(p.sim.view_step()) ?? 0) == (p.reference.hash(p.reference.view_step()) ?? 0)
		and digest(p.sim) == digest(p.reference)
		and same_pose(p.sim, p.reference, p.handles, 0)

physics : Loop.Physics(W, {}, Frame.Arrivals)
physics = {
	turn: |w, kind, mail| { ..w, phys: turned(w.phys, kind, mail) },
	ready: |w| {
		(phys, go) = ready(w.phys)
		({ ..w, phys }, go)
	},
	gate,
	seal: |w, pen, mail, events| {
		(phys, pen2, found) = sealed(w.phys, pen, mail, events)
		({ ..w, phys }, pen2, found)
	},
	react_contacts: |w, _, event|
		match event {
			Hit(_) => { ..w, contacts: w.contacts + 1 }
			_ => w
		},
	react_fx: |w, _, event|
		match event {
			Hit(_) => { ..w, sparks: w.sparks + 1 }
			_ => w
		},
	held: |w| w.phys.sim.held(),
}

turned : Worlds, [Vsync, Arrival(U32)], Frame.Arrivals -> Worlds
turned = |p, kind, mail| {
	{ opened, sim, reference, fx, mirror, handles, spawned } = p
	{ opened, sim: Link.turn(sim, kind, mail), reference: Link.turn(reference, kind, {}), fx: Link.turn(fx, kind, {}), mirror, handles, spawned }
}

ready : Worlds -> (Worlds, Bool)
ready = |p| {
	if !p.opened {
		(p, False)
	} else {
		{ opened, sim, reference, fx, mirror, handles, spawned } = p
		(sim1, go) = Link.ready(sim)
		({ opened, sim: sim1, reference, fx, mirror, handles, spawned }, go)
	}
}

# Gate both gameplay worlds and compare what they read.
gate : W, List(Phys.Event) -> (W, List(Phys.Event))
gate = |w, events| {
	{ phys, balls: b, chips: c, contacts, sparks, lost, different, compared } = w
	{ opened, sim, reference, fx, mirror, handles, spawned } = phys
	(sim1, found, dropped) = Link.gate(sim, events)
	(reference1, _) = reference.gate()
	next = { opened, sim: sim1, reference: reference1, fx, mirror, handles, spawned }
	wrong = if (equal(next)) different else different + 1
	({ phys: next, balls: b, chips: c, contacts, sparks, lost: if (dropped) lost + 1 else lost, different: wrong, compared: compared + 1 }, found)
}

# The mirrors of the balls, the seals, then the cosmetic world.
sealed : Worlds, Draw, Frame.Arrivals, List(Phys.Event) -> (Worlds, Draw, List(Phys.Event))
sealed = |p, pen, mail, events| {
	{ opened, sim, reference, fx, mirror, handles, spawned } = p
	(mirror1, fx1) = mirror.update(sim, fx, { layer: 1, mask: 1, report: True, take: dynamic_ball })
	(sim1, pen1) = Link.seal(sim, pen, mail)
	(reference1, _) = Link.seal(reference, {}, {})
	(fx2, pen2, found) = Link.fx(fx1, pen1, {}, events)
	({ opened, sim: sim1, reference: reference1, fx: fx2, mirror: mirror1, handles, spawned }, pen2, found)
}

dynamic_ball : Phys.Body, Phys.Shape -> Bool
dynamic_ball = |_, shape|
	match shape {
		Sphere(_) => True
		_ => False
	}

spec : Game.Spec(W, {})
spec = {
	step_ns: 16666667,
	max_steps: 4,
	stores: [Game.store("balls", balls), Game.store("chips", chips)],
	systems: [],
	huds: [
		Game.hud("contacts", |w| w.contacts),
		Game.hud("sparks", |w| w.sparks),
		Game.hud("lost", |w| w.lost),
		Game.hud("different", |w| w.different),
		Game.hud("compared", |w| w.compared),
	],
	react,
	merge: |a, _| a,
}

Model : { play : Loop.State(W, {}), note : Str }

frame_spec : Frame.Spec
frame_spec = { surface: "board", at: "play", labels: Game.labels(spec).map(|l| "game.${l}"), ui_every_ns: 250000000 }

phys_worker : Worker.Service
phys_worker = Worker.service(Service.name, Service.start, Service.step)

main = App.{ init!, view, game: Frame.loop(frame_spec, Lens.new(|m| m.play, |m, f| { ..m, play: f(m.play) }), frame_step, Loop.out), services: [phys_worker] }

start_of : Phys.Config, b -> Sim(b) where [b.caps : b -> Phys.Caps]
start_of = |c, backend| Sim.start(c, backend) ?? crash "the world does not take this config"

limits : List(U32)
limits = [64, 16]

init! : Str, Ctx(Model) => Model
init! = |_flags, ctx| {
	ctx.run!(|io| run!(io))
	ctx.run!(open!)
	{
		play: Loop.start(
			spec,
			{
				phys: {
					opened: False,
					sim: start_of(config, Port.new(0)),
					reference: start_of(config, Inline.new([])),
					fx: start_of(fx_config, Inline.new([])),
					mirror: Mirror.new(config.capacity),
					handles: List.repeat(Phys.Body.make(0, 0), ball_cap),
					spawned: 0,
				},
				balls: Store.with_capacity(ball_cap + 1),
				chips: Store.with_capacity(chip_count),
				contacts: 0,
				sparks: 0,
				lost: 0,
				different: 0,
				compared: 0,
			},
			Draw.new(65536 + Draw.instance_bytes(limits)),
		),
		note: "",
	}
}

# The load task of the physics: open the service, then start the world on its port.
open! : Io(Model) => Try({}, [Canceled])
open! = |io| {
	match Worker.open!(io, phys_worker, Service.start_bytes([])) {
		Ok(port) => io.write!(|m| on_open(m, Worker.port_id(port)))
		Err(e) => io.write!(|m| { ..m, note: Worker.message(e) })
	}
	Ok({})
}

on_open : Model, U32 -> Model
on_open = |m, port| {
	{ play, note } = m
	{ game, draw, contacts, effects, held } = play
	{ user, engine } = game
	{ phys, balls: b, chips: c, contacts: n, sparks, lost, different, compared } = user
	{ opened: _, sim: _, reference, fx, mirror, handles, spawned } = phys
	next = { opened: True, sim: start_of(config, Port.new(port)), reference, fx, mirror, handles, spawned }
	{ play: { game: { user: { phys: next, balls: b, chips: c, contacts: n, sparks, lost, different, compared }, engine }, draw, contacts, effects, held }, note }
}

frame_step : Loop.State(W, {}), Frame.Input -> Loop.State(W, {})
frame_step = |play, i| {
	s = Loop.advance(spec, physics, play, { now_ns: i.now_ns, turn: i.turn, mail: i.mail, first: {}, later: {}, size: { width: 800, height: 600 } })
	{ game, draw, contacts, effects, held } = s
	alpha = Game.alpha(game)
	d = draw.batch(game.user.balls, alpha, 64).batch(game.user.chips, alpha, 16).finish()
	{ game, draw: d, contacts, effects, held }
}

# A blue ball and an orange chip.
atlas_color : U32, F32, F32 -> U32
atlas_color = |cell, u, v| if (cell == 0) Sprites.disc(0x00FFB060, u, v) else Sprites.disc(0x003090F0, u, v)

# The GPU objects, then a new target at each resize.
scene! : Io(Model) => Try({}, GpuDevice.Error)
scene! = |io| {
	device = GpuDevice.open!(io)?
	render = Render.on(device)
	var $surface = device.target!("board")?
	atlas = Sprites.atlas(2, 16, atlas_color)
	texture = device.texture!({ width: atlas.width, height: atlas.height, format: Rgba8, usage: [Sampled], owner: App }, atlas.bytes)?
	sampler = device.sampler!({ filter: Linear, wrap: Clamp })?
	view_buffer = device.buffer!({ size: Sprites.view_bytes, usage: [Uniform], owner: App })?
	instances = device.buffer!({ size: Draw.instance_bytes(limits), usage: [Storage], owner: App })?
	pipeline = render.pipeline!(Sprites.shape(Screen))?
	group = render.bind_group!(pipeline, 0, [Buf(view_buffer, 0, 0), Buf(instances, 0, 0), Tex(texture), Samp(sampler)])?
	ready_scene = { target: $surface.id, pipeline: pipeline.id, group: group.id, view: view_buffer.id, instances: instances.id, cells: 2, clear: { r: 0.02, g: 0.02, b: 0.08, a: 1 } }
	io.write!(|m| { ..m, play: with_draw(m.play, |d| d.ready(ready_scene)) })
	while True {
		$surface = device.resized!($surface)?
		target = $surface.id
		io.write!(|m| { ..m, play: with_draw(m.play, |d| d.retarget(target)) })
	}
}

with_draw : Loop.State(W, {}), (Draw -> Draw) -> Loop.State(W, {})
with_draw = |play, f| {
	{ game, draw, contacts, effects, held } = play
	{ game, draw: f(draw), contacts, effects, held }
}

run! : Io(Model) => Try({}, [Canceled])
run! = |io|
	match scene!(io) {
		Ok({}) => Ok({})
		Err(Canceled) => Err(Canceled)
		Err(e) => {
			io.write!(|m| { ..m, note: GpuDevice.message(e) })
			Ok({})
		}
	}

number : Str, (Model -> Str) -> View(Model)
number = |label, f| Html.scope(label, text_of(f))

view : View(Model)
view =
	el(
		"main",
		[],
		[
			el("canvas", [attr("data-gpu", "board"), attr("style", "width: 800px; height: 600px; display: block")], []),
			el(
				"p",
				[attr("id", "hud")],
				[
					number("play.game.user.compared", |m| "compared ${m.play.game.user.compared.to_str()} "),
					number("play.game.user.different", |m| "different ${m.play.game.user.different.to_str()} "),
					number("play.game.user.lost", |m| "lost ${m.play.game.user.lost.to_str()} "),
					number("play.game.user.contacts", |m| "contacts ${m.play.game.user.contacts.to_str()} "),
					number("play.game.user.sparks", |m| "sparks ${m.play.game.user.sparks.to_str()} "),
					number("play.game.user.balls", |m| "balls ${m.play.game.user.balls.len().to_str()} "),
					number("play.game.user.compared", |m| "holds ${m.play.game.user.phys.sim.hold_count().to_str()} late ${m.play.game.user.phys.sim.late_count().to_str()} "),
					number("play.game.user.compared", |m| "mirrors ${m.play.game.user.phys.mirror.count().to_str()}"),
				],
			),
			el("p", [attr("id", "note")], [Html.scope("note", text_of(|m| m.note))]),
		],
	)
