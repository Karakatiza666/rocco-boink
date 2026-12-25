## The narrow phase of the CPU world: the contacts of two shapes at their poses. A contact has
## a world point, a unit normal from shape a to shape b, and a depth: above 0 the shapes
## overlap, below 0 there is a gap smaller than `margin`. Every function appends to the list
## that it gets, so a step makes no new list. `Hull` gives no contacts.
import math.Math
import math.Quat
import math.Vec3
import phys.Phys
import Mesh

Collide :: [].{

	Contact : { point : Vec3.Vec3, normal : Vec3.Vec3, depth : F32 }

	## A gap below this gives a contact, so a resting contact does not come and go.
	margin : F32
	margin = 0.02

	## Append the contacts of shape a at (pa, qa) and shape b at (pb, qb) with a gap below
	## `gap` (at least `margin`; more for bodies that close in fast).
	pair : List(Collide.Contact), Mesh.Table, F32, Phys.Shape, Vec3.Vec3, Quat.Quat, Phys.Shape, Vec3.Vec3, Quat.Quat -> List(Collide.Contact)
	pair = |out, meshes, gap, sa, pa, qa, sb, pb, qb|
		match sa {
			Sphere(a) =>
				match sb {
					Sphere(b) => spheres(out, gap, pa, a.r, pb, b.r)
					Box(b) => sphere_box(out, gap, pa, a.r, b, pb, qb, False)
					Capsule(b) => {
						(b0, b1) = ends(pb, qb, b.half)
						spheres(out, gap, pa, a.r, closest_on_segment(b0, b1, pa), b.r)
					}
					Mesh(id) => with_mesh(out, meshes, gap, id, pb, qb, sa, pa, qa, False)
					Hull(_) => out
				}
			Box(a) =>
				match sb {
					Sphere(b) => sphere_box(out, gap, pb, b.r, a, pa, qa, True)
					Box(b) => boxes(out, gap, a, pa, qa, b, pb, qb)
					Capsule(b) => capsule_box(out, gap, pb, qb, b.r, b.half, a, pa, qa, True)
					Mesh(id) => with_mesh(out, meshes, gap, id, pb, qb, sa, pa, qa, False)
					Hull(_) => out
				}
			Capsule(a) =>
				match sb {
					Sphere(b) => {
						(a0, a1) = ends(pa, qa, a.half)
						spheres(out, gap, closest_on_segment(a0, a1, pb), a.r, pb, b.r)
					}
					Box(b) => capsule_box(out, gap, pa, qa, a.r, a.half, b, pb, qb, False)
					Capsule(b) => {
						(a0, a1) = ends(pa, qa, a.half)
						(b0, b1) = ends(pb, qb, b.half)
						(ca, cb) = closest_of_segments(a0, a1, b0, b1)
						spheres(out, gap, ca, a.r, cb, b.r)
					}
					Mesh(id) => with_mesh(out, meshes, gap, id, pb, qb, sa, pa, qa, False)
					Hull(_) => out
				}
			Mesh(id) =>
				match sb {
					Mesh(_) => out
					Hull(_) => out
					_ => with_mesh(out, meshes, gap, id, pa, qa, sb, pb, qb, True)
				}
			Hull(_) => out
		}

	## The ends of the axis of a capsule: its local y.
	segment : Vec3.Vec3, Quat.Quat, F32 -> (Vec3.Vec3, Vec3.Vec3)
	segment = |p, q, half| ends(p, q, half)

	## The point of triangle abc nearest to p.
	on_triangle : Vec3.Vec3, Vec3.Vec3, Vec3.Vec3, Vec3.Vec3 -> Vec3.Vec3
	on_triangle = |p, a, b, c| closest_on_triangle(p, a, b, c)

	## The bounds of a shape at a pose, with no margin. A mesh that is not in the table has
	## empty bounds at its pose.
	bounds : Mesh.Table, Phys.Shape, Vec3.Vec3, Quat.Quat -> (Vec3.Vec3, Vec3.Vec3)
	bounds = |meshes, shape, p, q|
		match shape {
			Sphere(s) => (Vec3.sub(p, { x: s.r, y: s.r, z: s.r }), Vec3.add(p, { x: s.r, y: s.r, z: s.r }))
			Box(h) => {
				e = extent(q, h.hx, h.hy, h.hz)
				(Vec3.sub(p, e), Vec3.add(p, e))
			}
			Capsule(c) => {
				(e0, e1) = ends(p, q, c.half)
				r = { x: c.r, y: c.r, z: c.r }
				(Vec3.sub(low(e0, e1), r), Vec3.add(high(e0, e1), r))
			}
			Mesh(id) =>
				match Mesh.find(meshes, id) {
					Ok(d) =>
						if d.tris.is_empty() {
							(p, p)
						} else {
							mid = Vec3.scale(Vec3.add(d.lo, d.hi), 0.5)
							half = Vec3.scale(Vec3.sub(d.hi, d.lo), 0.5)
							c = Vec3.add(p, Quat.rotate(mid, q))
							e = extent(q, half.x, half.y, half.z)
							(Vec3.sub(c, e), Vec3.add(c, e))
						}
					Err(_) => (p, p)
				}
			Hull(_) => (p, p)
		}
}

V : Vec3.Vec3

ex : V
ex = { x: 1.0, y: 0.0, z: 0.0 }

ey : V
ey = { x: 0.0, y: 1.0, z: 0.0 }

