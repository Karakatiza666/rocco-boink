app [Model, main] {
	core: "../../.tmp/roc-boink/packages/core/main.roc",
	draw: "../../rb-draw/main.roc",
	html: "../../.tmp/roc-boink/packages/html/main.roc",
	math: "../../rocco-math/main.roc",
	pf: platform "../../.tmp/roc-boink/platforms/web/main.roc",
	rb: "../../rb-core/main.roc",
}

import core.App
import core.Ctx
import core.Frame
import core.GpuDevice
import core.Io
import core.Lens
import core.Render
import core.View
import html.Html exposing [attr, el, text_of]
import rb.Game
import rb.Store
import draw.Solid
import math.Camera
import math.Math
import math.Quat

# Lit meshes in 3D with rb-draw `Solid` (README.md of this folder): a floor, the five built-in
# meshes that turn, a ring of 240 small cubes that goes round, and in the middle a green cube in
# front of a larger magenta cube (the depth probe of tests/solid). The camera stands still.

# An entity in 3D: its place, the axis and the angle of its turn, the turn a second, its look.
Prop := { x : F32, y : F32, z : F32, axis : { x : F32, y : F32, z : F32 }, angle : F32, spin : F32, orbit : F32, look : Solid.Look }.{
	pose3 : Prop -> Store.Pose3
	pose3 = |p| {
		q = Quat.from_axis_angle(p.axis, p.angle)
		{ x: p.x, y: p.y, z: p.z, qx: q.x, qy: q.y, qz: q.z, qw: q.w }
	}

	alive : Prop -> Bool
	alive = |_p| True

	look : Prop -> Solid.Look
	look = |p| p.look

	# Turn by `spin` a second; with an `orbit`, also go round the y axis at that speed.
	step : Prop, Game.Ctx({}) -> Prop
	step = |p, c| {
		turn = p.orbit * c.dt
		cs = Math.cos(turn)
		sn = Math.sin(turn)
		{ ..p, x: p.x * cs + p.z * sn, z: p.z * cs - p.x * sn, angle: p.angle + p.spin * c.dt }
	}
}

W : { props : Store(Prop), ring : Store(Prop), probe : Store(Prop) }

props : Game.Lens(W, Store(Prop))
props = { get: |w| w.props, over: |w, f| { ..w, props: f(w.props) } }

ring : Game.Lens(W, Store(Prop))
ring = { get: |w| w.ring, over: |w, f| { ..w, ring: f(w.ring) } }

probe : Game.Lens(W, Store(Prop))
probe = { get: |w| w.probe, over: |w, f| { ..w, probe: f(w.probe) } }

up : { x : F32, y : F32, z : F32 }
up = { x: 0, y: 1, z: 0 }

prop : F32, F32, F32, F32, Solid.Look -> Prop
prop = |x, y, z, spin, look| { x, y, z, axis: { x: 0.3, y: 1, z: 0.2 }, angle: 0, spin, orbit: 0, look }

look_of : Solid.Mesh, U32, F32, F32, F32 -> Solid.Look
look_of = |mesh, colour, sx, sy, sz| { mesh, colour, sx, sy, sz }

ring_size : U64
ring_size = 240

