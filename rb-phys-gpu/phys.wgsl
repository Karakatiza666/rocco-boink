// The step of a 2D world of circles and boxes (rb-phys-gpu). Each entry point is one pass of the
// graph of GpuBack.roc; the twins in Kernels.roc do the same operations in the same order.
// Every binding has one number in this module, so a pass binds only the slots that its entry
// uses (bind by Binding.slot). Bodies do not turn: a box keeps the angle of its pose.

struct Params {
	n : u32,
	step_lo : u32,
	step_hi : u32,
	epoch : u32,
	asks : u32,
	large : u32,
	gw : u32,
	gh : u32,
	dt : f32,
	gx : f32,
	gy : f32,
	cell : f32,
	ox : f32,
	oy : f32,
	skin : f32,
	pose_mode : u32,
	pose_cap : u32,
	events_cap : u32,
	pose_at : u32,
	event_at : u32,
	answer_at : u32,
	pose_words : u32,
}

// x, y: the position; vx, vy: the velocity; ox, oy: the position at the start of the step.
struct Body { x : f32, y : f32, vx : f32, vy : f32, ox : f32, oy : f32 }

// kind: 0 dead, 1 static, 2 kinematic, 3 dynamic. form: 1 circle (a: radius), 2 box (a, b:
// half sizes). flags: 1 report, 2 large (in no cell). c, s: the cosine and sine of the angle.
struct Shape { kind : u32, form : u32, gen : u32, flags : u32, layer : u32, mask : u32, a : f32, b : f32, inv_mass : f32, c : f32, s : f32 }

// flags: 1 push, 2 kick, 4 aim, 8 place.
struct Drive { flags : u32, fx : f32, fy : f32, ix : f32, iy : f32, avx : f32, avy : f32, amax : f32, px : f32, py : f32 }

@group(0) @binding(0) var<storage, read> params : Params;
@group(0) @binding(1) var<storage, read> cur : array<Body>;
@group(0) @binding(2) var<storage, read_write> next : array<Body>;
@group(0) @binding(3) var<storage, read> shape : array<Shape>;
@group(0) @binding(4) var<storage, read> look : array<u32>;
@group(0) @binding(5) var<storage, read_write> drive : array<Drive>;
@group(0) @binding(6) var<storage, read_write> keys : array<u32>;
@group(0) @binding(7) var<storage, read> starts : array<u32>;
@group(0) @binding(8) var<storage, read> sorted : array<u32>;
@group(0) @binding(9) var<storage, read> large : array<u32>;
@group(0) @binding(10) var<storage, read_write> contact : array<u32>;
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

fn floor_cell(v : f32) -> i32 {
	return i32(floor(clamp(v, -1.0e9, 1.0e9)));
}

fn wrap(c : i32, w : u32) -> u32 {
	let m = i32(w);
	return u32(((c % m) + m) % m);
}

fn cell_x(x : f32) -> i32 {
	return floor_cell((x - params.ox) / params.cell);
}

fn cell_y(y : f32) -> i32 {
	return floor_cell((y - params.oy) / params.cell);
}

fn sign1(v : f32) -> f32 {
	return select(1.0, -1.0, v < 0.0);
}

fn collides(a : Shape, b : Shape) -> bool {
	return (a.mask & b.layer) != 0u && (b.mask & a.layer) != 0u;
}

// The normal from the box to the circle, and the depth.
fn circle_box(cx : f32, cy : f32, r : f32, bx : f32, by : f32, b : Shape) -> vec3<f32> {
	let rx = cx - bx;
	let ry = cy - by;
	let lx = b.c * rx + b.s * ry;
	let ly = b.c * ry - b.s * rx;
	let qx = clamp(lx, -b.a, b.a);
	let qy = clamp(ly, -b.b, b.b);
	let dx = lx - qx;
	let dy = ly - qy;
	let d2 = dx * dx + dy * dy;
	var nx = 0.0;
	var ny = 0.0;
	var depth = 0.0;
	if (d2 > 0.0) {
		let dist = sqrt(d2);
		nx = dx / dist;
		ny = dy / dist;
		depth = r - dist;
	} else {
		let px = b.a - abs(lx);
		let py = b.b - abs(ly);
		if (px < py) {
			nx = sign1(lx);
			depth = r + px;
		} else {
			ny = sign1(ly);
			depth = r + py;
		}
	}
	return vec3<f32>(b.c * nx - b.s * ny, b.s * nx + b.c * ny, depth);
}

