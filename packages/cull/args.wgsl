// The arguments of the indirect indexed draw of each LOD, 5 words from word 5 k:
// index_count, instance_count, first_index, base_vertex, first_instance (WebGPU
// drawIndexedIndirect). instance_count is the count of the list of LOD k. first_instance is
// always 0: another value needs the WebGPU feature indirect-first-instance.

struct Params {
	planes : array<vec4<f32>, 6>,
	eye : vec3<f32>,
	n : u32,
	lod_sq : vec2<f32>,
	pad : vec2<u32>,
	meshes : array<vec4<u32>, 3>,
}

@group(0) @binding(0) var<storage, read> params : Params;
@group(0) @binding(1) var<storage, read> count0 : array<u32>;
@group(0) @binding(2) var<storage, read> count1 : array<u32>;
@group(0) @binding(3) var<storage, read> count2 : array<u32>;
@group(0) @binding(4) var<storage, read_write> args : array<u32>;

@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) gid : vec3<u32>) {
	let k = gid.x;
	if (k >= 3u) {
		return;
	}
	var count = count0[0];
	if (k == 1u) {
		count = count1[0];
	} else if (k == 2u) {
		count = count2[0];
	}
	let mesh = params.meshes[k];
	let at = 5u * k;
	args[at] = mesh.x;
	args[at + 1u] = count;
	args[at + 2u] = mesh.y;
	args[at + 3u] = mesh.z;
	args[at + 4u] = 0u;
}