# Cube `i` of the ring: radius 7, at height 4.5, a colour from its place.
ring_cube : U64 -> Prop
ring_cube = |i| {
	a = 6.2831853 * i.to_f32() / ring_size.to_f32()
	shade = (i * 255 // ring_size).to_u32_wrap()
	{ x: 7 * Math.cos(a), y: 4.5, z: 7 * Math.sin(a), axis: { x: 1, y: 0.5, z: 0 }, angle: a, spin: 2, orbit: 0.4, look: look_of(Cube, 0xFF20_0000 + shade + 0x100 * (255 - shade), 0.15, 0.15, 0.15) }
}

spawn_ring : W, U64 -> W
spawn_ring = |w, i|
	if i < ring_size {
		spawn_ring(Game.spawn3(w, ring, ring_cube(i)), i + 1)
	} else {
		w
	}

# The first world: the probe cubes (the near one first, so that a missing depth test would let
# the far one cover it), the floor and the turning meshes, and the ring.
world : {} -> W
world = |{}| {
	w0 = { props: Store.with_capacity3(8), ring: Store.with_capacity3(ring_size), probe: Store.with_capacity3(2) }
	w1 = Game.spawn3(Game.spawn3(w0, probe, prop(0, 1, 3, 0, look_of(Cube, 0xFF00_FF00, 0.5, 0.5, 0.5))), probe, prop(0, 1, -2, 0, look_of(Cube, 0xFFFF_00FF, 1.5, 1.5, 1.5)))
	w2 = Game.spawn3(w1, props, { ..prop(0, -1, 0, 0, look_of(Plane, 0xFF50_6070, 12, 1, 12)), axis: up })
	w3 = Game.spawn3(Game.spawn3(w2, props, prop(-4.5, 0.2, 0, 0.7, look_of(Sphere, 0xFF20_80FF, 0.8, 0.8, 0.8))), props, prop(4.5, 0.2, 0, -0.9, look_of(Capsule, 0xFF30_C0FF, 0.4, 0.6, 0.4)))
	w4 = Game.spawn3(Game.spawn3(w3, props, prop(-4.5, 0.2, -4, 1.1, look_of(Cylinder, 0xFFFF_A040, 0.6, 0.9, 0.6))), props, prop(4.5, 0.2, -4, 0.5, look_of(Cube, 0xFF40_40E0, 0.7, 0.4, 0.9)))
	spawn_ring(w4, 0)
}

spec : Game.Spec(W, {})
spec = {
	step_ns: 8333333,
	max_steps: 4,
	stores: [Game.store3("props", props), Game.store3("ring", ring), Game.store3("probe", probe)],
	systems: [Game.system(props, Prop.step), Game.system(ring, Prop.step)],
	huds: [],
	react: |w, _c| w,
	merge: |_a, _b| {},
}

# The instance limits of the three batches.
limits : List(U32)
limits = [16, 256, 2]

camera : Camera.Camera
camera = Camera.look_at({ x: 0, y: 1, z: 10 }, { x: 0, y: 1, z: 0 })

light : Solid.Light
light = Solid.sun

Play : { game : Game.State(W, {}), solid : Solid, size : { width : U32, height : U32 } }

Model : { play : Play, note : Str }

frame_spec : Frame.Spec
frame_spec = { surface: "board", at: "play", labels: Game.labels(spec).map(|l| "game.${l}"), ui_every_ns: 250000000 }

main = App.{ init!, view, game: Frame.loop(frame_spec, Lens.new(|m| m.play, |m, f| { ..m, play: f(m.play) }), frame_step, out) }

init! : Str, Ctx(Model) => Model
init! = |_flags, ctx| {
	ctx.run!(|io| run!(io))
	{
		play: { game: Game.start(spec, world({})), solid: Solid.new(65536 + Solid.instance_bytes(limits)), size: { width: 800, height: 600 } },
		note: "",
	}
}

# One frame: the fixed steps, then the draw at the pose between the last two steps.
frame_step : Play, Frame.Input -> Play
frame_step = |play, i| {
	{ game, solid, size } = play
	g = Game.step(spec, game, { now_ns: i.now_ns, first: {}, later: {} })
	alpha = Game.alpha(g)
	s = solid.begin(camera, size, light).batch(g.user.probe, alpha, 2).batch(g.user.props, alpha, 16).batch(g.user.ring, alpha, 256).finish()
	{ game: g, solid: s, size }
}

out : Play -> Frame.Out
out = |play| {
	commands: play.solid.commands(),
	changed: Game.changed(play.game),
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
	scene = { target: $surface.id, depth: $depth.id, pipeline: pipeline.id, group: group.id, camera: camera_buffer.id, instances: instances.id, vertices: vertices.id, indices: indices.id, clear: { r: 0.55, g: 0.7, b: 0.9, a: 1 } }
	size = { width: $surface.width, height: $surface.height }
	io.write!(|m| { ..m, play: { ..m.play, solid: m.play.solid.ready(scene), size } })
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
			el("canvas", [attr("data-gpu", "board"), attr("style", "width: 100%; max-width: 800px; height: 600px; display: block")], []),
			el("p", [attr("id", "hud")], [Html.scope("play.game.user.ring", text_of(|m| "ring ${m.play.game.user.ring.len().to_str()} props ${m.play.game.user.props.len().to_str()}"))]),
			el("p", [attr("id", "note")], [Html.scope("note", text_of(|m| m.note))]),
		],
	)
