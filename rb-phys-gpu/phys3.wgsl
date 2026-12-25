// The step of a 3D world of spheres and oriented boxes that turn (rb-phys-gpu). Each entry point
// is one pass of the graph of GpuBack.roc; the twins in Kernels3.roc do the same operations in
// the same order. Every binding has one number in this module, so a pass binds only the slots
// that its entry uses. Vector helpers write each sum out, so the order of the operations is that
// of the twins.

struct Params {
	n : u32,
	step_lo : u32,
	step_hi : u32,
	epoch : u32,
	asks : u32,
	large : u32,
	gw : u32,
	gh : u32,
	gd : u32,
	substeps : u32,
	dt : f32,
	h : f32,
	gx : f32,
	gy : f32,
	gz : f32,
	cell : f32,
	ox : f32,
	oy : f32,
	oz : f32,
	skin : f32,
	friction : f32,
	relax : f32,
	push : f32,
	pose_mode : u32,
	pose_cap : u32,
	events_cap : u32,
	pose_at : u32,
	event_at : u32,
	answer_at : u32,
	pose_words : u32,
	restitution : f32,
	lin_keep : f32,
	ang_keep : f32,
}

// The position at the start of the substep, rotation, velocity, angular velocity, the move in
// the substep (the body is at position + move), and the turn in the substep (a rotation vector).
struct BodyRec {
	x : f32, y : f32, z : f32,
	qx : f32, qy : f32, qz : f32, qw : f32,
	vx : f32, vy : f32, vz : f32,
	wx : f32, wy : f32, wz : f32,
	dx : f32, dy : f32, dz : f32,
	tx : f32, ty : f32, tz : f32,
}

// kind: 0 dead, 1 static, 2 kinematic, 3 dynamic. form: 1 sphere (hx: radius), 2 box (half
// sizes). flags: 1 report, 2 large (in no cell). ix, iy, iz: the inverse inertia, body frame.
struct Shape {
	kind : u32, form : u32, gen : u32, flags : u32, layer : u32, mask : u32,
	hx : f32, hy : f32, hz : f32, inv_mass : f32, ix : f32, iy : f32, iz : f32,
}

// flags: 1 push, 2 kick, 4 aim, 8 place.
struct Drive {
	flags : u32,
	fx : f32, fy : f32, fz : f32,
	ix : f32, iy : f32, iz : f32,
	avx : f32, avy : f32, avz : f32, amax : f32,
	px : f32, py : f32, pz : f32,
	qx : f32, qy : f32, qz : f32, qw : f32,
}

struct Body { x : vec3<f32>, q : vec4<f32>, v : vec3<f32>, w : vec3<f32>, d : vec3<f32>, t : vec3<f32> }

// The contact points of two shapes: a on body a, b on body b, one normal from a to b.
struct Points { n : vec3<f32>, count : u32, a : array<vec3<f32>, 4>, b : array<vec3<f32>, 4> }

struct Poly { count : u32, p : array<vec3<f32>, 8> }

struct Hit { t : f32, at : vec3<f32>, n : vec3<f32> }

@group(0) @binding(0) var<storage, read> params : Params;
@group(0) @binding(1) var<storage, read> cur : array<BodyRec>;
@group(0) @binding(2) var<storage, read_write> next : array<BodyRec>;
@group(0) @binding(3) var<storage, read> shape : array<Shape>;
@group(0) @binding(4) var<storage, read_write> man : array<u32>;
@group(0) @binding(5) var<storage, read_write> drives : array<Drive>;
@group(0) @binding(6) var<storage, read_write> keys : array<u32>;
@group(0) @binding(7) var<storage, read> starts : array<u32>;
@group(0) @binding(8) var<storage, read> sorted : array<u32>;
@group(0) @binding(9) var<storage, read> large : array<u32>;
@group(0) @binding(10) var<storage, read_write> touch : array<u32>;
@group(0) @binding(11) var<storage, read_write> events : array<u32>;
@group(0) @binding(12) var<storage, read_write> poses : array<u32>;
@group(0) @binding(13) var<storage, read_write> flags : array<u32>;
@group(0) @binding(14) var<storage, read> asks : array<u32>;
@group(0) @binding(15) var<storage, read_write> answers : array<u32>;
@group(0) @binding(16) var<storage, read> pose_count : array<u32>;
@group(0) @binding(17) var<storage, read> event_count : array<u32>;
@group(0) @binding(18) var<storage, read_write> head : array<u32>;

const NONE : u32 = 0xFFFFFFFFu;
const FAR : f32 = 3.0e38;
const POINTS : u32 = 8u;
const ENTRY : u32 = 10u;
const SHORT : f32 = 0.001;

fn body_of(r : BodyRec) -> Body {
	return Body(vec3<f32>(r.x, r.y, r.z), vec4<f32>(r.qx, r.qy, r.qz, r.qw), vec3<f32>(r.vx, r.vy, r.vz), vec3<f32>(r.wx, r.wy, r.wz), vec3<f32>(r.dx, r.dy, r.dz), vec3<f32>(r.tx, r.ty, r.tz));
}

fn rec_of(b : Body) -> BodyRec {
	return BodyRec(b.x.x, b.x.y, b.x.z, b.q.x, b.q.y, b.q.z, b.q.w, b.v.x, b.v.y, b.v.z, b.w.x, b.w.y, b.w.z, b.d.x, b.d.y, b.d.z, b.t.x, b.t.y, b.t.z);
}

fn half(s : Shape) -> vec3<f32> {
	return vec3<f32>(s.hx, s.hy, s.hz);
}

fn floor_cell(v : f32) -> i32 {
	let c = min(max(v, -1.0e9), 1.0e9);
	let t = i32(c);
	return select(t, t - 1, c < f32(t));
}

fn wrap(c : i32, w : u32) -> u32 {
	let m = i32(w);
	return u32(((c % m) + m) % m);
}

fn key_of(cx : i32, cy : i32, cz : i32) -> u32 {
	return (wrap(cz, params.gd) * params.gh + wrap(cy, params.gh)) * params.gw + wrap(cx, params.gw);
}

fn cell_x(v : f32) -> i32 {
	return floor_cell((v - params.ox) / params.cell);
}

fn cell_y(v : f32) -> i32 {
	return floor_cell((v - params.oy) / params.cell);
}

fn cell_z(v : f32) -> i32 {
	return floor_cell((v - params.oz) / params.cell);
}

fn sign1(v : f32) -> f32 {
	return select(1.0, -1.0, v < 0.0);
}

fn clampf(v : f32, lo : f32, hi : f32) -> f32 {
	return min(max(v, lo), hi);
}

fn collides(a : Shape, b : Shape) -> bool {
	return (a.mask & b.layer) != 0u && (b.mask & a.layer) != 0u;
}

fn dot3(a : vec3<f32>, b : vec3<f32>) -> f32 {
	return a.x * b.x + a.y * b.y + a.z * b.z;
}

fn cross3(a : vec3<f32>, b : vec3<f32>) -> vec3<f32> {
	return vec3<f32>(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x);
}

fn div3(a : vec3<f32>, k : f32) -> vec3<f32> {
	return vec3<f32>(a.x / k, a.y / k, a.z / k);
}

fn comp(a : vec3<f32>, k : u32) -> f32 {
	if (k == 0u) {
		return a.x;
	}
	if (k == 1u) {
		return a.y;
	}
	return a.z;
}

fn unit(k : u32) -> vec3<f32> {
	if (k == 0u) {
		return vec3<f32>(1.0, 0.0, 0.0);
	}
	if (k == 1u) {
		return vec3<f32>(0.0, 1.0, 0.0);
	}
	return vec3<f32>(0.0, 0.0, 1.0);
}

