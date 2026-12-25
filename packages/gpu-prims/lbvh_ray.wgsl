// LBVH: the nearest box that each ray enters before `tmax`. A ray is 8 words: origin x, y, z,
// tmax, then 1 / dir x, y, z (finite: see `Lbvh.ray_record`) and a free word. The walk follows
// `left` into a node that the ray enters before the best hit so far, else the rope: no stack.
// A hit is (slot, t), with t = 0 from inside a box; a miss is (NONE, tmax). Min and max are
// written as selects and no product is added to, so the answer has the same bits on every
// device that does not flush subnormal numbers. Equal t: the first leaf in code order.
struct Params { n : u32, box_words : u32, box_at : u32, rays : u32, queries : u32, cap : u32 }
struct Node { lx : f32, ly : f32, lz : f32, hx : f32, hy : f32, hz : f32, left : u32, rope : u32 }
struct Ray { ox : f32, oy : f32, oz : f32, tmax : f32, ix : f32, iy : f32, iz : f32, free : u32 }
struct Hit { slot : u32, t : f32 }

@group(0) @binding(0) var<storage, read> params : Params;
@group(0) @binding(1) var<storage, read> nodes : array<Node>;
@group(0) @binding(2) var<storage, read> rays : array<Ray>;
@group(0) @binding(3) var<storage, read_write> hits : array<Hit>;

const NONE : u32 = 0xFFFFFFFFu;

fn lo(a : f32, b : f32) -> f32 {
	return select(b, a, a < b);
}

fn hi(a : f32, b : f32) -> f32 {
	return select(b, a, a > b);
}

// The t where the ray enters the box, or -1 when it misses it or enters at or after `best`.
fn enter(b : Node, r : Ray, best : f32) -> f32 {
	let x0 = (b.lx - r.ox) * r.ix;
	let x1 = (b.hx - r.ox) * r.ix;
	let y0 = (b.ly - r.oy) * r.iy;
	let y1 = (b.hy - r.oy) * r.iy;
	let z0 = (b.lz - r.oz) * r.iz;
	let z1 = (b.hz - r.oz) * r.iz;
	let near = hi(hi(hi(lo(x0, x1), lo(y0, y1)), lo(z0, z1)), 0.0);
	let far = lo(lo(hi(x0, x1), hi(y0, y1)), hi(z0, z1));
	if (near <= far && near < best) {
		return near;
	}
	return -1.0;
}

@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) gid : vec3<u32>) {
	if (gid.x >= params.rays) {
		return;
	}
	let r = rays[gid.x];
	let first_leaf = params.n - 1u;
	var best = r.tmax;
	var slot = NONE;
	var node = select(NONE, 0u, params.n > 0u);
	// A tree visits each node at most once; the bound keeps a broken tree from hanging the device.
	var steps = 2u * params.n;
	loop {
		if (node == NONE || steps == 0u) {
			break;
		}
		steps = steps - 1u;
		let b = nodes[node];
		let t = enter(b, r, best);
		if (t < 0.0) {
			node = b.rope;
		} else if (node >= first_leaf) {
			best = t;
			slot = b.left;
			node = b.rope;
		} else {
			node = b.left;
		}
	}
	hits[gid.x] = Hit(slot, best);
}