// The overlap of two boxes on one axis.
fn box_axis(dx : f32, dy : f32, ux : f32, uy : f32, a : Shape, b : Shape) -> f32 {
	let ra = a.a * abs(a.c * ux + a.s * uy) + a.b * abs(a.c * uy - a.s * ux);
	let rb = b.a * abs(b.c * ux + b.s * uy) + b.b * abs(b.c * uy - b.s * ux);
	return ra + rb - abs(dx * ux + dy * uy);
}

// The normal from body i to body j and the depth (above 0: they overlap).
fn contact_of(i : u32, bi : Body, si : Shape, j : u32, bj : Body, sj : Shape) -> vec3<f32> {
	if (si.form == 1u && sj.form == 1u) {
		let dx = bj.x - bi.x;
		let dy = bj.y - bi.y;
		let dist = sqrt(dx * dx + dy * dy);
		let depth = si.a + sj.a - dist;
		if (dist > 0.0) {
			return vec3<f32>(dx / dist, dy / dist, depth);
		}
		return vec3<f32>(select(-1.0, 1.0, i < j), 0.0, depth);
	}
	if (si.form == 1u) {
		let h = circle_box(bi.x, bi.y, si.a, bj.x, bj.y, sj);
		return vec3<f32>(-h.x, -h.y, h.z);
	}
	if (sj.form == 1u) {
		return circle_box(bj.x, bj.y, sj.a, bi.x, bi.y, si);
	}
	let dx = bj.x - bi.x;
	let dy = bj.y - bi.y;
	var best = box_axis(dx, dy, si.c, si.s, si, sj);
	var ux = si.c;
	var uy = si.s;
	let o2 = box_axis(dx, dy, -si.s, si.c, si, sj);
	if (o2 < best) {
		best = o2;
		ux = -si.s;
		uy = si.c;
	}
	let o3 = box_axis(dx, dy, sj.c, sj.s, si, sj);
	if (o3 < best) {
		best = o3;
		ux = sj.c;
		uy = sj.s;
	}
	let o4 = box_axis(dx, dy, -sj.s, sj.c, si, sj);
	if (o4 < best) {
		best = o4;
		ux = -sj.s;
		uy = sj.c;
	}
	let k = sign1(dx * ux + dy * uy);
	return vec3<f32>(ux * k, uy * k, best);
}

// Pass 1: forces, drives and the move of each body; the drives are cleared.
@compute @workgroup_size(64)
fn integrate(@builtin(global_invocation_id) gid : vec3<u32>) {
	let i = gid.x;
	if (i >= params.n) {
		return;
	}
	let b = cur[i];
	let s = shape[i];
	let d = drive[i];
	let dt = params.dt;
	var ox = b.x;
	var oy = b.y;
	var vx = b.vx;
	var vy = b.vy;
	var x = b.x;
	var y = b.y;
	let place = (d.flags & 8u) != 0u;
	if (s.kind == 1u) {
		vx = 0.0;
		vy = 0.0;
		if (place) {
			ox = d.px;
			oy = d.py;
		}
		x = ox;
		y = oy;
	} else if (s.kind == 2u) {
		if ((d.flags & 4u) != 0u) {
			vx = d.avx;
			vy = d.avy;
		}
		if (place) {
			vx = (d.px - ox) / dt;
			vy = (d.py - oy) / dt;
			x = d.px;
			y = d.py;
		} else {
			x = ox + vx * dt;
			y = oy + vy * dt;
		}
	} else if (s.kind == 3u) {
		if (place) {
			ox = d.px;
			oy = d.py;
			vx = 0.0;
			vy = 0.0;
		}
		let w = s.inv_mass;
		vx = vx + (params.gx + d.fx * w) * dt + d.ix * w;
		vy = vy + (params.gy + d.fy * w) * dt + d.iy * w;
		if ((d.flags & 4u) != 0u) {
			var dvx = d.avx - vx;
			var dvy = d.avy - vy;
			let lim = d.amax * w * dt;
			let len = sqrt(dvx * dvx + dvy * dvy);
			if (d.amax > 0.0 && len > lim) {
				let k = lim / len;
				dvx = dvx * k;
				dvy = dvy * k;
			}
			vx = vx + dvx;
			vy = vy + dvy;
		}
		x = ox + vx * dt;
		y = oy + vy * dt;
	}
	next[i] = Body(x, y, vx, vy, ox, oy);
	drive[i] = Drive(0u, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0);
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
	keys[i] = wrap(cell_y(b.y), params.gh) * params.gw + wrap(cell_x(b.x), params.gw);
}