fn rot(q : vec4<f32>, v : vec3<f32>) -> vec3<f32> {
	let tx = 2.0 * (q.y * v.z - q.z * v.y);
	let ty = 2.0 * (q.z * v.x - q.x * v.z);
	let tz = 2.0 * (q.x * v.y - q.y * v.x);
	return vec3<f32>(v.x + q.w * tx + (q.y * tz - q.z * ty), v.y + q.w * ty + (q.z * tx - q.x * tz), v.z + q.w * tz + (q.x * ty - q.y * tx));
}

fn unrot(q : vec4<f32>, v : vec3<f32>) -> vec3<f32> {
	return rot(vec4<f32>(-q.x, -q.y, -q.z, q.w), v);
}

fn turn(q : vec4<f32>, t : vec3<f32>) -> vec4<f32> {
	let x = q.x + 0.5 * (t.x * q.w + t.y * q.z - t.z * q.y);
	let y = q.y + 0.5 * (t.y * q.w + t.z * q.x - t.x * q.z);
	let z = q.z + 0.5 * (t.z * q.w + t.x * q.y - t.y * q.x);
	let w = q.w - 0.5 * (t.x * q.x + t.y * q.y + t.z * q.z);
	let len = sqrt(x * x + y * y + z * z + w * w);
	if (len > 0.0) {
		return vec4<f32>(x / len, y / len, z / len, w / len);
	}
	return vec4<f32>(0.0, 0.0, 0.0, 1.0);
}

fn spin(q : vec4<f32>, pq : vec4<f32>, h : f32) -> vec3<f32> {
	let dx = q.x * pq.w - q.w * pq.x - q.y * pq.z + q.z * pq.y;
	let dy = q.y * pq.w - q.w * pq.y - q.z * pq.x + q.x * pq.z;
	let dz = q.z * pq.w - q.w * pq.z - q.x * pq.y + q.y * pq.x;
	let dw = q.w * pq.w + q.x * pq.x + q.y * pq.y + q.z * pq.z;
	let k = select(2.0 / h, -2.0 / h, dw < 0.0);
	return vec3<f32>(dx * k, dy * k, dz * k);
}

fn inv_world(q : vec4<f32>, inv_i : vec3<f32>, v : vec3<f32>) -> vec3<f32> {
	return rot(q, inv_i * unrot(q, v));
}

fn weight(s : Shape, q : vec4<f32>, r : vec3<f32>, n : vec3<f32>) -> f32 {
	let rn = cross3(r, n);
	return s.inv_mass + dot3(rn, inv_world(q, vec3<f32>(s.ix, s.iy, s.iz), rn));
}

// ------------------------------------------------------------------ contact points

fn spheres(pa : vec3<f32>, ra : f32, pb : vec3<f32>, rb : f32, gap : f32) -> Points {
	var out : Points;
	let d = pb - pa;
	let dist = sqrt(dot3(d, d));
	let depth = ra + rb - dist;
	var n = vec3<f32>(1.0, 0.0, 0.0);
	if (dist > 0.0) {
		n = div3(d, dist);
	}
	out.n = n;
	out.count = 0u;
	if (depth > -gap) {
		out.a[0] = pa + n * ra;
		out.b[0] = pb - n * rb;
		out.count = 1u;
	}
	return out;
}

// A sphere and a box: n from the box to the sphere; a is the sphere point, b the box point.
fn sphere_box(c : vec3<f32>, r : f32, bb : Body, h : vec3<f32>, gap : f32) -> Points {
	var out : Points;
	let l = unrot(bb.q, c - bb.x);
	let q = vec3<f32>(clampf(l.x, -h.x, h.x), clampf(l.y, -h.y, h.y), clampf(l.z, -h.z, h.z));
	let d = l - q;
	let d2 = dot3(d, d);
	var nl = vec3<f32>(0.0, 0.0, 0.0);
	var ql = q;
	var depth = 0.0;
	if (d2 > 0.0) {
		let dist = sqrt(d2);
		nl = div3(d, dist);
		depth = r - dist;
	} else {
		let px = h.x - abs(l.x);
		let py = h.y - abs(l.y);
		let pz = h.z - abs(l.z);
		ql = l;
		if (px <= py && px <= pz) {
			nl = vec3<f32>(sign1(l.x), 0.0, 0.0);
			ql.x = sign1(l.x) * h.x;
			depth = r + px;
		} else if (py <= pz) {
			nl = vec3<f32>(0.0, sign1(l.y), 0.0);
			ql.y = sign1(l.y) * h.y;
			depth = r + py;
		} else {
			nl = vec3<f32>(0.0, 0.0, sign1(l.z));
			ql.z = sign1(l.z) * h.z;
			depth = r + pz;
		}
	}
	let n = rot(bb.q, nl);
	out.n = n;
	out.count = 0u;
	if (depth > -gap) {
		out.a[0] = c - n * r;
		out.b[0] = bb.x + rot(bb.q, ql);
		out.count = 1u;
	}
	return out;
}

fn box_depth(c : vec3<f32>, r : f32, bb : Body, h : vec3<f32>) -> f32 {
	let l = unrot(bb.q, c - bb.x);
	let d = vec3<f32>(l.x - clampf(l.x, -h.x, h.x), l.y - clampf(l.y, -h.y, h.y), l.z - clampf(l.z, -h.z, h.z));
	let d2 = dot3(d, d);
	if (d2 > 0.0) {
		return r - sqrt(d2);
	}
	return r + min(min(h.x - abs(l.x), h.y - abs(l.y)), h.z - abs(l.z));
}

struct Frame { a0 : vec3<f32>, a1 : vec3<f32>, a2 : vec3<f32> }

fn frame_of(q : vec4<f32>) -> Frame {
	return Frame(rot(q, unit(0u)), rot(q, unit(1u)), rot(q, unit(2u)));
}

fn axis_of(f : Frame, k : u32) -> vec3<f32> {
	if (k == 0u) {
		return f.a0;
	}
	if (k == 1u) {
		return f.a1;
	}
	return f.a2;
}

fn reach(f : Frame, h : vec3<f32>, l : vec3<f32>) -> f32 {
	return h.x * abs(dot3(f.a0, l)) + h.y * abs(dot3(f.a1, l)) + h.z * abs(dot3(f.a2, l));
}

fn sat_axis(fa : Frame, fb : Frame, k : u32) -> vec3<f32> {
	if (k < 3u) {
		return axis_of(fa, k);
	}
	if (k < 6u) {
		return axis_of(fb, k - 3u);
	}
	return cross3(axis_of(fa, (k - 6u) / 3u), axis_of(fb, (k - 6u) % 3u));
}

fn sat_depth(ba : Body, ha : vec3<f32>, bb : Body, hb : vec3<f32>) -> f32 {
	let fa = frame_of(ba.q);
	let fb = frame_of(bb.q);
	let t = bb.x - ba.x;
	var best = FAR;
	for (var k = 0u; k < 15u; k++) {
		let raw = sat_axis(fa, fb, k);
		let len = sqrt(dot3(raw, raw));
		if (len > SHORT) {
			let l = div3(raw, len);
			let o = reach(fa, ha, l) + reach(fb, hb, l) - abs(dot3(t, l));
			best = min(best, o);
		}
	}
	return best;
}

