## A ray and a sphere against one shape at a pose: pure, for queries on the main thread.
## `Hull` and `Mesh` have no geometry here, so nothing hits them.
import math.Math
import math.Quat
import math.Vec3
import Phys

Cast :: [].{

	## `t`: the distance along the ray, or from the centre of the sphere to the surface (0 when
	## the centre is inside). `normal`: out of the shape.
	Hit : [Miss, Hit({ t : F32, point : Vec3.Vec3, normal : Vec3.Vec3 })]

	## A ray from `origin` along the unit vector `dir`, up to `len`. A shape that holds the
	## origin is not hit, so the ray of a body does not hit the body itself.
	ray : Phys.Shape, Phys.Pose, Vec3.Vec3, Vec3.Vec3, F32 -> Cast.Hit
	ray = |shape, pose, origin, dir, len| {
		turn = { x: pose.qx, y: pose.qy, z: pose.qz, w: pose.qw }
		back = Quat.conjugate(turn)
		o = Quat.rotate(Vec3.sub(origin, { x: pose.x, y: pose.y, z: pose.z }), back)
		d = Quat.rotate(dir, back)
		local =
			match shape {
				Sphere(s) => ray_sphere(o, d, { x: 0.0, y: 0.0, z: 0.0 }, s.r)
				Box(s) => ray_box(o, d, { x: s.hx, y: s.hy, z: s.hz })
				Capsule(s) => ray_capsule(o, d, s.r, s.half)
				Hull(_) => NoHit
				Mesh(_) => NoHit
			}
		match local {
			At(h) =>
				if h.t > len {
					Miss
				} else {
					Hit({ t: h.t, point: Vec3.add(origin, Vec3.scale(dir, h.t)), normal: Quat.rotate(h.normal, turn) })
				}
			NoHit => Miss
		}
	}

	## The nearest point of the shape to `center`, when it is within `r`.
	overlap : Phys.Shape, Phys.Pose, Vec3.Vec3, F32 -> Cast.Hit
	overlap = |shape, pose, center, r| {
		turn = { x: pose.qx, y: pose.qy, z: pose.qz, w: pose.qw }
		pos = { x: pose.x, y: pose.y, z: pose.z }
		c = Quat.rotate(Vec3.sub(center, pos), Quat.conjugate(turn))
		# (the point of the core of the shape, the radius around the core)
		core =
			match shape {
				Sphere(s) => Core({ x: 0.0, y: 0.0, z: 0.0 }, s.r)
				Box(s) => Core({ x: clamp(c.x, s.hx), y: clamp(c.y, s.hy), z: clamp(c.z, s.hz) }, 0.0)
				Capsule(s) => Core({ x: 0.0, y: clamp(c.y, s.half), z: 0.0 }, s.r)
				Hull(_) => NoCore
				Mesh(_) => NoCore
			}
		match core {
			NoCore => Miss
			Core(p, radius) => {
				away = Vec3.sub(c, p)
				gap = Vec3.length(away) - radius
				if gap > r {
					Miss
				} else {
					n = Vec3.normalize(away)
					surface = if (gap > 0.0) Vec3.add(p, Vec3.scale(n, radius)) else c
					Hit({ t: gap.max(0.0), point: Vec3.add(pos, Quat.rotate(surface, turn)), normal: Quat.rotate(n, turn) })
				}
			}
		}
	}
}

clamp : F32, F32 -> F32
clamp = |x, h| x.max(-h).min(h)

Local : [NoHit, At({ t : F32, normal : Vec3.Vec3 })]

nearer : Local, Local -> Local
nearer = |a, b|
	match (a, b) {
		(At(x), At(y)) => if (y.t < x.t) b else a
		(At(_), NoHit) => a
		(NoHit, _) => b
	}

ray_sphere : Vec3.Vec3, Vec3.Vec3, Vec3.Vec3, F32 -> Local
ray_sphere = |o, d, center, r| {
	m = Vec3.sub(o, center)
	b = Vec3.dot(m, d)
	c = Vec3.dot(m, m) - r * r
	disc = b * b - c
	if c <= 0.0 or b > 0.0 or disc < 0.0 {
		NoHit
	} else {
		t = -b - Math.sqrt(disc)
		At({ t, normal: Vec3.normalize(Vec3.add(m, Vec3.scale(d, t))) })
	}
}

# One slab: the entry and exit distances of the planes at -h and h on one axis.
slab : F32, F32, F32 -> [Outside, Span(F32, F32)]
slab = |o, d, h|
	if d == 0.0 {
		if (o.abs() > h) Outside else Span(-F32.infinity, F32.infinity)
	} else {
		a = (-h - o) / d
		b = (h - o) / d
		Span(a.min(b), a.max(b))
	}

