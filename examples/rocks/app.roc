app [Model, main] {
	core: "../../.tmp/roc-boink/packages/core/main.roc",
	draw: "../../packages/draw/main.roc",
	html: "../../.tmp/roc-boink/packages/html/main.roc",
	input: "../../packages/input/main.roc",
	math: "../../packages/math/main.roc",
	pf: platform "../../.tmp/roc-boink/platforms/web/main.roc",
	rb: "../../packages/core/main.roc",
}

import core.App
import core.Ctx
import core.Frame
import core.GpuDevice
import core.Io
import core.Lens
import core.Render
import core.View
import html.Html exposing [attr, el, on_click_with, text, text_of]
import rb.Game
import rb.Store
import input.Actions
import input.Mapper
import input.Source
import draw.Draw
import draw.Pen
import draw.Sprites
import math.Math

# The B0 game of rocconstein (README.md of this folder): a field of 10,000 rocks that drift and
# spin, and a turret at the center that fires a shot each fixed step (about 1,000 shots in the
# air). The rocks of a wave live 6 to 8 seconds; when the field is empty, the next wave starts.
# Space fires a ring of 32 shots (in one step only), the arrows turn the turret. Two paints draw
# the rocks and the shots with one instanced draw each.
# The button "break" turns on a wrong form in `react` (the store from before a wave kept in the
# world: one store copy per wave), for the test that the frame counters see it.

field_w : F32
field_w = 800

field_h : F32
field_h = 600

wave_size : U64
wave_size = 10000

Rock := { x : F32, y : F32, vx : F32, vy : F32, angle : F32, spin : F32, life : F32 }.{
	pose : Rock -> Store.Pose
	pose = |r| { x: r.x, y: r.y, angle: r.angle }

	alive : Rock -> Bool
	alive = |r| r.life > 0

	# Scalars in, scalars out: no list, no Str, no closure.
	step : Rock, Game.Ctx(Actions(Act)) -> Rock
	step = |r, c| { ..r, x: wrap(r.x + r.vx * c.dt, field_w), y: wrap(r.y + r.vy * c.dt, field_h), angle: r.angle + r.spin * c.dt, life: r.life - c.dt }

	draw : Rock, Pen, Store.Pose -> Pen
	draw = |_r, pen, at| pen.sprite(rock_sprite, at)
}

Shot := { x : F32, y : F32, vx : F32, vy : F32, ttl : F32 }.{
	pose : Shot -> Store.Pose
	pose = |s| { x: s.x, y: s.y, angle: 0 }

	alive : Shot -> Bool
	alive = |s| s.ttl > 0

	step : Shot, Game.Ctx(Actions(Act)) -> Shot
	step = |s, c| { ..s, x: s.x + s.vx * c.dt, y: s.y + s.vy * c.dt, ttl: s.ttl - c.dt }

	draw : Shot, Pen, Store.Pose -> Pen
	draw = |_s, pen, at| pen.sprite(shot_sprite, at)
}

# The actions of the game. `Turn` holds an axis value, so its index is below 8.
Act := [Turn, Fire].{
	index : Act -> U64
	index = |a|
		match a {
			Turn => 0
			Fire => 8
		}
}

# Space fires once a press; the arrows turn, the left one the other way.
bindings : List(Source.Context(Act))
bindings = [
	{
		name: "gameplay",
		priority: 0,
		on: True,
		bindings: [
			Source.bind(Fire, Key(Space), Pressed),
			Source.bind(Turn, Key(ArrowRight), Down),
			{ action: Turn, source: Key(ArrowLeft), mods: [Negate], trigger: Down },
		],
	},
]

# `old` and `broken`: the wrong form of the test only.
W : { rocks : Store(Rock), shots : Store(Shot), wave : U64, turret : F32, broken : Bool, old : Store(Rock) }

rock_sprite : Pen.Sprite
rock_sprite = Pen.sprite_of({ cell: 0, size: 10 })

shot_sprite : Pen.Sprite
shot_sprite = Pen.sprite_of({ cell: 1, size: 5 })

wrap : F32, F32 -> F32
wrap = |v, size| if (v < 0) v + size else if (v > size) v - size else v

rocks : Game.Lens(W, Store(Rock))
rocks = { get: |w| w.rocks, over: |w, f| { ..w, rocks: f(w.rocks) } }

