// LBVH: the tree over the pairs sorted by Morton code (Karras 2012), one invocation per item.
// Nodes 0 to n - 2 are internal (node 0 is the root), nodes n - 1 to 2 n - 2 are the leaves in
// code order; with one item, node 0 is its leaf. A node is 8 words: the box (min x, y, z, max x,
// y, z; `lbvh_refit` writes it), `left` (the first child, or the slot of a leaf) and `rope` (the
// node after the subtree in depth-first order, or NONE), so a query walks the tree with no stack.
// Equal codes are told apart by their place in the sorted order. Each node has one writer of its
// parent link, so there is no race. The refit flag of each internal node starts at 0.
struct Params { n : u32, box_words : u32, box_at : u32, rays : u32, queries : u32, cap : u32 }
struct Pair { key : u32, value : u32 }

@group(0) @binding(0) var<storage, read> params : Params;
@group(0) @binding(1) var<storage, read> pairs : array<Pair>;
@group(0) @binding(2) var<storage, read_write> nodes : array<u32>;
@group(0) @binding(3) var<storage, read_write> parents : array<u32>;
@group(0) @binding(4) var<storage, read_write> flags : array<u32>;

const NONE : u32 = 0xFFFFFFFFu;

// The length of the common prefix of the codes of items i and j (with the place after equal
// codes), or -1 when j is outside.
fn delta(i : i32, j : i32, n : i32) -> i32 {
	if (j < 0 || j >= n) {
		return -1;
	}
	let a = pairs[i].key;
	let b = pairs[j].key;
	if (a == b) {
		return 32 + i32(countLeadingZeros(u32(i) ^ u32(j)));
	}
	return i32(countLeadingZeros(a ^ b));
}

fn direction(i : i32, n : i32) -> i32 {
	return select(-1, 1, delta(i, i + 1, n) > delta(i, i - 1, n));
}

// The node after a subtree whose last item is `last`: the right child of the common parent of
// items last and last + 1. That is internal node last + 1 when its range starts there, else the
// leaf of item last + 1.
fn rope(last : i32, n : i32) -> u32 {
	if (last >= n - 1) {
		return NONE;
	}
	let k = last + 1;
	if (k < n - 1 && direction(k, n) == 1) {
		return u32(k);
	}
	return u32(n - 1 + k);
}

@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) gid : vec3<u32>) {
	let n = i32(params.n);
	if (gid.x >= params.n) {
		return;
	}
	let i = i32(gid.x);
	if (i == 0) {
		parents[0] = NONE;
	}
	let leaf = u32(n - 1 + i);
	nodes[leaf * 8u + 6u] = pairs[i].value;
	nodes[leaf * 8u + 7u] = rope(i, n);
	if (i >= n - 1) {
		return;
	}
	flags[i] = 0u;
	let d = direction(i, n);
	let d_min = delta(i, i - d, n);
	var l_max = 2;
	while (delta(i, i + l_max * d, n) > d_min) {
		l_max = l_max * 2;
	}
	var l = 0;
	for (var t = l_max / 2; t >= 1; t = t / 2) {
		if (delta(i, i + (l + t) * d, n) > d_min) {
			l = l + t;
		}
	}
	let j = i + l * d;
	let d_node = delta(i, j, n);
	var s = 0;
	var t = l;
	loop {
		t = (t + 1) / 2;
		if (delta(i, i + (s + t) * d, n) > d_node) {
			s = s + t;
		}
		if (t <= 1) {
			break;
		}
	}
	let split = i + s * d + min(d, 0);
	let left = select(u32(split), u32(n - 1 + split), min(i, j) == split);
	let right = select(u32(split + 1), u32(n + split), max(i, j) == split + 1);
	nodes[u32(i) * 8u + 6u] = left;
	nodes[u32(i) * 8u + 7u] = rope(max(i, j), n);
	parents[left] = u32(i);
	parents[right] = u32(i);
}
