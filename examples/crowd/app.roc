app [Model, main] {
	core: "../../.tmp/roc-boink/packages/core/main.roc",
	crowd: "../../packages/crowd/main.roc",
	draw: "../../packages/draw/main.roc",
	html: "../../.tmp/roc-boink/packages/html/main.roc",
	math: "../../packages/math/main.roc",
	pf: platform "../../.tmp/roc-boink/platforms/web/main.roc",
	rb: "../../packages/core/main.roc",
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
import rb.Store
import rbgpu.Rg
import draw.Solid
import math.Camera
import crowd.Field
import crowd.Settle
import crowd.Steer

# Two crowds of crowd cross a maze to their goals (README.md of this folder). The field and
# the agents are steered on the GPU; the agents are drawn from their stream with `Solid`, the
# maze is one store of boxes. The grid lies in the xy plane and the camera looks down z, so the
# stream layout `Xy` needs no other mapping.

cols : U32
cols = 48

rows : U32
rows = 36

# Live agents of each goal set, and the dead agents at the end of the stream (a set index of
# `sets` or more): they are not moved and not drawn.
per_goal : U32
per_goal = 300

dead : U32
dead = 8

sets : U32
sets = 2

config : Steer.Config
config = {
	field: { width: cols, height: rows, sets, iterations: 8, count: Bool.True, latency: WhenReady({ max: 30 }), max_steps: 2, tag: 3 },
	agents: 2 * per_goal + dead,
	cell: 1,
	radius: 0.25,
	near: 1,
	speed: 5,
	response: 8,
	separation: 8,
	alignment: 0,
	cohesion: 0,
}

step_ns : U64
step_ns = 16666667

step_dt : F32
step_dt = 0.016666668

# The goals at the start: set 0 on the right, set 1 on the left.
goal0 : U32
goal0 = 18 * cols + 44

goal1 : U32
goal1 = 18 * cols + 3

# The walls of the maze: three columns with gaps, and two blocks.
wall_at : U32, U32 -> Bool
wall_at = |x, y| {
	gap_a = (y >= 4 and y < 13) or (y >= 23 and y < 32)
	gap_b = y >= 13 and y < 23
	(x == 15 and !gap_a)
		or (x == 24 and !gap_b)
		or (x == 33 and !gap_a)
		or (x >= 19 and x <= 20 and y >= 16 and y < 20)
		or (x >= 28 and x <= 29 and y >= 16 and y < 20)
}

first_cells : {} -> List(U32)
first_cells = |{}| {
	var $out = List.with_capacity((cols * rows).to_u64())
	var $i = 0.U32
	while $i < cols * rows {
		word =
			if wall_at($i % cols, $i // cols) {
				Field.cell(Field.wall, 0)
			} else if $i == goal0 {
				Field.cell(1, 1)
			} else if $i == goal1 {
				Field.cell(1, 2)
			} else {
				Field.cell(1, 0)
			}
		$out = $out.append(word)
		$i = $i + 1
	}
	$out
}

# The agents: set 0 on the left third, set 1 on the right third, then the dead ones left of
# the grid.
first_agents : {} -> List(Steer.Agent)
first_agents = |{}| {
	var $out = List.with_capacity(config.agents.to_u64())
	var $g = 0.U32
	while $g < sets {
		var $i = 0.U32
		while $i < per_goal {
			column = ($i % 20).to_f32()
			row = ($i // 20).to_f32()
			x = if ($g == 0) 1.5 + 0.55 * column else 46.5 - 0.55 * column
			$out = $out.append({ x, y: 2.5 + 1.05 * row, vx: 0, vy: 0, goal: $g, look: 0 })
			$i = $i + 1
		}
		$g = $g + 1
	}
	var $d = 0.U32
	while $d < dead {
		$out = $out.append({ x: -0.7, y: 14.5 + $d.to_f32(), vx: 0, vy: 0, goal: sets, look: 0 })
		$d = $d + 1
	}
	$out
}

# A wall or a goal of the maze, a box in its cell. Open cells have no entity: the floor is
# one box under all cells.
Tile := { index : U32, look : Solid.Look, z : F32, live : Bool }.{
	pose3 : Tile -> Store.Pose3
	pose3 = |t| {
		x = (t.index % cols).to_f32() + 0.5
		y = (t.index // cols).to_f32() + 0.5
		{ x, y, z: t.z, qx: 0, qy: 0, qz: 0, qw: 1 }
	}

	alive : Tile -> Bool
	alive = |t| t.live

	look : Tile -> Solid.Look
	look = |t| t.look
}

# The box of a cell word, if it has one: a tall grey wall or a flat goal plate.
tile_of : U32, U32 -> [Box(Tile), Open]
tile_of = |index, word| {
	goals = word.shr_zf_wrap(8)
	plate = |colour| Box({ index, look: { mesh: Cube, colour, sx: 0.5, sy: 0.5, sz: 0.1 }, z: -0.4, live: True })
	if word.bitwise_and(255) == Field.wall {
		Box({ index, look: { mesh: Cube, colour: 0xFF90_8070, sx: 0.5, sy: 0.5, sz: 0.5 }, z: 0, live: True })
	} else if goals.bitwise_and(1) != 0 {
		plate(0xFFC0_00C0)
	} else if goals.bitwise_and(2) != 0 {
		plate(0xFF10_A010)
	} else {
		Open
	}
}

# The boxes of the walls and goals of `cells`, in the store that had the boxes before.
tiles_of : Store(Tile), List(U32) -> Store(Tile)
tiles_of = |tiles, cells| {
	var $store = tiles.each({}, |t, _| { ..t, live: False }).sweep()
	var $i = 0.U64
	while $i < cells.len() {
		match tile_of($i.to_u32_wrap(), cells.get($i) ?? 0) {
			Box(tile) => {
				$store = $store.spawn3(tile).0
			}
			Open => {}
		}
		$i = $i + 1
	}
	$store
}

# The floor under all cells.
Floor := {}.{
	pose3 : Floor -> Store.Pose3
	pose3 = |_| { x: 24, y: 18, z: -0.6, qx: 0, qy: 0, qz: 0, qw: 1 }

	alive : Floor -> Bool
	alive = |_| True

	look : Floor -> Solid.Look
	look = |_| { mesh: Cube, colour: 0xFF30_2420, sx: 24, sy: 18, sz: 0.1 }
}

# The camera looks down z at the middle of the grid; the view is 38 units high, so there is a
# margin of 1 unit above and below the grid.
view_height : F32
view_height = 38

camera : Camera.Camera
camera = Camera.look_at({ x: 24, y: 18, z: 32.909 }, { x: 24, y: 18, z: 0 })

light : Solid.Light
light = { toward: { x: 0.3, y: 0.5, z: 1 }, colour: { x: 0.7, y: 0.7, z: 0.7 }, ambient: 0.35 }

agent_look : U32 -> Solid.Look
agent_look = |colour| { mesh: Cube, colour, sx: 0.25, sy: 0.25, sz: 0.25 }

# Orange for set 0, light blue for set 1.
colour0 : U32
colour0 = 0xFF28_96FF

colour1 : U32
colour1 = 0xFFFF_DC28

layout : Solid.Layout
layout = { stride: 24, position: Xy(0), rotation: NoRotation }

# The byte of the goal set in an agent record.
goal_byte : U32
goal_byte = 16

# The command bytes of one frame: the compute steps, the maze upload and the 3D pass.
list_capacity : U64
list_capacity = 262144

Crowd : {
	store : Rg.Store(GpuDevice.Buffer),
	full : Rg.Compiled(Encoder.Pipeline),
	steer : Rg.Compiled(Encoder.Pipeline),
	agents_at : U32,
	agents : U64,
	stream_pipeline : U64,
}

Gpu_state : [Loading, On(Crowd)]

Play : {
	clock : Frame.Clock,
	solid : Solid,
	list : Encoder,
	tiles : Store(Tile),
	floor : Store(Floor),
	cells : List(U32),
	boot : List(Steer.Agent),
	settle : Settle,
	gpu : Gpu_state,
	dirty : Bool,
	restarts : U32,
	settled : Bool,
	changed : U64,
}

Model : { play : Play, note : Str }

frame_spec : Frame.Spec
frame_spec = { surface: "board", at: "play", labels: ["restarts", "settled"], ui_every_ns: 250000000 }

main = App.{ init!, view, game: Frame.loop(frame_spec, Lens.new(|m| m.play, |m, f| { ..m, play: f(m.play) }), frame_step, out) }

init! : Str, Ctx(Model) => Model
init! = |_flags, ctx| {
	ctx.run!(|io| run!(io))
	cells = first_cells({})
	{
		play: {
			clock: Frame.clock(step_ns, 2),
			solid: Solid.new(65536 + Solid.instance_bytes([cols * rows, 1, 2])),
			list: Encoder.new({}),
			tiles: tiles_of(Store.with_capacity3((cols * rows).to_u64()), cells),
			floor: Store.with_capacity3(1).spawn3({}).0,
			cells,
			boot: first_agents({}),
			settle: Settle.new,
			gpu: Loading,
			dirty: True,
			restarts: 0,
			settled: False,
			changed: 0,
		},
		note: "",
	}
}

# The cell under the pointer on the plane z = 0, or `NoCell` outside the grid.
cell_under : Controls, Frame.Surface -> [Cell(U32), NoCell]
cell_under = |controls, surface| {
	p = controls.pointer()
	unit = view_height / surface.height.max(1).to_f32()
	x = 24 + (p.x - surface.width.to_f32() / 2) * unit
	y = 18 - (p.y - surface.height.to_f32() / 2) * unit
	if x >= 0 and y >= 0 and x < cols.to_f32() and y < rows.to_f32() {
		Cell(y.to_u32_wrap() * cols + x.to_u32_wrap())
	} else {
		NoCell
	}
}

# A left click moves the goal of set 0 (with Shift, of set 1) to an open cell. A right click
# puts a wall on an open cell, or takes a wall away.
Edit : [MoveGoal(U32, U32), Wall(U32), Nothing]

edit_of : Controls, Frame.Surface -> Edit
edit_of = |controls, surface| {
	left = controls.button_pressed(Primary)
	right = controls.button_pressed(Secondary)
	if left or right {
		match cell_under(controls, surface) {
			Cell(i) =>
				if right {
					Wall(i)
				} else if controls.key_down(ShiftLeft) or controls.key_down(ShiftRight) {
					MoveGoal(1, i)
				} else {
					MoveGoal(0, i)
				}
			NoCell => Nothing
		}
	} else {
		Nothing
	}
}

# `list` with `v` at `i`; past the end it is left out.
poke : List(U32), U64, U32 -> List(U32)
poke = |list, i, v|
	if i < list.len() {
		list.set(i, v) ?? []
	} else {
		list
	}

# The cells after an edit, and whether they changed. A goal does not go on a wall, and no wall
# goes on a goal.
apply : List(U32), Edit -> (List(U32), Bool)
apply = |cells, edit|
	match edit {
		MoveGoal(set, at) => {
			word = cells.get(at.to_u64()) ?? 0
			if word.bitwise_and(255) == Field.wall {
				(cells, False)
			} else {
				bit = (256.U32).shl_wrap(set.to_u8_wrap())
				var $cells = cells
				var $i = 0.U64
				while $i < (cols * rows).to_u64() {
					w = $cells.get($i) ?? 0
					if w.bitwise_and(bit) != 0 {
						$cells = poke($cells, $i, w - bit)
					}
					$i = $i + 1
				}
				now = $cells.get(at.to_u64()) ?? 0
				(poke($cells, at.to_u64(), now.bitwise_or(bit)), True)
			}
		}
		Wall(at) => {
			word = cells.get(at.to_u64()) ?? 0
			if word.shr_zf_wrap(8) != 0 {
				(cells, False)
			} else {
				next = if (word.bitwise_and(255) == Field.wall) Field.cell(1, 0) else Field.cell(Field.wall, 0)
				(poke(cells, at.to_u64(), next), True)
			}
		}
		Nothing => (cells, False)
	}

Stepping : { store : Rg.Store(GpuDevice.Buffer), pen : Encoder, settle : Settle }

# `steps` fixed steps. A settled field is not relaxed: the steps then run the steering graph.
run_steps : Stepping, Rg.Compiled(Encoder.Pipeline), Rg.Compiled(Encoder.Pipeline), U32 -> Stepping
run_steps = |{ store, pen, settle }, full, steer, steps| {
	if steps == 0 {
		return { store, pen, settle }
	}
	(gated, gate) = store.gate()
	# `Lost`: an answer does not come; the step runs without it.
	answered : [Run({ from : U64, to : U64 }), Stop]
	answered =
		match gate {
			Ready({ from, to, .. }) => Run({ from, to })
			Lost({ from, to, .. }) => Run({ from, to })
			Hold => Stop
		}
	match answered {
		Stop => { store: gated, pen, settle }
		Run({ from, to }) => {
			read = settle.answers(gated, from, to)
			params = Steer.params(gated, pen, config, { count: config.agents, dt: step_dt })
			if read.settled() {
				(next, out_pen) = gated.step(steer, params)
				run_steps({ store: next, pen: out_pen, settle: read }, full, steer, steps - 1)
			} else {
				(begun, restart) = read.begin(gated.next_step())
				with_field = Field.params(gated, params, config.field, restart)
				(next, out_pen) = gated.step(full, with_field)
				run_steps({ store: next, pen: out_pen, settle: begun }, full, steer, steps - 1)
			}
		}
	}
}

# One frame: a click edits the maze, then the fixed steps of the crowd, then the 3D pass.
frame_step : Play, Frame.Input -> Play
frame_step = |play, i| {
	{ clock, solid, list, tiles, floor, cells, boot, settle, gpu, dirty, restarts, settled, changed: _ } = play
	empty = list.reset()
	match gpu {
		Loading => { clock, solid, list: empty, tiles, floor, cells, boot, settle, gpu: Loading, dirty, restarts, settled, changed: 0 }
		On(on) => {
			{ store, full, steer, agents_at, agents, stream_pipeline } = on
			(cells2, edited) = apply(cells, edit_of(i.controls, i.surface))
			tiles2 = if edited tiles_of(tiles, cells2) else tiles
			ticked = Frame.advance(clock, i.now_ns)
			taken = store.turn(Vsync).take(i.readbacks)
			# The first frame writes the agents and the cells.
			first = if (boot.is_empty()) empty else Steer.put_agents(taken, empty, config, 0, boot)
			upload = dirty or edited
			(cells_in, settle_in, restarts2) =
				if upload {
					(Field.put_cells(taken, first, cells2), settle.touch(), restarts + 1)
				} else {
					(first, settle, restarts)
				}
			ran = run_steps({ store: taken, pen: cells_in, settle: settle_in }, full, steer, ticked.steps)
			position = match ran.store.current(agents_at) {
				Ok(c) => c.id
				Err(_) => 0
			}
			half = per_goal
			drawn =
				solid.begin(camera, { width: i.surface.width, height: i.surface.height }, light)
					.batch(floor, 1, 1)
					.batch(tiles2, 1, cols * rows)
					.stream_below({ pipeline: stream_pipeline, buffer: position, offset: 0, count: half, look: agent_look(colour0) }, sets)
					.stream_below({ pipeline: stream_pipeline, buffer: position, offset: 24 * half.to_u64(), count: agents.to_u32_wrap() - half, look: agent_look(colour1) }, sets)
					.finish()
			padded = ran.pen.padded(drawn.commands().drop_first(4))
			done = ran.settle.settled()
			flags : U64
			flags =
				match (restarts == restarts2, settled == done) {
					(True, True) => 0
					(False, True) => 1
					(True, False) => 2
					(False, False) => 3
				}
			{
				clock: ticked.clock,
				solid: drawn,
				list: padded,
				tiles: tiles2,
				floor,
				cells: cells2,
				boot: [],
				settle: ran.settle,
				gpu: On({ store: ran.store, full, steer, agents_at, agents, stream_pipeline }),
				dirty: False,
				restarts: restarts2,
				settled: done,
				changed: flags,
			}
		}
	}
}

out : Play -> Frame.Out
out = |play| {
	commands: play.list.bytes(),
	changed: play.changed,
	run: Continue,
	on_arrival: False,
}

retarget : Play, U64, U64 -> Play
retarget = |play, target, depth| {
	{ clock, solid, list, tiles, floor, cells, boot, settle, gpu, dirty, restarts, settled, changed } = play
	{ clock, solid: solid.retarget(target, depth), list, tiles, floor, cells, boot, settle, gpu, dirty, restarts, settled, changed }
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
	instances = device.buffer!({ size: Solid.instance_bytes([cols * rows, 1, 2]), usage: [Vertex], owner: App })?
	pipeline = render.pipeline!(Solid.shape(Screen))?
	group = render.bind_group!(pipeline, 0, [Buf(camera_buffer, 0, 0)])?
	stream_pipeline = render.pipeline!(Solid.stream_shape_below(Screen, layout, goal_byte))?
	var $depth = device.texture!({ width: $surface.width, height: $surface.height, format: Depth32, usage: [Target], owner: App }, [])?
	gpu = Gpu.on(device)
	plan = Steer.plan(config) ?? crash "crowd: bad config"
	store = match Rg.new!(gpu, plan.spec, |b| b.id) {
		Ok(s) => s
		Err(Failed(e)) => return Err(e)
		Err(Refused(_)) => return refuse!(io, "crowd store refused")
	}
	full = match Rg.compile!(gpu, store, plan.graph) {
		Ok(c) => c
		Err(Failed(e)) => return Err(e)
		Err(Refused(_)) => return refuse!(io, "crowd graph refused")
	}
	steer = match Rg.compile!(gpu, store, plan.settled) {
		Ok(c) => c
		Err(Failed(e)) => return Err(e)
		Err(Refused(_)) => return refuse!(io, "crowd graph refused")
	}
	crowd = { store, full, steer, agents_at: Steer.agents_stream(config), agents: config.agents.to_u64(), stream_pipeline: stream_pipeline.id }
	scene = { target: $surface.id, depth: $depth.id, pipeline: pipeline.id, group: group.id, camera: camera_buffer.id, instances: instances.id, vertices: vertices.id, indices: indices.id, clear: { r: 0.02, g: 0.02, b: 0.05, a: 1 } }
	io.write!(|m| { ..m, play: { ..m.play, solid: m.play.solid.ready(scene), gpu: On(crowd) } })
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
		io.write!(|m| { ..m, play: retarget(m.play, target, depth) })
	}
}

refuse! : Io(Model), Str => Try({}, GpuDevice.Error)
refuse! = |io, text| {
	io.write!(|m| { ..m, note: text })
	Ok({})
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
			el("canvas", [attr("data-gpu", "board"), attr("tabindex", "0"), attr("style", "width: 800px; height: 600px; display: block"), Html.on("contextmenu|prevent", |_, m| m)], []),
			el("p", [attr("id", "hud")], [Html.scope("play.restarts", text_of(|m| "restarts ${m.play.restarts.to_str()}")), Html.scope("play.settled", text_of(|m| if m.play.settled " settled" else " settling"))]),
			el("p", [attr("id", "note")], [Html.scope("note", text_of(|m| m.note))]),
		],
	)