shots : Game.Lens(W, Store(Shot))
shots = { get: |w| w.shots, over: |w, f| { ..w, shots: f(w.shots) } }

# A number from 0 to 1 for item `i` of wave `wave` and `salt`.
noise : U64, U64, U32 -> F32
noise = |wave, i, salt| {
	a = i.to_u32_wrap().times_wrap(2654435761).bitwise_xor(wave.to_u32_wrap().times_wrap(40503)).bitwise_xor(salt.times_wrap(0x9E3779B9))
	b = a.bitwise_xor(a.shr_zf_wrap(15)).times_wrap(2246822519)
	c = b.bitwise_xor(b.shr_zf_wrap(13)).times_wrap(3266489917)
	c.bitwise_xor(c.shr_zf_wrap(16)).shr_zf_wrap(8).to_f32() / 16777216
}

rock_of : U64, U64 -> Rock
rock_of = |wave, i| {
	heading = 6.2831853 * noise(wave, i, 1)
	speed = 20 + 60 * noise(wave, i, 2)
	{
		x: field_w * noise(wave, i, 3),
		y: field_h * noise(wave, i, 4),
		vx: speed * Math.cos(heading),
		vy: speed * Math.sin(heading),
		angle: 0,
		spin: 4 * noise(wave, i, 5) - 2,
		life: 6 + 2 * noise(wave, i, 6),
	}
}

shot_of : F32, F32 -> Shot
shot_of = |heading, ttl| {
	x: field_w / 2,
	y: field_h / 2,
	vx: 120 * Math.cos(heading),
	vy: 120 * Math.sin(heading),
	ttl,
}

# Once a step: turn and fire, and a new wave when the field is empty.
# `ring(w1, turret, 0)` and not `if fire ring(w1, ..) else w1`: a branch that gives back its
# input keeps that input alive, so the later writes of this step copy its stores.
react : W, Game.Ctx(Actions(Act)) -> W
react = |w0, c| {
	turret = w0.turret + c.input.axis1(Turn) * 3 * c.dt
	w1 = Game.spawn({ ..w0, turret }, shots, shot_of(turret + 0.05 * c.tick.to_f32(), 1000 * c.dt))
	shots_n = if (c.input.pressed(Fire)) 32 else 0
	w2 = ring(w1, turret, shots_n)
	if w2.rocks.len() > 0 {
		w2
	} else if w2.broken {
		# The wrong form: the store from before the wave is kept (for a compare), so the first
		# spawn of the wave finds it with two holders and copies it, once a wave.
		after = next_wave(spawn_rocks(w2, 0))
		{ ..after, old: w2.rocks }
	} else {
		next_wave(spawn_rocks(w2, 0))
	}
}

next_wave : W -> W
next_wave = |w| { ..w, wave: w.wave + 1 }

# Rocks `i` to `wave_size - 1` of the wave. Recursion, not a `while` over a `var` of the world:
# that form can keep the world from before the loop alive, and the spawns then copy the store.
spawn_rocks : W, U64 -> W
spawn_rocks = |w, i|
	if i < wave_size {
		wave = w.wave
		spawn_rocks(Game.spawn(w, rocks, rock_of(wave, i)), i + 1)
	} else {
		w
	}

# A ring of `n` shots around the turret.
ring : W, F32, U64 -> W
ring = |w, turret, n| ring_from(w, turret, n, 0)

ring_from : W, F32, U64, U64 -> W
ring_from = |w, turret, n, i|
	if i < n {
		ring_from(Game.spawn(w, shots, shot_of(turret + 6.2831853 * i.to_f32() / n.to_f32(), 3)), turret, n, i + 1)
	} else {
		w
	}

spec : Game.Spec(W, Actions(Act))
spec = {
	step_ns: 8333333,
	max_steps: 4,
	stores: [Game.store("rocks", rocks), Game.store("shots", shots)],
	systems: [Game.system(rocks, Rock.step), Game.system(shots, Shot.step)],
	huds: [Game.hud("wave", |w| w.wave)],
	react,
	merge: Actions.merge,
}

# The sprite limits of the two batches: rocks, then shots.
rock_limit : U32
rock_limit = 10000

