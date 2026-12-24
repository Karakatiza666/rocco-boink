// Sorts the slots of each cell in rising order: insertion sort for a short run, heap sort for a
// long one, so that a run of k slots takes O(k log k) at most.
struct Params { n : u32, cells : u32 }

@group(0) @binding(0) var<storage, read> params : Params;
@group(0) @binding(1) var<storage, read> starts : array<u32>;
@group(0) @binding(2) var<storage, read_write> sorted : array<u32>;

const SHORT : u32 = 32u;

fn insertion(first : u32, len : u32) {
	for (var i = 1u; i < len; i++) {
		let v = sorted[first + i];
		var j = i;
		while (j > 0u && sorted[first + j - 1u] > v) {
			sorted[first + j] = sorted[first + j - 1u];
			j -= 1u;
		}
		sorted[first + j] = v;
	}
}

// Moves the item at `root` down the max heap of `len` items.
fn sift(first : u32, len : u32, root : u32) {
	let v = sorted[first + root];
	var at = root;
	loop {
		var child = 2u * at + 1u;
		if (child >= len) {
			break;
		}
		if (child + 1u < len && sorted[first + child + 1u] > sorted[first + child]) {
			child += 1u;
		}
		if (sorted[first + child] <= v) {
			break;
		}
		sorted[first + at] = sorted[first + child];
		at = child;
	}
	sorted[first + at] = v;
}

fn heap_sort(first : u32, len : u32) {
	for (var i = len / 2u; i > 0u; i--) {
		sift(first, len, i - 1u);
	}
	for (var end = len - 1u; end > 0u; end--) {
		let top = sorted[first];
		sorted[first] = sorted[first + end];
		sorted[first + end] = top;
		sift(first, end, 0u);
	}
}

@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) gid : vec3<u32>) {
	if (gid.x >= params.cells) {
		return;
	}
	let first = starts[gid.x];
	let len = starts[gid.x + 1u] - first;
	if (len > SHORT) {
		heap_sort(first, len);
	} else {
		insertion(first, len);
	}
}
