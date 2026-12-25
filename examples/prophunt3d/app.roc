app [Model, main] {
	core: "../../.tmp/roc-boink/packages/core/main.roc",
	cpu: "../../rb-phys-cpu/main.roc",
	draw: "../../rb-draw/main.roc",
	game: "../../rb-game/main.roc",
	html: "../../.tmp/roc-boink/packages/html/main.roc",
	hunt3: "hunt3/main.roc",
	input: "../../rb-input/main.roc",
	math: "../../rocco-math/main.roc",
	pf: platform "../../.tmp/roc-boink/platforms/web/main.roc",
	phys: "../../rb-phys/main.roc",
	rb: "../../rb-core/main.roc",
	worker: "../../rb-phys-worker/main.roc",
}

import core.App
import core.Ctx
import core.Encoder
import core.Frame
import core.GpuDevice
import core.Io
import core.Lens
import core.Render
import core.View
import core.Worker
import draw.Draw
import draw.Solid
import game.Link
import game.Loop
import html.Html exposing [attr, el, on_click_with, text, text_of]
import hunt3.Hunt3
import input.Actions
import input.Mapper
import input.Source
import phys.Phys
import phys.Sim
import rb.Game
import rb.Store
import worker.Port
import worker.Service

# Prop hunt in 3D: a room of static boxes, props, a hunter with mouse look and a hider bot, drawn
# by rb-draw `Solid` (see README.md). This row has the Local mode; Lockstep, Server and the
# effects world come later (the hooks are named in README.md).

# A body of the gameplay world as a lit mesh.
Thing := { at : Phys.Body, x : F32, y : F32, z : F32, qx : F32, qy : F32, qz : F32, qw : F32, look : Solid.Look }.{
	pose3 : Thing -> Store.Pose3
	pose3 = |t| { x: t.x, y: t.y, z: t.z, qx: t.qx, qy: t.qy, qz: t.qz, qw: t.qw }

	alive : Thing -> Bool
	alive = |_t| True

	body : Thing -> Phys.Body
	body = |t| t.at

	look : Thing -> Solid.Look
	look = |t| t.look

	follow : Thing, Phys.Pose -> Thing
	follow = |t, p| { ..t, x: p.x, y: p.y, z: p.z, qx: p.qx, qy: p.qy, qz: p.qz, qw: p.qw }
}

# The actions. `Walk` and `Look` hold axis values, so their indexes are below 8. `Drag` (the
# secondary button) is the chord of the look without the pointer lock.
Act := [Walk, Look, Drag, Jump, Fire, View].{
	index : Act -> U64
	index = |a|
		match a {
			Walk => 0
			Look => 1
			Drag => 8
			Jump => 9
			Fire => 10
			View => 11
		}
}

# W, A, S, D or the arrows walk; the mouse looks under the pointer lock (or with the secondary
# button held); Space jumps; the primary button or F (held) fires; V toggles the camera.
bindings : List(Source.Context(Act))
bindings = [
	{
		name: "hunter",
		priority: 0,
		on: True,
		bindings: [
			Source.bind(Walk, Key(KeyD), Down),
			{ action: Walk, source: Key(KeyA), mods: [Negate], trigger: Down },
			{ action: Walk, source: Key(KeyW), mods: [Swizzle], trigger: Down },
			{ action: Walk, source: Key(KeyS), mods: [Swizzle, Negate], trigger: Down },
			Source.bind(Walk, Key(ArrowRight), Down),
			{ action: Walk, source: Key(ArrowLeft), mods: [Negate], trigger: Down },
			{ action: Walk, source: Key(ArrowUp), mods: [Swizzle], trigger: Down },
			{ action: Walk, source: Key(ArrowDown), mods: [Swizzle, Negate], trigger: Down },
			Source.bind(Drag, Button(Secondary), Down),
			Source.bind(Look, MouseDelta, Chord(8)),
			Source.bind(Jump, Key(Space), Pressed),
			Source.bind(Fire, Button(Primary), Down),
			Source.bind(Fire, Key(KeyF), Down),
			Source.bind(View, Key(KeyV), Pressed),
		],
	},
	# On while the pointer lock holds the mouse (`frame_step` turns it on and off).
	{ name: "locked", priority: 1, on: False, bindings: [Source.bind(Look, MouseDelta, Down)] },
]

# The modes of this row. Lockstep and Server join here (row PH3Db).
Mode : [Menu, Local]