fn clip(poly : Poly, k : u32, sign : f32, lim : f32) -> Poly {
	var out : Poly;
	out.count = 0u;
	let n = poly.count;
	for (var i = 0u; i < n; i++) {
		let c = poly.p[i];
		let x = poly.p[(i + 1u) % n];
		let dc = sign * select(c.y, c.x, k == 0u) - lim;
		let dx = sign * select(x.y, x.x, k == 0u) - lim;
		if (dc <= 0.0) {
			out.p[out.count] = c;
			out.count = out.count + 1u;
		}
		if ((dc < 0.0 && dx > 0.0) || (dc > 0.0 && dx < 0.0)) {
			let t = dc / (dc - dx);
			out.p[out.count] = c + (x - c) * t;
			out.count = out.count + 1u;
		}
	}
	return out;
}

fn far2(q : vec3<f32>, p1 : vec3<f32>) -> f32 {
	return (q.x - p1.x) * (q.x - p1.x) + (q.y - p1.y) * (q.y - p1.y);
}

fn side(q : vec3<f32>, p1 : vec3<f32>, p2 : vec3<f32>) -> f32 {
	return (p2.x - p1.x) * (q.y - p1.y) - (p2.y - p1.y) * (q.x - p1.x);
}

// At most 4 points: the deepest, the furthest from it, the largest area on each side.
fn reduce(pts : Poly) -> Poly {
	if (pts.count <= 4u) {
		return pts;
	}
	let n = pts.count;
	var i1 = 0u;
	for (var k = 1u; k < n; k++) {
		if (pts.p[k].z < pts.p[i1].z) {
			i1 = k;
		}
	}
	let p1 = pts.p[i1];
	var i2 = 0u;
	for (var k = 1u; k < n; k++) {
		if (far2(pts.p[k], p1) > far2(pts.p[i2], p1)) {
			i2 = k;
		}
	}
	let p2 = pts.p[i2];
	var i3 = 0u;
	var i4 = 0u;
	for (var k = 1u; k < n; k++) {
		if (side(pts.p[k], p1, p2) > side(pts.p[i3], p1, p2)) {
			i3 = k;
		}
		if (side(pts.p[k], p1, p2) < side(pts.p[i4], p1, p2)) {
			i4 = k;
		}
	}
	var out : Poly;
	out.p[0] = p1;
	out.count = 1u;
	if (i2 != i1) {
		out.p[out.count] = p2;
		out.count = out.count + 1u;
	}
	if (i3 != i1 && i3 != i2) {
		out.p[out.count] = pts.p[i3];
		out.count = out.count + 1u;
	}
	if (i4 != i1 && i4 != i2 && i4 != i3) {
		out.p[out.count] = pts.p[i4];
		out.count = out.count + 1u;
	}
	return out;
}

struct Seg { p0 : vec3<f32>, p1 : vec3<f32> }

fn off(f : Frame, h : vec3<f32>, dir : vec3<f32>, k : u32, i : u32) -> vec3<f32> {
	if (i == k) {
		return vec3<f32>(0.0, 0.0, 0.0);
	}
	let ax = axis_of(f, i);
	return ax * select(comp(h, i), -comp(h, i), dot3(ax, dir) < 0.0);
}

fn support_edge(p : vec3<f32>, f : Frame, h : vec3<f32>, dir : vec3<f32>, k : u32) -> Seg {
	let mid = p + (off(f, h, dir, k, 0u) + (off(f, h, dir, k, 1u) + off(f, h, dir, k, 2u)));
	let along = axis_of(f, k) * comp(h, k);
	return Seg(mid - along, mid + along);
}

fn closest(p0 : vec3<f32>, p1 : vec3<f32>, q0 : vec3<f32>, q1 : vec3<f32>) -> Seg {
	let d1 = p1 - p0;
	let d2 = q1 - q0;
	let r = p0 - q0;
	let a = dot3(d1, d1);
	let e = dot3(d2, d2);
	let f = dot3(d2, r);
	let c = dot3(d1, r);
	let b = dot3(d1, d2);
	let den = a * e - b * b;
	var s0 = 0.0;
	if (den > 0.0000001) {
		s0 = clampf((b * f - c * e) / den, 0.0, 1.0);
	}
	var t0 = 0.0;
	if (e > 0.0) {
		t0 = (b * s0 + f) / e;
	}
	var s = s0;
	var t = t0;
	if (t0 < 0.0) {
		s = 0.0;
		if (a > 0.0) {
			s = clampf(-c / a, 0.0, 1.0);
		}
		t = 0.0;
	} else if (t0 > 1.0) {
		s = 0.0;
		if (a > 0.0) {
			s = clampf((b - c) / a, 0.0, 1.0);
		}
		t = 1.0;
	}
	return Seg(p0 + d1 * s, q0 + d2 * t);
}

fn boxes(ba : Body, ha : vec3<f32>, bb : Body, hb : vec3<f32>, gap : f32) -> Points {
	var out : Points;
	out.count = 0u;
	let fa = frame_of(ba.q);
	let fb = frame_of(bb.q);
	let t = bb.x - ba.x;
	var best = FAR;
	var ax = unit(1u);
	var which = 0u;
	var apart = false;
	for (var k = 0u; k < 15u && !apart; k++) {
		let raw = sat_axis(fa, fb, k);
		let len = sqrt(dot3(raw, raw));
		if (len > SHORT) {
			let l = div3(raw, len);
			let o = reach(fa, ha, l) + reach(fb, hb, l) - abs(dot3(t, l));
			if (o < -gap) {
				apart = true;
			} else {
				var better = o < best;
				if (k >= 6u) {
					better = o + 0.05 * abs(o) + 0.001 < best;
				}
				if (better) {
					best = o;
					ax = l;
					which = k;
				}
			}
		}
	}
	var n = ax;
	if (dot3(ax, t) < 0.0) {
		n = -ax;
	}
	out.n = n;
	if (apart) {
		return out;
	}
	if (which < 6u) {
		let ref_a = which < 3u;
		var w = -n;
		var rp = bb.x;
		var rf = fb;
		var rh = hb;
		var ip = ba.x;
		var inf = fa;
		var ih = ha;
		if (ref_a) {
			w = n;
			rp = ba.x;
			rf = fa;
			rh = ha;
			ip = bb.x;
			inf = fb;
			ih = hb;
		}
		let rk = which % 3u;
		let e0 = abs(dot3(inf.a0, w));
		let e1 = abs(dot3(inf.a1, w));
		let e2 = abs(dot3(inf.a2, w));
		var m = 2u;
		if (e0 >= e1 && e0 >= e2) {
			m = 0u;
		} else if (e1 >= e2) {
			m = 1u;
		}
		let axm = axis_of(inf, m);
		var fnorm = axm;
		if (dot3(axm, w) > 0.0) {
			fnorm = -axm;
		}
		let ic = ip + fnorm * comp(ih, m);
		let iu = axis_of(inf, (m + 1u) % 3u);
		let iv = axis_of(inf, (m + 2u) % 3u);
		let ihu = comp(ih, (m + 1u) % 3u);
		let ihv = comp(ih, (m + 2u) % 3u);
		let rc = rp + w * comp(rh, rk);
		let ru = axis_of(rf, (rk + 1u) % 3u);
		let rv = axis_of(rf, (rk + 2u) % 3u);
		let rhu = comp(rh, (rk + 1u) % 3u);
		let rhv = comp(rh, (rk + 2u) % 3u);
		var quad : Poly;
		quad.count = 4u;
		let su = array<f32, 4>(ihu, -ihu, -ihu, ihu);
		let sv = array<f32, 4>(ihv, ihv, -ihv, -ihv);
		for (var c = 0u; c < 4u; c++) {
			let d = (ic + (iu * su[c] + iv * sv[c])) - rc;
			quad.p[c] = vec3<f32>(dot3(d, ru), dot3(d, rv), dot3(d, w));
		}
		let clipped = clip(clip(clip(clip(quad, 0u, 1.0, rhu), 0u, -1.0, rhu), 1u, 1.0, rhv), 1u, -1.0, rhv);
		var kept : Poly;
		kept.count = 0u;
		for (var c = 0u; c < clipped.count; c++) {
			if (clipped.p[c].z <= gap) {
				kept.p[kept.count] = clipped.p[c];
				kept.count = kept.count + 1u;
			}
		}
		let four = reduce(kept);
		for (var c = 0u; c < four.count; c++) {
			let on_ref = rc + (ru * four.p[c].x + rv * four.p[c].y);
			let on_inc = on_ref + w * four.p[c].z;
			if (ref_a) {
				out.a[c] = on_ref;
				out.b[c] = on_inc;
			} else {
				out.a[c] = on_inc;
				out.b[c] = on_ref;
			}
		}
		out.count = four.count;
		return out;
	}
	let i = (which - 6u) / 3u;
	let j = (which - 6u) % 3u;
	let ea = support_edge(ba.x, fa, ha, n, i);
	let eb = support_edge(bb.x, fb, hb, -n, j);
	let cl = closest(ea.p0, ea.p1, eb.p0, eb.p1);
	out.a[0] = cl.p0;
	out.b[0] = cl.p1;
	out.count = 1u;
	return out;
}