ray_box : Vec3.Vec3, Vec3.Vec3, Vec3.Vec3 -> Local
ray_box = |o, d, h|
	match (slab(o.x, d.x, h.x), slab(o.y, d.y, h.y), slab(o.z, d.z, h.z)) {
		(Span(x0, x1), Span(y0, y1), Span(z0, z1)) => {
			enter = x0.max(y0).max(z0)
			exit = x1.min(y1).min(z1)
			if enter > exit or enter < 0.0 {
				NoHit
			} else {
				normal =
					if enter == x0 {
						{ x: if (d.x > 0.0) -1.0 else 1.0, y: 0.0, z: 0.0 }
					} else if enter == y0 {
						{ x: 0.0, y: if (d.y > 0.0) -1.0 else 1.0, z: 0.0 }
					} else {
						{ x: 0.0, y: 0.0, z: if (d.z > 0.0) -1.0 else 1.0 }
					}
				At({ t: enter, normal })
			}
		}
		_ => NoHit
	}

# The side of the cylinder between the cap centres, then the two cap spheres.
ray_capsule : Vec3.Vec3, Vec3.Vec3, F32, F32 -> Local
ray_capsule = |o, d, r, half| {
	to_axis = Vec3.sub(o, { x: 0.0, y: clamp(o.y, half), z: 0.0 })
	if Vec3.dot(to_axis, to_axis) <= r * r {
		NoHit
	} else {
		a = d.x * d.x + d.z * d.z
		b = o.x * d.x + o.z * d.z
		c = o.x * o.x + o.z * o.z - r * r
		disc = b * b - a * c
		side =
			if a == 0.0 or disc < 0.0 {
				NoHit
			} else {
				t = (-b - Math.sqrt(disc)) / a
				y = o.y + t * d.y
				if t < 0.0 or y.abs() > half {
					NoHit
				} else {
					At({ t, normal: Vec3.normalize({ x: o.x + t * d.x, y: 0.0, z: o.z + t * d.z }) })
				}
			}
		top = ray_sphere(o, d, { x: 0.0, y: half, z: 0.0 }, r)
		bottom = ray_sphere(o, d, { x: 0.0, y: -half, z: 0.0 }, r)
		nearer(side, nearer(top, bottom))
	}
}

# Tests.

at : F32, F32, F32 -> Phys.Pose
at = |x, y, z| { ..Phys.identity, x, y, z }

v3 : F32, F32, F32 -> Vec3.Vec3
v3 = |x, y, z| { x, y, z }

close : Vec3.Vec3, Vec3.Vec3 -> Bool
close = |a, b| Vec3.length(Vec3.sub(a, b)) < 0.0001

is_hit : Cast.Hit, F32, Vec3.Vec3, Vec3.Vec3 -> Bool
is_hit = |got, t, point, normal|
	match got {
		Hit(h) => (h.t - t).abs() < 0.0001 and close(h.point, point) and close(h.normal, normal)
		Miss => False
	}

# A quarter turn about z: the local y axis points to world -x.
on_side : F32, F32, F32 -> Phys.Pose
on_side = |x, y, z| { ..at(x, y, z), qz: 0.70710677, qw: 0.70710677 }

ball : Phys.Shape
ball = Sphere({ r: 1.0 })

block : Phys.Shape
block = Box({ hx: 1.0, hy: 2.0, hz: 3.0 })

pill : Phys.Shape
pill = Capsule({ r: 1.0, half: 2.0 })

ahead : Vec3.Vec3
ahead = v3(0.0, 0.0, 1.0)

expect is_hit(Cast.ray(ball, at(0.0, 0.0, 5.0), v3(0.0, 0.0, 0.0), ahead, 10.0), 4.0, v3(0.0, 0.0, 4.0), v3(0.0, 0.0, -1.0))
# Too short, behind, beside, and from inside.
expect Cast.ray(ball, at(0.0, 0.0, 5.0), v3(0.0, 0.0, 0.0), ahead, 3.9) == Miss
expect Cast.ray(ball, at(0.0, 0.0, -5.0), v3(0.0, 0.0, 0.0), ahead, 10.0) == Miss
expect Cast.ray(ball, at(2.0, 0.0, 5.0), v3(0.0, 0.0, 0.0), ahead, 10.0) == Miss
expect Cast.ray(ball, at(0.0, 0.0, 0.5), v3(0.0, 0.0, 0.0), ahead, 10.0) == Miss

