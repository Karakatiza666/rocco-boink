// LBVH: the bounds of the box centres. Each workgroup folds the centres of 256 boxes in
// workgroup memory, then lane 0 folds the result into `bounds` with atomics. A centre is stored
// as its order key: the float bits with the sign bit set for a positive number, or all bits
// flipped for a negative one, so that an integer min and max give the float min and max. The
// min and max are exact, so the result does not depend on the order of the workgroups.
struct Params { n : u32, box_words : u32, box_at : u32, rays : u32, queries : u32, cap : u32 }

@group(0) @binding(0) var<storage, read> params : Params;
@group(0) @binding(1) var<storage, read> boxes : array<u32>;
@group(0) @binding(2) var<storage, read_write> bounds : array<atomic<u32>>;

var<workgroup> part : array<u32, 1536>;

fn key(b : u32) -> u32 {
	return select(b | 0x80000000u, ~b, (b & 0x80000000u) != 0u);
}

fn centre(i : u32, axis : u32) -> f32 {
	let at = i * params.box_words + params.box_at + axis;
	return (bitcast<f32>(boxes[at]) + bitcast<f32>(boxes[at + 3u])) * 0.5;
}

@compute @workgroup_size(256)
fn main(@builtin(local_invocation_index) lane : u32, @builtin(workgroup_id) group : vec3<u32>) {
	let i = group.x * 256u + lane;
	for (var a = 0u; a < 3u; a++) {
		var k_lo = 0xFFFFFFFFu;
		var k_hi = 0u;
		if (i < params.n) {
			k_lo = key(bitcast<u32>(centre(i, a)));
			k_hi = k_lo;
		}
		part[a * 256u + lane] = k_lo;
		part[(a + 3u) * 256u + lane] = k_hi;
	}
	workgroupBarrier();
	for (var s = 128u; s > 0u; s = s >> 1u) {
		if (lane < s) {
			for (var a = 0u; a < 3u; a++) {
				part[a * 256u + lane] = min(part[a * 256u + lane], part[a * 256u + lane + s]);
				let h = (a + 3u) * 256u + lane;
				part[h] = max(part[h], part[h + s]);
			}
		}
		workgroupBarrier();
	}
	if (lane == 0u && group.x * 256u < params.n) {
		for (var a = 0u; a < 3u; a++) {
			atomicMin(&bounds[a], part[a * 256u]);
			atomicMax(&bounds[a + 3u], part[(a + 3u) * 256u]);
		}
	}
}