fn points_of(ba : Body, sa : Shape, bb : Body, sb : Shape, gap : f32) -> Points {
	if (sa.form == 1u && sb.form == 1u) {
		return spheres(ba.x, sa.hx, bb.x, sb.hx, gap);
	}
	if (sa.form == 1u) {
		var c = sphere_box(ba.x, sa.hx, bb, half(sb), gap);
		c.n = -c.n;
		return c;
	}
	if (sb.form == 1u) {
		let c = sphere_box(bb.x, sb.hx, ba, half(sa), gap);
		var out = c;
		out.a[0] = c.b[0];
		out.b[0] = c.a[0];
		return out;
	}
	return boxes(ba, half(sa), bb, half(sb), gap);
}

fn depth_of(ba : Body, sa : Shape, bb : Body, sb : Shape) -> f32 {
	if (sa.form == 1u && sb.form == 1u) {
		let d = bb.x - ba.x;
		return sa.hx + sb.hx - sqrt(dot3(d, d));
	}
	if (sa.form == 1u) {
		return box_depth(ba.x, sa.hx, bb, half(sb));
	}
	if (sb.form == 1u) {
		return box_depth(bb.x, sb.hx, ba, half(sa));
	}
	return sat_depth(ba, half(sa), bb, half(sb));
}

// ------------------------------------------------------------------ passes

// Pass 1: drives and Place; the pose at the start of the step; the drives are cleared, but a
// kinematic body keeps its pose at the end of the step (its place) in its drive for `finish`.
@compute @workgroup_size(64)
fn drive(@builtin(global_invocation_id) gid : vec3<u32>) {
	let i = gid.x;
	if (i >= params.n) {
		return;
	}
	let b = body_of(cur[i]);
	let s = shape[i];
	let d = drives[i];
	let dt = params.dt;
	let place = (d.flags & 8u) != 0u;
	let aim = (d.flags & 4u) != 0u;
	let px = vec3<f32>(d.px, d.py, d.pz);
	let pq = vec4<f32>(d.qx, d.qy, d.qz, d.qw);
	let zero = vec3<f32>(0.0, 0.0, 0.0);
	var out = b;
	out.d = zero;
	out.t = zero;
	if (s.kind == 1u) {
		var x = b.x;
		var q = b.q;
		if (place) {
			x = px;
			q = pq;
		}
		out = Body(x, q, zero, zero, zero, zero);
	} else if (s.kind == 2u) {
		// The body starts the step at its pose and moves to the place in the substeps.
		if (place) {
			out = Body(b.x, b.q, div3(px - b.x, dt), spin(pq, b.q, dt), zero, zero);
		} else {
			out = Body(b.x, b.q, zero, zero, zero, zero);
		}
	} else if (s.kind == 3u) {
		var x = b.x;
		var q = b.q;
		var v0 = b.v;
		var w0 = b.w;
		if (place) {
			x = px;
			q = pq;
			v0 = zero;
			w0 = zero;
		}
		let m = s.inv_mass;
		let v1 = vec3<f32>(v0.x + (params.gx + d.fx * m) * dt + d.ix * m, v0.y + (params.gy + d.fy * m) * dt + d.iy * m, v0.z + (params.gz + d.fz * m) * dt + d.iz * m);
		var v2 = v1;
		if (aim) {
			let dv = vec3<f32>(d.avx - v1.x, d.avy - v1.y, d.avz - v1.z);
			let lim = d.amax * m * dt;
			let len = sqrt(dot3(dv, dv));
			var e = dv;
			if (d.amax > 0.0 && len > lim) {
				e = dv * (lim / len);
			}
			v2 = v1 + e;
		}
		let v = vec3<f32>(v2.x - params.gx * dt, v2.y - params.gy * dt, v2.z - params.gz * dt);
		out = Body(x, q, v, w0, zero, zero);
	}
	next[i] = rec_of(out);
	var kept = Drive(0u, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0);
	if (s.kind == 2u) {
		var tx = b.x;
		var tq = b.q;
		if (place) {
			tx = px;
			tq = pq;
		}
		kept.px = tx.x;
		kept.py = tx.y;
		kept.pz = tx.z;
		kept.qx = tq.x;
		kept.qy = tq.y;
		kept.qz = tq.z;
		kept.qw = tq.w;
	}
	drives[i] = kept;
}

// Pass 2: the cell of each body; a dead or large body is in no cell.
@compute @workgroup_size(64)
fn cell_keys(@builtin(global_invocation_id) gid : vec3<u32>) {
	let i = gid.x;
	if (i >= params.n) {
		return;
	}
	let s = shape[i];
	if (s.kind == 0u || (s.flags & 2u) != 0u) {
		keys[i] = NONE;
		return;
	}
	let b = cur[i];
	keys[i] = key_of(cell_x(b.x), cell_y(b.y), cell_z(b.z));
}

fn speed(b : Body) -> f32 {
	return sqrt(dot3(b.v, b.v));
}

// The contact points of body i with body j appended to the manifold of i from entry n.
fn add_points(n : u32, i : u32, b : Body, s : Shape, j : u32) -> u32 {
	if (j == i || n >= POINTS) {
		return n;
	}
	let sj = shape[j];
	if (sj.kind == 0u || !collides(s, sj)) {
		return n;
	}
	let bj = body_of(cur[j]);
	let lower = i < j;
	var got : Points;
	if (lower) {
		got = points_of(b, s, bj, sj, params.skin + (speed(b) + speed(bj)) * params.dt);
	} else {
		got = points_of(bj, sj, b, s, params.skin + (speed(bj) + speed(b)) * params.dt);
	}
	var nn = got.n;
	if (!lower) {
		nn = -got.n;
	}
	var m = n;
	for (var k = 0u; k < got.count; k++) {
		if (m < POINTS) {
			var mine = got.b[k];
			var theirs = got.a[k];
			if (lower) {
				mine = got.a[k];
				theirs = got.b[k];
			}
			let ra = unrot(b.q, mine - b.x);
			let rb = unrot(bj.q, theirs - bj.x);
			let at = (i * POINTS + m) * ENTRY;
			man[at] = j + 1u;
			man[at + 1u] = bitcast<u32>(ra.x);
			man[at + 2u] = bitcast<u32>(ra.y);
			man[at + 3u] = bitcast<u32>(ra.z);
			man[at + 4u] = bitcast<u32>(rb.x);
			man[at + 5u] = bitcast<u32>(rb.y);
			man[at + 6u] = bitcast<u32>(rb.z);
			man[at + 7u] = bitcast<u32>(nn.x);
			man[at + 8u] = bitcast<u32>(nn.y);
			man[at + 9u] = bitcast<u32>(nn.z);
			m = m + 1u;
		}
	}
	return m;
}

