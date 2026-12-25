// LBVH: the boxes that touch each query box (closed boxes: a shared face counts). Query q
// writes record q of `cap + 1` words: the count of touched boxes (it may be above `cap`), then
// the slots of the first `cap` in code order. The walk is the stackless one of lbvh_ray.wgsl.
struct Params { n : u32, box_words : u32, box_at : u32, rays : u32, queries : u32, cap : u32 }
struct Node { lx : f32, ly : f32, lz : f32, hx : f32, hy : f32, hz : f32, left : u32, rope : u32 }
struct Box { lx : f32, ly : f32, lz : f32, hx : f32, hy : f32, hz : f32 }

@group(0) @binding(0) var<storage, read> params : Params;
@group(0) @binding(1) var<storage, read> nodes : array<Node>;
@group(0) @binding(2) var<storage, read> queries : array<Box>;
@group(0) @binding(3) var<storage, read_write> results : array<u32>;

const NONE : u32 = 0xFFFFFFFFu;

fn touches(b : Node, q : Box) -> bool {
	return b.lx <= q.hx && q.lx <= b.hx && b.ly <= q.hy && q.ly <= b.hy && b.lz <= q.hz && q.lz <= b.hz;
}

@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) gid : vec3<u32>) {
	if (gid.x >= params.queries) {
		return;
	}
	let q = queries[gid.x];
	let base = gid.x * (params.cap + 1u);
	let first_leaf = params.n - 1u;
	var count = 0u;
	var node = select(NONE, 0u, params.n > 0u);
	// A tree visits each node at most once; the bound keeps a broken tree from hanging the device.
	var steps = 2u * params.n;
	loop {
		if (node == NONE || steps == 0u) {
			break;
		}
		steps = steps - 1u;
		let b = nodes[node];
		if (!touches(b, q)) {
			node = b.rope;
		} else if (node >= first_leaf) {
			let at = base + 1u + count;
			if (count < params.cap && at < arrayLength(&results)) {
				results[at] = b.left;
			}
			count = count + 1u;
			node = b.rope;
		} else {
			node = b.left;
		}
	}
	if (base < arrayLength(&results)) {
		results[base] = count;
	}
}