shot_limit : U32
shot_limit = 2048

instance_bytes : U64
instance_bytes = Draw.instance_bytes([rock_limit, shot_limit])

# The game part of the model: the game, its draw and its input.
Play : { game : Game.State(W, Actions(Act)), draw : Draw, mapper : Mapper(Act), contexts : List(Source.Context(Act)) }

Model : { play : Play, note : Str }

frame_spec : Frame.Spec
frame_spec = { surface: "board", at: "play", labels: Game.labels(spec).map(|l| "game.${l}"), ui_every_ns: 250000000 }

main = App.{ init!, view, game: Frame.loop(frame_spec, Lens.new(|m| m.play, |m, f| { ..m, play: f(m.play) }), frame_step, out) }

init! : Str, Ctx(Model) => Model
init! = |_flags, ctx| {
	ctx.run!(|io| run!(io))
	{
		play: {
			game: Game.start(spec, { rocks: Store.with_capacity(wave_size), shots: Store.with_capacity(2048), wave: 0, turret: 0, broken: False, old: Store.with_capacity(0) }),
			draw: Draw.new(65536 + instance_bytes),
			mapper: Mapper.new({}),
			contexts: bindings,
		},
		note: "",
	}
}

# One frame: the fixed steps, then the draw at the pose between the last two steps.
frame_step : Play, Frame.Input -> Play
frame_step = |play, i| {
	{ game, draw, mapper, contexts } = play
	input = Mapper.eval(mapper, contexts, i.controls, i.now_ns)
	g = Game.step(spec, game, { now_ns: i.now_ns, first: input.first, later: input.later })
	alpha = Game.alpha(g)
	d = draw.begin({ width: 800, height: 600 }).batch(g.user.rocks, alpha, rock_limit).batch(g.user.shots, alpha, shot_limit).finish()
	{ game: g, draw: d, mapper: input.mapper, contexts }
}

out : Play -> Frame.Out
out = |play| {
	commands: play.draw.commands(),
	changed: Game.changed(play.game),
	run: Continue,
	on_arrival: False,
}

# A gray rock and a yellow shot.
atlas_color : U32, F32, F32 -> U32
atlas_color = |cell, u, v| if (cell == 0) Sprites.disc(0x00A0A0A0, u, v) else Sprites.disc(0x0040E0FF, u, v)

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
	instances = device.buffer!({ size: instance_bytes, usage: [Storage], owner: App })?
	pipeline = render.pipeline!(Sprites.shape(Screen))?
	group = render.bind_group!(pipeline, 0, [Buf(view_buffer, 0, 0), Buf(instances, 0, 0), Tex(texture), Samp(sampler)])?
	scene = { target: $surface.id, pipeline: pipeline.id, group: group.id, view: view_buffer.id, instances: instances.id, cells: 2, clear: { r: 0.02, g: 0.02, b: 0.08, a: 1 } }
	io.write!(|m| { ..m, play: { ..m.play, draw: m.play.draw.ready(scene) } })
	while True {
		$surface = device.resized!($surface)?
		target = $surface.id
		io.write!(|m| { ..m, play: { ..m.play, draw: m.play.draw.retarget(target) } })
	}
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

# A number of the HUD: a hole that reads the field at `label` alone.
number : Str, (Model -> Str) -> View(Model)
number = |label, f| Html.scope(label, text_of(f))

view : View(Model)
view =
	el(
		"main",
		[],
		[
			el("canvas", [attr("data-gpu", "board"), attr("tabindex", "0"), attr("style", "width: 800px; height: 600px; display: block")], []),
			el(
				"p",
				[attr("id", "hud")],
				[
					number("play.game.user.wave", |m| "wave ${m.play.game.user.wave.to_str()} "),
					number("play.game.user.rocks", |m| "rocks ${m.play.game.user.rocks.len().to_str()} "),
					number("play.game.user.shots", |m| "shots ${m.play.game.user.shots.len().to_str()}"),
				],
			),
			el("button", [attr("id", "break"), on_click_with(|m, _| { ..m, play: { ..m.play, game: { ..m.play.game, user: { ..m.play.game.user, broken: True } } } })], [text("break")]),
			el("p", [attr("id", "note")], [Html.scope("note", text_of(|m| m.note))]),
		],
	)