// Pass 3: the contact points of each dynamic body at the start of the step, with every body of
// the 3 by 3 by 3 cells around it, then the large bodies (every body when it is large).
@compute @workgroup_size(64)
fn manifold(@builtin(global_invocation_id) gid : vec3<u32>) {
	let i = gid.x;
	if (i >= params.n) {
		return;
	}
	let s = shape[i];
	let b = body_of(cur[i]);
	var n = 0u;
	if (s.kind == 3u) {
		if ((s.flags & 2u) != 0u) {
			for (var j = 0u; j < params.n; j++) {
				n = add_points(n, i, b, s, j);
			}
		} else {
			let cx = cell_x(b.x.x);
			let cy = cell_y(b.x.y);
			let cz = cell_z(b.x.z);
			for (var dz = -1; dz <= 1; dz++) {
				for (var dy = -1; dy <= 1; dy++) {
					for (var dx = -1; dx <= 1; dx++) {
						let c = key_of(cx + dx, cy + dy, cz + dz);
						for (var k = starts[c]; k < starts[c + 1u]; k++) {
							n = add_points(n, i, b, s, sorted[k]);
						}
					}
				}
			}
			for (var k = 0u; k < params.large; k++) {
				n = add_points(n, i, b, s, large[k]);
			}
		}
	}
	if (n < POINTS) {
		man[(i * POINTS + n) * ENTRY] = 0u;
	}
}

fn predict_body(s : Shape, b : Body) -> Body {
	var out = b;
	out.x = b.x + b.d;
	out.d = vec3<f32>(0.0, 0.0, 0.0);
	out.t = vec3<f32>(0.0, 0.0, 0.0);
	if (s.kind == 3u) {
		let h = params.h;
		let k = params.lin_keep;
		let v = vec3<f32>(b.v.x * k + params.gx * h, b.v.y * k + params.gy * h, b.v.z * k + params.gz * h);
		let om = b.w * params.ang_keep;
		let t = om * h;
		out = Body(b.x + b.d, turn(b.q, t), v, om, v * h, t);
	} else if (s.kind == 2u) {
		// A kinematic body moves and turns at its velocities: in the substeps it goes from its
		// pose at the start of the step to its place.
		let t = b.w * params.h;
		out.q = turn(b.q, t);
		out.d = b.v * params.h;
		out.t = t;
	}
	return out;
}

fn settle_body(s : Shape, b : Body) -> Body {
	var out = b;
	if (s.kind == 3u) {
		out.v = div3(b.d, params.h);
		out.w = div3(b.t, params.h);
	}
	return out;
}

// Pass 4 (the first substep): the pose is kept, gravity acts, the body moves and turns.
@compute @workgroup_size(64)
fn predict(@builtin(global_invocation_id) gid : vec3<u32>) {
	let i = gid.x;
	if (i >= params.n) {
		return;
	}
	next[i] = rec_of(predict_body(shape[i], body_of(cur[i])));
}

// Pass 4 (every later substep): the velocities of the last substep, then predict.
@compute @workgroup_size(64)
fn advance(@builtin(global_invocation_id) gid : vec3<u32>) {
	let i = gid.x;
	if (i >= params.n) {
		return;
	}
	let s = shape[i];
	next[i] = rec_of(predict_body(s, settle_body(s, body_of(cur[i]))));
}

fn points_in(i : u32) -> f32 {
	var n = 0u;
	while (n < POINTS && man[(i * POINTS + n) * ENTRY] != 0u) {
		n = n + 1u;
	}
	return f32(n);
}

fn mf(at : u32, k : u32) -> f32 {
	return bitcast<f32>(man[at + k]);
}

// The sweeps of the projected Gauss-Seidel solve of one partner.
const SWEEPS : u32 = 8u;

// The rows of the solve of one partner (at most 4 normal rows, then 2 friction rows and a twist
// row): the direction of the push on body a, its turning part on a, and on the partner.
struct Rows { u : array<vec3<f32>, 7>, aa : array<vec3<f32>, 7>, ab : array<vec3<f32>, 7> }

// The arm of a contact point from the centre of a body (out: the normal from the body to the
// other). The point of a sphere is always on the normal, so it does not turn away as the sphere
// rolls; that of a box turns with the box.
fn arm(s : Shape, q : vec4<f32>, local : vec3<f32>, out : vec3<f32>) -> vec3<f32> {
	if (s.form == 1u) {
		return out * s.hx;
	}
	return rot(q, local);
}

// Two tangent directions of a unit normal (t1, t2, n is a right-handed frame).
fn tangent1(n : vec3<f32>) -> vec3<f32> {
	var raw = vec3<f32>(0.0, n.z, -n.y);
	if (abs(n.x) >= 0.57735) {
		raw = vec3<f32>(n.y, -n.x, 0.0);
	}
	return div3(raw, sqrt(dot3(raw, raw)));
}

// The residual of one row: its target less the matrix row times the multipliers.
fn residual(kk : ptr<function, array<f32, 49>>, c : ptr<function, array<f32, 7>>, l : ptr<function, array<f32, 7>>, m : u32, row : u32) -> f32 {
	var r = (*c)[row];
	for (var q = 0u; q < m; q++) {
		r = r - (*kk)[row * m + q] * (*l)[q];
	}
	return r;
}

// Projected Gauss-Seidel on the rows of one partner (see `pgs` in Kernels3.roc): k normal rows,
// two friction rows solved together and held to a disc of radius mu times the sum of the
// normal multipliers, and a twist row held to that times span.
fn pgs(kk : ptr<function, array<f32, 49>>, c : ptr<function, array<f32, 7>>, k : u32, mu : f32, span : f32) -> array<f32, 7> {
	let m = k + 3u;
	var l : array<f32, 7>;
	for (var e = 0u; e < 7u; e++) {
		l[e] = 0.0;
	}
	for (var it = 0u; it < SWEEPS; it++) {
		var sum = 0.0;
		for (var p = 0u; p < k; p++) {
			let kpp = (*kk)[p * m + p];
			if (kpp > 0.0) {
				l[p] = max(l[p] + residual(kk, c, &l, m, p) / kpp, 0.0);
			}
			sum = sum + l[p];
		}
		let lim = mu * sum;
		let r1 = residual(kk, c, &l, m, k);
		let r2 = residual(kk, c, &l, m, k + 1u);
		let k11 = (*kk)[k * m + k];
		let k12 = (*kk)[k * m + k + 1u];
		let k21 = (*kk)[(k + 1u) * m + k];
		let k22 = (*kk)[(k + 1u) * m + k + 1u];
		let det = k11 * k22 - k12 * k21;
		if (det > 0.0) {
			let l1 = l[k] + (k22 * r1 - k12 * r2) / det;
			let l2 = l[k + 1u] + (k11 * r2 - k21 * r1) / det;
			let len = sqrt(l1 * l1 + l2 * l2);
			var f = 1.0;
			if (len > lim) {
				f = lim / len;
			}
			l[k] = l1 * f;
			l[k + 1u] = l2 * f;
		}
		let ktt = (*kk)[(k + 2u) * m + k + 2u];
		if (ktt > 0.0) {
			let tw = lim * span;
			l[k + 2u] = min(max(l[k + 2u] + residual(kk, c, &l, m, k + 2u) / ktt, -tw), tw);
		}
	}
	return l;
}