# The gameplay world and the frame's command list. The effects world joins here (row PH3Db).
Worlds : { port : U32, open : U64, armed : Bool, a : Sim(Port), list : Encoder }

# The match: the mode, the score, the look of the hunter and the camera.
Match : { mode : Mode, score : Hunt3.Score, yaw : F32, pitch : F32, view : [First, Third] }

Stats : { lost : U64, contacts : U64, looks : U64 }

W : { phys : Worlds, game : Match, stats : Stats, things : Store(Thing), me : Store(Thing), marks : Store(Thing), room : Store(Thing) }

things : Game.Lens(W, Store(Thing))
things = { get: |w| w.things, over: |w, f| { ..w, things: f(w.things) } }

me : Game.Lens(W, Store(Thing))
me = { get: |w| w.me, over: |w, f| { ..w, me: f(w.me) } }

marks : Game.Lens(W, Store(Thing))
marks = { get: |w| w.marks, over: |w, f| { ..w, marks: f(w.marks) } }

# The gameplay world: every pose and velocity in each result, 32 views for the shots, the hash
# of every step (for the lockstep compare of a later row).
config : Phys.Config
config = { ..Phys.config(64), keep: 32, hash_every: 1, events_cap: 128, asks_cap: 8, latency: Fixed(2), out: { poses: All, velocities: True } }

start_of : Phys.Config, b -> Sim(b) where [b.caps : b -> Phys.Caps]
start_of = |c, backend| Sim.start(c, backend) ?? crash "the world does not take this config"

# A handle that no body has: the hit marker follows no body.
none : Phys.Body
none = Phys.Body.make(0, 0xFFFFFFFF)

# Colours: r + g * 2^8 + b * 2^16 + a * 2^24.
colour_of : U64, Phys.Spec -> U32
colour_of = |slot, sp|
	if slot == 0 {
		0xFF50_6070
	} else if slot < 5 {
		0xFFA0_9080
	} else if slot == 5 {
		0xFF00_FF00
	} else if slot == 6 {
		0xFFFF_00FF
	} else if slot < 9 {
		0xFF30_5070
	} else if slot < Hunt3.room {
		0xFF70_7070
	} else if slot == Hunt3.room + 1 {
		0xFFE8_3838
	} else {
		match sp.shape {
			Sphere(_) => 0xFF60_88A0
			Capsule(_) => 0xFF30_60C0
			_ => 0xFF2B_5A8B
		}
	}

look_of : U64, Phys.Spec -> Solid.Look
look_of = |slot, sp| {
	colour = colour_of(slot, sp)
	match sp.shape {
		Sphere(s) => { mesh: Sphere, colour, sx: s.r, sy: s.r, sz: s.r }
		Capsule(c) => { mesh: Capsule, colour, sx: c.r, sy: c.half, sz: c.r }
		Box(b) => { mesh: Cube, colour, sx: b.hx, sy: b.hy, sz: b.hz }
		_ => { mesh: Cube, colour, sx: 0.5, sy: 0.5, sz: 0.5 }
	}
}

thing_of : U64 -> Thing
thing_of = |slot| {
	sp = Hunt3.specs.get(slot) ?? Hunt3.hider_spec
	p = sp.at
	{ at: Phys.Body.make(slot.to_u32_wrap(), 0), x: p.x, y: p.y, z: p.z, qx: p.qx, qy: p.qy, qz: p.qz, qw: p.qw, look: look_of(slot, sp) }
}

marker : Thing
marker = { at: none, x: 0, y: -50, z: 0, qx: 0, qy: 0, qz: 0, qw: 1, look: { mesh: Sphere, colour: 0xFF20_20FF, sx: 0.12, sy: 0.12, sz: 0.12 } }

# The entities of slots `from` up to `to`, except `skip`.
spawn_range : Store(Thing), U64, U64, U64 -> Store(Thing)
spawn_range = |s, slot, to, skip|
	if slot >= to {
		s
	} else if slot == skip {
		spawn_range(s, slot + 1, to, skip)
	} else {
		(s1, _) = s.spawn3(thing_of(slot))
		spawn_range(s1, slot + 1, to, skip)
	}

# The pad of the hunter: the walk keys along the look, the look after this step's mouse motion.
key_pad : Actions(Act), F32, F32 -> Hunt3.Pad
key_pad = |input, yaw0, pitch0| {
	walk = input.axis2(Walk)
	turn = input.axis2(Look)
	(yaw, pitch) = Hunt3.look(yaw0, pitch0, turn.x, turn.y)
	{ fwd: walk.y, side: walk.x, yaw, pitch, jump: input.pressed(Jump), fire: input.down(Fire), lock: False }
}