// The push on dynamic body i from body j, added to acc (x, y, count).
fn push_of(acc : vec3<f32>, i : u32, bi : Body, si : Shape, j : u32) -> vec3<f32> {
	if (j == i) {
		return acc;
	}
	let sj = shape[j];
	if (sj.kind == 0u || !collides(si, sj)) {
		return acc;
	}
	let h = contact_of(i, bi, si, j, cur[j], sj);
	let wsum = si.inv_mass + sj.inv_mass;
	if (h.z <= 0.0 || wsum <= 0.0) {
		return acc;
	}
	let k = h.z * (si.inv_mass / wsum);
	return vec3<f32>(acc.x - h.x * k, acc.y - h.y * k, acc.z + 1.0);
}

// Pass 3, once per iteration: one Jacobi turn. Each dynamic body moves by the mean of the
// pushes of the bodies that it overlaps: the 3 by 3 cells around it, then the large bodies.
@compute @workgroup_size(64)
fn solve(@builtin(global_invocation_id) gid : vec3<u32>) {
	let i = gid.x;
	if (i >= params.n) {
		return;
	}
	let b = cur[i];
	let s = shape[i];
	if (s.kind != 3u) {
		next[i] = b;
		return;
	}
	var acc = vec3<f32>(0.0, 0.0, 0.0);
	if ((s.flags & 2u) != 0u) {
		for (var j = 0u; j < params.n; j++) {
			acc = push_of(acc, i, b, s, j);
		}
	} else {
		let cx = cell_x(b.x);
		let cy = cell_y(b.y);
		for (var dy = -1; dy <= 1; dy++) {
			for (var dx = -1; dx <= 1; dx++) {
				let c = wrap(cy + dy, params.gh) * params.gw + wrap(cx + dx, params.gw);
				for (var k = starts[c]; k < starts[c + 1u]; k++) {
					acc = push_of(acc, i, b, s, sorted[k]);
				}
			}
		}
		for (var k = 0u; k < params.large; k++) {
			acc = push_of(acc, i, b, s, large[k]);
		}
	}
	var x = b.x;
	var y = b.y;
	if (acc.z > 0.0) {
		x = x + acc.x / acc.z;
		y = y + acc.y / acc.z;
	}
	next[i] = Body(x, y, b.vx, b.vy, b.ox, b.oy);
}

// Pass 4: the velocity of each dynamic body from its move, and its pose record.
@compute @workgroup_size(64)
fn finish(@builtin(global_invocation_id) gid : vec3<u32>) {
	let i = gid.x;
	if (i >= params.n) {
		return;
	}
	let b = cur[i];
	let s = shape[i];
	var vx = b.vx;
	var vy = b.vy;
	if (s.kind == 3u) {
		vx = (b.x - b.ox) / params.dt;
		vy = (b.y - b.oy) / params.dt;
	}
	next[i] = Body(b.x, b.y, vx, vy, b.ox, b.oy);
	let at = i * params.pose_words;
	poses[at] = i;
	poses[at + 1u] = bitcast<u32>(b.x);
	poses[at + 2u] = bitcast<u32>(b.y);
	for (var w = 0u; w < 5u; w++) {
		poses[at + 3u + w] = look[5u * i + w];
	}
	if (params.pose_words == 14u) {
		poses[at + 8u] = bitcast<u32>(vx);
		poses[at + 9u] = bitcast<u32>(vy);
		for (var w = 10u; w < 14u; w++) {
			poses[at + w] = 0u;
		}
	}
}

// True when bodies i and j touch (overlap or are closer than the skin).
fn touches(i : u32, bi : Body, si : Shape, j : u32) -> bool {
	let sj = shape[j];
	let h = contact_of(i, bi, si, j, cur[j], sj);
	return h.z > -params.skin;
}

// The lowest slot of a candidate: above i, alive, collides, one of the two reports, touches.
fn lower(best : u32, i : u32, bi : Body, si : Shape, j : u32) -> u32 {
	if (j <= i || j >= best) {
		return best;
	}
	let sj = shape[j];
	if (sj.kind == 0u || !collides(si, sj) || ((si.flags | sj.flags) & 1u) == 0u) {
		return best;
	}
	return select(best, j, touches(i, bi, si, j));
}