// Pass 5, once per substep: one Jacobi turn of each dynamic body. The points of each partner
// are solved together; the mass of a body is split over its partners.
@compute @workgroup_size(64)
fn solve(@builtin(global_invocation_id) gid : vec3<u32>) {
	let i = gid.x;
	if (i >= params.n) {
		return;
	}
	let s = shape[i];
	let b = body_of(cur[i]);
	if (s.kind != 3u) {
		next[i] = cur[i];
		return;
	}
	let na = pairs_in(i);
	let ia = vec3<f32>(s.ix, s.iy, s.iz);
	let zero = vec3<f32>(0.0, 0.0, 0.0);
	var dx = zero;
	var dth = zero;
	var e = 0u;
	while (e < POINTS && man[(i * POINTS + e) * ENTRY] != 0u) {
		let partner = man[(i * POINTS + e) * ENTRY];
		let j = partner - 1u;
		let sj = shape[j];
		let bj = body_of(cur[j]);
		let ib = vec3<f32>(sj.ix, sj.iy, sj.iz);
		var nb = 1.0;
		if (sj.kind == 3u) {
			nb = pairs_in(j);
		}
		var k = 0u;
		var n = zero;
		var ra : array<vec3<f32>, 4>;
		var rb : array<vec3<f32>, 4>;
		var c : array<f32, 7>;
		var deep = false;
		while (e < POINTS && man[(i * POINTS + e) * ENTRY] == partner) {
			if (k < 4u) {
				let at = (i * POINTS + e) * ENTRY;
				let la = vec3<f32>(mf(at, 1u), mf(at, 2u), mf(at, 3u));
				let lb = vec3<f32>(mf(at, 4u), mf(at, 5u), mf(at, 6u));
				n = vec3<f32>(mf(at, 7u), mf(at, 8u), mf(at, 9u));
				let pra = arm(s, b.q, la, n);
				let prb = arm(sj, bj.q, lb, -n);
				// The move of each point in this substep (the turn to first order).
				let ma = b.d + cross3(b.t, pra);
				let mb = bj.d + cross3(bj.t, prb);
				let pa = (b.x + b.d) + pra;
				let pb = (bj.x + bj.d) + prb;
				let d = dot3(pa - pb, n);
				// Depth from before this substep goes out at most at `push`.
				let d0 = max(dot3((pa - ma) - (pb - mb), n), 0.0);
				let ck = d - d0 + min(d0, params.push * params.h);
				ra[k] = pra;
				rb[k] = prb;
				c[k] = ck;
				if (ck > 0.0) {
					deep = true;
				}
				k = k + 1u;
			}
			e = e + 1u;
		}
		if (sj.kind == 0u || !deep) {
			continue;
		}
		// The middle of the points, their mean distance from it, and the tangents.
		let kf = f32(k);
		var sa = zero;
		var sb = zero;
		for (var p = 0u; p < k; p++) {
			sa = sa + ra[p];
			sb = sb + rb[p];
		}
		let ca = div3(sa, kf);
		let cb = div3(sb, kf);
		var spread = 0.0;
		for (var p = 0u; p < k; p++) {
			let o = ra[p] - ca;
			spread = spread + sqrt(dot3(o, o));
		}
		let span = spread / kf;
		let t1 = tangent1(n);
		let t2 = cross3(n, t1);
		let slip = (b.d + cross3(b.t, ca)) - (bj.d + cross3(bj.t, cb));
		var rows : Rows;
		for (var p = 0u; p < k; p++) {
			rows.u[p] = n;
			rows.aa[p] = cross3(ra[p], n);
			rows.ab[p] = cross3(rb[p], n);
		}
		rows.u[k] = t1;
		rows.aa[k] = cross3(ca, t1);
		rows.ab[k] = cross3(cb, t1);
		rows.u[k + 1u] = t2;
		rows.aa[k + 1u] = cross3(ca, t2);
		rows.ab[k + 1u] = cross3(cb, t2);
		rows.u[k + 2u] = zero;
		rows.aa[k + 2u] = n;
		rows.ab[k + 2u] = n;
		c[k] = dot3(slip, t1);
		c[k + 1u] = dot3(slip, t2);
		c[k + 2u] = dot3(b.t - bj.t, n);
		// The matrix: the inverse masses of both bodies along the rows, each times the number of
		// partners of its body.
		let m = k + 3u;
		var turns_a : array<vec3<f32>, 7>;
		var turns_b : array<vec3<f32>, 7>;
		for (var p = 0u; p < m; p++) {
			turns_a[p] = inv_world(b.q, ia, rows.aa[p]);
			turns_b[p] = inv_world(bj.q, ib, rows.ab[p]);
		}
		var kk : array<f32, 49>;
		for (var p = 0u; p < m; p++) {
			for (var q = 0u; q < m; q++) {
				let uu = dot3(rows.u[p], rows.u[q]);
				let ta = s.inv_mass * uu + dot3(rows.aa[p], turns_a[q]);
				let tb = sj.inv_mass * uu + dot3(rows.ab[p], turns_b[q]);
				kk[p * m + q] = na * ta + nb * tb;
			}
		}
		let l = pgs(&kk, &c, k, params.friction, span);
		var lin = zero;
		var ang = zero;
		for (var p = 0u; p < m; p++) {
			lin = lin - rows.u[p] * l[p];
			ang = ang - rows.aa[p] * l[p];
		}
		dx = dx + lin * s.inv_mass;
		dth = dth + inv_world(b.q, ia, ang);
	}
	var out = b;
	let th = dth * params.relax;
	out.d = b.d + dx * params.relax;
	out.q = turn(b.q, th);
	out.t = b.t + th;
	next[i] = rec_of(out);
}

// The number of partners in the manifold of slot i (the points of one partner are next to each
// other).
fn pairs_in(i : u32) -> f32 {
	var n = 0u;
	var last = 0u;
	for (var e = 0u; e < POINTS; e++) {
		let partner = man[(i * POINTS + e) * ENTRY];
		if (partner == 0u) {
			break;
		}
		if (partner != last) {
			n = n + 1u;
		}
		last = partner;
	}
	return f32(n);
}