expect is_hit(Cast.ray(block, at(0.0, 0.0, 5.0), v3(0.0, 0.0, 0.0), ahead, 10.0), 2.0, v3(0.0, 0.0, 2.0), v3(0.0, 0.0, -1.0))
expect is_hit(Cast.ray(block, at(0.0, 0.0, 0.0), v3(5.0, 0.0, 0.0), v3(-1.0, 0.0, 0.0), 10.0), 4.0, v3(1.0, 0.0, 0.0), v3(1.0, 0.0, 0.0))
expect is_hit(Cast.ray(block, at(0.0, 0.0, 0.0), v3(0.0, -5.0, 0.0), v3(0.0, 1.0, 0.0), 10.0), 3.0, v3(0.0, -2.0, 0.0), v3(0.0, -1.0, 0.0))
expect Cast.ray(block, at(0.0, 0.0, 5.0), v3(1.5, 0.0, 0.0), ahead, 10.0) == Miss
expect Cast.ray(block, at(0.0, 0.0, 0.0), v3(0.0, 0.0, 0.0), ahead, 10.0) == Miss
expect Cast.ray(block, at(0.0, 0.0, -9.0), v3(0.0, 0.0, 0.0), ahead, 20.0) == Miss
# Turned on its side, the box reaches 2 along x.
expect is_hit(Cast.ray(block, on_side(0.0, 0.0, 0.0), v3(5.0, 0.0, 0.0), v3(-1.0, 0.0, 0.0), 10.0), 3.0, v3(2.0, 0.0, 0.0), v3(1.0, 0.0, 0.0))

# Capsule: the side, the top cap, the bottom cap, past the end and from inside.
expect is_hit(Cast.ray(pill, at(0.0, 0.0, 5.0), v3(0.0, 1.5, 0.0), ahead, 10.0), 4.0, v3(0.0, 1.5, 4.0), v3(0.0, 0.0, -1.0))
expect is_hit(Cast.ray(pill, at(0.0, 0.0, 0.0), v3(0.0, 9.0, 0.0), v3(0.0, -1.0, 0.0), 10.0), 6.0, v3(0.0, 3.0, 0.0), v3(0.0, 1.0, 0.0))
expect is_hit(Cast.ray(pill, at(0.0, 0.0, 0.0), v3(0.0, -9.0, 0.0), v3(0.0, 1.0, 0.0), 10.0), 6.0, v3(0.0, -3.0, 0.0), v3(0.0, -1.0, 0.0))
expect Cast.ray(pill, at(0.0, 0.0, 5.0), v3(0.0, 3.5, 0.0), ahead, 10.0) == Miss
expect Cast.ray(pill, at(0.0, 0.0, 0.0), v3(0.0, 2.5, 0.0), ahead, 10.0) == Miss
expect is_hit(Cast.ray(pill, on_side(0.0, 0.0, 0.0), v3(9.0, 0.0, 0.0), v3(-1.0, 0.0, 0.0), 10.0), 6.0, v3(3.0, 0.0, 0.0), v3(1.0, 0.0, 0.0))

expect Cast.ray(Hull(1), at(0.0, 0.0, 5.0), v3(0.0, 0.0, 0.0), ahead, 10.0) == Miss
expect Cast.overlap(Mesh(1), at(0.0, 0.0, 0.0), v3(0.0, 0.0, 0.0), 10.0) == Miss

expect is_hit(Cast.overlap(ball, at(0.0, 0.0, 0.0), v3(3.0, 0.0, 0.0), 2.5), 2.0, v3(1.0, 0.0, 0.0), v3(1.0, 0.0, 0.0))
expect Cast.overlap(ball, at(0.0, 0.0, 0.0), v3(3.0, 0.0, 0.0), 1.9) == Miss
expect is_hit(Cast.overlap(block, at(0.0, 0.0, 0.0), v3(0.0, 4.0, 0.0), 2.0), 2.0, v3(0.0, 2.0, 0.0), v3(0.0, 1.0, 0.0))
expect is_hit(Cast.overlap(block, on_side(10.0, 0.0, 0.0), v3(14.0, 0.0, 0.0), 2.0), 2.0, v3(12.0, 0.0, 0.0), v3(1.0, 0.0, 0.0))
expect is_hit(Cast.overlap(pill, at(0.0, 0.0, 0.0), v3(3.0, 1.0, 0.0), 2.0), 2.0, v3(1.0, 1.0, 0.0), v3(1.0, 0.0, 0.0))
# The centre inside the shape.
expect is_hit(Cast.overlap(ball, at(0.0, 0.0, 0.0), v3(0.5, 0.0, 0.0), 0.1), 0.0, v3(0.5, 0.0, 0.0), v3(1.0, 0.0, 0.0))
