import core.Encoder
import draw.Draw
import draw.Pen
import rb.Store

## The words of a command list, after the contract word.
Golden :: [].{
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
}

# Draw's engine methods need a Key that only rb-draw makes, and core's handles (buffers,
# surfaces, pipelines, bind groups) are opaque outside their packages. So each expected list
# is built from the records of core that take plain numbers (`post`, `draw`, `end_pass`,
# `f32`, `u32`), and the rest from `u32`, by the layout that the docs of `Encoder` give.
Dot := { x : F32, cell : U32 }.{
	pose : Dot -> Store.Pose
	pose = |d| { x: d.x, y: 1, angle: 0 }

	alive : Dot -> Bool
	alive = |_d| True

	draw : Dot, Pen, Store.Pose -> Pen
	draw = |d, pen, at| pen.sprite(Pen.sprite_of({ cell: d.cell, size: 1 }), at)
}

dots : List(F32) -> Store(Dot)
dots = |xs| xs.fold(Store.with_capacity(4), |s, x| s.spawn({ x, cell: 2 }).0)

test_scene : Draw.Scene
test_scene = { target: 11, pipeline: 12, group: 13, view: 14, instances: 15, cells: 4, clear: { r: 0, g: 0, b: 0, a: 1 } }

# WriteBuffer (0x0201) of the view uniform: 16 bytes at byte 0 of buffer 14 (`write4`).
view_record : Encoder -> Encoder
view_record = |e|
	e.u32(0x0009_0201).u32(14).u32(0).u32(0).u32(16).f32(8).f32(4).f32(4).u32(0)

# The long form of the WriteBuffer of a batch of `n` sprites at byte 0 of buffer 15: the length
# word counts the record and its length word.
batch_record : Encoder, U32 -> Encoder
batch_record = |e, n|
	e.u32(0x0201).u32(6 + 4 * n).u32(15).u32(0).u32(0).u32(16 * n)

# BeginPass (0x0101) into texture 11 with a clear to opaque black, the pipeline 12, bind group
# 13 at index 0 with no offsets, one Draw of `n` instances when `n` is more than 0, EndPass.
pass_record : Encoder, U32 -> Encoder
pass_record = |e, n| {
	head = e
		.u32(0x0009_0101).u32(11).u32(0).f32(0).f32(0).f32(0).f32(1).f32(0).f32(0)
		.u32(0x0002_0103).u32(12)
		.u32(0x0004_0104).u32(0).u32(13).u32(0)
	drawn = if n > 0 { head.draw({ vertices: 6, instances: n }) } else { head }
	drawn.end_pass()
}

# The contract word alone.
expect Draw.new(64).ready(test_scene).commands() == Encoder.new({}).bytes()

# Post (0x0601): the same words for a payload of 5 bytes (padded) and for an empty one.
expect Golden.words(Draw.new(64).post(7, 0x1_0000_0002, [1, 2, 3, 4, 5]).commands()) == Golden.words(Encoder.new({}).post(7, 0x1_0000_0002, [1, 2, 3, 4, 5]).bytes())

expect Golden.words(Draw.new(64).post(1, 1, []).commands()) == Golden.words(Encoder.new({}).post(1, 1, []).bytes())

# A frame with two sprites in one batch: the view uniform, the batch, the pass.
expect {
	pen = Draw.new(256).ready(test_scene).begin({ width: 8, height: 4 }).batch(dots([1, 2]), 0, 3).finish().commands()
	want = pass_record(
		batch_record(view_record(Encoder.new({})), 2)
			.f32(1).f32(1).f32(0).u32(258)
			.f32(2).f32(1).f32(0).u32(258),
		2,
	)
	Golden.words(pen) == Golden.words(want.bytes())
}

# A frame whose batch holds no sprite: the batch record with a byte count of 0, and no Draw.
expect {
	pen = Draw.new(256).ready(test_scene).begin({ width: 8, height: 4 }).batch(dots([]), 0, 4).finish().commands()
	want = pass_record(batch_record(view_record(Encoder.new({})), 0), 0)
	Golden.words(pen) == Golden.words(want.bytes())
}
