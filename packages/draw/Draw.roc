import Key
import Pen
import rb.Store

## The sprite batches of a frame. A batch draws the entities of one store, one sprite each (the
## entity's `draw` method), at the pose between the last two fixed steps. A frame is `begin`
## (the view uniform), one `batch` per store (one `WriteBuffer` into the shared instance buffer),
## then `finish` (one render pass with one instanced draw per batch):
##
## ```roc
## draw.begin({ width: 800, height: 600 }).batch(w.rocks, alpha, 10000).batch(w.shots, alpha, 2048).finish()
## ```
##
## The batches are calls, not a list of closures: a call of a closure from a list costs
## allocations in each frame on this compiler. The GPU objects come later, from a task: until
## `ready` gets them, the list is empty.
Draw :: { pen : Pen, scene : Draw.Scene, ready : Bool, first : U32, mute : Bool, over : Bool }.{

	## The GPU objects, by their handle ids: the target surface or texture, the sprite pipeline
	## (`Sprites.shape`), its bind group 0 (`Sprites.entries`), the view uniform buffer (16
	## bytes), the instance buffer (`Draw.instance_bytes` of the batch limits) and the atlas cells.
	Scene : { target : U64, pipeline : U64, group : U64, view : U64, instances : U64, cells : U32, clear : { r : F32, g : F32, b : F32, a : F32 } }

	## The bytes of the instance buffer for batches of these limits.
	instance_bytes : List(U32) -> U64
	instance_bytes = |limits| 16 * limits.fold(0, |n, l| n + l.to_u64())

	## A draw with no GPU objects yet, with room for `capacity` bytes of commands. Call it at
	## run time (`init!`), not in a top-level constant.
	new : U64 -> Draw
	new = |capacity| { pen: Pen.new(Key.make({}), capacity), scene: { target: 0, pipeline: 0, group: 0, view: 0, instances: 0, cells: 1, clear: { r: 0, g: 0, b: 0, a: 1 } }, ready: False, first: 0, mute: False, over: False }

	## The GPU objects are made: the next frame draws.
	ready : Draw, Draw.Scene -> Draw
	ready = |draw, scene| {
		{ pen, scene: _, ready: _, first, mute, over } = draw
		{ pen, scene, ready: True, first, mute, over }
	}

	## A new target and its size, after a resize.
	retarget : Draw, U64 -> Draw
	retarget = |draw, target| {
		{ pen, scene, ready: on, first, mute, over } = draw
		{ pen, scene: { ..scene, target }, ready: on, first, mute, over }
	}

	## With `True`, `finish` keeps what is in the target instead of clearing it: a HUD over a 3D
	## pass (`Solid.overlay`). The default is `False`.
	keep : Draw, Bool -> Draw
	keep = |draw, on_top| {
		{ pen, scene, ready: on, first, mute, over: _ } = draw
		{ pen, scene, ready: on, first, mute, over: on_top }
	}

	## Whether `ready` was called.
	is_ready : Draw -> Bool
	is_ready = |draw| draw.ready

	## Start the frame's commands: the view uniform of a field of `width` by `height` pixels.
	begin : Draw, { width : U32, height : U32 } -> Draw
	begin = |draw, size| {
		{ pen, scene, ready: on, first: _, mute: _, over } = draw
		key = Key.make({})
		view = (size.width.to_f32().to_bits(), size.height.to_f32().to_bits(), scene.cells.to_f32().to_bits(), 0)
		{ pen: if (on) pen.reset(key).write4(key, scene.view, view) else pen.reset(key), scene, ready: on, first: 0, mute: False, over }
	}

	## One batch: each entity of `store` draws itself (`e.draw`) at its pose between the last two
	## fixed steps (`alpha`), at most `limit` sprites, after the batches before it in the
	## instance buffer. Its draw is part of the pass that `finish` writes.
	batch : Draw, Store(e), F32, U32 -> Draw where [e.pose : e -> Store.Pose, e.draw : e, Pen, Store.Pose -> Pen]
	batch = |draw, store, alpha, limit| {
		{ pen, scene, ready: on, first, mute, over } = draw
		if on and !mute {
			key = Key.make({})
			opened = pen.begin_batch(key, scene.instances, first, limit)
			drawn = store.fold_poses(alpha, opened, |p, item, at| item.draw(p, at))
			{ pen: drawn.end_batch(key), scene, ready: on, first: first + limit, mute, over }
		} else {
			{ pen, scene, ready: on, first, mute, over }
		}
	}

	## End the frame's commands: one render pass with one instanced draw per batch.
	finish : Draw -> Draw
	finish = |draw| {
		{ pen, scene, ready: on, first, mute, over } = draw
		if on and !mute {
			key = Key.make({})
			{ pen: pen.pass(key, { target: scene.target, keep: over, pipeline: scene.pipeline, group: scene.group, clear: scene.clear }), scene, ready: on, first, mute, over }
		} else {
			{ pen, scene, ready: on, first, mute, over }
		}
	}

	## With `True`, draw nothing until the next `begin`: `batch` and `finish` do nothing, so the list of an
	## arrival turn holds no render pass. Posts still go in.
	quiet : Draw, Bool -> Draw
	quiet = |draw, on_turn| {
		{ pen, scene, ready: on, first, mute: _, over } = draw
		{ pen, scene, ready: on, first, mute: on_turn, over }
	}

	## A `Post` record for a service in the frame's commands (`Pen.post`), so a `Sim` can seal
	## into the draw: `sim.seal(draw)`. Call it after `begin`.
	post : Draw, U32, U64, List(U8) -> Draw
	post = |draw, port, stamp, data| {
		{ pen, scene, ready: on, first, mute, over } = draw
		{ pen: pen.post(port, stamp, data), scene, ready: on, first, mute, over }
	}

	## The command list of the last frame, for `Frame.Out.commands`: the pen's own list, so the
	## next frame writes into the same memory. Empty until `ready`, except for posts.
	commands : Draw -> List(U8)
	commands = |draw| {
		list = draw.pen.commands(Key.make({}))
		if (draw.ready or list.len() > 4) list else []
	}
}

