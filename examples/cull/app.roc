app [Model, main] {
	core: "../../.tmp/roc-boink/packages/core/main.roc",
	cull: "../../packages/cull/main.roc",
	draw: "../../packages/draw/main.roc",
	html: "../../.tmp/roc-boink/packages/html/main.roc",
	math: "../../packages/math/main.roc",
	pf: platform "../../.tmp/roc-boink/platforms/web/main.roc",
	rbgpu: "../../packages/gpu/main.roc",
}

import core.App
import core.Controls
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
import cull.Cull
import rbgpu.Rg
import draw.Solid
import math.Camera
import math.Math
import math.Vec3

# GPU frustum culling with indirect draws (README.md of this folder): 262,144 shapes in a field,
# culled by `cull` against the camera frustum, with one LOD by distance (spheres near,
# cylinders, then cubes). The culling writes the arguments of one indirect draw for each LOD;
# the CPU never names the count in a draw. The counts are read back one step late for the page.

count : U32
count = 262144

columns : U32
columns = 512

lod1 : F32
lod1 = 30

lod2 : F32
lod2 = 70

config : Cull.Config
config = { capacity: count, counts: Bool.True, latency: Fixed(1), max_steps: 1, stall_frames: 30, tag: 1 }

# The eye and the look of the fly camera.
Fly : { x : F32, y : F32, z : F32, yaw : F32, pitch : F32 }

start : Fly
start = { x: 0, y: 8, z: -60, yaw: 0, pitch: -0.15 }

# Units a second, radians a second for the arrows, radians for one CSS pixel of a drag.
move_speed : F32
move_speed = 25

turn_speed : F32
turn_speed = 1.5

drag_speed : F32
drag_speed = 0.004

# The GPU objects. `groups`: the bind group of the draw of each LOD (its list).
Scene : {
	store : Rg.Store(GpuDevice.Buffer),
	compiled : Rg.Compiled(Encoder.Pipeline),
	meshes : List(Cull.Mesh),
	pipeline : U64,
	args : U64,
	group0 : U64,
	group1 : U64,
	group2 : U64,
}

# The instances that the newest report draws, for each LOD.
Drawn : { a : U32, b : U32, c : U32 }

Play : {
	solid : Solid,
	gpu : [Loading, On(Scene)],
	list : Encoder,
	size : { width : U32, height : U32 },
	fly : Fly,
	last_ns : U64,
	seen : U64,
	drawn : Drawn,
	# The count of the CPU oracle for the view of the last press of C; `checks` counts the presses.
	cpu : U32,
	checks : U32,
}

Model : { play : Play, note : Str }

frame_spec : Frame.Spec
frame_spec = { surface: "board", at: "play", labels: ["drawn", "checks"], ui_every_ns: 250000000 }

main = App.{ init!, view, game: Frame.loop(frame_spec, Lens.new(|m| m.play, |m, f| { ..m, play: f(m.play) }), frame_step, out) }

init! : Str, Ctx(Model) => Model
init! = |_flags, ctx| {
	ctx.run!(|io| run!(io))
	{
		play: {
			solid: Solid.new(65536),
			gpu: Loading,
			list: Encoder.new({}),
			size: { width: 800, height: 600 },
			fly: start,
			last_ns: 0,
			seen: 0,
			drawn: { a: 0, b: 0, c: 0 },
			cpu: 0,
			checks: 0,
		},
		note: "",
	}
}

# The camera after `dt` seconds of the keys and the drag: W, A, S, D walk, Space and Shift go up
# and down, the arrows turn, and a drag of the primary button looks around.
steer : Fly, Controls, F32 -> Fly
steer = |fly, controls, dt| {
	axis = |plus, minus| (if (controls.key_down(plus)) 1.0.F32 else 0) - (if (controls.key_down(minus)) 1.0.F32 else 0)
	drag = controls.mouse_delta()
	held = if (controls.button_down(Primary)) drag_speed else 0
	yaw = fly.yaw + axis(ArrowLeft, ArrowRight) * turn_speed * dt - drag.dx * held
	pitch = (fly.pitch + axis(ArrowUp, ArrowDown) * turn_speed * dt - drag.dy * held).max(-Camera.max_pitch).min(Camera.max_pitch)
	walk = axis(KeyW, KeyS) * move_speed * dt
	side = axis(KeyD, KeyA) * move_speed * dt
	rise = axis(Space, ShiftLeft) * move_speed * dt
	right = Camera.right(yaw)
	{
		x: fly.x + Math.sin(yaw) * walk + right.x * side,
		y: fly.y + rise,
		z: fly.z + Math.cos(yaw) * walk + right.z * side,
		yaw,
		pitch,
	}
}

camera_of : Fly -> Camera.Camera
camera_of = |f| Camera.fly({ x: f.x, y: f.y, z: f.z }, f.yaw, f.pitch)

view_of : Camera.Camera, { width : U32, height : U32 }, List(Cull.Mesh) -> Cull.View
view_of = |camera, size, meshes|
	Cull.view_of(camera, size.width.max(1).to_f32() / size.height.max(1).to_f32(), { count, lod1, lod2, meshes })

