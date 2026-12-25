app [Model, main] {
	cloth: "../../packages/cloth/main.roc",
	core: "../../.tmp/roc-boink/packages/core/main.roc",
	cpu: "../../packages/phys-cpu/main.roc",
	draw: "../../packages/draw/main.roc",
	html: "../../.tmp/roc-boink/packages/html/main.roc",
	math: "../../packages/math/main.roc",
	pf: platform "../../.tmp/roc-boink/platforms/web/main.roc",
	phys: "../../packages/phys/main.roc",
	rb: "../../packages/core/main.roc",
}

import cloth.Cloth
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
import cpu.Inline
import html.Html exposing [attr, el, text_of]
import draw.Solid
import math.Camera
import math.Math
import phys.Phys
import phys.Sim
import rb.Store

# A curtain of `cloth` in a 3D scene (README.md of this folder): pinned at the top, moved
# by a gusty wind, and pushed by a ball. The ball is a kinematic body of an `phys` world;
# the cloth mirrors it each step (`Cloth.mirror_all`). The cloth steps on the GPU, and
# `Solid.mesh_stream` draws its position and normal buffers. One step a frame.

step_dt : F32
step_dt = 0.016666668

# 32 by 24 vertices, 0.1 apart, the top at y = 2.6, held at every fourth top vertex and at
# the last one.
config : Cloth.Config
config = {
	..Cloth.config(32, 24),
	origin: { x: -1.55, y: 2.6, z: 0 },
	pins: [0, 4, 8, 12, 16, 20, 24, 28, 31],
	substeps: 8,
	ground: Ground(0),
}

ball_radius : F32
ball_radius = 0.4

ball_shape : Phys.Shape
ball_shape = Sphere({ r: ball_radius })

# Where the ball is at step `tick`: it swings across the curtain and through it.
ball_at : U32 -> Phys.Pose
ball_at = |tick| {
	t = tick.to_f32() * step_dt
	{ ..Phys.identity, x: 1.1 * Math.sin(0.9 * t), y: 1.1, z: 0.8 * Math.sin(1.7 * t) }
}

# The wind of step `tick`, toward +z with gusts and a little sideways.
wind_at : U32 -> { x : F32, y : F32, z : F32 }
wind_at = |tick| {
	t = tick.to_f32() * step_dt
	{ x: 1.5 * Math.sin(0.6 * t), y: 0, z: 2.5 + 2 * Math.sin(2.3 * t) }
}

Prop := { x : F32, y : F32, z : F32, look : Solid.Look }.{
	pose3 : Prop -> Store.Pose3
	pose3 = |p| { x: p.x, y: p.y, z: p.z, qx: 0, qy: 0, qz: 0, qw: 1 }

	alive : Prop -> Bool
	alive = |_p| True

	look : Prop -> Solid.Look
	look = |p| p.look

	at : Prop, Phys.Pose -> Prop
	at = |p, to| { x: to.x, y: to.y, z: to.z, look: p.look }
}

floor_look : Solid.Look
floor_look = { mesh: Plane, colour: 0xFF70_6050, sx: 6, sy: 1, sz: 6 }

ball_look : Solid.Look
ball_look = { mesh: Sphere, colour: 0xFF30_D040, sx: ball_radius, sy: ball_radius, sz: ball_radius }

# The curtain: red.
cloth_colour : U32
cloth_colour = 0xFF30_30D0

# The instance limits of the floor and ball batches, then one record for the curtain.
limits : List(U32)
limits = [1, 1, 1]

camera : Camera.Camera
camera = Camera.look_at({ x: 0, y: 1.6, z: 5.5 }, { x: 0, y: 1.3, z: 0 })

Fx : Cloth(GpuDevice.Buffer, Encoder.Pipeline)

# The load task makes the cloth; the first frame after it writes the first positions
# (`placed`). One variant for both states: with a second variant of the same payload, the
# compiler keeps the lists of the cloth shared, and each step allocates.
Drape : [Loading, On(Curtain)]

Curtain : { fx : Fx, pipeline : U64, indices : U64, count : U32, placed : Bool }

Play : {
	solid : Solid,
	list : Encoder,
	drape : Drape,
	world : Sim(Inline),
	bodies : List((Phys.Body, Phys.Shape)),
	floor : Store(Prop),
	ball : Store(Prop),
	size : { width : U32, height : U32 },
	tick : U32,
}

Model : { play : Play, note : Str }

frame_spec : Frame.Spec
frame_spec = { surface: "board", at: "play", labels: ["tick"], ui_every_ns: 250000000 }

main = App.{ init!, view, game: Frame.loop(frame_spec, Lens.new(|m| m.play, |m, f| { ..m, play: f(m.play) }), frame_step, out) }

# The world of the ball: one kinematic body.
start_world : {} -> (Sim(Inline), Phys.Body)
start_world = |{}| {
	world = Sim.start(Phys.config(4), Inline.new([])) ?? crash "the world does not take this config"
	(with_ball, added) = world.add({ kind: Kinematic, shape: ball_shape, material: 0, layer: 1, mask: 1, report: False, bullet: False, at: ball_at(0) })
	(with_ball, added ?? crash "no room for the ball")
}

