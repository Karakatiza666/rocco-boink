// The boxes of examples/rays: box i at step s. Each axis of its centre goes up and down (a
// triangle wave of an integer phase), so every value is a multiple of 1 / 64 and the CPU twin has
// the same bits. Writes the box of the LBVH (min, max) and the 48-byte instance of the draw.
struct Params { n : u32, step : u32, side : u32, pad : u32 }
struct Box { lx : f32, ly : f32, lz : f32, hx : f32, hy : f32, hz : f32 }
struct Instance { x : f32, y : f32, z : f32, colour : u32, qx : f32, qy : f32, qz : f32, qw : f32, sx : f32, sy : f32, sz : f32, kind : u32 }

@group(0) @binding(0) var<storage, read> params : Params;
@group(0) @binding(1) var<storage, read_write> boxes : array<Box>;
@group(0) @binding(2) var<storage, read_write> instances : array<Instance>;

fn mix_bits(i : u32, k : u32) -> u32 {
	let a = (i * 2654435761u) ^ (k * 0x9E3779B9u);
	let b = (a ^ (a >> 15u)) * 2246822519u;
	let c = (b ^ (b >> 13u)) * 3266489917u;
	return c ^ (c >> 16u);
}

// The triangle wave of a phase, from 0 to 4095.
fn wave(p : u32) -> u32 {
	return select(~p, p, p < 0x80000000u) >> 19u;
}

fn phase(i : u32, axis : u32) -> u32 {
	let speed = 0x00200000u + (mix_bits(i, 3u + axis) >> 11u);
	return mix_bits(i, axis) + params.step * speed;
}

@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) gid : vec3<u32>) {
	let i = gid.x;
	if (i >= params.n) {
		return;
	}
	let x = f32(wave(phase(i, 0u))) * 0.015625 - 32.0;
	let y = f32(wave(phase(i, 1u)) >> 2u) * 0.015625 + 0.75;
	let z = f32(wave(phase(i, 2u))) * 0.015625 - 32.0;
	let h = f32(mix_bits(i, 6u) & 31u) * 0.015625 + 0.25;
	boxes[i] = Box(x - h, y - h, z - h, x + h, y + h, z + h);
	let c = mix_bits(i, 7u);
	let colour = 0xFF000000u | (60u + (c & 63u)) | ((90u + ((c >> 8u) & 63u)) << 8u) | (200u << 16u);
	instances[i] = Instance(x, y, z, colour, 0.0, 0.0, 0.0, 1.0, h, h, h, 0u);
}