# Start the world of the mode, when the mode is picked and the port is open.
arm : W -> W
arm = |w| {
	{ phys, game: g, stats, things: t, me: m, marks: k, room } = w
	if phys.armed or g.mode == Menu or phys.open < 1 {
		return { phys, game: g, stats, things: t, me: m, marks: k, room }
	}
	{ port, open, armed: _, a: _, list } = phys
	(a, _) = Hunt3.arena(start_of(config, Port.new(port)))
	{ phys: { port, open, armed: True, a, list }, game: g, stats, things: t, me: m, marks: k, room }
}

set_port : W, U32 -> W
set_port = |w, id| {
	p = w.phys
	{ ..w, phys: { ..p, port: id, open: p.open + 1 } }
}

set_mode : W, Mode -> W
set_mode = |w, mode| if (w.game.mode == Menu) arm({ ..w, game: { ..w.game, mode } }) else w

# ---- the frame order (Loop.Physics)

Mail : { mail : Frame.Arrivals, readbacks : Frame.Arrivals }

physics : Loop.Physics(W, Actions(Act), Mail)
physics = {
	turn: turned,
	ready,
	gate,
	seal,
	react_contacts: |w, _, event|
		match event {
			Begin(_) => { ..w, stats: { ..w.stats, contacts: w.stats.contacts + 1 } }
			_ => w
		},
	react_fx: |w, _, _| w,
	held: |w| w.phys.a.held(),
}

# Start a turn: take the results, clear the command list.
turned : W, [Vsync, Arrival(U32)], Mail -> W
turned = |w, kind, mail| {
	{ phys, game: g, stats, things: t, me: m, marks: k, room } = w
	{ port, open, armed, a, list } = phys
	a1 = Link.turn(a, kind, mail.mail)
	{ phys: { port, open, armed, a: a1, list: list.reset() }, game: g, stats, things: t, me: m, marks: k, room }
}

ready : W -> (W, Bool)
ready = |w| {
	{ phys, game: g, stats, things: t, me: m, marks: k, room } = w
	if !phys.armed {
		return ({ phys, game: g, stats, things: t, me: m, marks: k, room }, False)
	}
	{ port, open, armed, a, list } = phys
	(a1, go) = Link.ready(a)
	({ phys: { port, open, armed, a: a1, list }, game: g, stats, things: t, me: m, marks: k, room }, go)
}

gate : W, List(Phys.Event) -> (W, List(Phys.Event))
gate = |w, events| {
	{ phys, game: g, stats, things: t, me: m, marks: k, room } = w
	{ port, open, armed, a, list } = phys
	(a1, found, dropped) = Link.gate(a, events)
	stats1 = { ..stats, lost: if (dropped) stats.lost + 1 else stats.lost }
	({ phys: { port, open, armed, a: a1, list }, game: g, stats: stats1, things: t, me: m, marks: k, room }, found)
}

# Once a step: the pads and the shot of the mode, the camera toggle, then the entities follow
# the view and the marker goes to a hit.
react : W, Game.Ctx(Actions(Act)) -> W
react = |w, c| {
	{ phys, game: g, stats, things: t, me: m, marks: k, room } = w
	(phys1, g1, stats1) =
		match g.mode {
			Local => local_step(phys, g, stats, c)
			Menu => (phys, g, stats)
		}
	shown = if (c.input.pressed(View)) toggle(g1.view) else g1.view
	t1 = Link.follow(t, phys1.a)
	m1 = Link.follow(m, phys1.a)
	k1 = if (g1.score.burst) k.each(g1.score, mark) else k
	{ phys: phys1, game: { ..g1, view: shown }, stats: stats1, things: t1, me: m1, marks: k1, room }
}

toggle : [First, Third] -> [First, Third]
toggle = |v|
	match v {
		First => Third
		Third => First
	}

mark : Thing, Hunt3.Score -> Thing
mark = |t, sc| {
	colour = if (sc.hit_found) 0xFF00_E0FF else 0xFF20_20FF
	{ ..t, x: sc.hit.x, y: sc.hit.y, z: sc.hit.z, look: { ..t.look, colour } }
}

