// Adds each slot below n to the count of its cell. A key at or above `cells` is in no cell.
struct Params { n : u32, cells : u32 }

@group(0) @binding(0) var<storage, read> params : Params;
@group(0) @binding(1) var<storage, read> keys : array<u32>;
@group(0) @binding(2) var<storage, read_write> counts : array<atomic<u32>>;

@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) gid : vec3<u32>) {
	if (gid.x >= params.n) {
		return;
	}
	let key = keys[gid.x];
	if (key < params.cells) {
		atomicAdd(&counts[key], 1u);
	}
}