// Only with restitution above 0, after each solve: the velocities of the substep, then one
// Jacobi turn on them (Mueller and others 2020), with one push for each partner at the middle
// of its points that hit. A point hits when it came together faster than 2 |g| h before the
// solve and it reaches the other body in the substep. The pair then parts at `restitution`
// times that speed. The mass of a body is split over its partners, not over its points, so a
// flat face gets the whole push.
@compute @workgroup_size(64)
fn bounce(@builtin(global_invocation_id) gid : vec3<u32>) {
	let i = gid.x;
	if (i >= params.n) {
		return;
	}
	let s = shape[i];
	let b = body_of(cur[i]);
	if (s.kind != 3u) {
		next[i] = cur[i];
		return;
	}
	let h = params.h;
	let g = vec3<f32>(params.gx, params.gy, params.gz);
	let slow = 2.0 * sqrt(dot3(g, g)) * h;
	let na = pairs_in(i);
	let ia = vec3<f32>(s.ix, s.iy, s.iz);
	let v = div3(b.d, h);
	let om = div3(b.t, h);
	var dv = vec3<f32>(0.0, 0.0, 0.0);
	var dw = vec3<f32>(0.0, 0.0, 0.0);
	var e = 0u;
	while (e < POINTS && man[(i * POINTS + e) * ENTRY] != 0u) {
		let partner = man[(i * POINTS + e) * ENTRY];
		let j = partner - 1u;
		let sj = shape[j];
		let bj = body_of(cur[j]);
		var hits = 0u;
		var suma = vec3<f32>(0.0, 0.0, 0.0);
		var sumb = vec3<f32>(0.0, 0.0, 0.0);
		var n = vec3<f32>(0.0, 0.0, 0.0);
		while (e < POINTS && man[(i * POINTS + e) * ENTRY] == partner) {
			let at = (i * POINTS + e) * ENTRY;
			let la = vec3<f32>(mf(at, 1u), mf(at, 2u), mf(at, 3u));
			let lb = vec3<f32>(mf(at, 4u), mf(at, 5u), mf(at, 6u));
			n = vec3<f32>(mf(at, 7u), mf(at, 8u), mf(at, 9u));
			let ra = arm(s, b.q, la, n);
			let rb = arm(sj, bj.q, lb, -n);
			let ma = b.d + cross3(b.t, ra);
			let mb = bj.d + cross3(bj.t, rb);
			let pa0 = ((b.x + b.d) + ra) - ma;
			let pb0 = ((bj.x + bj.d) + rb) - mb;
			let before = dot3((b.v + cross3(b.w, ra)) - (bj.v + cross3(bj.w, rb)), n);
			if (before > slow && dot3(pa0 - pb0, n) + before * h > 0.0) {
				hits = hits + 1u;
				suma = suma + ra;
				sumb = sumb + rb;
			}
			e = e + 1u;
		}
		if (sj.kind == 0u || hits == 0u) {
			continue;
		}
		var nb = 1.0;
		var vj = bj.v;
		var wj = bj.w;
		if (sj.kind == 3u) {
			nb = pairs_in(j);
			vj = div3(bj.d, h);
			wj = div3(bj.t, h);
		}
		let ra = div3(suma, f32(hits));
		let rb = div3(sumb, f32(hits));
		let before = dot3((b.v + cross3(b.w, ra)) - (bj.v + cross3(bj.w, rb)), n);
		let now = dot3((v + cross3(om, ra)) - (vj + cross3(wj, rb)), n);
		let change = -params.restitution * before - now;
		let wsum = na * weight(s, b.q, ra, n) + nb * weight(sj, bj.q, rb, n);
		if (change < 0.0 && wsum > 0.0) {
			let imp = n * (change / wsum);
			dv = dv + imp * s.inv_mass;
			dw = dw + inv_world(b.q, ia, cross3(ra, imp));
		}
	}
	var out = b;
	out.x = b.x + b.d;
	out.d = vec3<f32>(0.0, 0.0, 0.0);
	out.t = vec3<f32>(0.0, 0.0, 0.0);
	out.v = v + dv * params.relax;
	out.w = om + dw * params.relax;
	next[i] = rec_of(out);
}

// Pass 6: the velocities of the last substep, and the pose record of each body.
@compute @workgroup_size(64)
fn finish(@builtin(global_invocation_id) gid : vec3<u32>) {
	let i = gid.x;
	if (i >= params.n) {
		return;
	}
	var b = body_of(cur[i]);
	let s = shape[i];
	// With restitution, `bounce` has given the velocities of the last substep.
	if (!(params.restitution > 0.0)) {
		b = settle_body(s, b);
	}
	if (s.kind == 2u) {
		// A kinematic body ends the step at its place, with no error of the sum of the moves.
		let dr = drives[i];
		b.x = vec3<f32>(dr.px, dr.py, dr.pz);
		b.q = vec4<f32>(dr.qx, dr.qy, dr.qz, dr.qw);
	} else {
		b.x = b.x + b.d;
	}
	b.d = vec3<f32>(0.0, 0.0, 0.0);
	b.t = vec3<f32>(0.0, 0.0, 0.0);
	next[i] = rec_of(b);
	let at = i * params.pose_words;
	poses[at] = i;
	poses[at + 1u] = bitcast<u32>(b.x.x);
	poses[at + 2u] = bitcast<u32>(b.x.y);
	poses[at + 3u] = bitcast<u32>(b.x.z);
	poses[at + 4u] = bitcast<u32>(b.q.x);
	poses[at + 5u] = bitcast<u32>(b.q.y);
	poses[at + 6u] = bitcast<u32>(b.q.z);
	poses[at + 7u] = bitcast<u32>(b.q.w);
	if (params.pose_words == 14u) {
		poses[at + 8u] = bitcast<u32>(b.v.x);
		poses[at + 9u] = bitcast<u32>(b.v.y);
		poses[at + 10u] = bitcast<u32>(b.v.z);
		poses[at + 11u] = bitcast<u32>(b.w.x);
		poses[at + 12u] = bitcast<u32>(b.w.y);
		poses[at + 13u] = bitcast<u32>(b.w.z);
	}
}

fn touches(b : Body, s : Shape, j : u32) -> bool {
	return depth_of(b, s, body_of(cur[j]), shape[j]) > -params.skin;
}

fn lower(best : u32, i : u32, b : Body, s : Shape, j : u32) -> u32 {
	if (j <= i || j >= best) {
		return best;
	}
	let sj = shape[j];
	if (sj.kind == 0u || !collides(s, sj) || ((s.flags | sj.flags) & 1u) == 0u) {
		return best;
	}
	return select(best, j, touches(b, s, j));
}

// Pass 7: at most one event per slot and step, for the lower slot of a pair: Begin when it
// starts to touch a partner, End when the partner stops to touch it. A dead slot writes kind 0.
@compute @workgroup_size(64)
fn contacts(@builtin(global_invocation_id) gid : vec3<u32>) {
	let i = gid.x;
	if (i >= params.n) {
		return;
	}
	let s = shape[i];
	let e = 6u * i;
	if (s.kind == 0u) {
		for (var w = 0u; w < 6u; w++) {
			events[e + w] = 0u;
		}
		touch[2u * i] = 0u;
		touch[2u * i + 1u] = 0u;
		return;
	}
	let b = body_of(cur[i]);
	let held = touch[2u * i];
	var kind = 0u;
	var other = 0u;
	var other_gen = 0u;
	if (held != 0u) {
		let p = held - 1u;
		let gen = touch[2u * i + 1u];
		let sp = shape[p];
		if (!(sp.kind != 0u && sp.gen == gen && touches(b, s, p))) {
			kind = 2u;
			other = p;
			other_gen = gen;
			touch[2u * i] = 0u;
			touch[2u * i + 1u] = 0u;
		}
	} else {
		var best = NONE;
		if ((s.flags & 2u) != 0u) {
			for (var j = 0u; j < params.n; j++) {
				best = lower(best, i, b, s, j);
			}
		} else {
			let cx = cell_x(b.x.x);
			let cy = cell_y(b.x.y);
			let cz = cell_z(b.x.z);
			for (var dz = -1; dz <= 1; dz++) {
				for (var dy = -1; dy <= 1; dy++) {
					for (var dx = -1; dx <= 1; dx++) {
						let c = key_of(cx + dx, cy + dy, cz + dz);
						for (var k = starts[c]; k < starts[c + 1u]; k++) {
							best = lower(best, i, b, s, sorted[k]);
						}
					}
				}
			}
			for (var k = 0u; k < params.large; k++) {
				best = lower(best, i, b, s, large[k]);
			}
		}
		if (best != NONE) {
			kind = 1u;
			other = best;
			other_gen = shape[best].gen;
			touch[2u * i] = best + 1u;
			touch[2u * i + 1u] = other_gen;
		}
	}
	events[e] = kind;
	events[e + 1u] = i;
	events[e + 2u] = s.gen;
	events[e + 3u] = other;
	events[e + 4u] = other_gen;
	events[e + 5u] = 0u;
}

