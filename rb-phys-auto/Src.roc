import phys.Wire

## The source of a result that `Sim` reads: the frame's mail of a Worker or GPU world, or the
## bytes of an inline world. `u32_at` reads a word of either, so `Sim` takes one type from every
## backend.
Src(m) :: [Mail(m), Bytes(Wire.Bytes)].{

	## The source of the mail of a Worker or GPU world.
	mail : m -> Src(m)
	mail = |m| Mail(m)

	## The source of the bytes of an inline world.
	bytes : Wire.Bytes -> Src(m)
	bytes = |b| Bytes(b)

	## The word at byte offset `at` of the result.
	u32_at : Src(m), U64 -> U32
		where [m.u32_at : m, U64 -> U32]
	u32_at = |src, at|
		match src {
			Mail(m) => m.u32_at(at)
			Bytes(b) => Wire.Bytes.u32_at(b, at)
		}
}

# Tests.

bytes_src : Src(Wire.Bytes)
bytes_src = Src.bytes(Wire.Bytes.new([1, 0, 0, 0, 2, 0, 0, 0]))

expect Src.u32_at(bytes_src, 4) == 2
expect Src.u32_at(bytes_src, 0) == 1
expect Src.u32_at(Src.mail(Wire.Bytes.new([9, 0, 0, 0])), 0) == 9
