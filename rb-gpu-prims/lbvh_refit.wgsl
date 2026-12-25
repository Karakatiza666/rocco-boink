// LBVH: the boxes of every node, bottom up. Each leaf takes the box of its slot, then walks up:
// at each internal node an atomic add on the flag tells the first arrival (even old value),
// which stops, from the second, which writes the union of the two children and goes on. Each
// refit adds 2 to every flag, so the flags need no clear. The right child of a node is the rope
// of its left child. The union takes the min and max by order key, which is exact, so the boxes
// do not depend on the order. Box words are atomic: WGSL atomics are relaxed, so this relies on
// the device keeping the order of the box stores and the flag add of one invocation.
struct Params { n : u32, box_words : u32, box_at : u32, rays : u32, queries : u32, cap : u32 }

@group(0) @binding(0) var<storage, read> params : Params;
@group(0) @binding(1) var<storage, read> boxes : array<u32>;
@group(0) @binding(2) var<storage, read_write> nodes : array<atomic<u32>>;
@group(0) @binding(3) var<storage, read> parents : array<u32>;
@group(0) @binding(4) var<storage, read_write> flags : array<atomic<u32>>;

const NONE : u32 = 0xFFFFFFFFu;

fn key(b : u32) -> u32 {
	return select(b | 0x80000000u, ~b, (b & 0x80000000u) != 0u);
}

fn lower(a : u32, b : u32) -> u32 {
	return select(b, a, key(a) < key(b));
}

fn upper(a : u32, b : u32) -> u32 {
	return select(b, a, key(a) > key(b));
}

@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) gid : vec3<u32>) {
	let n = params.n;
	if (gid.x >= n) {
		return;
	}
	let leaf = n - 1u + gid.x;
	let at = atomicLoad(&nodes[leaf * 8u + 6u]) * params.box_words + params.box_at;
	for (var k = 0u; k < 6u; k++) {
		atomicStore(&nodes[leaf * 8u + k], boxes[at + k]);
	}
	var p = parents[leaf];
	loop {
		if (p == NONE) {
			break;
		}
		if ((atomicAdd(&flags[p], 1u) & 1u) == 0u) {
			break;
		}
		let a = atomicLoad(&nodes[p * 8u + 6u]);
		let b = atomicLoad(&nodes[a * 8u + 7u]);
		for (var k = 0u; k < 3u; k++) {
			atomicStore(&nodes[p * 8u + k], lower(atomicLoad(&nodes[a * 8u + k]), atomicLoad(&nodes[b * 8u + k])));
			atomicStore(&nodes[p * 8u + k + 3u], upper(atomicLoad(&nodes[a * 8u + k + 3u]), atomicLoad(&nodes[b * 8u + k + 3u])));
		}
		p = parents[p];
	}
}
