import rbgpu.Rg
import rbgpu.Words
import "phys3.wgsl" as source : Str

## The kernels of the step of a 3D world (`phys3.wgsl`) and their Roc twins for the CPU executor.
## Bodies turn: each body has a quaternion and an angular velocity, and a box is an oriented box.
## A twin does the operations of its entry point in the same order. Records, in words:
##
## | Stream | Words |
## | --- | --- |
## | body | position at the start of the substep (3), rotation (qx, qy, qz, qw), velocity (3), angular velocity (3), the move in this substep (3; the body is at position + move), the turn in this substep (3, a rotation vector) |
## | shape | kind (0 dead, 1 static, 2 kinematic, 3 dynamic), form (1 sphere, 2 box), gen, flags (1 report, 2 large), layer, mask, half sizes (3; the radius in the first), inverse mass, inverse inertia in the body frame (3) |
## | drive | flags (1 push, 2 kick, 4 aim, 8 place), force (3), impulse (3), aim velocity (3), aim force, place position (3), place rotation (4); `drive` clears it, but keeps the pose of a kinematic body at the end of the step (its place) for `finish` |
## | manifold | `manifold_points` entries of: the partner slot + 1 (0: the end of the list), the point on this body in its frame (3), the point on the partner in its frame (3), the normal from this body to the partner (3) |
## | touch | the partner slot + 1 (0: none), its generation |
## | event | kind (0: none, 1 Begin, 2 End), slot a, gen a, slot b, gen b, impulse |
## | ask | id, kind (1 ray, 2 overlap), dx, dy, dz, len or radius, from x, y, z, mask |
##
## The step: `drive` (drives and `Place`), `cell_keys`, the grid, `manifold` (the contact points
## of each dynamic body, found once per step at its start), then for each substep `predict` (or
## `advance`: the velocities of the last substep, then `predict`) and one turn of `solve`, then
## `finish`, `contacts` (events), `pose_flags`, `answer` and `result_head`.
##
## The solve is XPBD (Mueller and others 2020) with a Jacobi turn: each dynamic body reads the
## poses of the last turn and writes only its own. The points of one partner (at most 4, one
## normal) are solved together by projected Gauss-Seidel (`sweeps`): a normal row for each point,
## two friction rows at the middle of the points and a twist row about the normal (friction as in
## BEPUphysics 2), the friction held to `friction` times the sum of the normal multipliers.
## The mass of a body is split over its partners (n in `na wa + nb wb`), and the push is applied
## in full with `relax`. Depth that a point had at the start of the substep goes out at most at
## `push`. A kinematic body moves to its place in the substeps (`predict`), so friction and
## depth see its real move; `finish` puts it at the place. The point of a sphere stays on the
## normal as the sphere rolls.
##
## With `restitution` above 0, each substep is `predict`, `solve` and `bounce`: `bounce` gives
## the velocities and does one Jacobi turn on them. `predict` multiplies the velocities of a
## dynamic body by `lin_keep` and `ang_keep` (damping).
Kernels3 :: [].{

	body_words : U32
	body_words = 19

	shape_words : U32
	shape_words = 13

	drive_words : U32
	drive_words = 18

	ask_words : U32
	ask_words = 10

	## The most contact points that one body keeps in a step.
	manifold_points : U32
	manifold_points = 8

	## The words of one manifold entry.
	entry_words : U32
	entry_words = 10

	## The words of the params window of the step.
	params_words : U32
	params_words = 33

	## The kernels, in this order: drive, cell keys, manifold, predict, solve, advance, finish,
	## contacts, pose flags, answer, result head, bounce.
	all : List(Rg.Kernel)
	all = [
		kernel("drive", [(0, Read), (1, Read), (2, ReadWrite), (3, Read), (5, ReadWrite)], drive_twin),
		kernel("cell_keys", [(0, Read), (1, Read), (3, Read), (6, ReadWrite)], keys_twin),
		kernel("manifold", [(0, Read), (1, Read), (3, Read), (7, Read), (8, Read), (9, Read), (4, ReadWrite)], manifold_twin),
		kernel("predict", [(0, Read), (1, Read), (2, ReadWrite), (3, Read)], predict_twin),
		kernel("solve", [(0, Read), (1, Read), (2, ReadWrite), (3, Read), (4, Read)], solve_twin),
		kernel("advance", [(0, Read), (1, Read), (2, ReadWrite), (3, Read)], advance_twin),
		kernel("finish", [(0, Read), (1, Read), (2, ReadWrite), (3, Read), (5, ReadWrite), (12, ReadWrite)], finish_twin),
		kernel("contacts", [(0, Read), (1, Read), (3, Read), (7, Read), (8, Read), (9, Read), (10, ReadWrite), (11, ReadWrite)], contacts_twin),
		kernel("pose_flags", [(0, Read), (3, Read), (13, ReadWrite)], flags_twin),
		kernel("answer", [(0, Read), (1, Read), (3, Read), (14, Read), (15, ReadWrite)], answer_twin),
		kernel("result_head", [(0, Read), (16, Read), (17, Read), (18, ReadWrite)], head_twin),
		kernel("bounce", [(0, Read), (1, Read), (2, ReadWrite), (3, Read), (4, Read)], bounce_twin),
	]

	## The cell of a position on one axis, as the kernels compute it.
	cell_of : F32, F32, F32 -> I32
	cell_of = |v, origin, cell| floor_cell((v - origin) / cell)

	## The cell key of a cell on a wrapped grid of w by h by d cells.
	key_of : I32, I32, I32, U32, U32, U32 -> U32
	key_of = |cx, cy, cz, w, h, d| (wrap(cz, d) * h + wrap(cy, h)) * w + wrap(cx, w)

	V : { x : F32, y : F32, z : F32 }

	Q : { x : F32, y : F32, z : F32, w : F32 }

	Body : { x : Kernels3.V, q : Kernels3.Q, v : Kernels3.V, w : Kernels3.V, d : Kernels3.V, t : Kernels3.V }

	Shape : { kind : U32, form : U32, gen : U32, flags : U32, layer : U32, mask : U32, h : Kernels3.V, inv_mass : F32, inv_i : Kernels3.V }

	## The contact points of two shapes: a point on a and a point on b for each, and one normal
	## from a to b. The depth of a point is `(a - b) . n` (above 0: they overlap).
	Points : { n : Kernels3.V, pts : List({ a : Kernels3.V, b : Kernels3.V }) }

	## The contact points of body a and body b with a gap below `gap`, at most 4. The kernels
	## always call it with the lower slot as a, so both bodies get the same points.
	points_of : Kernels3.Body, Kernels3.Shape, Kernels3.Body, Kernels3.Shape, F32 -> Kernels3.Points
	points_of = |ba, sa, bb, sb, gap|
		if sa.form == 1 and sb.form == 1 {
			spheres(ba.x, sa.h.x, bb.x, sb.h.x, gap)
		} else if sa.form == 1 {
			c = sphere_box(ba.x, sa.h.x, bb, sb.h, gap)
			# n points from the box to the sphere: from b to a.
			{ n: neg(c.n), pts: c.pts }
		} else if sb.form == 1 {
			c = sphere_box(bb.x, sb.h.x, ba, sa.h, gap)
			{ n: c.n, pts: c.pts.map(|p| { a: p.b, b: p.a }) }
		} else {
			boxes(ba, sa.h, bb, sb.h, gap)
		}

	## The depth of two shapes (above `-skin`: they touch), as the events test it.
	depth_of : Kernels3.Body, Kernels3.Shape, Kernels3.Body, Kernels3.Shape -> F32
	depth_of = |ba, sa, bb, sb|
		if sa.form == 1 and sb.form == 1 {
			d = sub(bb.x, ba.x)
			sa.h.x + sb.h.x - dot(d, d).sqrt()
		} else if sa.form == 1 {
			box_depth(ba.x, sa.h.x, bb, sb.h)
		} else if sb.form == 1 {
			box_depth(bb.x, sb.h.x, ba, sa.h)
		} else {
			sat_depth(ba, sa.h, bb, sb.h)
		}

	## Turn v by the unit quaternion q.
	rot : Kernels3.Q, Kernels3.V -> Kernels3.V
	rot = |q, v| {
		tx = 2.0 * (q.y * v.z - q.z * v.y)
		ty = 2.0 * (q.z * v.x - q.x * v.z)
		tz = 2.0 * (q.x * v.y - q.y * v.x)
		{ x: v.x + q.w * tx + (q.y * tz - q.z * ty), y: v.y + q.w * ty + (q.z * tx - q.x * tz), z: v.z + q.w * tz + (q.x * ty - q.y * tx) }
	}

	## Turn v back by q (by its conjugate).
	unrot : Kernels3.Q, Kernels3.V -> Kernels3.V
	unrot = |q, v| Kernels3.rot({ x: -q.x, y: -q.y, z: -q.z, w: q.w }, v)

	Params : {
		n : U32,
		step_lo : U32,
		step_hi : U32,
		epoch : U32,
		asks : U32,
		large : U32,
		gw : U32,
		gh : U32,
		gd : U32,
		substeps : U32,
		dt : F32,
		h : F32,
		gx : F32,
		gy : F32,
		gz : F32,
		cell : F32,
		ox : F32,
		oy : F32,
		oz : F32,
		skin : F32,
		friction : F32,
		relax : F32,
		push : F32,
		pose_mode : U32,
		pose_cap : U32,
		events_cap : U32,
		pose_at : U32,
		event_at : U32,
		answer_at : U32,
		pose_words : U32,
		restitution : F32,
		lin_keep : F32,
		ang_keep : F32,
	}

	params_of : List(U8) -> Kernels3.Params
	params_of = |b| {
		u = |k| Words.get(b, 4 * k)
		f = |k| Words.get_f32(b, 4 * k)
		{
			n: u(0),
			step_lo: u(1),
			step_hi: u(2),
			epoch: u(3),
			asks: u(4),
			large: u(5),
			gw: u(6),
			gh: u(7),
			gd: u(8),
			substeps: u(9),
			dt: f(10),
			h: f(11),
			gx: f(12),
			gy: f(13),
			gz: f(14),
			cell: f(15),
			ox: f(16),
			oy: f(17),
			oz: f(18),
			skin: f(19),
			friction: f(20),
			relax: f(21),
			push: f(22),
			pose_mode: u(23),
			pose_cap: u(24),
			events_cap: u(25),
			pose_at: u(26),
			event_at: u(27),
			answer_at: u(28),
			pose_words: u(29),
			restitution: f(30),
			lin_keep: f(31),
			ang_keep: f(32),
		}
	}

	## The params window as words, in the order of `Params`.
	params_list : Kernels3.Params -> List(U32)
	params_list = |p| [
		p.n,
		p.step_lo,
		p.step_hi,
		p.epoch,
		p.asks,
		p.large,
		p.gw,
		p.gh,
		p.gd,
		p.substeps,
		p.dt.to_bits(),
		p.h.to_bits(),
		p.gx.to_bits(),
		p.gy.to_bits(),
		p.gz.to_bits(),
		p.cell.to_bits(),
		p.ox.to_bits(),
		p.oy.to_bits(),
		p.oz.to_bits(),
		p.skin.to_bits(),
		p.friction.to_bits(),
		p.relax.to_bits(),
		p.push.to_bits(),
		p.pose_mode,
		p.pose_cap,
		p.events_cap,
		p.pose_at,
		p.event_at,
		p.answer_at,
		p.pose_words,
		p.restitution.to_bits(),
		p.lin_keep.to_bits(),
		p.ang_keep.to_bits(),
	]

	## Write the params window into `e`, as `params_list`, with no list: a list of the words
	## allocates in each step.
	put_params : e, Kernels3.Params -> e where [e.u32 : e, U32 -> e]
	put_params = |e, p|
		e
			.u32(p.n)
			.u32(p.step_lo)
			.u32(p.step_hi)
			.u32(p.epoch)
			.u32(p.asks)
			.u32(p.large)
			.u32(p.gw)
			.u32(p.gh)
			.u32(p.gd)
			.u32(p.substeps)
			.u32(p.dt.to_bits())
			.u32(p.h.to_bits())
			.u32(p.gx.to_bits())
			.u32(p.gy.to_bits())
			.u32(p.gz.to_bits())
			.u32(p.cell.to_bits())
			.u32(p.ox.to_bits())
			.u32(p.oy.to_bits())
			.u32(p.oz.to_bits())
			.u32(p.skin.to_bits())
			.u32(p.friction.to_bits())
			.u32(p.relax.to_bits())
			.u32(p.push.to_bits())
			.u32(p.pose_mode)
			.u32(p.pose_cap)
			.u32(p.events_cap)
			.u32(p.pose_at)
			.u32(p.event_at)
			.u32(p.answer_at)
			.u32(p.pose_words)
			.u32(p.restitution.to_bits())
			.u32(p.lin_keep.to_bits())
			.u32(p.ang_keep.to_bits())

	body_at : List(U8), U64 -> Kernels3.Body
	body_at = |b, i| {
		f = |k| Words.get_f32(b, 76 * i + 4 * k)
		{
			x: { x: f(0), y: f(1), z: f(2) },
			q: { x: f(3), y: f(4), z: f(5), w: f(6) },
			v: { x: f(7), y: f(8), z: f(9) },
			w: { x: f(10), y: f(11), z: f(12) },
			d: { x: f(13), y: f(14), z: f(15) },
			t: { x: f(16), y: f(17), z: f(18) },
		}
	}

	## The body record as words.
	body_list : Kernels3.Body -> List(U32)
	body_list = |b| [b.x.x, b.x.y, b.x.z, b.q.x, b.q.y, b.q.z, b.q.w, b.v.x, b.v.y, b.v.z, b.w.x, b.w.y, b.w.z, b.d.x, b.d.y, b.d.z, b.t.x, b.t.y, b.t.z].map(|x| x.to_bits())

	shape_at : List(U8), U64 -> Kernels3.Shape
	shape_at = |b, i| {
		u = |k| Words.get(b, 52 * i + 4 * k)
		f = |k| Words.get_f32(b, 52 * i + 4 * k)
		{ kind: u(0), form: u(1), gen: u(2), flags: u(3), layer: u(4), mask: u(5), h: { x: f(6), y: f(7), z: f(8) }, inv_mass: f(9), inv_i: { x: f(10), y: f(11), z: f(12) } }
	}

	## The shape record as words.
	shape_list : Kernels3.Shape -> List(U32)
	shape_list = |s| [s.kind, s.form, s.gen, s.flags, s.layer, s.mask, s.h.x.to_bits(), s.h.y.to_bits(), s.h.z.to_bits(), s.inv_mass.to_bits(), s.inv_i.x.to_bits(), s.inv_i.y.to_bits(), s.inv_i.z.to_bits()]
}