ez : V
ez = { x: 0.0, y: 0.0, z: 1.0 }

low : V, V -> V
low = |a, b| { x: a.x.min(b.x), y: a.y.min(b.y), z: a.z.min(b.z) }

high : V, V -> V
high = |a, b| { x: a.x.max(b.x), y: a.y.max(b.y), z: a.z.max(b.z) }

clamp : F32, F32, F32 -> F32
clamp = |x, lo, hi| x.max(lo).min(hi)

## The half sizes along the world axes of a box with half sizes (hx, hy, hz) turned by q.
extent : Quat.Quat, F32, F32, F32 -> V
extent = |q, hx, hy, hz| {
	a = Quat.rotate(ex, q)
	b = Quat.rotate(ey, q)
	c = Quat.rotate(ez, q)
	{
		x: a.x.abs() * hx + b.x.abs() * hy + c.x.abs() * hz,
		y: a.y.abs() * hx + b.y.abs() * hy + c.y.abs() * hz,
		z: a.z.abs() * hx + b.z.abs() * hy + c.z.abs() * hz,
	}
}

ends : V, Quat.Quat, F32 -> (V, V)
ends = |p, q, half| {
	axis = Vec3.scale(Quat.rotate(ey, q), half)
	(Vec3.sub(p, axis), Vec3.add(p, axis))
}

closest_on_segment : V, V, V -> V
closest_on_segment = |a, b, p| {
	ab = Vec3.sub(b, a)
	len2 = Vec3.dot(ab, ab)
	if len2 == 0.0 {
		a
	} else {
		t = clamp(Vec3.dot(Vec3.sub(p, a), ab) / len2, 0.0, 1.0)
		Vec3.add(a, Vec3.scale(ab, t))
	}
}

## The closest points of the segments p1-q1 and p2-q2 (Ericson 5.1.9).
closest_of_segments : V, V, V, V -> (V, V)
closest_of_segments = |p1, q1, p2, q2| {
	d1 = Vec3.sub(q1, p1)
	d2 = Vec3.sub(q2, p2)
	r = Vec3.sub(p1, p2)
	a = Vec3.dot(d1, d1)
	e = Vec3.dot(d2, d2)
	f = Vec3.dot(d2, r)
	if a == 0.0 and e == 0.0 {
		(p1, p2)
	} else if a == 0.0 {
		(p1, Vec3.add(p2, Vec3.scale(d2, clamp(f / e, 0.0, 1.0))))
	} else {
		c = Vec3.dot(d1, r)
		if e == 0.0 {
			(Vec3.add(p1, Vec3.scale(d1, clamp(-c / a, 0.0, 1.0))), p2)
		} else {
			b = Vec3.dot(d1, d2)
			denom = a * e - b * b
			s0 = if (denom != 0.0) clamp((b * f - c * e) / denom, 0.0, 1.0) else 0.0
			t0 = (b * s0 + f) / e
			(s, t) =
				if t0 < 0.0 {
					(clamp(-c / a, 0.0, 1.0), 0.0)
				} else if t0 > 1.0 {
					(clamp((b - c) / a, 0.0, 1.0), 1.0)
				} else {
					(s0, t0)
				}
			(Vec3.add(p1, Vec3.scale(d1, s)), Vec3.add(p2, Vec3.scale(d2, t)))
		}
	}
}

## The point of triangle abc nearest to p (Ericson 5.1.5).
closest_on_triangle : V, V, V, V -> V
closest_on_triangle = |p, a, b, c| {
	ab = Vec3.sub(b, a)
	ac = Vec3.sub(c, a)
	ap = Vec3.sub(p, a)
	d1 = Vec3.dot(ab, ap)
	d2 = Vec3.dot(ac, ap)
	if d1 <= 0.0 and d2 <= 0.0 {
		return a
	}
	bp = Vec3.sub(p, b)
	d3 = Vec3.dot(ab, bp)
	d4 = Vec3.dot(ac, bp)
	if d3 >= 0.0 and d4 <= d3 {
		return b
	}
	vc = d1 * d4 - d3 * d2
	if vc <= 0.0 and d1 >= 0.0 and d3 <= 0.0 {
		return Vec3.add(a, Vec3.scale(ab, d1 / (d1 - d3)))
	}
	cp = Vec3.sub(p, c)
	d5 = Vec3.dot(ab, cp)
	d6 = Vec3.dot(ac, cp)
	if d6 >= 0.0 and d5 <= d6 {
		return c
	}
	vb = d5 * d2 - d1 * d6
	if vb <= 0.0 and d2 >= 0.0 and d6 <= 0.0 {
		return Vec3.add(a, Vec3.scale(ac, d2 / (d2 - d6)))
	}
	va = d3 * d6 - d5 * d4
	if va <= 0.0 and d4 - d3 >= 0.0 and d5 - d6 >= 0.0 {
		return Vec3.add(b, Vec3.scale(Vec3.sub(c, b), (d4 - d3) / ((d4 - d3) + (d5 - d6))))
	}
	denom = 1.0 / (va + vb + vc)
	v = vb * denom
	w = vc * denom
	Vec3.add(a, Vec3.add(Vec3.scale(ab, v), Vec3.scale(ac, w)))
}

put : List(Collide.Contact), V, V, F32 -> List(Collide.Contact)
put = |out, point, normal, depth| out.append({ point, normal, depth })