# One frame: the camera, one culling step when the answers are not too old, then the three
# indirect draws. A held step draws again what the last step left.
frame_step : Play, Frame.Input -> Play
frame_step = |play, input| {
	{ solid, gpu, list, size: screen, fly, last_ns, seen, drawn, cpu, checks } = play
	dt = if (input.now_ns > last_ns) (input.now_ns - last_ns).min(50000000).to_u32_wrap().to_f32() * 0.000000001 else 0
	flown = steer(fly, input.controls, dt)
	camera = camera_of(flown)
	match gpu {
		Loading => { solid: solid.begin(camera, screen, Solid.sun).finish(), gpu: Loading, list, size: screen, fly: flown, last_ns: input.now_ns, seen, drawn, cpu, checks }
		On(scene) => {
			{ store, compiled, meshes, pipeline, args, group0, group1, group2 } = scene
			(gated, gate) = store.turn(Vsync).take(input.readbacks).gate()
			(answered, run) = match gate {
				Ready({ view: newest, from: _, to: _ }) => (newest, Bool.True)
				Lost({ view: newest, step: _, from: _, to: _ }) => (newest, Bool.True)
				Hold => (seen, Bool.False)
			}
			fresh = list.reset()
			shot = view_of(camera, screen, meshes)
			(stepped, computed) = if run {
				written = Cull.params(gated, fresh, shot)
				gated.step(compiled, written)
			} else {
				(gated, fresh)
			}
			found = match stepped.at_of(answered, 0) {
				Ok(at) => { a: stepped.u32_at(at + 4), b: stepped.u32_at(at + 24), c: stepped.u32_at(at + 44) }
				Err(_) => drawn
			}
			# The CPU oracle of the same view, only on a press of C (it allocates).
			(oracle, presses) = if input.controls.key_pressed(KeyC) {
				(Cull.cull(shot, bounds({})).lists.fold(0.U32, |n, l| n + l.len().to_u32_wrap()), checks + 1)
			} else {
				(cpu, checks)
			}
			pass = solid
				.begin(camera, screen, Solid.sun)
				.overlay(computed.bytes())
				.indirect({ pipeline, group: group0, args, offset: 0 })
				.indirect({ pipeline, group: group1, args, offset: 20 })
				.indirect({ pipeline, group: group2, args, offset: 40 })
				.finish()
			{
				solid: pass,
				gpu: On({ store: stepped, compiled, meshes, pipeline, args, group0, group1, group2 }),
				list: computed,
				size: screen,
				fly: flown,
				last_ns: input.now_ns,
				seen: answered,
				drawn: found,
				cpu: oracle,
				checks: presses,
			}
		}
	}
}

out : Play -> Frame.Out
out = |play| {
	commands: play.solid.commands(),
	changed: 3,
	run: Continue,
	on_arrival: Bool.False,
}

# Shape `i`: its place in a grid of 91 columns around the origin, and its size.
place : U32 -> { center : Vec3.Vec3, size : F32 }
place = |i| {
	col = i % columns
	row = i // columns
	{
		center: {
			x: (col.to_f32() - 45) * 2.5,
			y: ((i * 7) % 11).to_f32() * 0.6 - 3,
			z: (row.to_f32() - 45) * 2.5,
		},
		size: 0.35 + ((i * 13) % 5).to_f32() * 0.08,
	}
}

# The bounding sphere of each shape: it holds the sphere, the cylinder and the cube of its size.
bounds : {} -> List(Cull.Bound)
bounds = |{}| {
	var $out = List.with_capacity(count.to_u64())
	var $i = 0.U32
	while $i < count {
		p = place($i)
		$out = $out.append({ center: p.center, radius: 1.75 * p.size })
		$i = $i + 1
	}
	$out
}

le : List(U8), U32 -> List(U8)
le = |b, w| b.append(w.to_u8_wrap()).append(w.shr_zf_wrap(8).to_u8_wrap()).append(w.shr_zf_wrap(16).to_u8_wrap()).append(w.shr_zf_wrap(24).to_u8_wrap())

# The bounds as the 16-byte records of stream 0 of `cull`.
bound_bytes : {} -> List(U8)
bound_bytes = |{}|
	bounds({}).fold(
		List.with_capacity(16 * count.to_u64()),
		|l, b| l |> le(b.center.x.to_bits()) |> le(b.center.y.to_bits()) |> le(b.center.z.to_bits()) |> le(b.radius.to_bits()),
	)

