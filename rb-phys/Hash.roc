## The state hash of a result: FNV-1a 64 over (slot, generation, pose bits, velocity bits) of
## the live bodies in slot order, each word as 4 bytes, low byte first. Every backend that
## gives a hash uses this definition. `F32.to_bits` gives one bit pattern for every NaN.
import Phys

Hash :: [].{

	## The hash of no bodies.
	start : U64
	start = 0xCBF29CE484222325

	word : U64, U32 -> U64
	word = |h, w| {
		step = |a, b| a.bitwise_xor(b.to_u64()).times_wrap(0x100000001B3)
		h1 = step(h, w.bitwise_and(0xFF))
		h2 = step(h1, w.shr_zf_wrap(8).bitwise_and(0xFF))
		h3 = step(h2, w.shr_zf_wrap(16).bitwise_and(0xFF))
		step(h3, w.shr_zf_wrap(24))
	}

	f32 : U64, F32 -> U64
	f32 = |h, x| Hash.word(h, x.to_bits())

	## One live body. Call it for the bodies in slot order.
	body : U64, U32, U32, Phys.Pose, Phys.Velocity -> U64
	body = |h, slot, gen, p, v| {
		h1 = Hash.word(Hash.word(h, slot), gen)
		h2 = Hash.f32(Hash.f32(Hash.f32(h1, p.x), p.y), p.z)
		h3 = Hash.f32(Hash.f32(Hash.f32(Hash.f32(h2, p.qx), p.qy), p.qz), p.qw)
		h4 = Hash.f32(Hash.f32(Hash.f32(h3, v.vx), v.vy), v.vz)
		Hash.f32(Hash.f32(Hash.f32(h4, v.wx), v.wy), v.wz)
	}

	## True when step n carries a hash.
	due : U64, U32 -> Bool
	due = |step, every| every != 0 and step % every.to_u64() == 0
}

still : Phys.Velocity
still = { vx: 0.0, vy: 0.0, vz: 0.0, wx: 0.0, wy: 0.0, wz: 0.0 }

# FNV-1a 64 of the bytes "a", "b", "c", "d".
expect Hash.word(Hash.start, 0x64636261) == 0xFC179F83EE0724DD

# FNV-1a 64 of 60 bytes, computed apart from this code.
expect Hash.body(Hash.start, 1, 2, { x: 1.0, y: 2.0, z: 3.0, qx: 0.0, qy: 0.0, qz: 0.0, qw: 1.0 }, { vx: 4.0, vy: 5.0, vz: 6.0, wx: 7.0, wy: 8.0, wz: 9.0 }) == 0xC7C3A2B147C8A2C6

expect Hash.body(Hash.start, 0, 0, Phys.identity, still) != Hash.body(Hash.start, 0, 1, Phys.identity, still)

expect Hash.due(30, 30) and !Hash.due(31, 30) and !Hash.due(30, 0)