## Two spheres; also the round parts of capsules.
spheres : List(Collide.Contact), F32, V, F32, V, F32 -> List(Collide.Contact)
spheres = |out, gap, ca, ra, cb, rb| {
	d = Vec3.sub(cb, ca)
	reach = ra + rb + gap
	dist2 = Vec3.dot(d, d)
	if dist2 > reach * reach {
		out
	} else {
		dist = Math.sqrt(dist2)
		n = if (dist > 0.0) Vec3.scale(d, 1.0 / dist) else ey
		depth = ra + rb - dist
		put(out, Vec3.add(ca, Vec3.scale(n, ra - depth * 0.5)), n, depth)
	}
}

## A sphere at c and a box. `box_first`: the box is shape a.
sphere_box : List(Collide.Contact), F32, V, F32, { hx : F32, hy : F32, hz : F32 }, V, Quat.Quat, Bool -> List(Collide.Contact)
sphere_box = |out, gap, c, r, h, pb, qb, box_first| {
	l = Quat.rotate(Vec3.sub(c, pb), Quat.conjugate(qb))
	inside = l.x.abs() <= h.hx and l.y.abs() <= h.hy and l.z.abs() <= h.hz
	# (the point on the box, the normal out of the box, the depth)
	found =
		if inside {
			dx = h.hx - l.x.abs()
			dy = h.hy - l.y.abs()
			dz = h.hz - l.z.abs()
			sign = |v| if (v < 0.0) -1.0 else 1.0
			if dx <= dy and dx <= dz {
				Found({ ..l, x: sign(l.x) * h.hx }, { x: sign(l.x), y: 0.0, z: 0.0 }, r + dx)
			} else if dy <= dz {
				Found({ ..l, y: sign(l.y) * h.hy }, { x: 0.0, y: sign(l.y), z: 0.0 }, r + dy)
			} else {
				Found({ ..l, z: sign(l.z) * h.hz }, { x: 0.0, y: 0.0, z: sign(l.z) }, r + dz)
			}
		} else {
			q = { x: clamp(l.x, -h.hx, h.hx), y: clamp(l.y, -h.hy, h.hy), z: clamp(l.z, -h.hz, h.hz) }
			d = Vec3.sub(l, q)
			dist2 = Vec3.dot(d, d)
			reach = r + gap
			if dist2 > reach * reach {
				NoContact
			} else {
				dist = Math.sqrt(dist2)
				Found(q, Vec3.scale(d, 1.0 / dist), r - dist)
			}
		}
	match found {
		NoContact => out
		Found(q, n, depth) => {
			point = Vec3.add(pb, Quat.rotate(q, qb))
			out_n = Quat.rotate(n, qb)
			put(out, point, if (box_first) out_n else Vec3.neg(out_n), depth)
		}
	}
}

## A capsule as spheres at its two ends and at the point of its axis nearest the box centre.
capsule_box : List(Collide.Contact), F32, V, Quat.Quat, F32, F32, { hx : F32, hy : F32, hz : F32 }, V, Quat.Quat, Bool -> List(Collide.Contact)
capsule_box = |out, gap, pc, qc, r, half, h, pb, qb, box_first| {
	(e0, e1) = ends(pc, qc, half)
	mid = closest_on_segment(e0, e1, pb)
	o1 = sphere_box(sphere_box(out, gap, e0, r, h, pb, qb, box_first), gap, e1, r, h, pb, qb, box_first)
	far = |p| Vec3.length(Vec3.sub(p, mid)) > r * 0.5
	if (far(e0) and far(e1)) sphere_box(o1, gap, mid, r, h, pb, qb, box_first) else o1
}

## The radius of a box on an axis.
reach_on : V, V, V, { hx : F32, hy : F32, hz : F32 }, V -> F32
reach_on = |a0, a1, a2, h, l| h.hx * Vec3.dot(a0, l).abs() + h.hy * Vec3.dot(a1, l).abs() + h.hz * Vec3.dot(a2, l).abs()

## The 8 corners of a box, by the bits of k.
corner : V, V, V, V, { hx : F32, hy : F32, hz : F32 }, U64 -> V
corner = |p, a0, a1, a2, h, k| {
	s = |bit, v| if (k.bitwise_and(bit) == 0) -v else v
	Vec3.add(p, Vec3.add(Vec3.scale(a0, s(1, h.hx)), Vec3.add(Vec3.scale(a1, s(2, h.hy)), Vec3.scale(a2, s(4, h.hz)))))
}

