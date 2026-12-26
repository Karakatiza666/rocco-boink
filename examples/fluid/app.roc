app [Model, main] {
	core: "../../.tmp/roc-boink/packages/core/main.roc",
	draw: "../../packages/draw/main.roc",
	fluid: "../../packages/fluid/main.roc",
	html: "../../.tmp/roc-boink/packages/html/main.roc",
	math: "../../packages/math/main.roc",
	pf: platform "../../.tmp/roc-boink/platforms/web/main.roc",
	rb: "../../packages/core/main.roc",
	rocco: "../../.tmp/rocco/main.roc",
}

import core.App
import core.Ctx
import core.Encoder
import core.Frame
import core.Gpu
import core.GpuDevice
import core.Io
import core.Lens
import core.View
import html.Html exposing [attr, el, text_of]
import rb.Store
import draw.Solid
import fluid.Sph
import math.Camera
import rocco.RoccoFrame
import rocco.RoccoGpu

# A dam break in a tank: a block of water particles of `fluid` (`Sph`) falls and flows on the
# GPU, and a red ball, a gameplay object on the CPU, sweeps through it as a sphere collider. The
# particles draw as spheres from the simulation's buffer with `Solid.stream`; nothing is read
# back.

# The size of the tank, the ball and the view, as a factor of a tank of 1.2 by 1.0 by 0.6. The
# particles keep their size, so a larger tank holds more of them.
scale : F32
scale = 1.62

# The tank is the fluid's box: from (0, 0, 0) to (width, height, depth), y up.
width : F32
width = 1.2 * scale

height : F32
height = 1.0 * scale

depth : F32
depth = 0.6 * scale

step_dt : F32
step_dt = 0.016666668

# The block of the dam: 13 by 19 by 18 particles at the left wall.
dam : Sph.Block
dam = { x: 0.03, y: 0.03, z: 0.05, nx: 13, ny: 19, nz: 18, vx: 0, vy: 0, vz: 0, jitter: 0.02, seed: 1 }

count : U32
count = 4446

config : Sph.Config
config = { ..Sph.config(count), bounds: { width, height, depth }, colliders: 1 }

ball_radius : F32
ball_radius = 0.13 * scale

particle_look : Solid.Look
particle_look = { mesh: Sphere, colour: 0xFFFF_9020, sx: 0.026, sy: 0.026, sz: 0.026 }

# A static part of the tank, or the ball.
Prop := { x : F32, y : F32, z : F32, vx : F32, look : Solid.Look }.{
	pose3 : Prop -> Store.Pose3
	pose3 = |p| { x: p.x, y: p.y, z: p.z, qx: 0, qy: 0, qz: 0, qw: 1 }

	alive : Prop -> Bool
	alive = |_p| True

	look : Prop -> Solid.Look
	look = |p| p.look

	move : Prop -> Prop
	move = |p| {
		x = p.x + p.vx * step_dt
		vx = if (x < 0.2 * scale or x > width - 0.2 * scale) 0 - p.vx else p.vx
		{ ..p, x, vx }
	}
}

part : F32, F32, F32, F32, F32, F32, U32 -> Prop
part = |x, y, z, sx, sy, sz, colour| { x, y, z, vx: 0, look: { mesh: Cube, colour, sx, sy, sz } }

# The floor, four posts at the corners and the two rails at the back top.
tank : {} -> Store(Prop)
tank = |{}| {
	hw = width / 2
	hd = depth / 2
	rim = 0xFF70_7070
	post = 0.35 * scale
	thin = 0.008 * scale
	Store.with_capacity3(8)
		.spawn3(part(hw, -0.02 * scale, hd, hw, 0.02 * scale, hd, 0xFF50_6070)).0
		.spawn3(part(0, post, 0, thin, post, thin, rim)).0
		.spawn3(part(width, post, 0, thin, post, thin, rim)).0
		.spawn3(part(0, post, depth, thin, post, thin, rim)).0
		.spawn3(part(width, post, depth, thin, post, thin, rim)).0
		.spawn3(part(hw, 0.7 * scale, 0, hw, thin, thin, rim)).0
}

balls : {} -> Store(Prop)
balls = |{}|
	Store.with_capacity3(1).spawn3({ x: 0.9 * scale, y: 0.12 * scale, z: 0.3 * scale, vx: -0.4 * scale, look: { mesh: Sphere, colour: 0xFF30_30E0, sx: ball_radius, sy: ball_radius, sz: ball_radius } }).0

# The limits of the two batches and one record for the particle stream.
limits : List(U32)
limits = [8, 1, 1]

camera : Camera.Camera
camera = Camera.look_at({ x: 0.6 * scale, y: 0.95 * scale, z: 2.1 * scale }, { x: 0.6 * scale, y: 0.25 * scale, z: 0.3 * scale })

