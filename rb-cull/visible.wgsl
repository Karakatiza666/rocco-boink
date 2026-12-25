// The frustum test and the LOD choice of each instance. A bound is a sphere: center in xyz,
// radius in w. A slot at or above `n`, or with a radius below 0, is in no list. The planes are
// left, right, bottom, top, near, far with unit normals that point into the view (rocco-math
// Frustum). The LOD is by the squared distance from the eye to the center. Stream k gets
// slot + 1 when the instance is visible at LOD k, else 0 (the compaction keeps nonzero words).

struct Params {
	planes : array<vec4<f32>, 6>,
	eye : vec3<f32>,
	n : u32,
	lod_sq : vec2<f32>,
	pad : vec2<u32>,
	meshes : array<vec4<u32>, 3>,
}

@group(0) @binding(0) var<storage, read> params : Params;
@group(0) @binding(1) var<storage, read> bounds : array<vec4<f32>>;
@group(0) @binding(2) var<storage, read_write> lod0 : array<u32>;
@group(0) @binding(3) var<storage, read_write> lod1 : array<u32>;
@group(0) @binding(4) var<storage, read_write> lod2 : array<u32>;

fn inside(s : vec4<f32>) -> bool {
	for (var k = 0u; k < 6u; k++) {
		let p = params.planes[k];
		if (!(p.x * s.x + p.y * s.y + p.z * s.z + p.w >= -s.w)) {
			return false;
		}
	}
	return true;
}

@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) gid : vec3<u32>) {
	let i = gid.x;
	if (i >= arrayLength(&lod0)) {
		return;
	}
	var lod = 3u;
	if (i < params.n) {
		let s = bounds[i];
		if (s.w >= 0.0 && inside(s)) {
			let x = s.x - params.eye.x;
			let y = s.y - params.eye.y;
			let z = s.z - params.eye.z;
			let d = x * x + y * y + z * z;
			if (d < params.lod_sq.x) {
				lod = 0u;
			} else if (d < params.lod_sq.y) {
				lod = 1u;
			} else {
				lod = 2u;
			}
		}
	}
	lod0[i] = select(0u, i + 1u, lod == 0u);
	lod1[i] = select(0u, i + 1u, lod == 1u);
	lod2[i] = select(0u, i + 1u, lod == 2u);
}