// Pass 8: the flag of each pose record that the result holds.
@compute @workgroup_size(64)
fn pose_flags(@builtin(global_invocation_id) gid : vec3<u32>) {
	let i = gid.x;
	if (i >= params.n) {
		return;
	}
	let s = shape[i];
	flags[i] = select(0u, 1u, s.kind != 0u && (params.pose_mode == 0u || (s.flags & 1u) != 0u));
}

fn ray_sphere(o : vec3<f32>, d : vec3<f32>, c : vec3<f32>, r : f32) -> vec4<f32> {
	let m = o - c;
	let b = dot3(m, d);
	let cc = dot3(m, m) - r * r;
	let disc = b * b - cc;
	if (cc <= 0.0 || b > 0.0 || disc < 0.0) {
		return vec4<f32>(0.0, 0.0, 0.0, FAR);
	}
	let t = -b - sqrt(disc);
	let nv = m + d * t;
	let len = sqrt(dot3(nv, nv));
	if (len > 0.0) {
		return vec4<f32>(div3(nv, len), t);
	}
	return vec4<f32>(0.0, 0.0, 0.0, t);
}

// One slab: (entry, exit), or entry above exit when the ray misses it.
fn slab(o : f32, d : f32, h : f32) -> vec2<f32> {
	if (d == 0.0) {
		if (abs(o) > h) {
			return vec2<f32>(FAR, -FAR);
		}
		return vec2<f32>(-FAR, FAR);
	}
	let a = (-h - o) / d;
	let b = (h - o) / d;
	return vec2<f32>(min(a, b), max(a, b));
}

fn ray_box(o : vec3<f32>, d : vec3<f32>, bb : Body, h : vec3<f32>) -> vec4<f32> {
	let lo = unrot(bb.q, o - bb.x);
	let ld = unrot(bb.q, d);
	let sx = slab(lo.x, ld.x, h.x);
	let sy = slab(lo.y, ld.y, h.y);
	let sz = slab(lo.z, ld.z, h.z);
	if (sx.x == FAR || sy.x == FAR || sz.x == FAR) {
		return vec4<f32>(0.0, 0.0, 0.0, FAR);
	}
	let enter = max(max(sx.x, sy.x), sz.x);
	let exit = min(min(sx.y, sy.y), sz.y);
	if (enter > exit || enter < 0.0) {
		return vec4<f32>(0.0, 0.0, 0.0, FAR);
	}
	var nl = vec3<f32>(0.0, 0.0, select(1.0, -1.0, ld.z > 0.0));
	if (enter == sx.x) {
		nl = vec3<f32>(select(1.0, -1.0, ld.x > 0.0), 0.0, 0.0);
	} else if (enter == sy.x) {
		nl = vec3<f32>(0.0, select(1.0, -1.0, ld.y > 0.0), 0.0);
	}
	return vec4<f32>(rot(bb.q, nl), enter);
}

fn hit_of(what : u32, w : f32, org : vec3<f32>, d : vec3<f32>, bj : Body, sj : Shape) -> Hit {
	let miss = Hit(FAR, vec3<f32>(0.0, 0.0, 0.0), vec3<f32>(0.0, 0.0, 0.0));
	if (what == 1u) {
		var h = vec4<f32>(0.0, 0.0, 0.0, FAR);
		if (sj.form == 1u) {
			h = ray_sphere(org, d, bj.x, sj.hx);
		} else {
			h = ray_box(org, d, bj, half(sj));
		}
		if (h.w <= w) {
			return Hit(h.w, org + d * h.w, h.xyz);
		}
		return miss;
	}
	let boxed = sj.form == 2u;
	let r = org - bj.x;
	var l = r;
	var radius = sj.hx;
	var qc = vec3<f32>(0.0, 0.0, 0.0);
	if (boxed) {
		l = unrot(bj.q, r);
		radius = 0.0;
		qc = vec3<f32>(clampf(l.x, -sj.hx, sj.hx), clampf(l.y, -sj.hy, sj.hy), clampf(l.z, -sj.hz, sj.hz));
	}
	let a = l - qc;
	let dist = sqrt(dot3(a, a));
	let gap = dist - radius;
	if (gap <= w) {
		var ln = vec3<f32>(0.0, 0.0, 0.0);
		if (dist > 0.0) {
			ln = div3(a, dist);
		}
		var sp = l;
		if (gap > 0.0) {
			sp = qc + ln * radius;
		}
		let t = max(gap, 0.0);
		if (boxed) {
			return Hit(t, bj.x + rot(bj.q, sp), rot(bj.q, ln));
		}
		return Hit(t, bj.x + sp, ln);
	}
	return miss;
}

// Pass 9: one invocation per ask: the nearest body whose layer meets the mask, in slot order.
@compute @workgroup_size(64)
fn answer(@builtin(global_invocation_id) gid : vec3<u32>) {
	let k = gid.x;
	if (k >= params.asks) {
		return;
	}
	let q = 10u * k;
	let what = asks[q + 1u];
	let d0 = vec3<f32>(bitcast<f32>(asks[q + 2u]), bitcast<f32>(asks[q + 3u]), bitcast<f32>(asks[q + 4u]));
	let w = bitcast<f32>(asks[q + 5u]);
	let org = vec3<f32>(bitcast<f32>(asks[q + 6u]), bitcast<f32>(asks[q + 7u]), bitcast<f32>(asks[q + 8u]));
	let mask = asks[q + 9u];
	let dlen = sqrt(dot3(d0, d0));
	var d = d0;
	if (dlen > 0.0) {
		d = div3(d0, dlen);
	}
	var best = NONE;
	var hit = Hit(FAR, vec3<f32>(0.0, 0.0, 0.0), vec3<f32>(0.0, 0.0, 0.0));
	if (what != 1u || dlen > 0.0) {
		for (var j = 0u; j < params.n; j++) {
			let sj = shape[j];
			if (sj.kind == 0u || (mask & sj.layer) == 0u) {
				continue;
			}
			let h = hit_of(what, w, org, d, body_of(cur[j]), sj);
			if (h.t < hit.t) {
				hit = h;
				best = j;
			}
		}
	}
	answers[q] = asks[q];
	if (best == NONE) {
		for (var i = 1u; i < 10u; i++) {
			answers[q + i] = 0u;
		}
		return;
	}
	answers[q + 1u] = 1u;
	answers[q + 2u] = best;
	answers[q + 3u] = shape[best].gen;
	answers[q + 4u] = bitcast<u32>(hit.at.x);
	answers[q + 5u] = bitcast<u32>(hit.at.y);
	answers[q + 6u] = bitcast<u32>(hit.at.z);
	answers[q + 7u] = bitcast<u32>(hit.n.x);
	answers[q + 8u] = bitcast<u32>(hit.n.y);
	answers[q + 9u] = bitcast<u32>(hit.n.z);
}

// Pass 10: the 13 header words of the result.
@compute @workgroup_size(64)
fn result_head(@builtin(global_invocation_id) gid : vec3<u32>) {
	if (gid.x != 0u) {
		return;
	}
	head[0] = 0x314F4850u;
	head[1] = params.step_lo;
	head[2] = params.step_hi;
	head[3] = params.epoch;
	head[4] = 0u;
	head[5] = 0u;
	head[6] = min(pose_count[0], params.pose_cap);
	head[7] = min(event_count[0], params.events_cap);
	head[8] = params.asks;
	head[9] = params.pose_at;
	head[10] = params.event_at;
	head[11] = params.answer_at;
	head[12] = 0u;
}