kernel : Str, List((U32, [Read, ReadWrite, Surface])), Rg.Twin -> Rg.Kernel
kernel = |entry, bindings, twin| {
	gpu: { contract: 1, source, entry, workgroup: 64, bindings: bindings.map(|(slot, access)| { slot, access, stride: 0 }) },
	twin,
}

none : U32
none = 0xFFFF_FFFF

far : F32
far = 3.0e38

win : List(List(U8)), U64 -> List(U8)
win = |windows, i| windows.get(i) ?? []

floor_cell : F32 -> I32
floor_cell = |v| {
	c = v.max(-1.0e9).min(1.0e9)
	t = c.to_i32_wrap()
	if (c < t.to_f32()) t - 1 else t
}

wrap : I32, U32 -> U32
wrap = |c, w| {
	m = w.to_i32_wrap()
	if (m <= 0) 0 else (((c % m) + m) % m).to_u32_wrap()
}

sign1 : F32 -> F32
sign1 = |v| if (v < 0.0) -1.0 else 1.0

clamp : F32, F32, F32 -> F32
clamp = |v, lo, hi| v.max(lo).min(hi)

collides : Kernels3.Shape, Kernels3.Shape -> Bool
collides = |a, b| a.mask.bitwise_and(b.layer) != 0 and b.mask.bitwise_and(a.layer) != 0

v3 : F32, F32, F32 -> V
v3 = |x, y, z| { x, y, z }

zero : V
zero = v3(0.0, 0.0, 0.0)

add : V, V -> V
add = |a, b| { x: a.x + b.x, y: a.y + b.y, z: a.z + b.z }

sub : V, V -> V
sub = |a, b| { x: a.x - b.x, y: a.y - b.y, z: a.z - b.z }

scale : V, F32 -> V
scale = |a, k| { x: a.x * k, y: a.y * k, z: a.z * k }

neg : V -> V
neg = |a| { x: -a.x, y: -a.y, z: -a.z }

dot : V, V -> F32
dot = |a, b| a.x * b.x + a.y * b.y + a.z * b.z

cross : V, V -> V
cross = |a, b| { x: a.y * b.z - a.z * b.y, y: a.z * b.x - a.x * b.z, z: a.x * b.y - a.y * b.x }

mul : V, V -> V
mul = |a, b| { x: a.x * b.x, y: a.y * b.y, z: a.z * b.z }

# a / k on each axis.
div : V, F32 -> V
div = |a, k| { x: a.x / k, y: a.y / k, z: a.z / k }

# The component k (0, 1, 2) of a vector.
comp : V, U32 -> F32
comp = |a, k| if (k == 0) a.x else if (k == 1) a.y else a.z

# The axis k of a frame.
axis : V, V, V, U32 -> V
axis = |a0, a1, a2, k| if (k == 0) a0 else if (k == 1) a1 else a2

unit : U32 -> V
unit = |k| if (k == 0) v3(1.0, 0.0, 0.0) else if (k == 1) v3(0.0, 1.0, 0.0) else v3(0.0, 0.0, 1.0)

# The quaternion q turned by the small rotation vector t (q + 0.5 (t, 0) q), normalized.
turn : Q, V -> Q
turn = |q, t| {
	x = q.x + 0.5 * (t.x * q.w + t.y * q.z - t.z * q.y)
	y = q.y + 0.5 * (t.y * q.w + t.z * q.x - t.x * q.z)
	z = q.z + 0.5 * (t.z * q.w + t.x * q.y - t.y * q.x)
	w = q.w - 0.5 * (t.x * q.x + t.y * q.y + t.z * q.z)
	len = (x * x + y * y + z * z + w * w).sqrt()
	if (len > 0.0) { x: x / len, y: y / len, z: z / len, w: w / len } else { x: 0.0, y: 0.0, z: 0.0, w: 1.0 }
}

# The angular velocity that turns pq into q in time h.
spin : Q, Q, F32 -> V
spin = |q, pq, h| {
	# q * conjugate(pq)
	dx = q.x * pq.w - q.w * pq.x - q.y * pq.z + q.z * pq.y
	dy = q.y * pq.w - q.w * pq.y - q.z * pq.x + q.x * pq.z
	dz = q.z * pq.w - q.w * pq.z - q.x * pq.y + q.y * pq.x
	dw = q.w * pq.w + q.x * pq.x + q.y * pq.y + q.z * pq.z
	k = if (dw < 0.0) -2.0 / h else 2.0 / h
	{ x: dx * k, y: dy * k, z: dz * k }
}

# The inverse inertia in the world frame times v.
inv_world : Q, V, V -> V
inv_world = |q, inv_i, v| Kernels3.rot(q, mul(inv_i, Kernels3.unrot(q, v)))

# The inverse mass of a body at the point r (from its centre) along n.
weight : Kernels3.Shape, Q, V, V -> F32
weight = |s, q, r, n| {
	rn = cross(r, n)
	s.inv_mass + dot(rn, inv_world(q, s.inv_i, rn))
}

# ------------------------------------------------------------------ contact points

point : V, V -> { a : V, b : V }
point = |a, b| { a, b }

spheres : V, F32, V, F32, F32 -> Kernels3.Points
spheres = |pa, ra, pb, rb, gap| {
	d = sub(pb, pa)
	dist = dot(d, d).sqrt()
	depth = ra + rb - dist
	n = if (dist > 0.0) div(d, dist) else v3(1.0, 0.0, 0.0)
	if depth > -gap {
		{ n, pts: [point(add(pa, scale(n, ra)), sub(pb, scale(n, rb)))] }
	} else {
		{ n, pts: [] }
	}
}

# A sphere (centre c, radius r) and a box: n from the box to the sphere; a is the sphere point,
# b the box point.
sphere_box : V, F32, Kernels3.Body, V, F32 -> Kernels3.Points
sphere_box = |c, r, bb, h, gap| {
	l = Kernels3.unrot(bb.q, sub(c, bb.x))
	q = v3(clamp(l.x, -h.x, h.x), clamp(l.y, -h.y, h.y), clamp(l.z, -h.z, h.z))
	d = sub(l, q)
	d2 = dot(d, d)
	(nl, ql, depth) =
		if d2 > 0.0 {
			dist = d2.sqrt()
			(div(d, dist), q, r - dist)
		} else {
			px = h.x - l.x.abs()
			py = h.y - l.y.abs()
			pz = h.z - l.z.abs()
			if px <= py and px <= pz {
				(v3(sign1(l.x), 0.0, 0.0), { ..l, x: sign1(l.x) * h.x }, r + px)
			} else if py <= pz {
				(v3(0.0, sign1(l.y), 0.0), { ..l, y: sign1(l.y) * h.y }, r + py)
			} else {
				(v3(0.0, 0.0, sign1(l.z)), { ..l, z: sign1(l.z) * h.z }, r + pz)
			}
		}
	n = Kernels3.rot(bb.q, nl)
	if depth > -gap {
		{ n, pts: [point(sub(c, scale(n, r)), add(bb.x, Kernels3.rot(bb.q, ql)))] }
	} else {
		{ n, pts: [] }
	}
}

# The depth of a sphere and a box.
box_depth : V, F32, Kernels3.Body, V -> F32
box_depth = |c, r, bb, h| {
	l = Kernels3.unrot(bb.q, sub(c, bb.x))
	d = v3(l.x - clamp(l.x, -h.x, h.x), l.y - clamp(l.y, -h.y, h.y), l.z - clamp(l.z, -h.z, h.z))
	d2 = dot(d, d)
	if d2 > 0.0 {
		r - d2.sqrt()
	} else {
		r + (h.x - l.x.abs()).min(h.y - l.y.abs()).min(h.z - l.z.abs())
	}
}

# The reach of a box (axes a0, a1, a2, half sizes h) along the unit axis l.
reach : V, V, V, V, V -> F32
reach = |a0, a1, a2, h, l| h.x * dot(a0, l).abs() + h.y * dot(a1, l).abs() + h.z * dot(a2, l).abs()