## Two boxes: the separating axis test on the 15 axes. On a face axis the face of the other
## box that looks most against it is clipped to the face (Sutherland-Hodgman); on an edge
## axis one point between the two nearest edges.
boxes : List(Collide.Contact), F32, { hx : F32, hy : F32, hz : F32 }, V, Quat.Quat, { hx : F32, hy : F32, hz : F32 }, V, Quat.Quat -> List(Collide.Contact)
boxes = |out, gap, ha, pa, qa, hb, pb, qb| {
	a0 = Quat.rotate(ex, qa)
	a1 = Quat.rotate(ey, qa)
	a2 = Quat.rotate(ez, qa)
	b0 = Quat.rotate(ex, qb)
	b1 = Quat.rotate(ey, qb)
	b2 = Quat.rotate(ez, qb)
	t = Vec3.sub(pb, pa)
	overlap = |l| reach_on(a0, a1, a2, ha, l) + reach_on(b0, b1, b2, hb, l) - Vec3.dot(t, l).abs()
	var $best = F32.infinity
	var $axis = ey
	var $which = 0.U64
	var $apart = False
	var $k = 0.U64
	while $k < 15 and !$apart {
		raw =
			if $k < 3 {
				pick(a0, a1, a2, $k)
			} else if $k < 6 {
				pick(b0, b1, b2, $k - 3)
			} else {
				Vec3.cross(pick(a0, a1, a2, ($k - 6) // 3), pick(b0, b1, b2, ($k - 6) % 3))
			}
		len = Vec3.length(raw)
		if len > 0.00001 {
			l = Vec3.scale(raw, 1.0 / len)
			o = overlap(l)
			if o < -gap {
				$apart = True
			} else {
				# An edge axis must be clearly better than a face axis.
				better = if ($k < 6) o < $best else o * 1.05 + 0.001 < $best
				if better {
					$best = o
					$axis = l
					$which = $k
				}
			}
		}
		$k = $k + 1
	}
	if $apart {
		return out
	}
	n = if (Vec3.dot($axis, t) < 0.0) Vec3.neg($axis) else $axis
	if $which < 3 {
		clip_face(out, gap, n, n, { p: pa, a0, a1, a2, h: ha }, $which, { p: pb, a0: b0, a1: b1, a2: b2, h: hb })
	} else if $which < 6 {
		clip_face(out, gap, n, Vec3.neg(n), { p: pb, a0: b0, a1: b1, a2: b2, h: hb }, $which - 3, { p: pa, a0, a1, a2, h: ha })
	} else {
		i = ($which - 6) // 3
		j = ($which - 6) % 3
		(ea0, ea1) = support_edge({ p: pa, a0, a1, a2, h: ha }, n, i)
		(eb0, eb1) = support_edge({ p: pb, a0: b0, a1: b1, a2: b2, h: hb }, Vec3.neg(n), j)
		(ca, cb) = closest_of_segments(ea0, ea1, eb0, eb1)
		put(out, Vec3.scale(Vec3.add(ca, cb), 0.5), n, $best)
	}
}

Frame : { p : V, a0 : V, a1 : V, a2 : V, h : { hx : F32, hy : F32, hz : F32 } }

pick : V, V, V, U64 -> V
pick = |a0, a1, a2, k| if (k == 0) a0 else if (k == 1) a1 else a2

half_of : { hx : F32, hy : F32, hz : F32 }, U64 -> F32
half_of = |h, k| if (k == 0) h.hx else if (k == 1) h.hy else h.hz

## The edge of a box along its axis k that reaches furthest along `dir`.
support_edge : Frame, V, U64 -> (V, V)
support_edge = |f, dir, k| {
	off = |axis, i| if (i == k) Vec3.zero else Vec3.scale(axis, if (Vec3.dot(axis, dir) < 0.0) -half_of(f.h, i) else half_of(f.h, i))
	mid = Vec3.add(f.p, Vec3.add(off(f.a0, 0), Vec3.add(off(f.a1, 1), off(f.a2, 2))))
	along = Vec3.scale(pick(f.a0, f.a1, f.a2, k), half_of(f.h, k))
	(Vec3.sub(mid, along), Vec3.add(mid, along))
}

## The face of `inc` that looks most against `w` (the face normal of `ref` on its axis k),
## clipped to that face of `ref` (grown by the margin). The points of the clipped polygon
## are: the corners of the incident face inside the reference face, the points where its
## edges cross the sides of the reference face, and the corners of the reference face over
## the incident face. Those below the reference face are the contacts, with normal n. No
## list is made.
clip_face : List(Collide.Contact), F32, V, V, Frame, U64, Frame -> List(Collide.Contact)
clip_face = |out, gap, n, w, ref, k, inc| {
	# The incident face: the axis of inc most parallel to w, on the side against w.
	d0 = Vec3.dot(inc.a0, w).abs()
	d1 = Vec3.dot(inc.a1, w).abs()
	d2 = Vec3.dot(inc.a2, w).abs()
	m = if (d0 >= d1 and d0 >= d2) 0 else if (d1 >= d2) 1 else 2
	axis_m = pick(inc.a0, inc.a1, inc.a2, m)
	face_n = if (Vec3.dot(axis_m, w) > 0.0) Vec3.neg(axis_m) else axis_m
	centre = Vec3.add(inc.p, Vec3.scale(face_n, half_of(inc.h, m)))
	iu_i = (m + 1) % 3
	iv_i = (m + 2) % 3
	iu = pick(inc.a0, inc.a1, inc.a2, iu_i)
	iv = pick(inc.a0, inc.a1, inc.a2, iv_i)
	ihu = half_of(inc.h, iu_i)
	ihv = half_of(inc.h, iv_i)
	# The reference face: its centre, side axes and half sizes.
	ru_i = (k + 1) % 3
	rv_i = (k + 2) % 3
	ru = pick(ref.a0, ref.a1, ref.a2, ru_i)
	rv = pick(ref.a0, ref.a1, ref.a2, rv_i)
	rhu = half_of(ref.h, ru_i)
	rhv = half_of(ref.h, rv_i)
	hu = rhu + Collide.margin
	hv = rhv + Collide.margin
	top = Vec3.dot(ref.p, w) + half_of(ref.h, k)
	inside = |x| {
		d = Vec3.sub(x, ref.p)
		Vec3.dot(d, ru).abs() <= hu and Vec3.dot(d, rv).abs() <= hv
	}
	keep = |acc, x| {
		depth = top - Vec3.dot(x, w)
		if (depth >= -gap) put(acc, x, n, depth) else acc
	}
	incident = |c| {
		su = if (c == 0 or c == 3) ihu else -ihu
		sv = if (c < 2) ihv else -ihv
		Vec3.add(centre, Vec3.add(Vec3.scale(iu, su), Vec3.scale(iv, sv)))
	}
	var $out = out
	var $c = 0.U64
	while $c < 4 {
		x = incident($c)
		if inside(x) {
			$out = keep($out, x)
		}
		# The edge to the next corner against the four sides.
		y = incident(($c + 1) % 4)
		var $side = 0.U64
		while $side < 4 {
			axis = if ($side < 2) ru else rv
			sign = if ($side % 2 == 0) 1.0 else -1.0
			half = if ($side < 2) hu else hv
			da = sign * Vec3.dot(Vec3.sub(x, ref.p), axis) - half
			db = sign * Vec3.dot(Vec3.sub(y, ref.p), axis) - half
			if (da < 0.0 and db > 0.0) or (da > 0.0 and db < 0.0) {
				cross = Vec3.add(x, Vec3.scale(Vec3.sub(y, x), da / (da - db)))
				# On this side; it must be inside the other two sides.
				d = Vec3.sub(cross, ref.p)
				other = if ($side < 2) Vec3.dot(d, rv).abs() <= hv else Vec3.dot(d, ru).abs() <= hu
				if other {
					$out = keep($out, cross)
				}
			}
			$side = $side + 1
		}
		# A corner of the reference face over the incident face, moved along w onto it.
		su = if ($c == 0 or $c == 3) rhu else -rhu
		sv = if ($c < 2) rhv else -rhv
		corner_r = Vec3.add(Vec3.add(ref.p, Vec3.scale(w, half_of(ref.h, k))), Vec3.add(Vec3.scale(ru, su), Vec3.scale(rv, sv)))
		down = Vec3.dot(w, face_n)
		if down != 0.0 {
			t = Vec3.dot(Vec3.sub(corner_r, centre), face_n) / down
			on = Vec3.sub(corner_r, Vec3.scale(w, t))
			e = Vec3.sub(on, centre)
			if Vec3.dot(e, iu).abs() < ihu and Vec3.dot(e, iv).abs() < ihv {
				$out = keep($out, on)
			}
		}
		$c = $c + 1
	}
	$out
}

## A shape against a static mesh at (pm, qm). `mesh_first`: the mesh is shape a.
with_mesh : List(Collide.Contact), Mesh.Table, F32, U32, V, Quat.Quat, Phys.Shape, V, Quat.Quat, Bool -> List(Collide.Contact)
with_mesh = |out, meshes, gap, id, pm, qm, shape, ps, qs, mesh_first|
	match Mesh.find(meshes, id) {
		Err(_) => out
		Ok(d) => {
			back = Quat.conjugate(qm)
			lp = Quat.rotate(Vec3.sub(ps, pm), back)
			lq = Quat.mul(back, qs)
			(lo0, hi0) = Collide.bounds(meshes, shape, lp, lq)
			m = { x: gap, y: gap, z: gap }
			lo = Vec3.sub(lo0, m)
			hi = Vec3.add(hi0, m)
			# Contacts in mesh space, normal from the mesh to the shape; then to the world.
			start = out.len()
			var $out = out
			for tri in d.tris {
				if tri.lo.x <= hi.x and tri.hi.x >= lo.x and tri.lo.y <= hi.y and tri.hi.y >= lo.y and tri.lo.z <= hi.z and tri.hi.z >= lo.z {
					$out =
						match shape {
							Sphere(s) => tri_sphere($out, gap, tri, lp, s.r)
							Capsule(c) => {
								(e0, e1) = ends(lp, lq, c.half)
								mid = Vec3.scale(Vec3.add(e0, e1), 0.5)
								tri_sphere(tri_sphere(tri_sphere($out, gap, tri, e0, c.r), gap, tri, e1, c.r), gap, tri, mid, c.r)
							}
							Box(h) => tri_box($out, gap, tri, lp, lq, h)
							_ => $out
						}
				}
			}
			to_world($out, start, pm, qm, mesh_first)
		}
	}

to_world : List(Collide.Contact), U64, V, Quat.Quat, Bool -> List(Collide.Contact)
to_world = |out, start, pm, qm, mesh_first| {
	var $out = out
	var $i = start
	while $i < $out.len() {
		c = $out.get($i) ?? { point: Vec3.zero, normal: ey, depth: 0.0 }
		n = Quat.rotate(c.normal, qm)
		$out = $out.set($i, { point: Vec3.add(pm, Quat.rotate(c.point, qm)), normal: if (mesh_first) n else Vec3.neg(n), depth: c.depth }) ?? []
		$i = $i + 1
	}
	$out
}

tri_sphere : List(Collide.Contact), F32, Mesh.Tri, V, F32 -> List(Collide.Contact)
tri_sphere = |out, gap, tri, c, r| {
	q = closest_on_triangle(c, tri.a, tri.b, tri.c)
	d = Vec3.sub(c, q)
	dist2 = Vec3.dot(d, d)
	reach = r + gap
	if dist2 > reach * reach {
		out
	} else {
		dist = Math.sqrt(dist2)
		n = if (dist > 0.0) Vec3.scale(d, 1.0 / dist) else tri.n
		put(out, q, n, r - dist)
	}
}

## The corners of a box that lie on or below the plane of the triangle, over the triangle.
tri_box : List(Collide.Contact), F32, Mesh.Tri, V, Quat.Quat, { hx : F32, hy : F32, hz : F32 } -> List(Collide.Contact)
tri_box = |out, gap, tri, p, q, h| {
	a0 = Quat.rotate(ex, q)
	a1 = Quat.rotate(ey, q)
	a2 = Quat.rotate(ez, q)
	n = if (Vec3.dot(Vec3.sub(p, tri.a), tri.n) < 0.0) Vec3.neg(tri.n) else tri.n
	below = 2.0 * (h.hx.max(h.hy).max(h.hz))
	var $out = out
	var $c = 0.U64
	while $c < 8 {
		v = corner(p, a0, a1, a2, h, $c)
		s = Vec3.dot(Vec3.sub(v, tri.a), n)
		if s < gap and s > -below {
			on = Vec3.sub(v, Vec3.scale(n, s))
			foot = closest_on_triangle(on, tri.a, tri.b, tri.c)
			if Vec3.length(Vec3.sub(foot, on)) < 0.0001 {
				$out = put($out, v, n, -s)
			}
		}
		$c = $c + 1
	}
	$out
}

# Tests.

at : F32, F32, F32 -> V
at = |x, y, z| { x, y, z }

none : Quat.Quat
none = Quat.identity

cs : Phys.Shape, V, Quat.Quat, Phys.Shape, V, Quat.Quat -> List(Collide.Contact)
cs = |sa, pa, qa, sb, pb, qb| Collide.pair([], Mesh.table([floor]), Collide.margin, sa, pa, qa, sb, pb, qb)

near : F32, F32 -> Bool
near = |a, b| (a - b).abs() < 0.0001

same : V, V -> Bool
same = |a, b| Vec3.length(Vec3.sub(a, b)) < 0.0001

one : List(Collide.Contact), V, V, F32 -> Bool
one = |got, point, normal, depth|
	match got {
		[c] => same(c.point, point) and same(c.normal, normal) and near(c.depth, depth)
		_ => False
	}

## Every contact has this normal; the depths, in order.
depths : List(Collide.Contact), V -> List(F32)
depths = |got, normal| got.map(|c| if (same(c.normal, normal)) c.depth else 99.0)

## The depths are these, in order, near enough.
deep : List(F32), List(F32) -> Bool
deep = |got, want| got.len() == want.len() and List.map2(got, want, |x, y| near(x, y)).all(|ok| ok)

ball : Phys.Shape
ball = Sphere({ r: 1.0 })

cube : Phys.Shape
cube = Box({ hx: 1.0, hy: 1.0, hz: 1.0 })

pill : Phys.Shape
pill = Capsule({ r: 0.5, half: 1.0 })

floor : Mesh.Source
floor = {
	id: 3,
	points: [{ x: -10.0, y: 0.0, z: -10.0 }, { x: 10.0, y: 0.0, z: -10.0 }, { x: 10.0, y: 0.0, z: 10.0 }, { x: -10.0, y: 0.0, z: 10.0 }],
	triangles: [0, 2, 1, 0, 3, 2],
}

# A quarter turn about z: local y points to world -x.
side : Quat.Quat
side = { x: 0.0, y: 0.0, z: 0.70710677, w: 0.70710677 }

# Sphere and sphere: overlap, a gap within the margin, apart, and the order of a and b.
expect one(cs(ball, at(0.0, 0.0, 0.0), none, ball, at(1.5, 0.0, 0.0), none), at(0.75, 0.0, 0.0), ex, 0.5)
expect one(cs(ball, at(0.0, 0.0, 0.0), none, ball, at(2.01, 0.0, 0.0), none), at(1.005, 0.0, 0.0), ex, -0.01)
expect cs(ball, at(0.0, 0.0, 0.0), none, ball, at(2.03, 0.0, 0.0), none) == []
expect one(cs(ball, at(1.5, 0.0, 0.0), none, ball, at(0.0, 0.0, 0.0), none), at(0.75, 0.0, 0.0), Vec3.neg(ex), 0.5)

# Sphere and box: from outside a face, at a corner, from inside; the normal goes from a to b.
expect one(cs(ball, at(0.0, 1.5, 0.0), none, cube, at(0.0, 0.0, 0.0), none), at(0.0, 1.0, 0.0), Vec3.neg(ey), 0.5)
expect one(cs(cube, at(0.0, 0.0, 0.0), none, ball, at(0.0, 1.5, 0.0), none), at(0.0, 1.0, 0.0), ey, 0.5)
expect one(cs(ball, at(0.0, 0.5, 0.0), none, cube, at(0.0, 0.0, 0.0), none), at(0.0, 1.0, 0.0), Vec3.neg(ey), 1.5)
expect {
	got = cs(cube, at(0.0, 0.0, 0.0), none, ball, at(1.5, 1.5, 0.0), none)
	d = Math.sqrt(0.5)
	one(got, at(1.0, 1.0, 0.0), Vec3.normalize(at(1.0, 1.0, 0.0)), 1.0 - d)
}
expect cs(ball, at(0.0, 3.1, 0.0), none, cube, at(0.0, 0.0, 0.0), none) == []
# A turned box reaches 1 along its turned axes.
expect one(cs(Box({ hx: 1.0, hy: 3.0, hz: 1.0 }), at(0.0, 0.0, 0.0), side, ball, at(-3.5, 0.0, 0.0), none), at(-3.0, 0.0, 0.0), Vec3.neg(ex), 0.5)

# Sphere and capsule: the axis is the local y.
expect one(cs(ball, at(1.0, 1.0, 0.0), none, pill, at(0.0, 0.0, 0.0), none), at(0.25, 1.0, 0.0), Vec3.neg(ex), 0.5)
expect one(cs(ball, at(0.0, 2.5, 0.0), none, pill, at(0.0, 0.0, 0.0), none), at(0.0, 1.5, 0.0), Vec3.neg(ey), 0.0)
expect one(cs(pill, at(0.0, 0.0, 0.0), side, ball, at(-2.0, 0.0, 0.0), none), at(-1.25, 0.0, 0.0), Vec3.neg(ex), 0.5)
expect one(cs(pill, at(0.0, 0.0, 0.0), none, ball, at(1.0, 1.0, 0.0), none), at(0.25, 1.0, 0.0), ex, 0.5)

# Capsule and capsule: crossed, and side by side.
expect one(cs(pill, at(0.0, 0.0, 0.0), none, pill, at(0.0, 0.0, 0.8), side), at(0.0, 0.0, 0.4), ez, 0.2)
expect one(cs(pill, at(0.0, 0.0, 0.0), none, pill, at(0.9, 0.5, 0.0), none), at(0.45, -0.5, 0.0), ex, 0.1)

# Capsule and box: lying on the box gives a contact at each end and one in the middle.
expect deep(depths(cs(pill, at(0.0, 1.4, 0.0), side, cube, at(0.0, 0.0, 0.0), none), Vec3.neg(ey)), [0.1, 0.1, 0.1])
expect deep(depths(cs(cube, at(0.0, 0.0, 0.0), none, pill, at(0.0, 1.4, 0.0), side), ey), [0.1, 0.1, 0.1])
# Standing on the box: one contact at the lower end.
expect one(cs(pill, at(0.0, 2.4, 0.0), none, cube, at(0.0, 0.0, 0.0), none), at(0.0, 1.0, 0.0), Vec3.neg(ey), 0.1)
# Lying across a thin box, with both ends off it: the middle point.
expect one(cs(pill, at(0.0, 0.4, 0.0), side, Box({ hx: 0.1, hy: 0.1, hz: 1.0 }), at(0.0, 0.0, 0.0), none), at(0.0, 0.1, 0.0), Vec3.neg(ey), 0.2)

# Box and box: resting face on face gives the 4 lower corners of the upper box; a gap within
# the margin gives 4 too.
expect {
	got = cs(Box({ hx: 5.0, hy: 1.0, hz: 5.0 }), at(0.0, 0.0, 0.0), none, cube, at(0.0, 1.9, 0.0), none)
	deep(depths(got, ey), [0.1, 0.1, 0.1, 0.1]) and got.all(|c| near(c.point.y, 0.9))
}
# The small box below the large one: the face of the large box, clipped to the small one.
expect {
	got = cs(cube, at(0.0, 0.0, 0.0), none, Box({ hx: 5.0, hy: 1.0, hz: 5.0 }), at(0.0, 1.9, 0.0), none)
	deep(depths(got, ey), [0.1, 0.1, 0.1, 0.1]) and got.all(|c| near(c.point.y, 0.9) and near(c.point.x.abs(), 1.0) and near(c.point.z.abs(), 1.0))
}
expect cs(cube, at(0.0, 0.0, 0.0), none, cube, at(0.0, 2.1, 0.0), none) == []
expect deep(depths(cs(cube, at(0.0, 0.0, 0.0), none, cube, at(2.01, 0.0, 0.0), none), ex), [-0.01, -0.01, -0.01, -0.01])
# A box turned 45 degrees about y on another box: the separating axis is the up axis.
expect {
	turn = { x: 0.0, y: 0.38268343, z: 0.0, w: 0.9238795 }
	got = cs(cube, at(0.0, 0.0, 0.0), none, cube, at(0.0, 1.95, 0.0), turn)
	got.len() >= 4 and got.all(|c| same(c.normal, ey) and near(c.depth, 0.05))
}
# Edge on edge: no corner is in the other box, so one point between the supports.
expect {
	turn_z = { x: 0.0, y: 0.0, z: 0.38268343, w: 0.9238795 }
	turn_x = { x: 0.38268343, y: 0.0, z: 0.0, w: 0.9238795 }
	got = cs(cube, at(0.0, 0.0, 0.0), turn_z, cube, at(0.0, 2.8, 0.0), turn_x)
	match got {
		[c] => same(c.normal, ey) and near(c.depth, 2.0 * 1.4142135 - 2.8) and near(c.point.y, 1.4)
		_ => False
	}
}

# Meshes: a sphere, a capsule and a box on the floor; a mesh that is not in the table.
expect one(cs(Mesh(3), at(0.0, 0.0, 0.0), none, ball, at(1.0, 0.9, 2.0), none), at(1.0, 0.0, 2.0), ey, 0.1)
expect one(cs(ball, at(1.0, 0.9, 2.0), none, Mesh(3), at(0.0, 0.0, 0.0), none), at(1.0, 0.0, 2.0), Vec3.neg(ey), 0.1)
expect one(cs(Mesh(3), at(0.0, 1.0, 0.0), none, ball, at(1.0, 1.9, 2.0), none), at(1.0, 1.0, 2.0), ey, 0.1)
expect cs(Mesh(3), at(0.0, 0.0, 0.0), none, ball, at(1.0, 1.1, 2.0), none) == []
expect cs(Mesh(4), at(0.0, 0.0, 0.0), none, ball, at(1.0, 0.5, 2.0), none) == []
expect cs(Mesh(3), at(0.0, 0.0, 0.0), none, Mesh(3), at(0.0, 0.0, 0.0), none) == []
expect cs(Hull(1), at(0.0, 0.0, 0.0), none, ball, at(0.0, 0.0, 0.0), none) == []
expect cs(ball, at(0.0, 0.0, 0.0), none, Hull(1), at(0.0, 0.0, 0.0), none) == []
expect depths(cs(Mesh(3), at(0.0, 0.0, 0.0), none, pill, at(0.0, 0.4, 3.0), side), ey).all(|d| near(d, 0.1))
expect {
	got = cs(Mesh(3), at(0.0, 0.0, 0.0), none, cube, at(2.0, 0.95, -4.0), none)
	got.len() == 4 and depths(got, ey).all(|d| near(d, 0.05))
}
# A mesh turned upside down faces down; a sphere below it is pushed down.
expect {
	flip = { x: 1.0, y: 0.0, z: 0.0, w: 0.0 }
	one(cs(Mesh(3), at(0.0, 0.0, 0.0), flip, ball, at(1.0, -0.9, 2.0), none), at(1.0, 0.0, 2.0), Vec3.neg(ey), 0.1)
}

# Bounds: a turned box, a lying capsule, the floor mesh.
expect {
	(lo, hi) = Collide.bounds([], Box({ hx: 1.0, hy: 3.0, hz: 2.0 }), at(1.0, 0.0, 0.0), side)
	same(lo, at(-2.0, -1.0, -2.0)) and same(hi, at(4.0, 1.0, 2.0))
}
expect {
	(lo, hi) = Collide.bounds([], pill, at(0.0, 0.0, 0.0), side)
	same(lo, at(-1.5, -0.5, -0.5)) and same(hi, at(1.5, 0.5, 0.5))
}
expect Collide.bounds(Mesh.table([floor]), Mesh(3), at(0.0, 1.0, 0.0), none) == (at(-10.0, 1.0, -10.0), at(10.0, 1.0, 10.0))
expect Collide.bounds([], Mesh(3), at(0.0, 1.0, 0.0), none) == (at(0.0, 1.0, 0.0), at(0.0, 1.0, 0.0))

# The closest points of two segments, parallel ones included.
expect {
	(a, b) = closest_of_segments(at(0.0, 0.0, 0.0), at(2.0, 0.0, 0.0), at(1.0, 1.0, -1.0), at(1.0, 1.0, 1.0))
	same(a, at(1.0, 0.0, 0.0)) and same(b, at(1.0, 1.0, 0.0))
}
expect {
	(a, b) = closest_of_segments(at(0.0, 0.0, 0.0), at(2.0, 0.0, 0.0), at(3.0, 1.0, 0.0), at(5.0, 1.0, 0.0))
	same(a, at(2.0, 0.0, 0.0)) and same(b, at(3.0, 1.0, 0.0))
}
expect closest_on_triangle(at(5.0, 1.0, 5.0), at(0.0, 0.0, 0.0), at(1.0, 0.0, 0.0), at(0.0, 0.0, 1.0)) == at(0.5, 0.0, 0.5)
expect closest_on_triangle(at(-1.0, 1.0, -1.0), at(0.0, 0.0, 0.0), at(1.0, 0.0, 0.0), at(0.0, 0.0, 1.0)) == at(0.0, 0.0, 0.0)
expect same(closest_on_triangle(at(0.2, 1.0, 0.2), at(0.0, 0.0, 0.0), at(1.0, 0.0, 0.0), at(0.0, 0.0, 1.0)), at(0.2, 0.0, 0.2))

# Clipping: a box across the edge of another gives the polygon of their overlap: two corners
# of the upper box and two points where its edges cross the side of the lower box.
expect {
	got = cs(cube, at(0.0, 0.0, 0.0), none, cube, at(1.5, 1.9, 0.0), none)
	xs = got.map(|c| c.point.x)
	got.len() == 4 and xs.all(|x| near(x, 0.5) or near(x, 1.02)) and xs.keep_if(|x| near(x, 0.5)).len() == 2 and deep(depths(got, ey), [0.1, 0.1, 0.1, 0.1])
}

# The normal goes from a to b also when b is below a.
expect deep(depths(cs(cube, at(0.0, 0.0, 0.0), none, cube, at(0.0, -1.9, 0.0), none), Vec3.neg(ey)), [0.1, 0.1, 0.1, 0.1])

# A sphere with its centre inside a box: the depth is the radius plus the distance to the face.
expect deep(depths(cs(Sphere({ r: 0.5 }), at(0.8, 0.0, 0.0), none, cube, at(0.0, 0.0, 0.0), none), Vec3.neg(ex)), [0.7])