# The 48-byte instance of each shape (position, colour, rotation, sizes, kind 0).
instance_bytes : {} -> List(U8)
instance_bytes = |{}| {
	var $out = List.with_capacity(48 * count.to_u64())
	var $i = 0.U32
	while $i < count {
		p = place($i)
		red = ($i % columns) * 255 // columns
		blue = ($i // columns) * 255 // (count // columns + 1)
		colour = 0xFF00_0000 + red + 0x100 * 180 + 0x10000 * blue
		words = [p.center.x.to_bits(), p.center.y.to_bits(), p.center.z.to_bits(), colour, 0, 0, 0, 0x3F80_0000, p.size.to_bits(), p.size.to_bits(), p.size.to_bits(), 0]
		$out = words.fold($out, le)
		$i = $i + 1
	}
	$out
}

mesh_of : Solid.Mesh -> Cull.Mesh
mesh_of = |m| {
	span = Solid.range(m)
	{ index_count: span.count, first_index: span.first, base_vertex: 0 }
}

# The GPU objects, then a new target and depth texture at each resize.
scene! : Io(Model) => Try({}, GpuDevice.Error)
scene! = |io| {
	device = GpuDevice.open!(io)?
	render = Render.on(device)
	var $surface = device.target!("board")?
	shapes = Solid.meshes({})
	vertices = device.upload!({ usage: [Vertex], owner: App }, shapes.vertices)?
	indices = device.upload!({ usage: [Index], owner: App }, shapes.indices)?
	camera_buffer = device.buffer!({ size: Solid.camera_bytes, usage: [Uniform], owner: App })?
	instances = device.buffer!({ size: Solid.instance_bytes([1]), usage: [Vertex], owner: App })?
	pipeline = render.pipeline!(Solid.shape(Screen))?
	group = render.bind_group!(pipeline, 0, [Buf(camera_buffer, 0, 0)])?
	var $depth = device.texture!({ width: $surface.width, height: $surface.height, format: Depth32, usage: [Target], owner: App }, [])?
	solid_scene = { target: $surface.id, depth: $depth.id, pipeline: pipeline.id, group: group.id, camera: camera_buffer.id, instances: instances.id, vertices: vertices.id, indices: indices.id, clear: { r: 0.03, g: 0.04, b: 0.09, a: 1 } }
	screen = { width: $surface.width, height: $surface.height }
	made = match Cull.new!(device, config, |b| b.id) {
		Ok(m) => m
		Err(Failed(e)) => return Err(e)
		Err(Refused(_)) => {
			io.write!(|m| { ..m, note: "cull refused" })
			return Ok({})
		}
	}
	store = made.store
	compiled = match Rg.compile!(Gpu.on(device), store, Cull.graph(config)) {
		Ok(c) => c
		Err(Failed(e)) => return Err(e)
		Err(Refused(_)) => {
			io.write!(|m| { ..m, note: "cull refused" })
			return Ok({})
		}
	}
	match store.current(0) {
		Ok(bound) => device.write!(bound.buf, 0, bound_bytes({}))?
		Err(_) => {}
	}
	stored = device.upload!({ usage: [Storage], owner: App }, instance_bytes({}))?
	list_pipeline = render.pipeline!(Solid.list_shape(Screen))?
	(l0, l1, l2) = match (made.lists.get(0), made.lists.get(1), made.lists.get(2)) {
		(Ok(a), Ok(b), Ok(c)) => (a, b, c)
		_ => {
			io.write!(|m| { ..m, note: "cull refused" })
			return Ok({})
		}
	}
	# The list of a LOD starts after the 256 bytes of its count.
	group0 = render.bind_group!(list_pipeline, 0, [Buf(camera_buffer, 0, 0), Buf(l0, 256, 0), Buf(stored, 0, 0)])?
	group1 = render.bind_group!(list_pipeline, 0, [Buf(camera_buffer, 0, 0), Buf(l1, 256, 0), Buf(stored, 0, 0)])?
	group2 = render.bind_group!(list_pipeline, 0, [Buf(camera_buffer, 0, 0), Buf(l2, 256, 0), Buf(stored, 0, 0)])?
	on = On({
		store,
		compiled,
		meshes: [mesh_of(Sphere), mesh_of(Cylinder), mesh_of(Cube)],
		pipeline: list_pipeline.id,
		args: made.args.id,
		group0: group0.id,
		group1: group1.id,
		group2: group2.id,
	})
	io.write!(|m| { ..m, play: { ..m.play, solid: m.play.solid.ready(solid_scene), gpu: on, size: screen } })
	var $old = 0.U64
	while Bool.True {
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
			el("canvas", [attr("data-gpu", "board"), attr("tabindex", "0"), attr("style", "width: 100%; max-width: 800px; height: 600px; display: block")], []),
			el("p", [attr("id", "hud")], [Html.scope("play.drawn", text_of(|m| "drawn ${(m.play.drawn.a + m.play.drawn.b + m.play.drawn.c).to_str()} of ${count.to_str()} near ${m.play.drawn.a.to_str()} mid ${m.play.drawn.b.to_str()} far ${m.play.drawn.c.to_str()}"))]),
			el("p", [attr("id", "cpu")], [Html.scope("play.checks", text_of(|m| "checks ${m.play.checks.to_str()} cpu ${m.play.cpu.to_str()}"))]),
			el("p", [attr("id", "note")], [Html.scope("note", text_of(|m| m.note))]),
		],
	)
