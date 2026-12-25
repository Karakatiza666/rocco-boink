// Writes each slot into the run of its cell. The order inside a run depends on the adapter;
// grid_cell_sort makes it the slot order.
struct Params { n : u32, cells : u32 }

@group(0) @binding(0) var<storage, read> params : Params;
@group(0) @binding(1) var<storage, read> keys : array<u32>;
@group(0) @binding(2) var<storage, read_write> cursor : array<atomic<u32>>;
@group(0) @binding(3) var<storage, read_write> sorted : array<u32>;

@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) gid : vec3<u32>) {
	if (gid.x >= params.n) {
		return;
	}
	let key = keys[gid.x];
	if (key < params.cells) {
		let at = atomicAdd(&cursor[key], 1u);
		sorted[at] = gid.x;
	}
}
