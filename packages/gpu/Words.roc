## Little-endian 32-bit words in byte lists: for twins and for readers of answers. Reads past
## the end give 0; writes past the end are left out.
Words :: [].{

	## The word at byte `at`.
	get : List(U8), U64 -> U32
	get = |bytes, at| U32.from_le_bytes(bytes, at) ?? 0

	## The number with the bits of the word at byte `at`.
	get_f32 : List(U8), U64 -> F32
	get_f32 = |bytes, at| F32.from_bits(Words.get(bytes, at))

	## The word `w` at byte `at`, in place when the list is unique.
	set : List(U8), U64, U32 -> List(U8)
	set = |bytes, at, w| {
		b0 = poke(bytes, at, w.to_u8_wrap())
		b1 = poke(b0, at + 1, w.shr_zf_wrap(8).to_u8_wrap())
		b2 = poke(b1, at + 2, w.shr_zf_wrap(16).to_u8_wrap())
		poke(b2, at + 3, w.shr_zf_wrap(24).to_u8_wrap())
	}

	## The bits of `x` at byte `at`.
	set_f32 : List(U8), U64, F32 -> List(U8)
	set_f32 = |bytes, at, x| Words.set(bytes, at, x.to_bits())

	## The words as bytes.
	bytes_of : List(U32) -> List(U8)
	bytes_of = |ws| ws.fold(List.with_capacity(4 * ws.len()), |out, w| append(out, w))

	## The words of the bytes (a last part word is left out).
	words_of : List(U8) -> List(U32)
	words_of = |bytes| {
		var $out = List.with_capacity(bytes.len() // 4)
		var $at = 0
		while $at + 4 <= bytes.len() {
			$out = $out.append(Words.get(bytes, $at))
			$at = $at + 4
		}
		$out
	}

	## Every invocation of a dispatch of `groups` workgroups of `workgroup` invocations, by
	## global id: x first, then y, then z. One order that a GPU could also take.
	each : { x : U32, y : U32, z : U32 }, U32, s, (s, { x : U32, y : U32, z : U32 } -> s) -> s
	each = |groups, workgroup, init, f| {
		width = groups.x * workgroup
		var $acc = init
		var $z = 0
		while $z < groups.z {
			var $y = 0
			while $y < groups.y {
				var $x = 0
				while $x < width {
					$acc = f($acc, { x: $x, y: $y, z: $z })
					$x = $x + 1
				}
				$y = $y + 1
			}
			$z = $z + 1
		}
		$acc
	}
}

# The byte `b` at `at`; past the end it is left out. `bytes.set(at, b) ?? bytes` would keep a
# second reference to the list, so that every write copied the whole list.
poke : List(U8), U64, U8 -> List(U8)
poke = |bytes, at, b|
	if at < bytes.len() {
		bytes.set(at, b) ?? []
	} else {
		bytes
	}

append : List(U8), U32 -> List(U8)
append = |out, w|
	out
		.append(w.to_u8_wrap())
		.append(w.shr_zf_wrap(8).to_u8_wrap())
		.append(w.shr_zf_wrap(16).to_u8_wrap())
		.append(w.shr_zf_wrap(24).to_u8_wrap())

expect Words.get([1, 2, 3, 4, 5], 1) == 0x05040302

expect Words.get([1, 2, 3], 0) == 0

expect Words.set([0, 0, 0, 0, 0], 1, 0x0A0B0C0D) == [0, 0x0D, 0x0C, 0x0B, 0x0A]

expect Words.set([0, 0, 0], 0, 7) == [7, 0, 0]

expect Words.get_f32(Words.set_f32([0, 0, 0, 0], 0, 1.5), 0) == 1.5

expect Words.words_of(Words.bytes_of([1, 0xFFFF_FFFF, 3])) == [1, 0xFFFF_FFFF, 3]

expect Words.words_of([1, 0, 0, 0, 9]) == [1]

expect Words.each({ x: 2, y: 2, z: 1 }, 2, [], |l, id| l.append(id.x + 10 * id.y)) == [0, 1, 2, 3, 10, 11, 12, 13]

expect Words.each({ x: 1, y: 1, z: 2 }, 1, [], |l, id| l.append(id.z)) == [0, 1]

expect Words.each({ x: 0, y: 1, z: 1 }, 64, 0, |n, _| n + 1) == 0
