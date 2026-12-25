// LBVH: the 30-bit Morton code of each box centre, as the pair (code, slot) for the radix sort.
// Each axis maps the centre bounds to 1024 cells with a scale that is a power of two, so every
// step is exact or one correctly rounded operation: the codes are the same on every device.
struct Params { n : u32, box_words : u32, box_at : u32, rays : u32, queries : u32, cap : u32 }
struct Pair { key : u32, value : u32 }

@group(0) @binding(0) var<storage, read> params : Params;
@group(0) @binding(1) var<storage, read> boxes : array<u32>;
@group(0) @binding(2) var<storage, read> bounds : array<u32>;
@group(0) @binding(3) var<storage, read_write> pairs : array<Pair>;

fn unkey(k : u32) -> u32 {
	return select(~k, k & 0x7FFFFFFFu, (k & 0x80000000u) != 0u);
}

// 1024 / 2^k for the smallest power of two 2^k at or above the extent; 0 for an extent below
// 2^-40, an infinite one or no extent.
fn scale(extent : f32) -> f32 {
	let b = bitcast<u32>(extent);
	let e = (b >> 23u) & 255u;
	if (e < 87u || e == 255u || (b & 0x80000000u) != 0u) {
		return 0.0;
	}
	let up = select(0u, 1u, (b & 0x7FFFFFu) != 0u);
	return bitcast<f32>((264u - e - up) << 23u);
}

fn cell(c : f32, lo : f32, s : f32) -> u32 {
	if (s == 0.0) {
		return 0u;
	}
	return min(u32((c - lo) * s), 1023u);
}

// The 10 low bits of v, two zero bits after each.
fn spread(v : u32) -> u32 {
	var x = v & 0x3FFu;
	x = (x | (x << 16u)) & 0x030000FFu;
	x = (x | (x << 8u)) & 0x0300F00Fu;
	x = (x | (x << 4u)) & 0x030C30C3u;
	x = (x | (x << 2u)) & 0x09249249u;
	return x;
}

@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) gid : vec3<u32>) {
	let i = gid.x;
	if (i >= params.n) {
		return;
	}
	var q = array<u32, 3>(0u, 0u, 0u);
	for (var a = 0u; a < 3u; a++) {
		let lo = bitcast<f32>(unkey(bounds[a]));
		let hi = bitcast<f32>(unkey(bounds[a + 3u]));
		let at = i * params.box_words + params.box_at + a;
		let c = (bitcast<f32>(boxes[at]) + bitcast<f32>(boxes[at + 3u])) * 0.5;
		q[a] = cell(c, lo, scale(hi - lo));
	}
	pairs[i] = Pair((spread(q[0]) << 2u) | (spread(q[1]) << 1u) | spread(q[2]), i);
}