local_step : Worlds, Match, Stats, Game.Ctx(Actions(Act)) -> (Worlds, Match, Stats)
local_step = |p, g, stats, c| {
	{ port, open, armed, a, list } = p
	{ mode, score, yaw, pitch, view: shown } = g
	pad = key_pad(c.input, yaw, pitch)
	bot = Hunt3.bot(a.now(), a, Hunt3.roles)
	(a1, score1) = Hunt3.play(a, Hunt3.roles, score, pad, bot)
	looks = if (pad.yaw != yaw or pad.pitch != pitch) stats.looks + 1 else stats.looks
	({ port, open, armed, a: a1, list }, { mode, score: score1, yaw: pad.yaw, pitch: pad.pitch, view: shown }, { ..stats, looks })
}

# The gameplay seal. The mirrors and the effects world join here (row PH3Db).
seal : W, Draw, Mail, List(Phys.Event) -> (W, Draw, List(Phys.Event))
seal = |w, pen, mail, events| {
	{ phys, game: g, stats, things: t, me: m, marks: k, room } = w
	{ port, open, armed, a, list } = phys
	(a1, list1) = Link.seal(a, list, mail.mail)
	({ phys: { port, open, armed, a: a1, list: list1 }, game: g, stats, things: t, me: m, marks: k, room }, pen, events)
}

hud_of : (Stats -> U64) -> (W -> U64)
hud_of = |f| |w| f(w.stats)

mode_code : Mode -> U64
mode_code = |mode|
	match mode {
		Menu => 0
		Local => 1
	}

view_code : [First, Third] -> U64
view_code = |v|
	match v {
		First => 1
		Third => 3
	}

spec : Game.Spec(W, Actions(Act))
spec = {
	step_ns: 16666667,
	max_steps: 4,
	stores: [Game.store3("things", things), Game.store3("me", me), Game.store3("marks", marks)],
	systems: [],
	huds: [
		Game.hud("mode", |w| mode_code(w.game.mode)),
		Game.hud("steps", |w| w.phys.a.now()),
		Game.hud("found", |w| w.game.score.found),
		Game.hud("wrong", |w| w.game.score.wrong),
		Game.hud("shots", |w| w.game.score.shots),
		Game.hud("hp", |w| w.game.score.hunter_hp),
		Game.hud("rounds", |w| w.game.score.rounds),
		Game.hud("view", |w| view_code(w.game.view)),
		Game.hud("lost", hud_of(|s| s.lost)),
		Game.hud("holds", |w| w.phys.a.hold_count()),
		Game.hud("contacts", hud_of(|s| s.contacts)),
		Game.hud("looks", hud_of(|s| s.looks)),
	],
	react,
	merge: Actions.merge,
}

# The batch limits of `Solid`: the room, the props and the hider, the hit marker, the hunter.
limits : List(U32)
limits = [16, 40, 1, 1]

# The sun from above and behind the hunter's start, so the faces toward the start are lit.
light : Solid.Light
light = { ..Solid.sun, toward: { x: 0.3, y: 1.0, z: -0.6 } }

# The game part of the model: the loop, the input beside it, the 3D drawing and the target size.
Play : { loop : Loop.State(W, Actions(Act)), mapper : Mapper(Act), contexts : List(Source.Context(Act)), solid : Solid, size : { width : U32, height : U32 } }

Model : { play : Play, note : Str }

frame_spec : Frame.Spec
frame_spec = { surface: "board", at: "play", labels: Game.labels(spec).map(|l| "loop.game.${l}"), ui_every_ns: 250000000 }

phys_worker : Worker.Service
phys_worker = Worker.service(Service.name, Service.start, Service.step)

main = App.{ init!, view, game: Frame.loop(frame_spec, Lens.new(|m| m.play, |m, f| { ..m, play: f(m.play) }), frame_step, out), services: [phys_worker] }

init! : Str, Ctx(Model) => Model
init! = |_flags, ctx| {
	ctx.run!(|io| run!(io))
	ctx.run!(open!)
	hunter = Hunt3.roles.hunter.slot().to_u64()
	user = {
		phys: { port: 0, open: 0, armed: False, a: start_of(config, Port.new(0)), list: Encoder.new({}) },
		game: { mode: Menu, score: Hunt3.start_score, yaw: 0, pitch: 0, view: First },
		stats: { lost: 0, contacts: 0, looks: 0 },
		things: spawn_range(Store.with_capacity3(40), Hunt3.room, Hunt3.specs.len(), hunter),
		me: spawn_range(Store.with_capacity3(1), hunter, hunter + 1, 0),
		marks: Store.with_capacity3(1).spawn3(marker).0,
		room: spawn_range(Store.with_capacity3(Hunt3.room), 0, Hunt3.room, Hunt3.room),
	}
	{
		play: {
			loop: Loop.start(spec, user, Draw.new(256)),
			mapper: Mapper.new({}),
			contexts: bindings,
			solid: Solid.new(65536 + Solid.instance_bytes(limits)),
			size: { width: 800, height: 600 },
		},
		note: "",
	}
}

