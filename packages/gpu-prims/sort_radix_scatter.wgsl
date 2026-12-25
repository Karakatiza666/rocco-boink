// Moves each pair to the start of its digit in its block, plus the count of earlier items of the
// block with the same digit. No atomics, so equal digits keep their order.
struct Params { n : u32, shift : u32 }
struct Pair { key : u32, value : u32 }

@group(0) @binding(0) var<storage, read> params : Params;
@group(0) @binding(1) var<storage, read> in_pairs : array<Pair>;
@group(0) @binding(2) var<storage, read> offsets : array<u32>;
@group(0) @binding(3) var<storage, read_write> out_pairs : array<Pair>;

var<workgroup> digits : array<u32, 256>;

@compute @workgroup_size(256)
fn main(@builtin(local_invocation_index) lane : u32, @builtin(workgroup_id) group : vec3<u32>) {
	let i = group.x * 256u + lane;
	// 16 is no digit: a lane past the end counts for none.
	var digit = 16u;
	if (i < params.n) {
		digit = (in_pairs[i].key >> params.shift) & 15u;
	}
	digits[lane] = digit;
	workgroupBarrier();
	if (i >= params.n) {
		return;
	}
	var rank = 0u;
	for (var j = 0u; j < lane; j++) {
		if (digits[j] == digit) {
			rank += 1u;
		}
	}
	let blocks = (params.n + 255u) / 256u;
	out_pairs[offsets[digit * blocks + group.x] + rank] = in_pairs[i];
}
