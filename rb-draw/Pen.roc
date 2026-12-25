import Key
import rb.Store

## The draw encoder of rocco-boink. It holds the GPU command list of the frame (contract 1 of
## the roc-boink command list: little-endian words, a header word with the op in the low 16
## bits and the length in words in the high 16). A draw function gets a `Pen` and appends one
## sprite with `sprite`; it never gets the bytes. The engine methods need a `Key`, which only
## rb-draw can make, so user code cannot take the list, clear it or open a batch.
##
## A batch is one `WriteBuffer` (0x0201, in the long form: the header word holds the op only and
## the next word the length) of the instances of one paint. The engine opens it before the draw
## functions run and patches its length and byte count after them, so no list of draws is built.
## The list keeps its capacity from frame to frame: `reset` keeps it.
Pen :: { bytes : List(U8), open : U64, count : U32, limit : U32, batches : List(U32) }.{

	## A sprite of the atlas: its cell and its size in pixels. Made by `sprite_of`.
	Sprite :: { look : U32 }.{

		## The instance word of the sprite: the cell in bits 0 to 7, the size in bits 8 to 31.
		look : Pen.Sprite -> U32
		look = |s| s.look
	}

	## The sprite of atlas cell `cell` (0 to 255) drawn `size` pixels wide and high.
	sprite_of : { cell : U32, size : U32 } -> Pen.Sprite
	sprite_of = |{ cell, size }| { look: cell.min(255) + 256 * size.min(0xFF_FFFF) }

	## Append one sprite to the open batch: x, y, angle and the look, four words. A sprite past
	## the batch's limit, or outside a batch, is dropped.
	sprite : Pen, Pen.Sprite, Store.Pose -> Pen
	sprite = |pen, s, at| {
		{ bytes, open, count, limit, batches } = pen
		if count < limit {
			{
				bytes: bytes |> word(at.x.to_bits()) |> word(at.y.to_bits()) |> word(at.angle.to_bits()) |> word(s.look),
				open,
				count: count + 1,
				limit,
				batches,
			}
		} else {
			{ bytes, open, count, limit, batches }
		}
	}

	## The sprites of the open batch so far.
	batch_len : Pen -> U32
	batch_len = |pen| pen.count

	## Engine: a list with room for `capacity` bytes.
	new : Key, U64 -> Pen
	new = |_key, capacity| { bytes: List.with_capacity(capacity) |> word(1), open: 0, count: 0, limit: 0, batches: List.with_capacity(16) }

	## Engine: the list with the contract word only, at the same capacity.
	reset : Pen, Key -> Pen
	reset = |pen, _key| {
		{ bytes, open: _, count: _, limit: _, batches } = pen
		{ bytes: bytes.clear() |> word(1), open: 0, count: 0, limit: 0, batches: batches.clear() }
	}

	## Engine: `WriteBuffer` of four words at byte 0 of `buffer`.
	write4 : Pen, Key, U64, (U32, U32, U32, U32) -> Pen
	write4 = |pen, _key, buffer, (a, b, c, d)| {
		{ bytes, open, count, limit, batches } = pen
		{
			bytes: bytes |> word(0x0201 + 65536 * 9) |> word(buffer.to_u32_wrap()) |> word(0) |> word(0) |> word(16) |> word(a) |> word(b) |> word(c) |> word(d),
			open,
			count,
			limit,
			batches,
		}
	}

	## Engine: open a batch of at most `limit` sprites, written to `buffer` from instance
	## `first` (16 bytes an instance).
	begin_batch : Pen, Key, U64, U32, U32 -> Pen
	begin_batch = |pen, _key, buffer, first, limit| {
		{ bytes, open: _, count: _, limit: _, batches } = pen
		offset = 16 * first.to_u64()
		at = bytes.len()
		{
			bytes: bytes |> word(0x0201) |> word(6) |> word(buffer.to_u32_wrap()) |> word(offset.to_u32_wrap()) |> word(offset.shr_zf_wrap(32).to_u32_wrap()) |> word(0),
			open: at,
			count: 0,
			limit,
			batches: batches.append(first),
		}
	}

	## Engine: close the batch: patch its length and byte count in place.
	end_batch : Pen, Key -> Pen
	end_batch = |pen, _key| {
		{ bytes, open, count, limit: _, batches } = pen
		{
			bytes: bytes |> patch(open + 4, 6 + 4 * count) |> patch(open + 20, 16 * count),
			open: 0,
			count: 0,
			limit: 0,
			batches: batches.append(count),
		}
	}

	## Engine: one render pass into `target`, cleared to `clear` (with `keep`, what is in the
	## target stays), that draws each batch of the frame with `pipeline` and bind group `group`
	## (group 0): 6 vertices an instance.
	pass : Pen, Key, { target : U64, keep : Bool, pipeline : U64, group : U64, clear : { r : F32, g : F32, b : F32, a : F32 } } -> Pen
	pass = |pen, _key, p| {
		{ bytes, open, count, limit, batches } = pen
		load = match p.keep {
			True => 1
			False => 0
		}
		head = bytes
			|> word(0x0101 + 65536 * 9)
			|> word(p.target.to_u32_wrap())
			|> word(load)
			|> word(p.clear.r.to_bits())
			|> word(p.clear.g.to_bits())
			|> word(p.clear.b.to_bits())
			|> word(p.clear.a.to_bits())
			|> word(0)
			|> word(0)
			|> word(0x0103 + 65536 * 2)
			|> word(p.pipeline.to_u32_wrap())
			|> word(0x0104 + 65536 * 4)
			|> word(0)
			|> word(p.group.to_u32_wrap())
			|> word(0)
		var $out = head
		var $i = 0.U64
		while $i + 1 < batches.len() {
			first = batches.get($i) ?? 0
			n = batches.get($i + 1) ?? 0
			if n > 0 {
				$out = $out |> word(0x0107 + 65536 * 5) |> word(6) |> word(n) |> word(0) |> word(first)
			}
			$i = $i + 2
		}
		{ bytes: $out |> word(0x0102 + 65536), open, count, limit, batches }
	}

	## Engine: one word (for the records of `Solid`).
	put : Pen, Key, U32 -> Pen
	put = |pen, _key, w| {
		{ bytes, open, count, limit, batches } = pen
		{ bytes: bytes |> word(w), open, count, limit, batches }
	}

	## Engine: open a `WriteBuffer` (in the long form) at byte `offset` of `buffer`. The words
	## put after it are its data, until `close_write`.
	open_write : Pen, Key, U64, U64 -> Pen
	open_write = |pen, _key, buffer, offset| {
		{ bytes, open: _, count, limit, batches } = pen
		at = bytes.len()
		{
			bytes: bytes |> word(0x0201) |> word(6) |> word(buffer.to_u32_wrap()) |> word(offset.to_u32_wrap()) |> word((offset // 4294967296).to_u32_wrap()) |> word(0),
			open: at,
			count,
			limit,
			batches,
		}
	}

	## Engine: append the records of another command list, without its contract word.
	append : Pen, Key, List(U8) -> Pen
	append = |pen, _key, list| {
		{ bytes, open, count, limit, batches } = pen
		var $out = bytes
		var $i = 4.U64
		while $i < list.len() {
			$out = $out.append(list.get($i) ?? 0)
			$i = $i + 1
		}
		{ bytes: $out, open, count, limit, batches }
	}

	## Engine: close the write that `open_write` opened: patch its length and byte count from
	## the words after it.
	close_write : Pen, Key -> Pen
	close_write = |pen, _key| {
		{ bytes, open, count, limit, batches } = pen
		data = (bytes.len() - open - 24).to_u32_wrap()
		{ bytes: bytes |> patch(open + 4, 6 + data // 4) |> patch(open + 20, data), open: 0, count, limit, batches }
	}

	## `Post` (0x0601): the bytes for the service of port `port`, with the number `stamp`. A
	## physics world in a Worker uses it (`Sim.seal`).
	post : Pen, U32, U64, List(U8) -> Pen
	post = |pen, port, stamp, data| {
		{ bytes, open, count, limit, batches } = pen
		len = data.len()
		n = 5 + (len + 3) // 4
		head = if (n <= 65535) bytes |> word(0x0601 + 65536 * n.to_u32_wrap()) else bytes |> word(0x0601) |> word((n + 1).to_u32_wrap())
		var $out = head |> word(port) |> word(stamp.to_u32_wrap()) |> word(stamp.shr_zf_wrap(32).to_u32_wrap()) |> word(len.to_u32_wrap())
		var $i = 0.U64
		while $i < len {
			$out = $out.append(data.get($i) ?? 0)
			$i = $i + 1
		}
		while $out.len() % 4 != 0 {
			$out = $out.append(0)
		}
		{ bytes: $out, open, count, limit, batches }
	}

	## Engine: the command list, for `Frame.Out.commands`.
	commands : Pen, Key -> List(U8)
	commands = |pen, _key| pen.bytes

	## Escape hatch: one record that `Pen` has no method for, op and argument words. The host
	## checks it and reports `CommandInvalid` for a bad one.
	dangerous_record : Pen, U32, List(U32) -> Pen
	dangerous_record = |pen, op, args| {
		{ bytes, open, count, limit, batches } = pen
		len = args.len() + 1
		head = if (len <= 65535) bytes |> word(op.bitwise_and(0xFFFF) + 65536 * len.to_u32_wrap()) else bytes |> word(op.bitwise_and(0xFFFF)) |> word((len + 1).to_u32_wrap())
		{ bytes: args.fold(head, |b, a| b |> word(a)), open, count, limit, batches }
	}
}

# Append a little-endian word.
word : List(U8), U32 -> List(U8)
word = |b, w|
	b
		.append(w.to_u8_wrap())
		.append(w.shr_zf_wrap(8).to_u8_wrap())
		.append(w.shr_zf_wrap(16).to_u8_wrap())
		.append(w.shr_zf_wrap(24).to_u8_wrap())

# Write the word at byte `at` in place.
patch : List(U8), U64, U32 -> List(U8)
patch = |b, at, w| {
	b0 = b.set(at, w.to_u8_wrap()) ?? []
	b1 = b0.set(at + 1, w.shr_zf_wrap(8).to_u8_wrap()) ?? []
	b2 = b1.set(at + 2, w.shr_zf_wrap(16).to_u8_wrap()) ?? []
	b2.set(at + 3, w.shr_zf_wrap(24).to_u8_wrap()) ?? []
}

# ------------------------------------------------------------ tests

# The words of a list.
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

k : Key
k = Key.make({})

pose : F32, F32, F32 -> Store.Pose
pose = |x, y, angle| { x, y, angle }

dot : Pen.Sprite
dot = Pen.sprite_of({ cell: 3, size: 10 })

expect dot.look() == 3 + 2560 and Pen.sprite_of({ cell: 300, size: 2 }).look() == 255 + 512

expect words(Pen.new(k, 64).commands(k)) == [1]

# A batch: the long form, its length and byte count patched after two sprites.
expect {
	pen = Pen.new(k, 64).begin_batch(k, 7, 3, 10).sprite(dot, pose(1, 2, 0.5)).sprite(dot, pose(3, 4, 0)).end_batch(k)
	words(pen.commands(k)) == [1, 0x0201, 14, 7, 48, 0, 32, 0x3F800000, 0x40000000, 0x3F000000, 2563, 0x40400000, 0x40800000, 0, 2563]
}

# An empty batch has length 6 and no bytes.
expect words(Pen.new(k, 64).begin_batch(k, 7, 0, 10).end_batch(k).commands(k)) == [1, 0x0201, 6, 7, 0, 0, 0]

# Past the limit, and outside a batch, a sprite is dropped.
expect {
	pen = Pen.new(k, 64).begin_batch(k, 7, 0, 1).sprite(dot, pose(1, 1, 1)).sprite(dot, pose(2, 2, 2))
	pen.batch_len() == 1 and words(pen.end_batch(k).sprite(dot, pose(5, 5, 5)).commands(k)) == [1, 0x0201, 10, 7, 0, 0, 16, 0x3F800000, 0x3F800000, 0x3F800000, 2563]
}

# A big first instance: the offset's high word.
expect words(Pen.new(k, 64).begin_batch(k, 7, 0x1000_0000, 1).end_batch(k).commands(k)) == [1, 0x0201, 6, 7, 0, 1, 0]

# The pass draws each batch that has sprites, from its first instance.
expect {
	pen = Pen.new(k, 64)
		.begin_batch(k, 7, 0, 4)
		.sprite(dot, pose(0, 0, 0))
		.end_batch(k)
		.begin_batch(k, 7, 4, 4)
		.end_batch(k)
		.begin_batch(k, 7, 8, 4)
		.sprite(dot, pose(0, 0, 0))
		.sprite(dot, pose(0, 0, 0))
		.end_batch(k)
		.pass(k, { target: 5, keep: Bool.False, pipeline: 6, group: 9, clear: { r: 0, g: 0.5, b: 1, a: 1 } })
	tail = words(pen.commands(k)).drop_first(1 + 10 + 6 + 14)
	tail == [0x0009_0101, 5, 0, 0, 0x3F000000, 0x3F800000, 0x3F800000, 0, 0, 0x0002_0103, 6, 0x0004_0104, 0, 9, 0, 0x0005_0107, 6, 1, 0, 0, 0x0005_0107, 6, 2, 0, 8, 0x0001_0102]
}

# With `keep`, the pass loads the target.
expect words(Pen.new(k, 64).pass(k, { target: 5, keep: Bool.True, pipeline: 6, group: 9, clear: { r: 0, g: 0, b: 0, a: 0 } }).commands(k)).take_first(4) == [1, 0x0009_0101, 5, 1]

# `append` puts the records of another list after these, without its contract word.
expect words(Pen.new(k, 64).put(k, 7).append(k, Pen.new(k, 64).put(k, 8).put(k, 9).commands(k)).commands(k)) == [1, 7, 8, 9]

expect words(Pen.new(k, 64).append(k, []).commands(k)) == [1]

# reset keeps the contract word only; the batches of the last frame are gone.
expect {
	pen = Pen.new(k, 64).begin_batch(k, 7, 0, 4).sprite(dot, pose(0, 0, 0)).end_batch(k).reset(k)
	words(pen.pass(k, { target: 1, keep: Bool.False, pipeline: 2, group: 3, clear: { r: 0, g: 0, b: 0, a: 0 } }).commands(k)) == [1, 0x0009_0101, 1, 0, 0, 0, 0, 0, 0, 0, 0x0002_0103, 2, 0x0004_0104, 0, 3, 0, 0x0001_0102]
}

expect words(Pen.new(k, 64).write4(k, 4, (1, 2, 3, 4)).commands(k)) == [1, 0x0009_0201, 4, 0, 0, 16, 1, 2, 3, 4]

expect words(Pen.new(k, 64).dangerous_record(0x1_0105, [1, 2]).commands(k)) == [1, 0x0003_0105]
	.concat([1, 2])

# A record of more than 65535 words takes the long form.
expect {
	big = Pen.new(k, 64).dangerous_record(0x0201, List.repeat(0, 65535)).commands(k)
	head = words(big.sublist({ start: 4, len: 8 }))
	head == [0x0201, 65537] and big.len() == 4 + 4 * 65537
}

expect patch([9, 9, 9, 9, 9], 1, 0x01020304) == [9, 4, 3, 2, 1]

# The words of core's `Encoder.post`: header, port, stamp, byte count, the bytes, padded.
expect words(Pen.new(k, 64).post(7, 0x1_0000_0002, [1, 2, 3, 4, 5]).commands(k)) == [1, 0x0007_0601, 7, 2, 1, 5, 0x04030201, 5]

expect words(Pen.new(k, 64).post(7, 1, []).commands(k)) == [1, 0x0005_0601, 7, 1, 0, 0]

# The long form past 65535 words.
expect {
	big = Pen.new(k, 64).post(1, 1, List.repeat(0, 262124)).commands(k)
	words(big.sublist({ start: 4, len: 8 })) == [0x0601, 65537]
}

expect {
	short = Pen.new(k, 64).post(1, 1, List.repeat(0, 262120)).commands(k)
	words(short.sublist({ start: 4, len: 4 })) == [0xFFFF_0601]
}

# The words of `Solid`: a write opened, two words, closed; then one word more.
expect words(Pen.new(k, 64).open_write(k, 7, 0x1_0000_0030).put(k, 5).put(k, 6).close_write(k).put(k, 9).commands(k)) == [1, 0x0201, 8, 7, 0x30, 1, 8, 5, 6, 9]

expect words(Pen.new(k, 64).open_write(k, 7, 0).close_write(k).commands(k)) == [1, 0x0201, 6, 7, 0, 0, 0]