# The load task of the gameplay world: open its service.
open! : Io(Model) => Try({}, [Canceled])
open! = |io| {
	match Worker.open!(io, phys_worker, Service.start_bytes([])) {
		Ok(port) => io.write!(|m| with_user(m, |w| arm(set_port(w, Worker.port_id(port)))))
		Err(e) => io.write!(|m| { ..m, note: Worker.message(e) })
	}
	Ok({})
}

with_user : Model, (W -> W) -> Model
with_user = |m, f| {
	{ play, note } = m
	{ loop, mapper, contexts, solid, size } = play
	{ game, draw, contacts, effects, held } = loop
	{ user, engine } = game
	{ play: { loop: { game: { user: f(user), engine }, draw, contacts, effects, held }, mapper, contexts, solid, size }, note }
}

with_solid : Model, (Solid -> Solid), { width : U32, height : U32 } -> Model
with_solid = |m, f, size| {
	{ play, note } = m
	{ loop, mapper, contexts, solid, size: _ } = play
	{ play: { loop, mapper, contexts, solid: f(solid), size }, note }
}

# The "locked" context is on while the pointer lock holds the mouse. The fallback of `set` names
# no list: one that names `contexts` copies the list at each write (SETFIX).
lock_contexts : List(Source.Context(Act)), Bool -> List(Source.Context(Act))
lock_contexts = |contexts, locked|
	match contexts.get(1) {
		Ok(c) => if (c.on == locked) contexts else contexts.set(1, { ..c, on: locked }) ?? []
		Err(_) => contexts
	}

# The interpolated pose of the hunter, for the camera.
hunter_pose : Store(Thing), F32 -> Phys.Pose
hunter_pose = |s, alpha| s.fold_poses3(alpha, Phys.identity, |_, _, p| p)

# One frame: input, fixed steps, the 3D draw; the list is the posts, then the draw.
frame_step : Play, Frame.Input -> Play
frame_step = |play, i| {
	{ loop, mapper, contexts, solid, size } = play
	contexts1 = lock_contexts(contexts, i.controls.pointer_locked())
	input = Mapper.eval(mapper, contexts1, i.controls, i.now_ns)
	s = Loop.advance(spec, physics, loop, { now_ns: i.now_ns, turn: i.turn, mail: { mail: i.mail, readbacks: i.readbacks }, first: input.first, later: input.later, size })
	{ game, draw, contacts, effects, held } = s
	alpha = Game.alpha(game)
	{ user, engine } = game
	{ phys, game: g, stats, things: t, me: m, marks: k, room } = user
	camera = Hunt3.camera(hunter_pose(m, alpha), g.yaw, g.pitch, g.view)
	drawn = solid.begin(camera, size, light).quiet(i.turn != Vsync).batch(room, alpha, 16).batch(t, alpha, 40).batch(k, alpha, 1)
	third = g.view == Third
	all = if (third) drawn.batch(m, alpha, 1) else drawn
	d = all.finish()
	{ port, open, armed, a, list } = phys
	list1 = list.padded(d.commands().drop_first(4))
	user1 = { phys: { port, open, armed, a, list: list1 }, game: g, stats, things: t, me: m, marks: k, room }
	{ loop: { game: { user: user1, engine }, draw, contacts, effects, held }, mapper: input.mapper, contexts: contexts1, solid: d, size }
}

out : Play -> Frame.Out
out = |play| {
	commands: play.loop.game.user.phys.list.bytes(),
	changed: Game.changed(play.loop.game),
	run: Continue,
	on_arrival: play.loop.held,
}