init! : Str, Ctx(Model) => Model
init! = |_flags, ctx| {
	ctx.run!(|io| run!(io))
	(world, body) = start_world({})
	start = ball_at(0)
	{
		play: {
			solid: Solid.new(4096 + Solid.instance_bytes(limits)),
			list: Encoder.new({}),
			drape: Loading,
			world,
			bodies: [(body, ball_shape)],
			floor: Store.with_capacity3(1).spawn3({ x: 0, y: 0, z: 0, look: floor_look }).0,
			ball: Store.with_capacity3(1).spawn3({ x: start.x, y: start.y, z: start.z, look: ball_look }).0,
			size: { width: 800, height: 600 },
			tick: 0,
		},
		note: "",
	}
}

# One step of the ball's world: the drive of step `tick`, and the newest results.
world_step : Sim(Inline), List((Phys.Body, Phys.Shape)), U32 -> Sim(Inline)
world_step = |world, bodies, tick| {
	(gated, _) = world.turn(Vsync).take({}).gate()
	driven =
		match bodies.first() {
			Ok((body, _)) => gated.drive(body, Place(ball_at(tick)))
			Err(_) => gated
		}
	(sealed, _) = driven.seal({})
	sealed.take({})
}

# One frame: the ball, the cloth step, then the scene with the curtain.
frame_step : Play, Frame.Input -> Play
frame_step = |play, _input| {
	{ solid, list, drape, world, bodies, floor, ball, size, tick } = play
	next = world_step(world, bodies, tick)
	at =
		match bodies.first() {
			Ok((body, _)) => next.pose(body) ?? ball_at(tick)
			Err(_) => ball_at(tick)
		}
	moved = ball.each(at, |p, to| Prop.at(p, to))
	scene = solid.begin(camera, size, Solid.sun).batch(floor, 1, 1).batch(moved, 1, 1)
	empty = list.reset()
	match drape {
		Loading => {
			done = scene.finish()
			{ solid: done, list: empty.padded(done.commands().drop_first(4)), drape: Loading, world: next, bodies, floor, ball: moved, size, tick: tick + 1 }
		}
		On({ fx, pipeline, indices, count, placed }) => {
			# The first positions, once. `init` writes into the pen and keeps the cloth.
			first = if (placed) empty else fx.init(empty)
			(stepped, computed) = fx.mirror_all(next, bodies).set_wind(wind_at(tick)).step(first, step_dt)
			done = draw_curtain(scene, stepped, pipeline, indices, count).finish()
			drape2 = On({ fx: stepped, pipeline, indices, count, placed: True })
			{ solid: done, list: computed.padded(done.commands().drop_first(4)), drape: drape2, world: next, bodies, floor, ball: moved, size, tick: tick + 1 }
		}
	}
}

# The curtain mesh: the buffers of the last step, with the fixed index buffer.
draw_curtain : Solid, Fx, U64, U64, U32 -> Solid
draw_curtain = |solid, fx, pipeline, indices, count|
	match (fx.positions(), fx.normals()) {
		(Ok(positions), Ok(normals)) =>
			solid.mesh_stream(
				{
					pipeline,
					positions: { buffer: positions.id, offset: 0 },
					normals: { buffer: normals.id, offset: 0 },
					indices: { buffer: indices, format: Index16 },
					count,
					colour: cloth_colour,
				},
			)
		_ => solid
	}

out : Play -> Frame.Out
out = |play| {
	commands: play.list.bytes(),
	changed: 1,
	run: Continue,
	on_arrival: False,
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
	solid_scene = { target: $surface.id, depth: $depth.id, pipeline: pipeline.id, group: group.id, camera: camera_buffer.id, instances: instances.id, vertices: vertices.id, indices: indices.id, clear: { r: 0.55, g: 0.7, b: 0.9, a: 1 } }
	size = { width: $surface.width, height: $surface.height }
	fx = match Cloth.new!(device, Gpu.on(device), config, |b| b.id) {
		Ok(made) => made
		Err(Failed(e)) => return Err(e)
		Err(_) => {
			io.write!(|m| { ..m, note: "cloth refused" })
			return Ok({})
		}
	}
	cloth_indices = device.upload!({ usage: [Index], owner: App }, Cloth.indices(config))?
	mesh_pipeline = render.pipeline!(Solid.mesh_shape(Screen, Cloth.mesh_layout))?
	drape = On({ fx, pipeline: mesh_pipeline.id, indices: cloth_indices.id, count: Cloth.index_count(config), placed: False })
	io.write!(|m| { ..m, play: { ..m.play, solid: m.play.solid.ready(solid_scene), drape, size } })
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
		io.write!(|m| { ..m, play: { ..m.play, solid: m.play.solid.retarget(target, depth), size: next } })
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
