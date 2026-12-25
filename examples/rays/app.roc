app [Model, main] {
	core: "../../.tmp/roc-boink/packages/core/main.roc",
	draw: "../../packages/draw/main.roc",
	field: "field/main.roc",
	html: "../../.tmp/roc-boink/packages/html/main.roc",
	math: "../../packages/math/main.roc",
	pf: platform "../../.tmp/roc-boink/platforms/web/main.roc",
	rbgpu: "../../packages/gpu/main.roc",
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
import field.Field
import rbgpu.Rg
import draw.Solid
import math.Camera

# Ray casts on the GPU (README.md of this folder): 1,500 boxes move, a linear BVH over them is
# built every 8th step and refit on the others, and 4,096 rays from a moving eye are cast through
# it. The boxes and a marker at each hit are GPU buffers that the draw reads. A report (the hit
# count and one ray of each row of the fan) is read back for the count on the page and for those
# 64 rays, drawn as lines (red to a hit, grey to the ground).

size : Field.Size
size = { boxes: 1500, side: 64 }

line_count : U32
line_count = size.side

# The tree is built again at the first step of each period, and refit at the others.
build_period : U64
build_period = 8

Scene : {
	store : Rg.Store(GpuDevice.Buffer),
	build : Rg.Compiled(Encoder.Pipeline),
	refit : Rg.Compiled(Encoder.Pipeline),
	boxes : U64,
	markers : U64,
	floor : U64,
	line_pipeline : U64,
}

Play : {
	solid : Solid,
	rays : [Loading, On(Scene)],
	list : Encoder,
	size : { width : U32, height : U32 },
	step : U64,
	seen : U64,
	hits : U32,
}

Model : { play : Play, note : Str }

frame_spec : Frame.Spec
frame_spec = { surface: "board", at: "play", labels: ["step", "hits"], ui_every_ns: 250000000 }

main = App.{ init!, view, game: Frame.loop(frame_spec, Lens.new(|m| m.play, |m, f| { ..m, play: f(m.play) }), frame_step, out) }

init! : Str, Ctx(Model) => Model
init! = |_flags, ctx| {
	ctx.run!(|io| run!(io))
	{
		play: {
			solid: Solid.new(65536 + Solid.instance_bytes([line_count])),
			rays: Loading,
			list: Encoder.new({}),
			size: { width: 800, height: 600 },
			step: 0,
			seen: 0,
			hits: 0,
		},
		note: "",
	}
}

camera : Camera.Camera
camera = Camera.look_at({ x: 0, y: 58, z: 62 }, { x: 0, y: 0, z: 4 })

# One frame: one step of the graph when the answers are not too old, then the draw.
frame_step : Play, Frame.Input -> Play
frame_step = |play, input| {
	{ solid, rays, list, size: screen, step, seen, hits } = play
	match rays {
		Loading => { solid: solid.begin(camera, screen, Solid.sun).finish(), rays: Loading, list, size: screen, step, seen, hits }
		On(scene) => {
			{ store, build, refit, boxes, markers, floor, line_pipeline } = scene
			(gated, gate) = store.turn(Vsync).take(input.readbacks).gate()
			# A held step draws again what the last step left, with the lines of the last report.
			(answered, run) = match gate {
				Ready({ view: newest, from: _, to: _ }) => (newest, Bool.True)
				Lost({ view: newest, step: _, from: _, to: _ }) => (newest, Bool.True)
				Hold => (seen, Bool.False)
			}
			fresh = list.reset()
			next = gated.next_step()
			(stepped, computed) = if (run) {
				written = Field.params(gated, fresh, size, next.to_u32_wrap())
				# A `match` with both calls: nightly-2026-12-16 copies the lists of the store
				# when an `if` expression is the argument of `step`.
				match next % build_period {
					1 => gated.step(build, written)
					_ => gated.step(refit, written)
				}
			} else {
				(gated, fresh)
			}
			started = solid
				.begin(camera, screen, Solid.sun)
				.overlay(computed.bytes())
				.from_buffer({ buffer: floor, mesh: Plane, first: 0, count: 1 })
				.from_buffer({ buffer: boxes, mesh: Cube, first: 0, count: size.boxes })
				.from_buffer({ buffer: markers, mesh: Cube, first: 0, count: Field.rays(size) })
			(drawn, found) = match stepped.at_of(answered, 0) {
				Ok(at) => (lines(started, stepped, at, answered.to_u32_wrap(), line_pipeline), stepped.u32_at(at))
				Err(_) => (started, hits)
			}
			{
				solid: drawn.finish(),
				rays: On({ store: stepped, build, refit, boxes, markers, floor, line_pipeline }),
				list: computed,
				size: screen,
				step: if (run) next else step,
				seen: answered,
				hits: found,
			}
		}
	}
}

# One ray of each row of the fan, as a line from the eye of the step that the report is of.
lines : Solid, Rg.Store(GpuDevice.Buffer), U64, U32, U64 -> Solid
lines = |solid, store, at, step, pipeline| {
	(ex, ey, ez) = Field.eye(step)
	var $s = solid
	var $k = 0.U32
	while $k < size.side {
		record = at + 8 * (1 + $k).to_u64()
		hit = store.u32_at(record) != 0xFFFF_FFFF
		t = store.f32_at(record + 4)
		(tx, ty, tz) = Field.target(size, Field.sampled(size, $k))
		to = { x: ex + (tx - ex) * t, y: ey + (ty - ey) * t, z: ez + (tz - ez) * t }
		colour = if (hit) 0xFF30_30FF else 0xFF80_8080
		$s = $s.line({ pipeline, from: { x: ex, y: ey, z: ez }, to, colour })
		$k = $k + 1
	}
	$s
}

out : Play -> Frame.Out
out = |play| {
	commands: play.solid.commands(),
	changed: 3,
	run: Continue,
	on_arrival: Bool.False,
}

# The floor: a plane instance of 48 bytes.
floor_bytes : List(U8)
floor_bytes = {
	words = [0.U32, 0, 0, 0xFF40_3830, 0, 0, 0, 0x3F80_0000, 34.0.F32.to_bits(), 1.0.F32.to_bits(), 34.0.F32.to_bits(), 0]
	words.fold([], |l, w| l.append(w.to_u8_wrap()).append(w.shr_zf_wrap(8).to_u8_wrap()).append(w.shr_zf_wrap(16).to_u8_wrap()).append(w.shr_zf_wrap(24).to_u8_wrap()))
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
	instances = device.buffer!({ size: Solid.instance_bytes([line_count]), usage: [Vertex], owner: App })?
	floor = device.upload!({ usage: [Vertex], owner: App }, floor_bytes)?
	pipeline = render.pipeline!(Solid.shape(Screen))?
	group = render.bind_group!(pipeline, 0, [Buf(camera_buffer, 0, 0)])?
	line_pipeline = render.pipeline!(Solid.line_shape(Screen))?
	var $depth = device.texture!({ width: $surface.width, height: $surface.height, format: Depth32, usage: [Target], owner: App }, [])?
	solid_scene = { target: $surface.id, depth: $depth.id, pipeline: pipeline.id, group: group.id, camera: camera_buffer.id, instances: instances.id, vertices: vertices.id, indices: indices.id, clear: { r: 0.03, g: 0.04, b: 0.09, a: 1 } }
	screen = { width: $surface.width, height: $surface.height }
	compiler = Gpu.on(device)
	store = match Rg.new!(device, Field.spec(size), |b| b.id) {
		Ok(made) => made
		Err(Failed(e)) => return Err(e)
		Err(Refused(_)) => {
			io.write!(|m| { ..m, note: "rays refused" })
			return Ok({})
		}
	}
	build = match Rg.compile!(compiler, store, Field.build_graph(size)) {
		Ok(made) => made
		Err(Failed(e)) => return Err(e)
		Err(Refused(_)) => {
			io.write!(|m| { ..m, note: "rays refused" })
			return Ok({})
		}
	}
	refit = match Rg.compile!(compiler, store, Field.refit_graph(size)) {
		Ok(made) => made
		Err(Failed(e)) => return Err(e)
		Err(Refused(_)) => {
			io.write!(|m| { ..m, note: "rays refused" })
			return Ok({})
		}
	}
	id_of = |stream|
		match store.current(stream) {
			Ok(c) => c.id
			Err(_) => 0
		}
	on = On({ store, build, refit, boxes: id_of(Field.box_instances), markers: id_of(Field.marker_instances), floor: floor.id, line_pipeline: line_pipeline.id })
	io.write!(|m| { ..m, play: { ..m.play, solid: m.play.solid.ready(solid_scene), rays: on, size: screen } })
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
			el("canvas", [attr("data-gpu", "board"), attr("style", "width: 100%; max-width: 800px; height: 600px; display: block")], []),
			el("p", [attr("id", "hud")], [Html.scope("play.hits", text_of(|m| "boxes ${size.boxes.to_str()} rays ${Field.rays(size).to_str()} hits ${m.play.hits.to_str()}"))]),
			el("p", [attr("id", "step")], [Html.scope("play.step", text_of(|m| "step ${m.play.step.to_str()}"))]),
			el("p", [attr("id", "note")], [Html.scope("note", text_of(|m| m.note))]),
		],
	)