# The GPU objects, then a new target and depth texture at each resize. The depth texture of the
# size before is freed at the next resize, so no list of a frame names a freed texture.
scene! : Io(Model) => Try({}, GpuDevice.Error)
scene! = |io| {
	device = GpuDevice.open!(io)?
	render = Render.on(device)
	var $surface = device.target!("board")?
	meshes = Solid.meshes({})
	vertices = device.upload!({ usage: [Vertex], owner: App }, meshes.vertices)?
	indices = device.upload!({ usage: [Index], owner: App }, meshes.indices)?
	camera_buffer = device.buffer!({ size: Solid.camera_bytes, usage: [Uniform], owner: App })?
	instances = device.buffer!({ size: Solid.instance_bytes(limits), usage: [Vertex], owner: App })?
	pipeline = render.pipeline!(Solid.shape(Screen))?
	group = render.bind_group!(pipeline, 0, [Buf(camera_buffer, 0, 0)])?
	var $depth = device.texture!({ width: $surface.width, height: $surface.height, format: Depth32, usage: [Target], owner: App }, [])?
	scene = { target: $surface.id, depth: $depth.id, pipeline: pipeline.id, group: group.id, camera: camera_buffer.id, instances: instances.id, vertices: vertices.id, indices: indices.id, clear: { r: 0.55, g: 0.7, b: 0.9, a: 1 } }
	size = { width: $surface.width, height: $surface.height }
	io.write!(|m| with_solid(m, |sd| sd.ready(scene), size))
	var $old = 0.U64
	while True {
		$surface = device.resized!($surface)?
		if $old != 0 {
			device.free!($old)
		}
		$old = $depth.id
		$depth = device.texture!({ width: $surface.width, height: $surface.height, format: Depth32, usage: [Target], owner: App }, [])?
		target = $surface.id
		depth = $depth.id
		next = { width: $surface.width, height: $surface.height }
		io.write!(|m| with_solid(m, |sd| sd.retarget(target, depth), next))
	}
}

run! : Io(Model) => Try({}, [Canceled])
run! = |io|
	match scene!(io) {
		Ok({}) => Ok({})
		Err(Canceled) => Err(Canceled)
		Err(e) => {
			io.write!(|m| { ..m, note: "no GPU: ${GpuDevice.message(e)}" })
			Ok({})
		}
	}

number : Str, (Model -> Str) -> View(Model)
number = |label, f| Html.scope("play.loop.game.user.${label}", text_of(f))

pick : Str, Mode -> View(Model)
pick = |id, mode| el("button", [attr("id", id), on_click_with(|m, _| with_user(m, |w| set_mode(w, mode)))], [text(id)])

view : View(Model)
view =
	el(
		"main",
		[],
		[
			el("div", [], [pick("local", Local)]),
			el(
				"div",
				[attr("style", "position: relative; width: 800px; height: 600px")],
				[
					el("canvas", [attr("data-gpu", "board"), attr("tabindex", "0"), attr("style", "width: 800px; height: 600px; display: block"), Html.on_pointer_down({ capture: False, lock: True, samples: False }, |_, m| m)], []),
					el("div", [attr("id", "crosshair"), attr("style", "position: absolute; left: 50%; top: 50%; transform: translate(-50%, -50%); color: white; font: 20px monospace; pointer-events: none")], [text("+")]),
				],
			),
			el(
				"p",
				[attr("id", "hud")],
				[
					number("mode", |m| "mode ${mode_code(m.play.loop.game.user.game.mode).to_str()} "),
					number("steps", |m| "steps ${m.play.loop.game.user.phys.a.now().to_str()} "),
					number("found", |m| "found ${m.play.loop.game.user.game.score.found.to_str()} "),
					number("wrong", |m| "wrong ${m.play.loop.game.user.game.score.wrong.to_str()} "),
					number("shots", |m| "shots ${m.play.loop.game.user.game.score.shots.to_str()} "),
					number("hp", |m| "hp ${m.play.loop.game.user.game.score.hunter_hp.to_str()} "),
					number("rounds", |m| "rounds ${m.play.loop.game.user.game.score.rounds.to_str()} "),
					number("view", |m| "view ${view_code(m.play.loop.game.user.game.view).to_str()} "),
					number("lost", |m| "lost ${m.play.loop.game.user.stats.lost.to_str()} "),
					number("holds", |m| "holds ${m.play.loop.game.user.phys.a.hold_count().to_str()} "),
					number("contacts", |m| "contacts ${m.play.loop.game.user.stats.contacts.to_str()} "),
					number("looks", |m| "looks ${m.play.loop.game.user.stats.looks.to_str()}"),
				],
			),
			el("p", [attr("id", "note")], [Html.scope("note", text_of(|m| m.note))]),
		],
	)
