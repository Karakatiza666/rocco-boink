app [Model, main] {
	core: "../../.tmp/roc-boink/packages/core/main.roc",
	draw: "../../packages/draw/main.roc",
	fx: "../../packages/particles/main.roc",
	html: "../../.tmp/roc-boink/packages/html/main.roc",
	math: "../../packages/math/main.roc",
	pf: platform "../../.tmp/roc-boink/platforms/web/main.roc",
	rb: "../../packages/core/main.roc",
}

import core.App
import core.Ctx
import core.Encoder
import core.Frame
import core.Gpu
import core.GpuDevice
import core.Io
import core.Lens
import core.Render
import core.View
import html.Html exposing [attr, el, text, text_of]
import rb.Store
import draw.Draw
import draw.Pen
import draw.Sprites
import fx.Particles
import math.Math

# A fountain of sparks over three balls that drift: the balls are sprites of draw and
# mirrors of an particles population, the sparks collide with them, with the walls and
# with each other on the GPU.

field_w : F32
field_w = 800

field_h : F32
field_h = 600

Ball := { x : F32, y : F32, vx : F32, vy : F32 }.{
	pose : Ball -> Store.Pose
	pose = |b| { x: b.x, y: b.y, angle: 0 }

	alive : Ball -> Bool
	alive = |_b| Bool.True

	draw : Ball, Pen, Store.Pose -> Pen
	draw = |_b, pen, at| pen.sprite(ball_sprite, at)

	move : Ball -> Ball
	move = |b| {
		x = b.x + b.vx * step_dt
		y = b.y + b.vy * step_dt
		{ x, y, vx: if (x < 100 or x > field_w - 100) 0 - b.vx else b.vx, vy: if (y < 250 or y > field_h - 60) 0 - b.vy else b.vy }
	}
}

ball_radius : F32
ball_radius = 40

ball_sprite : Pen.Sprite
ball_sprite = Pen.sprite_of({ cell: 0, size: 80 })

spark_sprite : Pen.Sprite
spark_sprite = Pen.sprite_of({ cell: 1, size: 6 })

step_dt : F32
step_dt = 0.016666668

config : Particles.Config
config = { ..Particles.config(8192), radius: 3, collide: Bool.True, bounce: 0.6, bounds: { width: field_w, height: field_h } }

Fx : Particles(GpuDevice.Buffer, Encoder.Pipeline)

Sparks : [Loading, On({ fx : Fx, scene : { target : U64, pipeline : U64, a : U64, b : U64 } })]

Play : { sprites : Draw, sparks : Sparks, list : Encoder, balls : Store(Ball), tick : U32 }

Model : { play : Play, note : Str }

frame_spec : Frame.Spec
frame_spec = { surface: "board", at: "play", labels: ["tick"], ui_every_ns: 250000000 }

main = App.{ init!, view, game: Frame.loop(frame_spec, Lens.new(|m| m.play, |m, f| { ..m, play: f(m.play) }), frame_step, out) }

init! : Str, Ctx(Model) => Model
init! = |_flags, ctx| {
	ctx.run!(|io| run!(io))
	balls = Store.with_capacity(3)
		.spawn({ x: 200, y: 420, vx: 50, vy: 30 }).0
		.spawn({ x: 420, y: 330, vx: -40, vy: 25 }).0
		.spawn({ x: 600, y: 460, vx: 30, vy: -35 }).0
	{
		play: { sprites: Draw.new(65536), sparks: Loading, list: Encoder.new({}), balls, tick: 0 },
		note: "",
	}
}

# The burst of one step: a fountain at the bottom that swings.
fountain : U32 -> Particles.Burst
fountain = |tick| {
	x: 400 + 250 * Math.sin(0.01 * tick.to_f32()),
	y: 590,
	angle: -1.5707964,
	spread: 0.35,
	speed_min: 300,
	speed_max: 460,
	ttl_min: 2,
	ttl_max: 3.5,
	sprite: spark_sprite,
	count: 48,
	seed: tick,
}

# One ball as a mirror of the sparks.
mirror_of : Fx, Ball -> Fx
mirror_of = |sim, b| sim.mirror_at({ x: b.x, y: b.y, r: ball_radius, vx: b.vx, vy: b.vy })