# ------------------------------------------------------------ tests

Dot := { x : F32, cell : U32 }.{
	pose : Dot -> Store.Pose
	pose = |d| { x: d.x, y: 1, angle: 0 }

	alive : Dot -> Bool
	alive = |_d| True

	draw : Dot, Pen, Store.Pose -> Pen
	draw = |d, pen, at| pen.sprite(Pen.sprite_of({ cell: d.cell, size: 1 }), at)
}

words : List(U8) -> List(U32)
words = |b| {
	var $out = []
	var $at = 0.U64
	while $at + 4 <= b.len() {
		$out = $out.append(U32.from_le_bytes(b, $at) ?? 0)
		$at = $at + 4
	}
	$out
}

dots : List(F32) -> Store(Dot)
dots = |xs| xs.fold(Store.with_capacity(4), |s, x| s.spawn({ x, cell: 2 }).0)

test_scene : Draw.Scene
test_scene = { target: 11, pipeline: 12, group: 13, view: 14, instances: 15, cells: 4, clear: { r: 0, g: 0, b: 0, a: 1 } }

expect Draw.instance_bytes([10, 6]) == 256

# Before `ready` a frame has no commands.
expect {
	d = Draw.new(256).begin({ width: 8, height: 4 }).batch(dots([1]), 0, 4).finish()
	d.commands() == [] and !d.is_ready()
}

# The view uniform, one batch per store after the batches before it, one pass.
expect {
	d = Draw.new(256).ready(test_scene).begin({ width: 8, height: 4 }).batch(dots([1, 2]), 0, 3).batch(dots([5]), 0, 4).finish()
	words(d.commands()) == [
		1,
		0x0009_0201,
		14,
		0,
		0,
		16,
		0x41000000,
		0x40800000,
		0x40800000,
		0,
		0x0201,
		14,
		15,
		0,
		0,
		32,
		0x3F800000,
		0x3F800000,
		0,
		258,
		0x40000000,
		0x3F800000,
		0,
		258,
		0x0201,
		10,
		15,
		48,
		0,
		16,
		0x40A00000,
		0x3F800000,
		0,
		258,
		0x0009_0101,
		11,
		0,
		0,
		0,
		0,
		0x3F800000,
		0,
		0,
		0x0002_0103,
		12,
		0x0004_0104,
		0,
		13,
		0,
		0x0005_0107,
		6,
		2,
		0,
		0,
		0x0005_0107,
		6,
		1,
		0,
		3,
		0x0001_0102,
	]
}

# The next frame starts again from the contract word; a new target after a resize.
expect {
	d0 = Draw.new(256).ready(test_scene).begin({ width: 8, height: 4 }).batch(dots([1, 2]), 0, 3).finish()
	d = d0.retarget(21).begin({ width: 8, height: 4 }).finish()
	words(d.commands()) == [1, 0x0009_0201, 14, 0, 0, 16, 0x41000000, 0x40800000, 0x40800000, 0, 0x0009_0101, 21, 0, 0, 0, 0, 0x3F800000, 0, 0, 0x0002_0103, 12, 0x0004_0104, 0, 13, 0, 0x0001_0102]
}

# Each frame's batches start at instance 0 again.
expect {
	d0 = Draw.new(256).ready(test_scene).begin({ width: 8, height: 4 }).batch(dots([1]), 0, 3).finish()
	d = d0.begin({ width: 8, height: 4 }).batch(dots([1]), 0, 3).finish()
	words(d.commands()).drop_first(10).take_first(6) == [0x0201, 10, 15, 0, 0, 16]
}

# With `keep`, the pass loads the target; `begin` keeps the setting.
expect {
	d = Draw.new(256).ready(test_scene).keep(True).begin({ width: 8, height: 4 }).finish()
	words(d.commands()).drop_first(10).take_first(3) == [0x0009_0101, 11, 1]
}

expect {
	d = Draw.new(256).ready(test_scene).keep(True).keep(False).begin({ width: 8, height: 4 }).finish()
	words(d.commands()).drop_first(10).take_first(3) == [0x0009_0101, 11, 0]
}

# A post goes out before the GPU objects are there, and with no pass in an arrival turn.
expect {
	d = Draw.new(256).begin({ width: 8, height: 4 }).post(3, 5, [9])
	words(d.commands()) == [1, 0x0006_0601, 3, 5, 0, 1, 9]
}

expect Draw.new(256).begin({ width: 8, height: 4 }).commands() == []

# A quiet frame has its view uniform and posts, and no batch or pass until the next `begin`.
expect {
	d = Draw.new(256).ready(test_scene).begin({ width: 8, height: 4 }).quiet(True).batch(dots([1]), 0, 3).finish()
	words(d.commands()) == [1, 0x0009_0201, 14, 0, 0, 16, 0x41000000, 0x40800000, 0x40800000, 0]
		and words(d.begin({ width: 8, height: 4 }).batch(dots([1]), 0, 3).finish().commands()).len() > 20
}
