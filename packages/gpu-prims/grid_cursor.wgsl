// Sets the count of each cell to its start: the cursor of the scatter.
struct Params { n : u32, cells : u32 }

@group(0) @binding(0) var<storage, read> params : Params;
@group(0) @binding(1) var<storage, read> starts : array<u32>;
@group(0) @binding(2) var<storage, read_write> counts : array<u32>;

@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) gid : vec3<u32>) {
	if (gid.x >= params.cells) {
		return;
	}
	counts[gid.x] = starts[gid.x];
}