// Pass 5: at most one event per slot and step, for the lower slot of a pair: Begin when it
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
		contact[2u * i] = 0u;
		contact[2u * i + 1u] = 0u;
		return;
	}
	let b = cur[i];
	let held = contact[2u * i];
	var kind = 0u;
	var other = 0u;
	var other_gen = 0u;
	if (held != 0u) {
		let p = held - 1u;
		let gen = contact[2u * i + 1u];
		let sp = shape[p];
		if (!(sp.kind != 0u && sp.gen == gen && touches(i, b, s, p))) {
			kind = 2u;
			other = p;
			other_gen = gen;
			contact[2u * i] = 0u;
			contact[2u * i + 1u] = 0u;
		}
	} else {
		var best = NONE;
		if ((s.flags & 2u) != 0u) {
			for (var j = 0u; j < params.n; j++) {
				best = lower(best, i, b, s, j);
			}
		} else {
			let cx = cell_x(b.x);
			let cy = cell_y(b.y);
			for (var dy = -1; dy <= 1; dy++) {
				for (var dx = -1; dx <= 1; dx++) {
					let c = wrap(cy + dy, params.gh) * params.gw + wrap(cx + dx, params.gw);
					for (var k = starts[c]; k < starts[c + 1u]; k++) {
						best = lower(best, i, b, s, sorted[k]);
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
			contact[2u * i] = best + 1u;
			contact[2u * i + 1u] = other_gen;
		}
	}
	events[e] = kind;
	events[e + 1u] = i;
	events[e + 2u] = s.gen;
	events[e + 3u] = other;
	events[e + 4u] = other_gen;
	events[e + 5u] = 0u;
}

// Pass 6: the flag of each pose record that the result holds.
@compute @workgroup_size(64)
fn pose_flags(@builtin(global_invocation_id) gid : vec3<u32>) {
	let i = gid.x;
	if (i >= params.n) {
		return;
	}
	let s = shape[i];
	flags[i] = select(0u, 1u, s.kind != 0u && (params.pose_mode == 0u || (s.flags & 1u) != 0u));
}

// The distance along a ray (o, d) to a circle, or FAR; the normal in nx, ny of the result.
fn ray_circle(ox : f32, oy : f32, dx : f32, dy : f32, cx : f32, cy : f32, r : f32) -> vec3<f32> {
	let mx = ox - cx;
	let my = oy - cy;
	let b = mx * dx + my * dy;
	let c = mx * mx + my * my - r * r;
	let disc = b * b - c;
	if (c <= 0.0 || b > 0.0 || disc < 0.0) {
		return vec3<f32>(0.0, 0.0, FAR);
	}
	let t = -b - sqrt(disc);
	let nx = mx + dx * t;
	let ny = my + dy * t;
	let len = sqrt(nx * nx + ny * ny);
	if (len > 0.0) {
		return vec3<f32>(nx / len, ny / len, t);
	}
	return vec3<f32>(0.0, 0.0, t);
}

fn ray_box(ox : f32, oy : f32, dx : f32, dy : f32, bx : f32, by : f32, s : Shape) -> vec3<f32> {
	let rx = ox - bx;
	let ry = oy - by;
	let lox = s.c * rx + s.s * ry;
	let loy = s.c * ry - s.s * rx;
	let ldx = s.c * dx + s.s * dy;
	let ldy = s.c * dy - s.s * dx;
	var x0 = -FAR;
	var x1 = FAR;
	var y0 = -FAR;
	var y1 = FAR;
	if (ldx == 0.0) {
		if (abs(lox) > s.a) {
			return vec3<f32>(0.0, 0.0, FAR);
		}
	} else {
		let a = (-s.a - lox) / ldx;
		let b = (s.a - lox) / ldx;
		x0 = min(a, b);
		x1 = max(a, b);
	}
	if (ldy == 0.0) {
		if (abs(loy) > s.b) {
			return vec3<f32>(0.0, 0.0, FAR);
		}
	} else {
		let a = (-s.b - loy) / ldy;
		let b = (s.b - loy) / ldy;
		y0 = min(a, b);
		y1 = max(a, b);
	}
	let enter = max(x0, y0);
	let exit = min(x1, y1);
	if (enter > exit || enter < 0.0) {
		return vec3<f32>(0.0, 0.0, FAR);
	}
	var nx = 0.0;
	var ny = 0.0;
	if (enter == x0) {
		nx = select(1.0, -1.0, ldx > 0.0);
	} else {
		ny = select(1.0, -1.0, ldy > 0.0);
	}
	return vec3<f32>(s.c * nx - s.s * ny, s.s * nx + s.c * ny, enter);
}

// Pass 7: one invocation per ask: the nearest body whose layer meets the mask, in slot order.
@compute @workgroup_size(64)
fn answer(@builtin(global_invocation_id) gid : vec3<u32>) {
	let k = gid.x;
	if (k >= params.asks) {
		return;
	}
	let q = 10u * k;
	let what = asks[q + 1u];
	let w = bitcast<f32>(asks[q + 4u]);
	let fx = bitcast<f32>(asks[q + 5u]);
	let fy = bitcast<f32>(asks[q + 6u]);
	let mask = asks[q + 8u];
	var dx = bitcast<f32>(asks[q + 2u]);
	var dy = bitcast<f32>(asks[q + 3u]);
	let dlen = sqrt(dx * dx + dy * dy);
	var best = NONE;
	var bt = FAR;
	var px = 0.0;
	var py = 0.0;
	var nx = 0.0;
	var ny = 0.0;
	if (what != 1u || dlen > 0.0) {
		if (dlen > 0.0) {
			dx = dx / dlen;
			dy = dy / dlen;
		}
		for (var j = 0u; j < params.n; j++) {
			let sj = shape[j];
			if (sj.kind == 0u || (mask & sj.layer) == 0u) {
				continue;
			}
			let bj = cur[j];
			var t = FAR;
			var hx = 0.0;
			var hy = 0.0;
			var hnx = 0.0;
			var hny = 0.0;
			if (what == 1u) {
				var h = vec3<f32>(0.0, 0.0, FAR);
				if (sj.form == 1u) {
					h = ray_circle(fx, fy, dx, dy, bj.x, bj.y, sj.a);
				} else {
					h = ray_box(fx, fy, dx, dy, bj.x, bj.y, sj);
				}
				if (h.z <= w) {
					t = h.z;
					hx = fx + dx * h.z;
					hy = fy + dy * h.z;
					hnx = h.x;
					hny = h.y;
				}
			} else {
				let rx = fx - bj.x;
				let ry = fy - bj.y;
				var lx = rx;
				var ly = ry;
				var radius = sj.a;
				var qx = 0.0;
				var qy = 0.0;
				if (sj.form == 2u) {
					lx = sj.c * rx + sj.s * ry;
					ly = sj.c * ry - sj.s * rx;
					qx = clamp(lx, -sj.a, sj.a);
					qy = clamp(ly, -sj.b, sj.b);
					radius = 0.0;
				}
				let ax = lx - qx;
				let ay = ly - qy;
				let dist = sqrt(ax * ax + ay * ay);
				let gap = dist - radius;
				if (gap <= w) {
					var lnx = 0.0;
					var lny = 0.0;
					if (dist > 0.0) {
						lnx = ax / dist;
						lny = ay / dist;
					}
					var sx = lx;
					var sy = ly;
					if (gap > 0.0) {
						sx = qx + lnx * radius;
						sy = qy + lny * radius;
					}
					t = max(gap, 0.0);
					if (sj.form == 2u) {
						hx = bj.x + (sj.c * sx - sj.s * sy);
						hy = bj.y + (sj.s * sx + sj.c * sy);
						hnx = sj.c * lnx - sj.s * lny;
						hny = sj.s * lnx + sj.c * lny;
					} else {
						hx = bj.x + sx;
						hy = bj.y + sy;
						hnx = lnx;
						hny = lny;
					}
				}
			}
			if (t < bt) {
				bt = t;
				best = j;
				px = hx;
				py = hy;
				nx = hnx;
				ny = hny;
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
	answers[q + 4u] = bitcast<u32>(px);
	answers[q + 5u] = bitcast<u32>(py);
	answers[q + 6u] = asks[q + 7u];
	answers[q + 7u] = bitcast<u32>(nx);
	answers[q + 8u] = bitcast<u32>(ny);
	answers[q + 9u] = 0u;
}

// Pass 8: the 13 header words of the result.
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
