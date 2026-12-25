// LBVH: sets the scene bounds to "no centre" before `lbvh_bounds` folds the box centres into
// them. bounds: the order keys of min x, y, z, then max x, y, z (see lbvh_bounds.wgsl).

@group(0) @binding(0) var<storage, read_write> bounds : array<u32>;

@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) gid : vec3<u32>) {
	if (gid.x < 3u) {
		bounds[gid.x] = 0xFFFFFFFFu;
		bounds[gid.x + 3u] = 0u;
	}
}