# The axis k of the 15 of two boxes, before its length is made 1.
sat_axis : V, V, V, V, V, V, U32 -> V
sat_axis = |a0, a1, a2, b0, b1, b2, k|
	if k < 3 {
		axis(a0, a1, a2, k)
	} else if k < 6 {
		axis(b0, b1, b2, k - 3)
	} else {
		cross(axis(a0, a1, a2, (k - 6) // 3), axis(b0, b1, b2, (k - 6) % 3))
	}

# A cross axis shorter than this (near-parallel edges) is left out.
short : F32
short = 0.001

# The depth of two boxes: the least overlap on the 15 axes.
sat_depth : Kernels3.Body, V, Kernels3.Body, V -> F32
sat_depth = |ba, ha, bb, hb| {
	a0 = Kernels3.rot(ba.q, unit(0))
	a1 = Kernels3.rot(ba.q, unit(1))
	a2 = Kernels3.rot(ba.q, unit(2))
	b0 = Kernels3.rot(bb.q, unit(0))
	b1 = Kernels3.rot(bb.q, unit(1))
	b2 = Kernels3.rot(bb.q, unit(2))
	t = sub(bb.x, ba.x)
	var $best = far
	var $k = 0.U32
	while $k < 15 {
		raw = sat_axis(a0, a1, a2, b0, b1, b2, $k)
		len = dot(raw, raw).sqrt()
		if len > short {
			l = div(raw, len)
			o = reach(a0, a1, a2, ha, l) + reach(b0, b1, b2, hb, l) - dot(t, l).abs()
			$best = $best.min(o)
		}
		$k = $k + 1
	}
	$best
}

# One side of the clip of a polygon of (u, v, h) points: keep the part with sign * u (k 0) or
# sign * v (k 1) at most `half`.
clip : List(V), U32, F32, F32 -> List(V)
clip = |poly, k, sign, half| {
	n = poly.len()
	var $out = List.with_capacity(8)
	var $i = 0.U64
	while $i < n {
		c = poly.get($i) ?? zero
		x = poly.get(($i + 1) % n) ?? zero
		dc = sign * (if (k == 0) c.x else c.y) - half
		dx = sign * (if (k == 0) x.x else x.y) - half
		if dc <= 0.0 {
			$out = $out.append(c)
		}
		if (dc < 0.0 and dx > 0.0) or (dc > 0.0 and dx < 0.0) {
			t = dc / (dc - dx)
			$out = $out.append(add(c, scale(sub(x, c), t)))
		}
		$i = $i + 1
	}
	$out
}

# At most 4 of the points (u, v, h): the deepest (least h), the one furthest from it, then the
# two that span the largest area on each side of the line between them.
reduce : List(V) -> List(V)
reduce = |pts|
	if pts.len() <= 4 {
		pts
	} else {
		get = |i| pts.get(i) ?? zero
		n = pts.len()
		var $i1 = 0.U64
		var $k = 1.U64
		while $k < n {
			if get($k).z < get($i1).z {
				$i1 = $k
			}
			$k = $k + 1
		}
		p1 = get($i1)
		far2 = |q| (q.x - p1.x) * (q.x - p1.x) + (q.y - p1.y) * (q.y - p1.y)
		var $i2 = 0.U64
		$k = 1
		while $k < n {
			if far2(get($k)) > far2(get($i2)) {
				$i2 = $k
			}
			$k = $k + 1
		}
		p2 = get($i2)
		side = |q| (p2.x - p1.x) * (q.y - p1.y) - (p2.y - p1.y) * (q.x - p1.x)
		var $i3 = 0.U64
		var $i4 = 0.U64
		$k = 1
		while $k < n {
			if side(get($k)) > side(get($i3)) {
				$i3 = $k
			}
			if side(get($k)) < side(get($i4)) {
				$i4 = $k
			}
			$k = $k + 1
		}
		var $out = [p1]
		if $i2 != $i1 {
			$out = $out.append(p2)
		}
		if $i3 != $i1 and $i3 != $i2 {
			$out = $out.append(get($i3))
		}
		if $i4 != $i1 and $i4 != $i2 and $i4 != $i3 {
			$out = $out.append(get($i4))
		}
		$out
	}

# The edge of a box (centre p, axes, half sizes h) along its axis k that reaches furthest
# along dir.
support_edge : V, V, V, V, V, V, U32 -> (V, V)
support_edge = |p, a0, a1, a2, h, dir, k| {
	off = |i|
		if i == k {
			zero
		} else {
			ax = axis(a0, a1, a2, i)
			scale(ax, if (dot(ax, dir) < 0.0) -comp(h, i) else comp(h, i))
		}
	mid = add(p, add(off(0), add(off(1), off(2))))
	along = scale(axis(a0, a1, a2, k), comp(h, k))
	(sub(mid, along), add(mid, along))
}

# The closest points of the segments p0 p1 and q0 q1.
closest : V, V, V, V -> (V, V)
closest = |p0, p1, q0, q1| {
	d1 = sub(p1, p0)
	d2 = sub(q1, q0)
	r = sub(p0, q0)
	a = dot(d1, d1)
	e = dot(d2, d2)
	f = dot(d2, r)
	c = dot(d1, r)
	b = dot(d1, d2)
	den = a * e - b * b
	s0 = if (den > 0.0000001) clamp((b * f - c * e) / den, 0.0, 1.0) else 0.0
	t0 = if (e > 0.0) (b * s0 + f) / e else 0.0
	(s, t) =
		if t0 < 0.0 {
			(if (a > 0.0) clamp(-c / a, 0.0, 1.0) else 0.0, 0.0)
		} else if t0 > 1.0 {
			(if (a > 0.0) clamp((b - c) / a, 0.0, 1.0) else 0.0, 1.0)
		} else {
			(s0, t0)
		}
	(add(p0, scale(d1, s)), add(q0, scale(d2, t)))
}

# Two oriented boxes: the separating axis test of 15 axes (an edge axis must be clearly better
# than a face axis), then the incident face clipped to the reference face (at most 4 points),
# or one point between two edges.
boxes : Kernels3.Body, V, Kernels3.Body, V, F32 -> Kernels3.Points
boxes = |ba, ha, bb, hb, gap| {
	a0 = Kernels3.rot(ba.q, unit(0))
	a1 = Kernels3.rot(ba.q, unit(1))
	a2 = Kernels3.rot(ba.q, unit(2))
	b0 = Kernels3.rot(bb.q, unit(0))
	b1 = Kernels3.rot(bb.q, unit(1))
	b2 = Kernels3.rot(bb.q, unit(2))
	t = sub(bb.x, ba.x)
	var $best = far
	var $ax = unit(1)
	var $which = 0.U32
	var $apart = Bool.False
	var $k = 0.U32
	while $k < 15 and !$apart {
		raw = sat_axis(a0, a1, a2, b0, b1, b2, $k)
		len = dot(raw, raw).sqrt()
		if len > short {
			l = div(raw, len)
			o = reach(a0, a1, a2, ha, l) + reach(b0, b1, b2, hb, l) - dot(t, l).abs()
			if o < -gap {
				$apart = Bool.True
			} else {
				better = if ($k < 6) o < $best else o + 0.05 * o.abs() + 0.001 < $best
				if better {
					$best = o
					$ax = l
					$which = $k
				}
			}
		}
		$k = $k + 1
	}
	n = if (dot($ax, t) < 0.0) neg($ax) else $ax
	if $apart {
		{ n, pts: [] }
	} else if $which < 6 {
		# The reference box faces the other along w.
		ref_a = $which < 3
		w = if (ref_a) n else neg(n)
		(rp, r0, r1, r2, rh) = if (ref_a) (ba.x, a0, a1, a2, ha) else (bb.x, b0, b1, b2, hb)
		(ip, i0, i1, i2, ih) = if (ref_a) (bb.x, b0, b1, b2, hb) else (ba.x, a0, a1, a2, ha)
		rk = $which % 3
		# The incident face: the axis of the other box most parallel to w, on the side against w.
		e0 = dot(i0, w).abs()
		e1 = dot(i1, w).abs()
		e2 = dot(i2, w).abs()
		m = if (e0 >= e1 and e0 >= e2) 0 else if (e1 >= e2) 1 else 2
		axm = axis(i0, i1, i2, m)
		fnorm = if (dot(axm, w) > 0.0) neg(axm) else axm
		ic = add(ip, scale(fnorm, comp(ih, m)))
		iu = axis(i0, i1, i2, (m + 1) % 3)
		iv = axis(i0, i1, i2, (m + 2) % 3)
		ihu = comp(ih, (m + 1) % 3)
		ihv = comp(ih, (m + 2) % 3)
		rc = add(rp, scale(w, comp(rh, rk)))
		ru = axis(r0, r1, r2, (rk + 1) % 3)
		rv = axis(r0, r1, r2, (rk + 2) % 3)
		rhu = comp(rh, (rk + 1) % 3)
		rhv = comp(rh, (rk + 2) % 3)
		corner = |su, sv| {
			d = sub(add(ic, add(scale(iu, su), scale(iv, sv))), rc)
			v3(dot(d, ru), dot(d, rv), dot(d, w))
		}
		quad = [corner(ihu, ihv), corner(-ihu, ihv), corner(-ihu, -ihv), corner(ihu, -ihv)]
		clipped = clip(clip(clip(clip(quad, 0, 1.0, rhu), 0, -1.0, rhu), 1, 1.0, rhv), 1, -1.0, rhv)
		kept = reduce(clipped.keep_if(|c| c.z <= gap))
		pts = kept.map(
			|c| {
				on_ref = add(rc, add(scale(ru, c.x), scale(rv, c.y)))
				on_inc = add(on_ref, scale(w, c.z))
				if (ref_a) point(on_ref, on_inc) else point(on_inc, on_ref)
			},
		)
		{ n, pts }
	} else {
		i = ($which - 6) // 3
		j = ($which - 6) % 3
		(ea0, ea1) = support_edge(ba.x, a0, a1, a2, ha, n, i)
		(eb0, eb1) = support_edge(bb.x, b0, b1, b2, hb, neg(n), j)
		(ca, cb) = closest(ea0, ea1, eb0, eb1)
		{ n, pts: [point(ca, cb)] }
	}
}

# ------------------------------------------------------------------ records

put_words : List(U8), U64, List(U32) -> List(U8)
put_words = |bytes, at, ws| {
	var $out = bytes
	var $k = 0.U64
	for w in ws {
		$out = Words.set($out, at + 4 * $k, w)
		$k = $k + 1
	}
	$out
}

put_body : List(U8), U64, Kernels3.Body -> List(U8)
put_body = |bytes, i, b| put_words(bytes, 76 * i, Kernels3.body_list(b))

# The slots to visit around body i: the 3 by 3 by 3 cells, then the large bodies; every slot
# when i is large. The same order as the kernels.
fold_near : { p : Kernels3.Params, starts : List(U8), sorted : List(U8), large : List(U8) }, Kernels3.Body, Kernels3.Shape, a, (a, U32 -> a) -> a
fold_near = |g, b, s, init, f| {
	p = g.p
	var $acc = init
	if s.flags.bitwise_and(2) != 0 {
		var $j = 0.U32
		while $j < p.n {
			$acc = f($acc, $j)
			$j = $j + 1
		}
	} else {
		cx = Kernels3.cell_of(b.x.x, p.ox, p.cell)
		cy = Kernels3.cell_of(b.x.y, p.oy, p.cell)
		cz = Kernels3.cell_of(b.x.z, p.oz, p.cell)
		var $dz = -1.I32
		while $dz <= 1 {
			var $dy = -1.I32
			while $dy <= 1 {
				var $dx = -1.I32
				while $dx <= 1 {
					c = Kernels3.key_of(cx + $dx, cy + $dy, cz + $dz, p.gw, p.gh, p.gd).to_u64()
					var $k = Words.get(g.starts, 4 * c)
					end = Words.get(g.starts, 4 * c + 4)
					while $k < end {
						$acc = f($acc, Words.get(g.sorted, 4 * $k.to_u64()))
						$k = $k + 1
					}
					$dx = $dx + 1
				}
				$dy = $dy + 1
			}
			$dz = $dz + 1
		}
		var $l = 0.U32
		while $l < p.large {
			$acc = f($acc, Words.get(g.large, 4 * $l.to_u64()))
			$l = $l + 1
		}
	}
	$acc
}

# ------------------------------------------------------------------ twins

drive_twin : Rg.Twin
drive_twin = |_, w| {
	pw = win(w, 0)
	cur = win(w, 1)
	shapes = win(w, 3)
	p = Kernels3.params_of(pw)
	dt = p.dt
	var $next = win(w, 2)
	var $drive = win(w, 4)
	var $i = 0.U64
	while $i < p.n.to_u64() {
		b = Kernels3.body_at(cur, $i)
		s = Kernels3.shape_at(shapes, $i)
		dg = |k| Words.get_f32($drive, 72 * $i + 4 * k)
		dflags = Words.get($drive, 72 * $i)
		place = dflags.bitwise_and(8) != 0
		aim = dflags.bitwise_and(4) != 0
		px = v3(dg(11), dg(12), dg(13))
		pq = { x: dg(14), y: dg(15), z: dg(16), w: dg(17) }
		moved =
			if s.kind == 1 {
				(x, q) = if (place) (px, pq) else (b.x, b.q)
				{ x, q, v: zero, w: zero, d: zero, t: zero }
			} else if s.kind == 2 {
				# A drive lasts one step: with no Place the body stays. Aim is for dynamic bodies.
				# The body starts the step at its pose and moves to the place in the substeps.
				if place {
					v = div(sub(px, b.x), dt)
					{ x: b.x, q: b.q, v, w: spin(pq, b.q, dt), d: zero, t: zero }
				} else {
					{ x: b.x, q: b.q, v: zero, w: zero, d: zero, t: zero }
				}
			} else if s.kind == 3 {
				(x, q, v0, w0) = if (place) (px, pq, zero, zero) else (b.x, b.q, b.v, b.w)
				m = s.inv_mass
				# The velocity at the end of the step with gravity; the substeps add gravity.
				v1 = v3(
					v0.x + (p.gx + dg(1) * m) * dt + dg(4) * m,
					v0.y + (p.gy + dg(2) * m) * dt + dg(5) * m,
					v0.z + (p.gz + dg(3) * m) * dt + dg(6) * m,
				)
				v2 =
					if aim {
						dv = v3(dg(7) - v1.x, dg(8) - v1.y, dg(9) - v1.z)
						amax = dg(10)
						lim = amax * m * dt
						len = dot(dv, dv).sqrt()
						e = if (amax > 0.0 and len > lim) scale(dv, lim / len) else dv
						add(v1, e)
					} else {
						v1
					}
				v = v3(v2.x - p.gx * dt, v2.y - p.gy * dt, v2.z - p.gz * dt)
				{ x, q, v, w: w0, d: zero, t: zero }
			} else {
				{ ..b, d: zero, t: zero }
			}
		$next = put_body($next, $i, moved)
		# A kinematic body keeps its pose at the end of the step for `finish`.
		kept =
			if s.kind == 2 {
				(tx, tq) = if (place) (px, pq) else (b.x, b.q)
				List.repeat(0, 11).concat([tx.x, tx.y, tx.z, tq.x, tq.y, tq.z, tq.w].map(|x| x.to_bits()))
			} else {
				List.repeat(0, 18)
			}
		$drive = put_words($drive, 72 * $i, kept)
		$i = $i + 1
	}
	[pw, cur, $next, shapes, $drive]
}

keys_twin : Rg.Twin
keys_twin = |_, w| {
	pw = win(w, 0)
	cur = win(w, 1)
	shapes = win(w, 2)
	p = Kernels3.params_of(pw)
	var $keys = win(w, 3)
	var $i = 0.U64
	while $i < p.n.to_u64() {
		s = Kernels3.shape_at(shapes, $i)
		key =
			if s.kind == 0 or s.flags.bitwise_and(2) != 0 {
				none
			} else {
				b = Kernels3.body_at(cur, $i)
				Kernels3.key_of(Kernels3.cell_of(b.x.x, p.ox, p.cell), Kernels3.cell_of(b.x.y, p.oy, p.cell), Kernels3.cell_of(b.x.z, p.oz, p.cell), p.gw, p.gh, p.gd)
			}
		$keys = Words.set($keys, 4 * $i, key)
		$i = $i + 1
	}
	[pw, cur, shapes, $keys]
}

speed : Kernels3.Body -> F32
speed = |b| dot(b.v, b.v).sqrt()

manifold_twin : Rg.Twin
manifold_twin = |_, w| {
	pw = win(w, 0)
	cur = win(w, 1)
	shapes = win(w, 2)
	p = Kernels3.params_of(pw)
	g = { p, starts: win(w, 3), sorted: win(w, 4), large: win(w, 5) }
	cap = Kernels3.manifold_points
	stride = 4 * Kernels3.entry_words.to_u64()
	var $out = win(w, 6)
	var $i = 0.U64
	while $i < p.n.to_u64() {
		s = Kernels3.shape_at(shapes, $i)
		base = stride * cap.to_u64() * $i
		i = $i.to_u32_wrap()
		b = Kernels3.body_at(cur, $i)
		(count, out1) =
			if s.kind != 3 {
				(0, $out)
			} else {
				fold_near(
					g,
					b,
					s,
					(0.U32, $out),
					|(n, out), j| {
						sj = Kernels3.shape_at(shapes, j.to_u64())
						if j == i or n >= cap or sj.kind == 0 or !collides(s, sj) {
							(n, out)
						} else {
							bj = Kernels3.body_at(cur, j.to_u64())
							lower = i < j
							(ba, sa, bb, sb) = if (lower) (b, s, bj, sj) else (bj, sj, b, s)
							gap = p.skin + (speed(ba) + speed(bb)) * p.dt
							got = Kernels3.points_of(ba, sa, bb, sb, gap)
							nn = if (lower) got.n else neg(got.n)
							var $n = n
							var $o = out
							for pt in got.pts {
								if $n < cap {
									(mine, theirs) = if (lower) (pt.a, pt.b) else (pt.b, pt.a)
									ra = Kernels3.unrot(b.q, sub(mine, b.x))
									rb = Kernels3.unrot(bj.q, sub(theirs, bj.x))
									ws = [j + 1].concat([ra.x, ra.y, ra.z, rb.x, rb.y, rb.z, nn.x, nn.y, nn.z].map(|x| x.to_bits()))
									$o = put_words($o, base + stride * $n.to_u64(), ws)
									$n = $n + 1
								}
							}
							($n, $o)
						}
					},
				)
			}
		$out = if (count < cap) Words.set(out1, base + stride * count.to_u64(), 0) else out1
		$i = $i + 1
	}
	[pw, cur, shapes, g.starts, g.sorted, g.large, $out]
}

# The start of a substep: the move of the last one is added to the position, gravity acts,
# the body moves and turns. The move and the turn of the substep are kept apart from the pose,
# so the velocities at its end do not lose bits to a large position or to the quaternion (F32).
predict : Kernels3.Params, Kernels3.Shape, Kernels3.Body -> Kernels3.Body
predict = |p, s, b|
	if s.kind == 3 {
		h = p.h
		k = p.lin_keep
		v = v3(b.v.x * k + p.gx * h, b.v.y * k + p.gy * h, b.v.z * k + p.gz * h)
		om = scale(b.w, p.ang_keep)
		t = scale(om, h)
		{ x: add(b.x, b.d), q: turn(b.q, t), v, w: om, d: scale(v, h), t }
	} else if s.kind == 2 {
		# A kinematic body moves and turns at its velocities: in the substeps it goes from its
		# pose at the start of the step to its place.
		t = scale(b.w, p.h)
		{ ..b, x: add(b.x, b.d), q: turn(b.q, t), d: scale(b.v, p.h), t }
	} else {
		{ ..b, x: add(b.x, b.d), d: zero, t: zero }
	}

# The end of a substep: the velocities of a dynamic body from its move.
settle : Kernels3.Params, Kernels3.Shape, Kernels3.Body -> Kernels3.Body
settle = |p, s, b|
	if s.kind == 3 {
		{ ..b, v: div(b.d, p.h), w: div(b.t, p.h) }
	} else {
		b
	}

map_bodies : List(List(U8)), (Kernels3.Params, Kernels3.Shape, Kernels3.Body -> Kernels3.Body) -> List(List(U8))
map_bodies = |w, f| {
	pw = win(w, 0)
	cur = win(w, 1)
	shapes = win(w, 3)
	p = Kernels3.params_of(pw)
	var $next = win(w, 2)
	var $i = 0.U64
	while $i < p.n.to_u64() {
		$next = put_body($next, $i, f(p, Kernels3.shape_at(shapes, $i), Kernels3.body_at(cur, $i)))
		$i = $i + 1
	}
	[pw, cur, $next, shapes]
}

predict_twin : Rg.Twin
predict_twin = |_, w| map_bodies(w, predict)

advance_twin : Rg.Twin
advance_twin = |_, w| map_bodies(w, |p, s, b| predict(p, s, settle(p, s, b)))

# The number of contact points in the manifold of slot i.
points_in : List(U8), U64 -> F32
points_in = |man, i| {
	stride = 4 * Kernels3.entry_words.to_u64()
	base = stride * Kernels3.manifold_points.to_u64() * i
	var $n = 0.U64
	while $n < Kernels3.manifold_points.to_u64() and Words.get(man, base + stride * $n) != 0 {
		$n = $n + 1
	}
	$n.to_f32()
}

# The sweeps of the projected Gauss-Seidel solve of one partner.
sweeps : U64
sweeps = 8

# One row of the solve of a partner: the direction of the push on body a (none for the twist),
# its turning part on a, and on the partner (the same sign convention for every row).
Row : { u : V, aa : V, ab : V }

# The matrix of the rows of one partner: the inverse masses of both bodies along the rows, each
# times the number of partners of its body (mass splitting).
rows_matrix : Kernels3.Shape, Kernels3.Body, F32, Kernels3.Shape, Kernels3.Body, F32, List(Row) -> List(F32)
rows_matrix = |s, b, na, sj, bj, nb, rows| {
	m = rows.len()
	turns_a = rows.map(|r| inv_world(b.q, s.inv_i, r.aa))
	turns_b = rows.map(|r| inv_world(bj.q, sj.inv_i, r.ab))
	row = |e| rows.get(e) ?? { u: zero, aa: zero, ab: zero }
	var $kk = List.with_capacity(m * m)
	var $p = 0.U64
	while $p < m {
		rp = row($p)
		var $q = 0.U64
		while $q < m {
			uu = dot(rp.u, row($q).u)
			ta = s.inv_mass * uu + dot(rp.aa, turns_a.get($q) ?? zero)
			tb = sj.inv_mass * uu + dot(rp.ab, turns_b.get($q) ?? zero)
			$kk = $kk.append(na * ta + nb * tb)
			$q = $q + 1
		}
		$p = $p + 1
	}
	$kk
}

# Projected Gauss-Seidel on the rows of one partner: k normal rows (one for each point), two
# friction rows at the middle of the points and one twist row about the normal. A normal
# multiplier is at least 0. The two friction ones are solved together (2 by 2) and held to a
# disc of radius `mu` times the sum of the normal ones; the twist one to that times `span` (the
# mean distance of the points from their middle).
pgs : List(F32), List(F32), U64, F32, F32 -> List(F32)
pgs = |kk, c, k, mu, span| {
	m = k + 3
	at = |row, col| kk.get(row * m + col) ?? 0.0
	residual = |l, row| {
		var $r = c.get(row) ?? 0.0
		var $q = 0.U64
		while $q < m {
			$r = $r - at(row, $q) * (l.get($q) ?? 0.0)
			$q = $q + 1
		}
		$r
	}
	var $l = List.repeat(0.0, m)
	var $it = 0.U64
	while $it < sweeps {
		var $sum = 0.0
		var $p = 0.U64
		while $p < k {
			kpp = at($p, $p)
			if kpp > 0.0 {
				$l = poke($l, $p, (($l.get($p) ?? 0.0) + residual($l, $p) / kpp).max(0.0))
			}
			$sum = $sum + ($l.get($p) ?? 0.0)
			$p = $p + 1
		}
		lim = mu * $sum
		r1 = residual($l, k)
		r2 = residual($l, k + 1)
		k11 = at(k, k)
		k12 = at(k, k + 1)
		k21 = at(k + 1, k)
		k22 = at(k + 1, k + 1)
		det = k11 * k22 - k12 * k21
		if det > 0.0 {
			l1 = ($l.get(k) ?? 0.0) + (k22 * r1 - k12 * r2) / det
			l2 = ($l.get(k + 1) ?? 0.0) + (k11 * r2 - k21 * r1) / det
			len = (l1 * l1 + l2 * l2).sqrt()
			f = if (len > lim) lim / len else 1.0
			$l = poke(poke($l, k, l1 * f), k + 1, l2 * f)
		}
		ktt = at(k + 2, k + 2)
		if ktt > 0.0 {
			tw = lim * span
			$l = poke($l, k + 2, (($l.get(k + 2) ?? 0.0) + residual($l, k + 2) / ktt).max(-tw).min(tw))
		}
		$it = $it + 1
	}
	$l
}

poke : List(a), U64, a -> List(a)
poke = |list, i, v|
	if i < list.len() {
		list.set(i, v) ?? []
	} else {
		list
	}

# One contact point of the solve: the arms on the two bodies, the moves of the two points in
# the substep, and the depth to remove.
Spot : { ra : V, rb : V, ma : V, mb : V, c : F32 }

# Two tangent directions of a unit normal (t1, t2, n is a right-handed frame); for -n they are
# -t1 and t2, so both bodies of a pair solve the same friction.
tangents : V -> (V, V)
tangents = |n| {
	raw = if (n.x.abs() >= 0.57735) v3(n.y, -n.x, 0.0) else v3(0.0, n.z, -n.y)
	t1 = div(raw, dot(raw, raw).sqrt())
	(t1, cross(n, t1))
}

# The push on body a by one partner (normal n from a to the partner), as a sum of impulses and
# a sum of angular impulses: one projected Gauss-Seidel solve of the depths of its points and
# of the friction at their middle (the tangent move of the middle, and the twist about n).
pushes : Kernels3.Params, Kernels3.Shape, Kernels3.Body, F32, Kernels3.Shape, Kernels3.Body, F32, V, List(Spot) -> (V, V)
pushes = |p, s, b, na, sj, bj, nb, n, spots| {
	k = spots.len()
	kf = k.to_f32()
	ca = div(spots.fold(zero, |acc, x| add(acc, x.ra)), kf)
	cb = div(spots.fold(zero, |acc, x| add(acc, x.rb)), kf)
	span = spots.fold(0.0, |acc, x| acc + dot(sub(x.ra, ca), sub(x.ra, ca)).sqrt()) / kf
	(t1, t2) = tangents(n)
	slip = sub(add(b.d, cross(b.t, ca)), add(bj.d, cross(bj.t, cb)))
	normal_rows = spots.map(|x| { u: n, aa: cross(x.ra, n), ab: cross(x.rb, n) })
	rows = normal_rows.concat([{ u: t1, aa: cross(ca, t1), ab: cross(cb, t1) }, { u: t2, aa: cross(ca, t2), ab: cross(cb, t2) }, { u: zero, aa: n, ab: n }])
	aims = spots.map(|x| x.c).concat([dot(slip, t1), dot(slip, t2), dot(sub(b.t, bj.t), n)])
	l = pgs(rows_matrix(s, b, na, sj, bj, nb, rows), aims, k, p.friction, span)
	var $lin = zero
	var $ang = zero
	var $e = 0.U64
	while $e < k + 3 {
		r = rows.get($e) ?? { u: zero, aa: zero, ab: zero }
		le = l.get($e) ?? 0.0
		$lin = sub($lin, scale(r.u, le))
		$ang = sub($ang, scale(r.aa, le))
		$e = $e + 1
	}
	($lin, $ang)
}

# The arm of a contact point from the centre of a body (out: the normal from the body to the
# other). The point of a sphere is always on the normal, so it does not turn away as the
# sphere rolls; that of a box turns with the box.
arm : Kernels3.Shape, Q, V, V -> V
arm = |s, q, local, out| if (s.form == 1) scale(out, s.h.x) else Kernels3.rot(q, local)

# One Jacobi turn for a dynamic body (see the text of `Kernels3`): the points of each partner
# are solved together; the mass of a body is split over its partners.
solve_body : Kernels3.Params, List(U8), List(U8), List(U8), U64, Kernels3.Shape, Kernels3.Body -> Kernels3.Body
solve_body = |p, cur, shapes, man, i, s, b| {
	stride = 4 * Kernels3.entry_words.to_u64()
	base = stride * Kernels3.manifold_points.to_u64() * i
	na = pairs_in(man, i)
	partner_at = |e| if (e < Kernels3.manifold_points.to_u64()) Words.get(man, base + stride * e) else 0
	var $dx = zero
	var $dth = zero
	var $e = 0.U64
	while partner_at($e) != 0 {
		partner = partner_at($e)
		j = (partner - 1).to_u64()
		sj = Kernels3.shape_at(shapes, j)
		bj = Kernels3.body_at(cur, j)
		nb = if (sj.kind == 3) pairs_in(man, j) else 1.0
		var $spots = List.with_capacity(4)
		var $n = zero
		while partner_at($e) == partner {
			at = base + stride * $e
			f = |k| Words.get_f32(man, at + 4 * k)
			if $spots.len() < 4 {
				la = v3(f(1), f(2), f(3))
				lb = v3(f(4), f(5), f(6))
				n = v3(f(7), f(8), f(9))
				ra = arm(s, b.q, la, n)
				rb = arm(sj, bj.q, lb, neg(n))
				# The move of each point in this substep (the turn to first order).
				ma = add(b.d, cross(b.t, ra))
				mb = add(bj.d, cross(bj.t, rb))
				pa = add(add(b.x, b.d), ra)
				pb = add(add(bj.x, bj.d), rb)
				d = dot(sub(pa, pb), n)
				# Depth from before this substep goes out at most at `push`.
				d0 = dot(sub(sub(pa, ma), sub(pb, mb)), n).max(0.0)
				$spots = $spots.append({ ra, rb, ma, mb, c: d - d0 + d0.min(p.push * p.h) })
				$n = n
			}
			$e = $e + 1
		}
		if sj.kind != 0 and $spots.any(|x| x.c > 0.0) {
			(lin, ang) = pushes(p, s, b, na, sj, bj, nb, $n, $spots)
			$dx = add($dx, scale(lin, s.inv_mass))
			$dth = add($dth, inv_world(b.q, s.inv_i, ang))
		}
	}
	th = scale($dth, p.relax)
	{ ..b, d: add(b.d, scale($dx, p.relax)), q: turn(b.q, th), t: add(b.t, th) }
}

solve_twin : Rg.Twin
solve_twin = |_, w| {
	pw = win(w, 0)
	cur = win(w, 1)
	shapes = win(w, 3)
	man = win(w, 4)
	p = Kernels3.params_of(pw)
	var $next = win(w, 2)
	var $i = 0.U64
	while $i < p.n.to_u64() {
		b = Kernels3.body_at(cur, $i)
		s = Kernels3.shape_at(shapes, $i)
		moved = if (s.kind == 3) solve_body(p, cur, shapes, man, $i, s, b) else b
		$next = put_body($next, $i, moved)
		$i = $i + 1
	}
	[pw, cur, $next, shapes, man]
}

# The number of partners in the manifold of slot i.
pairs_in : List(U8), U64 -> F32
pairs_in = |man, i| {
	stride = 4 * Kernels3.entry_words.to_u64()
	base = stride * Kernels3.manifold_points.to_u64() * i
	var $n = 0.U64
	var $last = 0.U32
	var $e = 0.U64
	var $more = Bool.True
	while $more and $e < Kernels3.manifold_points.to_u64() {
		partner = Words.get(man, base + stride * $e)
		if partner == 0 {
			$more = Bool.False
		} else {
			if partner != $last {
				$n = $n + 1
			}
			$last = partner
			$e = $e + 1
		}
	}
	$n.to_f32()
}

# With restitution: the velocities of the substep of a dynamic body, then one Jacobi turn on
# them (see the text of `bounce` in `phys3.wgsl`).
bounce_body : Kernels3.Params, List(U8), List(U8), List(U8), U64, Kernels3.Shape, Kernels3.Body -> Kernels3.Body
bounce_body = |p, cur, shapes, man, i, s, b| {
	stride = 4 * Kernels3.entry_words.to_u64()
	base = stride * Kernels3.manifold_points.to_u64() * i
	h = p.h
	g = v3(p.gx, p.gy, p.gz)
	slow = 2.0 * dot(g, g).sqrt() * h
	na = pairs_in(man, i)
	v = div(b.d, h)
	om = div(b.t, h)
	partner_at = |e| if (e < Kernels3.manifold_points.to_u64()) Words.get(man, base + stride * e) else 0
	var $dv = zero
	var $dw = zero
	var $e = 0.U64
	while partner_at($e) != 0 {
		partner = partner_at($e)
		j = (partner - 1).to_u64()
		sj = Kernels3.shape_at(shapes, j)
		bj = Kernels3.body_at(cur, j)
		var $hits = 0.U32
		var $suma = zero
		var $sumb = zero
		var $n = zero
		while partner_at($e) == partner {
			at = base + stride * $e
			f = |k| Words.get_f32(man, at + 4 * k)
			la = v3(f(1), f(2), f(3))
			lb = v3(f(4), f(5), f(6))
			$n = v3(f(7), f(8), f(9))
			ra = arm(s, b.q, la, $n)
			rb = arm(sj, bj.q, lb, neg($n))
			ma = add(b.d, cross(b.t, ra))
			mb = add(bj.d, cross(bj.t, rb))
			pa0 = sub(add(add(b.x, b.d), ra), ma)
			pb0 = sub(add(add(bj.x, bj.d), rb), mb)
			before = dot(sub(add(b.v, cross(b.w, ra)), add(bj.v, cross(bj.w, rb))), $n)
			if before > slow and dot(sub(pa0, pb0), $n) + before * h > 0.0 {
				$hits = $hits + 1
				$suma = add($suma, ra)
				$sumb = add($sumb, rb)
			}
			$e = $e + 1
		}
		if sj.kind != 0 and $hits != 0 {
			n = $n
			moving = sj.kind == 3
			nb = if (moving) pairs_in(man, j) else 1.0
			vj = if (moving) div(bj.d, h) else bj.v
			wj = if (moving) div(bj.t, h) else bj.w
			ra = div($suma, $hits.to_f32())
			rb = div($sumb, $hits.to_f32())
			before = dot(sub(add(b.v, cross(b.w, ra)), add(bj.v, cross(bj.w, rb))), n)
			now = dot(sub(add(v, cross(om, ra)), add(vj, cross(wj, rb))), n)
			change = -p.restitution * before - now
			wsum = na * weight(s, b.q, ra, n) + nb * weight(sj, bj.q, rb, n)
			if change < 0.0 and wsum > 0.0 {
				imp = scale(n, change / wsum)
				$dv = add($dv, scale(imp, s.inv_mass))
				$dw = add($dw, inv_world(b.q, s.inv_i, cross(ra, imp)))
			}
		}
	}
	{ ..b, x: add(b.x, b.d), d: zero, t: zero, v: add(v, scale($dv, p.relax)), w: add(om, scale($dw, p.relax)) }
}

bounce_twin : Rg.Twin
bounce_twin = |_, w| {
	pw = win(w, 0)
	cur = win(w, 1)
	shapes = win(w, 3)
	man = win(w, 4)
	p = Kernels3.params_of(pw)
	var $next = win(w, 2)
	var $i = 0.U64
	while $i < p.n.to_u64() {
		b = Kernels3.body_at(cur, $i)
		s = Kernels3.shape_at(shapes, $i)
		moved = if (s.kind == 3) bounce_body(p, cur, shapes, man, $i, s, b) else b
		$next = put_body($next, $i, moved)
		$i = $i + 1
	}
	[pw, cur, $next, shapes, man]
}

finish_twin : Rg.Twin
finish_twin = |_, w| {
	pw = win(w, 0)
	cur = win(w, 1)
	shapes = win(w, 3)
	drive = win(w, 4)
	p = Kernels3.params_of(pw)
	pose_words = p.pose_words.to_u64()
	var $next = win(w, 2)
	var $poses = win(w, 5)
	var $i = 0.U64
	while $i < p.n.to_u64() {
		b0 = Kernels3.body_at(cur, $i)
		s = Kernels3.shape_at(shapes, $i)
		# With restitution, `bounce` has given the velocities of the last substep.
		b1 = if (p.restitution > 0.0) b0 else settle(p, s, b0)
		b =
			if s.kind == 2 {
				# A kinematic body ends the step at its place, with no error of the sum of the moves.
				dg = |k| Words.get_f32(drive, 72 * $i + 4 * k)
				{ ..b1, x: v3(dg(11), dg(12), dg(13)), q: { x: dg(14), y: dg(15), z: dg(16), w: dg(17) }, d: zero, t: zero }
			} else {
				{ ..b1, x: add(b1.x, b1.d), d: zero, t: zero }
			}
		$next = put_body($next, $i, b)
		ws =
			[$i.to_u32_wrap()]
				.concat([b.x.x, b.x.y, b.x.z, b.q.x, b.q.y, b.q.z, b.q.w].map(|x| x.to_bits()))
				.concat(if (pose_words == 14) [b.v.x, b.v.y, b.v.z, b.w.x, b.w.y, b.w.z].map(|x| x.to_bits()) else [])
		$poses = put_words($poses, 4 * pose_words * $i, ws)
		$i = $i + 1
	}
	[pw, cur, $next, shapes, drive, $poses]
}

contacts_twin : Rg.Twin
contacts_twin = |_, w| {
	pw = win(w, 0)
	cur = win(w, 1)
	shapes = win(w, 2)
	p = Kernels3.params_of(pw)
	g = { p, starts: win(w, 3), sorted: win(w, 4), large: win(w, 5) }
	var $contact = win(w, 6)
	var $events = win(w, 7)
	var $i = 0.U64
	while $i < p.n.to_u64() {
		i = $i.to_u32_wrap()
		s = Kernels3.shape_at(shapes, $i)
		e = 24 * $i
		if s.kind == 0 {
			$events = put_words($events, e, [0, 0, 0, 0, 0, 0])
			$contact = put_words($contact, 8 * $i, [0, 0])
		} else {
			b = Kernels3.body_at(cur, $i)
			touches = |j, sj| Kernels3.depth_of(b, s, Kernels3.body_at(cur, j.to_u64()), sj) > -p.skin
			held = Words.get($contact, 8 * $i)
			(kind, other, other_gen) =
				if held != 0 {
					q = held - 1
					gen = Words.get($contact, 8 * $i + 4)
					sp = Kernels3.shape_at(shapes, q.to_u64())
					if sp.kind != 0 and sp.gen == gen and touches(q, sp) {
						(0, 0, 0)
					} else {
						$contact = put_words($contact, 8 * $i, [0, 0])
						(2, q, gen)
					}
				} else {
					best = fold_near(
						g,
						b,
						s,
						none,
						|lo, j| {
							if j <= i or j >= lo {
								lo
							} else {
								sj = Kernels3.shape_at(shapes, j.to_u64())
								if sj.kind == 0 or !collides(s, sj) or s.flags.bitwise_or(sj.flags).bitwise_and(1) == 0 {
									lo
								} else if touches(j, sj) {
									j
								} else {
									lo
								}
							}
						},
					)
					if best != none {
						gen = Kernels3.shape_at(shapes, best.to_u64()).gen
						$contact = put_words($contact, 8 * $i, [best + 1, gen])
						(1, best, gen)
					} else {
						(0, 0, 0)
					}
				}
			$events = put_words($events, e, [kind, i, s.gen, other, other_gen, 0])
		}
		$i = $i + 1
	}
	[pw, cur, shapes, g.starts, g.sorted, g.large, $contact, $events]
}

flags_twin : Rg.Twin
flags_twin = |_, w| {
	pw = win(w, 0)
	shapes = win(w, 1)
	p = Kernels3.params_of(pw)
	var $flags = win(w, 2)
	var $i = 0.U64
	while $i < p.n.to_u64() {
		s = Kernels3.shape_at(shapes, $i)
		keep = s.kind != 0 and (p.pose_mode == 0 or s.flags.bitwise_and(1) != 0)
		$flags = Words.set($flags, 4 * $i, if (keep) 1 else 0)
		$i = $i + 1
	}
	[pw, shapes, $flags]
}

Hit : { t : F32, at : V, n : V }

miss : Hit
miss = { t: far, at: zero, n: zero }

ray_sphere : V, V, V, F32 -> { n : V, t : F32 }
ray_sphere = |o, d, c, r| {
	m = sub(o, c)
	b = dot(m, d)
	cc = dot(m, m) - r * r
	disc = b * b - cc
	if cc <= 0.0 or b > 0.0 or disc < 0.0 {
		{ n: zero, t: far }
	} else {
		t = -b - disc.sqrt()
		nv = add(m, scale(d, t))
		len = dot(nv, nv).sqrt()
		if (len > 0.0) { n: div(nv, len), t } else { n: zero, t }
	}
}

# One slab of a ray in the frame of a box: entry and exit, or Outside.
slab : F32, F32, F32 -> [Outside, Span(F32, F32)]
slab = |o, d, h|
	if d == 0.0 {
		if (o.abs() > h) Outside else Span(-far, far)
	} else {
		a = (-h - o) / d
		b = (h - o) / d
		Span(a.min(b), a.max(b))
	}

ray_box : V, V, Kernels3.Body, V -> { n : V, t : F32 }
ray_box = |o, d, bb, h| {
	lo = Kernels3.unrot(bb.q, sub(o, bb.x))
	ld = Kernels3.unrot(bb.q, d)
	no = { n: zero, t: far }
	match (slab(lo.x, ld.x, h.x), slab(lo.y, ld.y, h.y), slab(lo.z, ld.z, h.z)) {
		(Span(x0, x1), Span(y0, y1), Span(z0, z1)) => {
			enter = x0.max(y0).max(z0)
			exit = x1.min(y1).min(z1)
			if enter > exit or enter < 0.0 {
				no
			} else {
				nl =
					if enter == x0 {
						v3(if (ld.x > 0.0) -1.0 else 1.0, 0.0, 0.0)
					} else if enter == y0 {
						v3(0.0, if (ld.y > 0.0) -1.0 else 1.0, 0.0)
					} else {
						v3(0.0, 0.0, if (ld.z > 0.0) -1.0 else 1.0)
					}
				{ n: Kernels3.rot(bb.q, nl), t: enter }
			}
		}
		_ => no
	}
}

# The hit of one ask on body j, or a miss (t far).
hit_of : { what : U32, w : F32, from : V, d : V }, Kernels3.Body, Kernels3.Shape -> Hit
hit_of = |q, bj, sj|
	if q.what == 1 {
		h = if (sj.form == 1) ray_sphere(q.from, q.d, bj.x, sj.h.x) else ray_box(q.from, q.d, bj, sj.h)
		if (h.t <= q.w) { t: h.t, at: add(q.from, scale(q.d, h.t)), n: h.n } else miss
	} else {
		boxed = sj.form == 2
		r = sub(q.from, bj.x)
		(l, radius, qc) =
			if boxed {
				l0 = Kernels3.unrot(bj.q, r)
				(l0, 0.0, v3(clamp(l0.x, -sj.h.x, sj.h.x), clamp(l0.y, -sj.h.y, sj.h.y), clamp(l0.z, -sj.h.z, sj.h.z)))
			} else {
				(r, sj.h.x, zero)
			}
		a = sub(l, qc)
		dist = dot(a, a).sqrt()
		gap = dist - radius
		if gap <= q.w {
			ln = if (dist > 0.0) div(a, dist) else zero
			sp = if (gap > 0.0) add(qc, scale(ln, radius)) else l
			t = gap.max(0.0)
			if boxed {
				{ t, at: add(bj.x, Kernels3.rot(bj.q, sp)), n: Kernels3.rot(bj.q, ln) }
			} else {
				{ t, at: add(bj.x, sp), n: ln }
			}
		} else {
			miss
		}
	}

answer_twin : Rg.Twin
answer_twin = |_, w| {
	pw = win(w, 0)
	cur = win(w, 1)
	shapes = win(w, 2)
	asks = win(w, 3)
	p = Kernels3.params_of(pw)
	var $answers = win(w, 4)
	var $k = 0.U64
	while $k < p.asks.to_u64() {
		at = 40 * $k
		u = |i| Words.get(asks, at + 4 * i)
		f = |i| Words.get_f32(asks, at + 4 * i)
		what = u(1)
		d0 = v3(f(2), f(3), f(4))
		dlen = dot(d0, d0).sqrt()
		d = if (dlen > 0.0) div(d0, dlen) else d0
		q = { what, w: f(5), from: v3(f(6), f(7), f(8)), d }
		mask = u(9)
		var $best = none
		var $hit = miss
		if what != 1 or dlen > 0.0 {
			var $j = 0.U64
			while $j < p.n.to_u64() {
				sj = Kernels3.shape_at(shapes, $j)
				if sj.kind != 0 and mask.bitwise_and(sj.layer) != 0 {
					h = hit_of(q, Kernels3.body_at(cur, $j), sj)
					if h.t < $hit.t {
						$hit = h
						$best = $j.to_u32_wrap()
					}
				}
				$j = $j + 1
			}
		}
		ws =
			if $best == none {
				[u(0), 0, 0, 0, 0, 0, 0, 0, 0, 0]
			} else {
				gen = Kernels3.shape_at(shapes, $best.to_u64()).gen
				[u(0), 1, $best, gen].concat([$hit.at.x, $hit.at.y, $hit.at.z, $hit.n.x, $hit.n.y, $hit.n.z].map(|x| x.to_bits()))
			}
		$answers = put_words($answers, at, ws)
		$k = $k + 1
	}
	[pw, cur, shapes, asks, $answers]
}

head_twin : Rg.Twin
head_twin = |_, w| {
	pw = win(w, 0)
	poses = win(w, 1)
	evs = win(w, 2)
	p = Kernels3.params_of(pw)
	words = [
		0x314F4850,
		p.step_lo,
		p.step_hi,
		p.epoch,
		0,
		0,
		Words.get(poses, 0).min(p.pose_cap),
		Words.get(evs, 0).min(p.events_cap),
		p.asks,
		p.pose_at,
		p.event_at,
		p.answer_at,
		0,
	]
	[pw, poses, evs, put_words(win(w, 3), 0, words)]
}

# ------------------------------------------------------------------ tests

ident : Q
ident = { x: 0.0, y: 0.0, z: 0.0, w: 1.0 }

at_rest : V, Q -> Kernels3.Body
at_rest = |x, q| { x, q, v: zero, w: zero, d: zero, t: zero }

cube : F32 -> Kernels3.Shape
cube = |h| { kind: 3, form: 2, gen: 1, flags: 0, layer: 1, mask: 1, h: v3(h, h, h), inv_mass: 1.0, inv_i: v3(1.0, 1.0, 1.0) }

# A cube of side 1 and mass 1 (inverse inertia 6).
solid_cube : Kernels3.Shape
solid_cube = { ..cube(0.5), inv_i: v3(6.0, 6.0, 6.0) }

near : F32, F32, F32 -> Bool
near = |a, b, eps| (a - b).abs() <= eps

# Keys wrap on the three axes.
expect Kernels3.key_of(-1, 0, 0, 4, 3, 2) == 3 and Kernels3.key_of(0, -1, 0, 4, 3, 2) == 8 and Kernels3.key_of(0, 0, -1, 4, 3, 2) == 12 and Kernels3.key_of(1, 2, 1, 4, 3, 2) == 21

# Cells round down, also below 0.
expect Kernels3.cell_of(-0.5, 0.0, 1.0) == -1 and Kernels3.cell_of(2.5, 1.0, 0.5) == 3

# A turn by 90 degrees about z takes x to y; unrot takes it back.
expect {
	q = { x: 0.0, y: 0.0, z: 0.70710678, w: 0.70710678 }
	r = Kernels3.rot(q, v3(1.0, 0.0, 0.0))
	back = Kernels3.unrot(q, r)
	near(r.x, 0.0, 0.00001) and near(r.y, 1.0, 0.00001) and near(back.x, 1.0, 0.00001) and near(back.y, 0.0, 0.00001)
}

# spin and turn are inverse: a turn by w h gives back w.
expect {
	q0 = { x: 0.1, y: 0.2, z: 0.3, w: 0.927362 }
	om = v3(0.5, -1.0, 2.0)
	q1 = turn(q0, scale(om, 0.01))
	w = spin(q1, q0, 0.01)
	near(w.x, 0.5, 0.01) and near(w.y, -1.0, 0.01) and near(w.z, 2.0, 0.01)
}

# A cube on a wide flat box gives 4 points of depth 0.1 with the normal up.
expect {
	floor = { ..cube(1.0), h: v3(4.0, 0.5, 4.0) }
	got = Kernels3.points_of(at_rest(v3(0.0, 0.0, 0.0), ident), floor, at_rest(v3(0.3, 0.9, 0.0), ident), cube(0.5), 0.01)
	depths = got.pts.map(|pt| dot(sub(pt.a, pt.b), got.n))
	got.pts.len() == 4 and near(got.n.y, 1.0, 0.0) and depths.all(|d| near(d, 0.1, 0.0001))
}

# A cube 0.05 above a floor (a contact ahead of time) has 4 points, not an edge contact: the
# bias for a face axis holds with an overlap below 0.
expect {
	floor = { ..cube(1.0), h: v3(6.0, 0.5, 6.0) }
	got = Kernels3.points_of(at_rest(v3(0.0, 0.55, 0.0), ident), cube(0.5), at_rest(v3(0.0, -0.5, 0.0), ident), floor, 0.08)
	got.pts.len() == 4 and near(got.n.y, -1.0, 0.0)
}

# A cube turned by 45 degrees about y on a floor still gives 4 points (face clip).
expect {
	floor = { ..cube(1.0), h: v3(4.0, 0.5, 4.0) }
	q = { x: 0.0, y: 0.38268343, z: 0.0, w: 0.92387953 }
	got = Kernels3.points_of(at_rest(v3(0.0, 0.0, 0.0), ident), floor, at_rest(v3(0.0, 0.95, 0.0), q), cube(0.5), 0.01)
	got.pts.len() == 4 and near(got.n.y, 1.0, 0.0)
}

# A cube on its edge on a floor gives 2 points.
expect {
	floor = { ..cube(1.0), h: v3(4.0, 0.5, 4.0) }
	q = { x: 0.38268343, y: 0.0, z: 0.0, w: 0.92387953 }
	got = Kernels3.points_of(at_rest(v3(0.0, 0.0, 0.0), ident), floor, at_rest(v3(0.0, 1.2, 0.0), q), cube(0.5), 0.01)
	got.pts.len() == 2 and near(got.n.y, 1.0, 0.0)
}

# Two cubes crossed edge to edge give one point between the edges.
expect {
	qa = { x: 0.38268343, y: 0.0, z: 0.0, w: 0.92387953 }
	qb = { x: 0.0, y: 0.0, z: 0.38268343, w: 0.92387953 }
	got = Kernels3.points_of(at_rest(v3(0.0, 0.0, 0.0), qa), cube(0.5), at_rest(v3(0.0, 1.38, 0.0), qb), cube(0.5), 0.01)
	d = got.pts.map(|pt| dot(sub(pt.a, pt.b), got.n))
	got.pts.len() == 1 and near(got.n.y, 1.0, 0.001) and d.all(|x| near(x, 1.41421356 - 1.38, 0.001))
}

# A sphere on a box: the normal from the sphere (a) to the box (b) points down.
expect {
	ball = { ..cube(0.5), form: 1 }
	got = Kernels3.points_of(at_rest(v3(0.2, 0.9, 0.1), ident), ball, at_rest(v3(0.0, 0.0, 0.0), ident), { ..cube(1.0), h: v3(2.0, 0.5, 2.0) }, 0.01)
	pt = got.pts.first() ?? point(zero, zero)
	got.pts.len() == 1 and near(got.n.y, -1.0, 0.0) and near(dot(sub(pt.a, pt.b), got.n), 0.1, 0.0001) and near(pt.b.y, 0.5, 0.0001)
}

# A box below a sphere: the same contact with a and b swapped.
expect {
	ball = { ..cube(0.5), form: 1 }
	got = Kernels3.points_of(at_rest(v3(0.0, 0.0, 0.0), ident), { ..cube(1.0), h: v3(2.0, 0.5, 2.0) }, at_rest(v3(0.2, 0.9, 0.1), ident), ball, 0.01)
	pt = got.pts.first() ?? point(zero, zero)
	got.pts.len() == 1 and near(got.n.y, 1.0, 0.0) and near(dot(sub(pt.a, pt.b), got.n), 0.1, 0.0001) and near(pt.a.y, 0.5, 0.0001)
}

# A sphere centre inside a box goes out by the nearest face.
expect {
	got = sphere_box(v3(0.0, 0.0, 0.8), 0.25, at_rest(zero, ident), v3(1.0, 1.0, 1.0), 0.01)
	near(got.n.z, 1.0, 0.0) and got.pts.len() == 1
}

# Apart beyond the gap: no points; the events depth agrees with the sign.
expect {
	a = at_rest(zero, ident)
	b = at_rest(v3(1.2, 0.0, 0.0), ident)
	Kernels3.points_of(a, cube(0.5), b, cube(0.5), 0.1).pts.is_empty() and near(Kernels3.depth_of(a, cube(0.5), b, cube(0.5)), -0.2, 0.0001)
}

# The clip of a square larger than the reference face gives its 4 corners; reduce keeps 4
# of 8 points and the deepest first.
expect {
	sq = [v3(2.0, 2.0, 0.0), v3(-2.0, 2.0, 0.0), v3(-2.0, -2.0, 0.0), v3(2.0, -2.0, 0.0)]
	c = clip(clip(clip(clip(sq, 0, 1.0, 1.0), 0, -1.0, 1.0), 1, 1.0, 1.0), 1, -1.0, 1.0)
	oct = [v3(1.0, 0.0, 0.0), v3(0.7, 0.7, -0.1), v3(0.0, 1.0, 0.0), v3(-0.7, 0.7, 0.0), v3(-1.0, 0.0, 0.0), v3(-0.7, -0.7, 0.0), v3(0.0, -1.0, 0.0), v3(0.7, -0.7, 0.0)]
	r = reduce(oct)
	c.len() == 4 and c.all(|x| x.x.abs() == 1.0 and x.y.abs() == 1.0) and r.len() == 4 and r.first() == Ok(v3(0.7, 0.7, -0.1))
}

# The params window round-trips.
expect {
	p = { n: 3, step_lo: 4, step_hi: 5, epoch: 6, asks: 7, large: 8, gw: 9, gh: 10, gd: 11, substeps: 4, dt: 0.5, h: 0.125, gx: 1.5, gy: -2.5, gz: 0.25, cell: 3.0, ox: 4.0, oy: 5.0, oz: 6.0, skin: 0.25, friction: 0.5, relax: 1.0, push: 3.0, pose_mode: 1, pose_cap: 11, events_cap: 12, pose_at: 256, event_at: 512, answer_at: 768, pose_words: 14, restitution: 0.75, lin_keep: 0.875, ang_keep: 0.625 }
	w = Kernels3.params_list(p)
	w.len() == 33 and Kernels3.params_of(Words.bytes_of(w)) == p
}

Words32 := { words : List(U32) }.{
	u32 : Words32, U32 -> Words32
	u32 = |w, v| { words: w.words.append(v) }
}

# `put_params` writes the words of `params_list`.
expect {
	p = { n: 3, step_lo: 4, step_hi: 5, epoch: 6, asks: 7, large: 8, gw: 9, gh: 10, gd: 11, substeps: 4, dt: 0.5, h: 0.125, gx: 1.5, gy: -2.5, gz: 0.25, cell: 3.0, ox: 4.0, oy: 5.0, oz: 6.0, skin: 0.25, friction: 0.5, relax: 1.0, push: 3.0, pose_mode: 1, pose_cap: 11, events_cap: 12, pose_at: 256, event_at: 512, answer_at: 768, pose_words: 14, restitution: 0.75, lin_keep: 0.875, ang_keep: 0.625 }
	empty : Words32
	empty = { words: [] }
	Kernels3.put_params(empty, p).words == Kernels3.params_list(p)
}

# One solve turn of a cube that sinks 0.1 into a static floor at 4 points: the 4 points are
# solved together, so the cube rises by the full 0.1 in one turn and does not turn.
expect {
	p = { ..Kernels3.params_of([]), h: 0.01, friction: 0.5, relax: 1.0, push: 1000.0 }
	floor = { ..cube(4.0), kind: 1, inv_mass: 0.0, inv_i: zero }
	shape_bytes = Words.bytes_of(Kernels3.shape_list(solid_cube).concat(Kernels3.shape_list(floor)))
	b = at_rest(v3(0.0, 0.4, 0.0), ident)
	f = at_rest(v3(0.0, -4.0, 0.0), ident)
	cur = Words.bytes_of(Kernels3.body_list(b).concat(Kernels3.body_list(f)))
	entry = |x, z| [2].concat([x, -0.5.F32, z, x, 4.0, z, 0.0, -1.0, 0.0].map(|v| v.to_bits()))
	man = Words.bytes_of(entry(0.5, 0.5).concat(entry(-0.5, 0.5)).concat(entry(-0.5, -0.5)).concat(entry(0.5, -0.5)).concat(List.repeat(0, 40)))
	out = solve_body(p, cur, shape_bytes, man, 0, solid_cube, b)
	near(out.d.y, 0.1, 0.0002) and near(out.d.x, 0.0, 0.0001) and near(out.q.w, 1.0, 0.000001) and near(out.q.z, 0.0, 0.0001)
}

# A cube that comes down on one edge (2 points, 0.5 to the side of its centre) on a static
# floor, with restitution 0.5: one push at the middle of the edge, so the edge goes up at half
# the speed it came at (v.y 0.4 and w.z 1.2 from 2 m/s down). Below 2 |g| h it is left alone.
bounced : F32 -> Kernels3.Body
bounced = |speed_down| {
	p = { ..Kernels3.params_of([]), h: 0.01, gy: -10.0, restitution: 0.5, relax: 1.0 }
	floor = { ..cube(4.0), kind: 1, inv_mass: 0.0, inv_i: zero }
	shape_bytes = Words.bytes_of(Kernels3.shape_list(cube(0.5)).concat(Kernels3.shape_list(floor)))
	b = { ..at_rest(v3(0.0, 0.5, 0.0), ident), v: v3(0.0, -speed_down, 0.0), d: v3(0.0, -speed_down * 0.01, 0.0) }
	cur = Words.bytes_of(Kernels3.body_list(b).concat(Kernels3.body_list(at_rest(v3(0.0, -4.0, 0.0), ident))))
	entry = |z| [2].concat([0.5.F32, -0.5, z, 0.5, 4.0, z, 0.0, -1.0, 0.0].map(|v| v.to_bits()))
	man = Words.bytes_of(entry(0.5).concat(entry(-0.5)).concat(List.repeat(0, 60)))
	bounce_body(p, cur, shape_bytes, man, 0, cube(0.5), b)
}

expect {
	out = bounced(2.0)
	near(out.v.y, 0.4, 0.0001) and near(out.w.z, 1.2, 0.0001) and out.d == zero and near(out.x.y, 0.48, 0.000001)
}

expect {
	out = bounced(0.1)
	near(out.v.y, -0.1, 0.00001) and out.w.z == 0.0
}

# One solve turn of a cube on a static floor that moves 0.01 along x and sinks 0.0001 (4 points):
# friction holds a move of 0.00004 (below 0.5 of the normal move; 95 % in one solve of 8 sweeps),
# and of a move of 0.01 it takes 0.5 of the normal move, 0.00005. The cube does not turn.
slid : F32 -> Kernels3.Body
slid = |dx| {
	p = { ..Kernels3.params_of([]), h: 0.01, friction: 0.5, relax: 1.0, push: 1000.0 }
	floor = { ..cube(4.0), kind: 1, inv_mass: 0.0, inv_i: zero }
	shape_bytes = Words.bytes_of(Kernels3.shape_list(solid_cube).concat(Kernels3.shape_list(floor)))
	b = { ..at_rest(v3(0.0, 0.5, 0.0), ident), d: v3(dx, -0.0001, 0.0) }
	cur = Words.bytes_of(Kernels3.body_list(b).concat(Kernels3.body_list(at_rest(v3(0.0, -4.0, 0.0), ident))))
	entry = |x, z| [2].concat([x, -0.5.F32, z, x, 4.0, z, 0.0, -1.0, 0.0].map(|v| v.to_bits()))
	man = Words.bytes_of(entry(0.5, 0.5).concat(entry(-0.5, 0.5)).concat(entry(-0.5, -0.5)).concat(entry(0.5, -0.5)).concat(List.repeat(0, 40)))
	solve_body(p, cur, shape_bytes, man, 0, solid_cube, b)
}

expect {
	held = slid(0.00004)
	sliding = slid(0.01)
	near(held.d.x, 0.0, 0.000002) and near(held.d.y, 0.0, 0.0000002) and near(sliding.d.x, 0.00995, 0.0000002) and near(sliding.d.y, 0.0, 0.0000001) and near(sliding.q.w, 1.0, 0.000001)
}

# A cube that spins about the normal on the floor: the twist row holds a small turn in full.
expect {
	p = { ..Kernels3.params_of([]), h: 0.01, friction: 0.5, relax: 1.0, push: 1000.0 }
	floor = { ..cube(4.0), kind: 1, inv_mass: 0.0, inv_i: zero }
	shape_bytes = Words.bytes_of(Kernels3.shape_list(solid_cube).concat(Kernels3.shape_list(floor)))
	b = { ..at_rest(v3(0.0, 0.5, 0.0), ident), d: v3(0.0, -0.0001, 0.0), t: v3(0.0, 0.00005, 0.0) }
	cur = Words.bytes_of(Kernels3.body_list(b).concat(Kernels3.body_list(at_rest(v3(0.0, -4.0, 0.0), ident))))
	entry = |x, z| [2].concat([x, -0.5.F32, z, x, 4.0, z, 0.0, -1.0, 0.0].map(|v| v.to_bits()))
	man = Words.bytes_of(entry(0.5, 0.5).concat(entry(-0.5, 0.5)).concat(entry(-0.5, -0.5)).concat(entry(0.5, -0.5)).concat(List.repeat(0, 40)))
	out = solve_body(p, cur, shape_bytes, man, 0, solid_cube, b)
	near(out.t.y, 0.0, 0.000001) and near(out.d.y, 0.0, 0.0000001)
}

# The tangents of a normal make a right-handed frame, and those of -n are -t1 and t2.
expect {
	n = div(v3(0.3, -0.8, 0.52), dot(v3(0.3, -0.8, 0.52), v3(0.3, -0.8, 0.52)).sqrt())
	(t1, t2) = tangents(n)
	(u1, u2) = tangents(neg(n))
	near(dot(t1, n), 0.0, 0.000001) and near(dot(t2, n), 0.0, 0.000001) and near(dot(t1, t2), 0.0, 0.000001) and near(dot(cross(t1, t2), n), 1.0, 0.000001) and u1 == neg(t1) and u2 == t2
}

# A kinematic body moves to its place in the substeps: predict gives it the move v h, and
# turns it by w h.
expect {
	p = { ..Kernels3.params_of([]), h: 0.01 }
	k = { ..solid_cube, kind: 2, inv_mass: 0.0, inv_i: zero }
	out = predict(p, k, { ..at_rest(v3(1.0, 0.0, 0.0), ident), v: v3(2.0, 0.0, 0.0), w: v3(0.0, 0.0, 1.0), d: v3(0.5, 0.0, 0.0) })
	out.x == v3(1.5, 0.0, 0.0) and near(out.d.x, 0.02, 0.0000001) and near(out.t.z, 0.01, 0.0000001) and near(out.q.z, 0.005, 0.00001)
}

# The arm of a sphere is on the normal (it does not turn with the sphere); that of a box turns.
expect {
	q = { x: 0.0, y: 0.0, z: 0.70710678, w: 0.70710678 }
	ball = { ..solid_cube, form: 1 }
	a = arm(ball, q, v3(0.5, 0.0, 0.0), v3(0.0, -1.0, 0.0))
	c = arm(solid_cube, q, v3(0.5, 0.0, 0.0), v3(0.0, -1.0, 0.0))
	a == v3(0.0, -0.5, 0.0) and near(c.y, 0.5, 0.00001)
}

# A cube on a static floor (4 points, entries of slot 1) with the anchors on the floor at the
# heights `tops` (4.0: the top) and the move `d` and turn `t` in the substep. Slot 2 is a static
# wall with one point at depth 0 when `wall` is set.
on_floor : List(F32), V, V, Bool -> Kernels3.Body
on_floor = |tops, d, t, wall| {
	p = { ..Kernels3.params_of([]), h: 0.01, friction: 0.5, relax: 1.0, push: 1000.0 }
	still_box = { ..cube(4.0), kind: 1, inv_mass: 0.0, inv_i: zero }
	shape_bytes = Words.bytes_of(Kernels3.shape_list(solid_cube).concat(Kernels3.shape_list(still_box)).concat(Kernels3.shape_list(still_box)))
	b = { ..at_rest(v3(0.0, 0.4, 0.0), ident), d, t }
	cur = Words.bytes_of(Kernels3.body_list(b).concat(Kernels3.body_list(at_rest(v3(0.0, -4.0, 0.0), ident))).concat(Kernels3.body_list(at_rest(v3(4.5, 0.4, 0.0), ident))))
	entry = |x, z, top| [2].concat([x, -0.5.F32, z, x, top, z, 0.0, -1.0, 0.0].map(|v| v.to_bits()))
	top = |k| tops.get(k) ?? 4.0
	side = if (wall) [3].concat([0.5.F32, 0.0, 0.0, -4.0, 0.0, 0.0, 1.0, 0.0, 0.0].map(|v| v.to_bits())) else List.repeat(0, 10)
	man = Words.bytes_of(entry(0.5, 0.5, top(0)).concat(entry(-0.5, 0.5, top(1))).concat(entry(-0.5, -0.5, top(2))).concat(entry(0.5, -0.5, top(3))).concat(side).concat(List.repeat(0, 30)))
	solve_body(p, cur, shape_bytes, man, 0, solid_cube, b)
}

# The mass of a body is split over its partners: with a wall at depth 0 as a second partner, a
# cube that sinks 0.1 into the floor rises by 0.05 in one turn (0.1 with the floor alone).
expect near(on_floor([], zero, zero, Bool.True).d.y, 0.05, 0.0001) and near(on_floor([], zero, zero, Bool.False).d.y, 0.1, 0.0002)

# A normal multiplier only pushes: when the points at x -0.5 are 0.1 above the floor and those at
# x 0.5 are 0.1 in it, the cube rises and turns; it is not pulled down on the free side.
expect {
	out = on_floor([4.0, 3.8, 3.8, 4.0], zero, zero, Bool.False)
	out.d.y > 0.01 and out.t.z > 0.0
}

# Twist friction is held: a cube that turns 0.01 about y in a substep, 0.0001 deep in the floor,
# keeps most of its turn (friction 0.5 of the normal multiplier times the reach of 0.71).
expect {
	out = on_floor([3.9001, 3.9001, 3.9001, 3.9001], zero, v3(0.0, 0.01, 0.0), Bool.False)
	out.t.y > 0.009 and out.t.y < 0.01
}