Fluid : Sph(GpuDevice.Buffer, Encoder.Pipeline)

Water : [Loading, On({ fx : Fluid, pipeline : U64, poured : Bool })]

Play : { solid : Solid, water : Water, list : Encoder, tank : Store(Prop), balls : Store(Prop), size : { width : U32, height : U32 }, tick : U32 }

Model : { play : Play, note : Str }

frame_spec : Frame.Spec
frame_spec = RoccoFrame.spec("board", "play", ["tick"])

main = App.{ init!, view, game: Frame.loop(frame_spec, Lens.new(|m| m.play, |m, f| { ..m, play: f(m.play) }), frame_step, out) }

init! : Str, Ctx(Model) => Model
init! = |_flags, ctx| {
	ctx.run!(|io| RoccoGpu.run!(io, scene!, |m, note| { ..m, note }))
	{
		play: {
			solid: Solid.new(65536 + Solid.instance_bytes(limits)),
			water: Loading,
			list: Encoder.new({}),
			tank: tank({}),
			balls: balls({}),
			size: { width: 800, height: 600 },
			tick: 0,
		},
		note: "",
	}
}

# The ball as a sphere collider of the fluid.
collide : Fluid, Prop -> Fluid
collide = |sim, b| sim.sphere({ x: b.x, y: b.y, z: b.z, r: ball_radius, vx: b.vx, vy: 0, vz: 0 })

# One frame: move the ball, step the fluid, then draw the tank, the ball and the particles. The
# compute passes come first in the list, then the render pass.
frame_step : Play, Frame.Input -> Play
frame_step = |play, _input| {
	{ solid, water, list, tank: walls, balls: moving, size, tick } = play
	moved = moving.each(0, |b, _| Prop.move(b))
	batched = solid.begin(camera, size, Solid.sun).batch(walls, 1, 8).batch(moved, 1, 1)
	empty = list.reset()
	match water {
		Loading => {
			done = batched.finish()
			{ solid: done, water: Loading, list: RoccoFrame.commands(empty, done), tank: walls, balls: moved, size, tick: tick + 1 }
		}
		On(on) => {
			{ fx: sim, pipeline, poured } = on
			collided = moved.fold_poses3(1, sim.clear_colliders(), |s, b, _| collide(s, b))
			(filled, p1) = if (poured) (collided, empty) else collided.emit(empty, dam)
			(stepped, p2) = filled.step(p1, step_dt)
			pair = stepped.buffers()
			buffer = if (stepped.side() == A) pair.a.id else pair.b.id
			done = batched.stream({ pipeline, buffer, offset: 0, count: stepped.filled(), look: particle_look }).finish()
			p3 = RoccoFrame.commands(p2, done)
			{ solid: done, water: On({ fx: stepped, pipeline, poured: True }), list: p3, tank: walls, balls: moved, size, tick: tick + 1 }
		}
	}
}

out : Play -> Frame.Out
out = |play| RoccoFrame.out(play.list.bytes(), 1, False)

# The GPU objects, then a new target and depth texture at each resize.
scene! : Io(Model) => Try({}, GpuDevice.Error)
scene! = |io| {
	screen = RoccoGpu.open!(io, "board")?
	{ device, render, surface: _, size } = screen
	{ scene, camera: _ } = RoccoGpu.solid!(screen, { limits, clear: { r: 0.08, g: 0.1, b: 0.14, a: 1 } })?
	sim = match Sph.new!(device, Gpu.on(device), config, |b| b.id) {
		Ok(made) => made
		Err(Failed(e)) => return Err(e)
		Err(Refused(_)) => {
			io.write!(|m| { ..m, note: "fluid refused" })
			return Ok({})
		}
	}
	stream = render.pipeline!(Solid.stream_shape(Screen, { stride: 32, position: Xyz(0), rotation: NoRotation }))?
	io.write!(|m| { ..m, play: { ..m.play, solid: m.play.solid.ready(scene), water: On({ fx: sim, pipeline: stream.id, poured: False }), size } })
	RoccoGpu.follow_solid!(io, screen, scene, |m, t| { ..m, play: { ..m.play, solid: m.play.solid.retarget(t.target, t.depth), size: t.size } })
}

view : View(Model)
view =
	el(
		"main",
		[],
		[
			el("canvas", [attr("data-gpu", "board"), attr("style", "width: 800px; height: 600px; display: block")], []),
			el("p", [attr("id", "hud")], [Html.scope("play.tick", text_of(|m| "tick ${m.play.tick.to_str()}"))]),
			el("p", [attr("id", "note")], [Html.scope("note", text_of(|m| m.note))]),
		],
	)
