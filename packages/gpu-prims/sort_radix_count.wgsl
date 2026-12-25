// Counts, per block of 256 items, the items of each 4-bit digit. One workgroup per block, one
// invocation per digit. table[digit * blocks + block], with blocks = ceil(n / 256).
struct Params { n : u32, shift : u32 }
struct Pair { key : u32, value : u32 }

@group(0) @binding(0) var<storage, read> params : Params;
@group(0) @binding(1) var<storage, read> in_pairs : array<Pair>;
@group(0) @binding(2) var<storage, read_write> table : array<u32>;

@compute @workgroup_size(16)
fn main(@builtin(local_invocation_index) digit : u32, @builtin(workgroup_id) group : vec3<u32>) {
	let blocks = (params.n + 255u) / 256u;
	if (group.x >= blocks) {
		return;
	}
	let first = group.x * 256u;
	var count = 0u;
	for (var i = first; i < min(first + 256u, params.n); i++) {
		if (((in_pairs[i].key >> params.shift) & 15u) == digit) {
			count += 1u;
		}
	}
	table[digit * blocks + group.x] = count;
}
