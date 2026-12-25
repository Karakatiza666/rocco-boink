app [Model, main] {
	core: "../../.tmp/roc-boink/packages/core/main.roc",
	draw: "../../packages/draw/main.roc",
	fluid: "../../packages/fluid/main.roc",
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
import html.Html exposing [attr, el, text_of]
import rb.Store
import draw.Solid
import fluid.Sph
import math.Camera

# A dam break in a tank: a block of water particles of `fluid` (`Sph`) falls and flows on the
# GPU, and a red ball, a gameplay object on the CPU, sweeps through it as a sphere collider. The
# particles draw as spheres from the simulation's buffer with `Solid.stream`; nothing is read
# back.

# The tank is the fluid's box: from (0, 0, 0) to (width, height, depth), y up.
width : F32
width = 1.2

height : F32
height = 1.0

depth : F32
depth = 0.6

step_dt : F32
step_dt = 0.016666668

# The block of the dam: 8 by 12 by 11 particles at the left wall.
dam : Sph.Block
dam = { x: 0.03, y: 0.03, z: 0.05, nx: 8, ny: 12, nz: 11, vx: 0, vy: 0, vz: 0, jitter: 0.02, seed: 1 }

count : U32
count = 1056

config : Sph.Config
config = { ..Sph.config(count), bounds: { width, height, depth }, colliders: 1 }

ball_radius : F32
ball_radius = 0.13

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
		vx = if (x < 0.2 or x > width - 0.2) 0 - p.vx else p.vx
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
	Store.with_capacity3(8)
		.spawn3(part(hw, -0.02, hd, hw, 0.02, hd, 0xFF50_6070)).0
		.spawn3(part(0, 0.35, 0, 0.008, 0.35, 0.008, rim)).0
		.spawn3(part(width, 0.35, 0, 0.008, 0.35, 0.008, rim)).0
		.spawn3(part(0, 0.35, depth, 0.008, 0.35, 0.008, rim)).0
		.spawn3(part(width, 0.35, depth, 0.008, 0.35, 0.008, rim)).0
		.spawn3(part(hw, 0.7, 0, hw, 0.008, 0.008, rim)).0
}

balls : {} -> Store(Prop)
balls = |{}|
	Store.with_capacity3(1).spawn3({ x: 0.9, y: 0.12, z: 0.3, vx: -0.4, look: { mesh: Sphere, colour: 0xFF30_30E0, sx: ball_radius, sy: ball_radius, sz: ball_radius } }).0

# The limits of the two batches and one record for the particle stream.
limits : List(U32)
limits = [8, 1, 1]

camera : Camera.Camera
camera = Camera.look_at({ x: 0.6, y: 0.95, z: 2.1 }, { x: 0.6, y: 0.25, z: 0.3 })

Fluid : Sph(GpuDevice.Buffer, Encoder.Pipeline)

Water : [Loading, On({ fx : Fluid, pipeline : U64, poured : Bool })]

Play : { solid : Solid, water : Water, list : Encoder, tank : Store(Prop), balls : Store(Prop), size : { width : U32, height : U32 }, tick : U32 }

Model : { play : Play, note : Str }

frame_spec : Frame.Spec
frame_spec = { surface: "board", at: "play", labels: ["tick"], ui_every_ns: 250000000 }

main = App.{ init!, view, game: Frame.loop(frame_spec, Lens.new(|m| m.play, |m, f| { ..m, play: f(m.play) }), frame_step, out) }

init! : Str, Ctx(Model) => Model
init! = |_flags, ctx| {
	ctx.run!(|io| run!(io))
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
			{ solid: done, water: Loading, list: empty.padded(done.commands().drop_first(4)), tank: walls, balls: moved, size, tick: tick + 1 }
		}
		On(on) => {
			{ fx: sim, pipeline, poured } = on
			collided = moved.fold_poses3(1, sim.clear_colliders(), |s, b, _| collide(s, b))
			(filled, p1) = if (poured) (collided, empty) else collided.emit(empty, dam)
			(stepped, p2) = filled.step(p1, step_dt)
			pair = stepped.buffers()
			buffer = if (stepped.side() == A) pair.a.id else pair.b.id
			done = batched.stream({ pipeline, buffer, offset: 0, count: stepped.filled(), look: particle_look }).finish()
			p3 = p2.padded(done.commands().drop_first(4))
			{ solid: done, water: On({ fx: stepped, pipeline, poured: True }), list: p3, tank: walls, balls: moved, size, tick: tick + 1 }
		}
	}
}

out : Play -> Frame.Out
out = |play| {
	commands: play.list.bytes(),
	changed: 1,
	run: Continue,
	on_arrival: False,
}

# The GPU objects, then a new target and depth texture at each resize.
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
	scene = { target: $surface.id, depth: $depth.id, pipeline: pipeline.id, group: group.id, camera: camera_buffer.id, instances: instances.id, vertices: vertices.id, indices: indices.id, clear: { r: 0.08, g: 0.1, b: 0.14, a: 1 } }
	sim = match Sph.new!(device, Gpu.on(device), config, |b| b.id) {
		Ok(made) => made
		Err(Failed(e)) => return Err(e)
		Err(Refused(_)) => {
			io.write!(|m| { ..m, note: "fluid refused" })
			return Ok({})
		}
	}
	stream = render.pipeline!(Solid.stream_shape(Screen, { stride: 32, position: Xyz(0), rotation: NoRotation }))?
	size = { width: $surface.width, height: $surface.height }
	io.write!(|m| { ..m, play: { ..m.play, solid: m.play.solid.ready(scene), water: On({ fx: sim, pipeline: stream.id, poured: False }), size } })
	var $old = 0.U64
	while True {
		$surface = device.resized!($surface)?
		if $old != 0 {
			device.free!($old)
		}
		$old = $depth.id
		$depth = device.texture!({ width: $surface.width, height: $surface.height, format: Depth32, usage: [Target], owner: App }, [])?
		target = $surface.id
		depth_id = $depth.id
		next = { width: $surface.width, height: $surface.height }
		io.write!(|m| { ..m, play: { ..m.play, solid: m.play.solid.retarget(target, depth_id), size: next } })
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