frame_step : Play, Frame.Input -> Play
frame_step = |play, _input| {
	{ sprites, sparks, list, balls, tick } = play
	moved = balls.each(0, |b, _| Ball.move(b))
	drawn = sprites.begin({ width: 800, height: 600 }).batch(moved, 1, 8).finish()
	empty = list.reset()
	match sparks {
		Loading => { sprites: drawn, sparks: Loading, list: empty.padded(drawn.commands().drop_first(4)), balls: moved, tick: tick + 1 }
		On(on) => {
			{ fx: sim, scene } = on
			mirrored = moved.fold_poses(1, sim.clear_mirrors(), |s, b, _| mirror_of(s, b))
			(emitted, p1) = mirrored.emit(empty, fountain(tick))
			(stepped, p2) = emitted.step(p1, step_dt)
			p3 = stepped.draw(p2.padded(drawn.commands().drop_first(4)), scene)
			{ sprites: drawn, sparks: On({ fx: stepped, scene }), list: p3, balls: moved, tick: tick + 1 }
		}
	}
}

out : Play -> Frame.Out
out = |play| {
	commands: play.list.bytes(),
	changed: 1,
	run: Continue,
	on_arrival: Bool.False,
}

atlas_color : U32, F32, F32 -> U32
atlas_color = |cell, u, v| if (cell == 0) Sprites.disc(0x00603020, u, v) else Sprites.disc(0x0040C0FF, u, v)

# The GPU objects, then a new target at each resize.
scene! : Io(Model) => Try({}, GpuDevice.Error)
scene! = |io| {
	device = GpuDevice.open!(io)?
	render = Render.on(device)
	var $surface = device.target!("board")?
	atlas = Sprites.atlas(2, 32, atlas_color)
	texture = device.texture!({ width: atlas.width, height: atlas.height, format: Rgba8, usage: [Sampled], owner: App }, atlas.bytes)?
	sampler = device.sampler!({ filter: Linear, wrap: Clamp })?
	view_buffer = device.buffer!({ size: Sprites.view_bytes, usage: [Uniform], owner: App })?
	instances = device.buffer!({ size: Draw.instance_bytes([8]), usage: [Storage], owner: App })?
	ball_pipeline = render.pipeline!(Sprites.shape(Screen))?
	ball_group = render.bind_group!(ball_pipeline, 0, [Buf(view_buffer, 0, 0), Buf(instances, 0, 0), Tex(texture), Samp(sampler)])?
	sim = match Particles.new!(device, Gpu.on(device), config, |b| b.id) {
		Ok(made) => made
		Err(Failed(e)) => return Err(e)
		Err(Refused(_)) => {
			io.write!(|m| { ..m, note: "particles refused" })
			return Ok({})
		}
	}
	spark_pipeline = render.pipeline!(Particles.shape(Screen))?
	buffers = sim.buffers()
	group_a = render.bind_group!(spark_pipeline, 0, [Buf(view_buffer, 0, 0), Buf(buffers.a.buf, 0, 0), Tex(texture), Samp(sampler)])?
	group_b = render.bind_group!(spark_pipeline, 0, [Buf(view_buffer, 0, 0), Buf(buffers.b.buf, 0, 0), Tex(texture), Samp(sampler)])?
	balls_scene = { target: $surface.id, pipeline: ball_pipeline.id, group: ball_group.id, view: view_buffer.id, instances: instances.id, cells: 2, clear: { r: 0.02, g: 0.02, b: 0.08, a: 1 } }
	sparks_scene = { target: $surface.id, pipeline: spark_pipeline.id, a: group_a.id, b: group_b.id }
	io.write!(|m| { ..m, play: { ..m.play, sprites: m.play.sprites.ready(balls_scene), sparks: On({ fx: sim, scene: sparks_scene }) } })
	while Bool.True {
		$surface = device.resized!($surface)?
		target = $surface.id
		io.write!(|m| { ..m, play: retarget(m.play, target) })
	}
}

retarget : Play, U64 -> Play
retarget = |play, target| {
	{ sprites, sparks, list, balls, tick } = play
	next = match sparks {
		Loading => Loading
		On(on) => On({ fx: on.fx, scene: { ..on.scene, target } })
	}
	{ sprites: sprites.retarget(target), sparks: next, list, balls, tick }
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

view : View(Model)
view =
	el(
		"main",
		[],
		[
			el("canvas", [attr("data-gpu", "board"), attr("tabindex", "0"), attr("style", "width: 800px; height: 600px; display: block")], []),
			el("p", [attr("id", "hud")], [Html.scope("play.tick", text_of(|m| "tick ${m.play.tick.to_str()}"))]),
			el("p", [attr("id", "note")], [Html.scope("note", text_of(|m| m.note))]),
		],
	)
