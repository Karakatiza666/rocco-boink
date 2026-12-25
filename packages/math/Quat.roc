import Math
import Vec3

## Ported from rocco `packages/linalg/Quat.roc`.
## Copyright (c) 2026 Braeden Foster, UPL-1.0 (see ../LICENSE and ../NOTICE).
##
## Rotations as unit quaternions. Angles are in radians. The trigonometry and the roots come
## from `Math`, so the results are the same bits on every target.
Quat := [].{

	## A rotation as a unit quaternion.
	Quat : { x : F32, y : F32, z : F32, w : F32 }

	## No rotation.
	identity : Quat.Quat
	identity = { x: 0.0, y: 0.0, z: 0.0, w: 1.0 }

	## A turn of `yaw` about `+y`, so `+z` goes to (sin, 0, cos).
	from_yaw : F32 -> Quat.Quat
	from_yaw = |yaw| from_axis_angle({ x: 0.0, y: 1.0, z: 0.0 }, yaw)

	## A turn of `angle` about `axis`. The axis need not be unit length.
	from_axis_angle : Vec3.Vec3, F32 -> Quat.Quat
	from_axis_angle = |axis, angle| {
		half = angle / 2.0
		s = Math.sin(half)
		n = Vec3.normalize(axis)
		{ x: n.x * s, y: n.y * s, z: n.z * s, w: Math.cos(half) }
	}

	# The Hamilton product.
	## The two turns as one. The result applies `b` first, then `a`.
	mul : Quat.Quat, Quat.Quat -> Quat.Quat
	mul = |a, b| {
		x: a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
		y: a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
		z: a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w,
		w: a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
	}

	## The turn that undoes `q`. `q` must be unit length.
	conjugate : Quat.Quat -> Quat.Quat
	conjugate = |q| { x: -q.x, y: -q.y, z: -q.z, w: q.w }

	## The shortest turn that sends `a` to `b`. Both must be unit length.
	between : Vec3.Vec3, Vec3.Vec3 -> Quat.Quat
	between = |a, b| {
		w = 1.0 + Vec3.dot(a, b)
		if w < 0.000001 {
			side = if a.x.abs() < 0.9 {
				{ x: 1.0, y: 0.0, z: 0.0 }
			} else {
				{ x: 0.0, y: 0.0, z: 1.0 }
			}
			axis = Vec3.normalize(Vec3.cross(a, side))
			{ x: axis.x, y: axis.y, z: axis.z, w: 0.0 }
		} else {
			c = Vec3.cross(a, b)
			inverse_length = 1.0 / Math.sqrt(c.x * c.x + c.y * c.y + c.z * c.z + w * w)
			{ x: c.x * inverse_length, y: c.y * inverse_length, z: c.z * inverse_length, w: w * inverse_length }
		}
	}

	## The sum of the products of the four parts.
	dot : Quat.Quat, Quat.Quat -> F32
	dot = |a, b| a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w

	## The quaternion scaled to length 1. Use it after many steps of `mul`, to remove the drift.
	## Zero gives `identity`.
	normalize : Quat.Quat -> Quat.Quat
	normalize = |q| {
		len = Math.sqrt(dot(q, q))
		if len == 0.0 {
			identity
		} else {
			s = 1.0 / len
			{ x: q.x * s, y: q.y * s, z: q.z * s, w: q.w * s }
		}
	}

	## Turns `v` by `q`. `q` must be unit length.
	rotate : Vec3.Vec3, Quat.Quat -> Vec3.Vec3
	rotate = |v, q| {
		u = { x: q.x, y: q.y, z: q.z }
		t = Vec3.scale(Vec3.cross(u, v), 2.0)
		Vec3.add(v, Vec3.add(Vec3.scale(t, q.w), Vec3.cross(u, t)))
	}
}

pi : F32
pi = 3.1415927

near : Vec3.Vec3, Vec3.Vec3 -> Bool
near = |a, b| Vec3.length(Vec3.sub(a, b)) < 0.0001

expect {
	v = { x: 1.0, y: 2.0, z: 3.0 }
	Quat.rotate(v, Quat.identity) == v
}

# Turning +z a quarter turn about +y gives +x.
expect near(Quat.rotate({ x: 0.0, y: 0.0, z: 1.0 }, Quat.from_yaw(pi / 2.0)), { x: 1.0, y: 0.0, z: 0.0 })

# The axis need not be unit length.
expect near(Quat.rotate({ x: 1.0, y: 0.0, z: 0.0 }, Quat.from_axis_angle({ x: 0.0, y: 0.0, z: 2.0 }, pi / 2.0)), { x: 0.0, y: 1.0, z: 0.0 })

# mul(a, b) applies b first. b turns +z to +x and a, about +x, keeps it.
# The other order sends +z to -y.
expect {
	a = Quat.from_axis_angle({ x: 1.0, y: 0.0, z: 0.0 }, pi / 2.0)
	b = Quat.from_yaw(pi / 2.0)
	near(Quat.rotate({ x: 0.0, y: 0.0, z: 1.0 }, Quat.mul(a, b)), { x: 1.0, y: 0.0, z: 0.0 })
}

# rotate matches the closed-form turn about +y.
expect {
	v = { x: 1.0, y: 2.0, z: 3.0 }
	yaw = 0.7
	c = Math.cos(yaw)
	s = Math.sin(yaw)
	near(Quat.rotate(v, Quat.from_yaw(yaw)), { x: v.x * c + v.z * s, y: v.y, z: v.z * c - v.x * s })
}

# The conjugate undoes the turn.
expect {
	q = Quat.from_axis_angle({ x: 1.0, y: 2.0, z: 3.0 }, 0.8)
	v = { x: 0.3, y: -1.0, z: 2.0 }
	near(Quat.rotate(Quat.rotate(v, q), Quat.conjugate(q)), v)
}

expect near(Quat.rotate({ x: 0.0, y: 1.0, z: 0.0 }, Quat.between({ x: 0.0, y: 1.0, z: 0.0 }, { x: 0.0, y: 0.0, z: -1.0 })), { x: 0.0, y: 0.0, z: -1.0 })

expect Quat.between({ x: 0.0, y: 1.0, z: 0.0 }, { x: 0.0, y: 1.0, z: 0.0 }) == Quat.identity

## The turn is unit length and sends a to b, off every axis.
expect {
	a = Vec3.normalize({ x: 1.0, y: 2.0, z: 3.0 })
	b = Vec3.normalize({ x: -2.0, y: 0.5, z: 1.0 })
	turn = Quat.between(a, b)
	length_squared = turn.x * turn.x + turn.y * turn.y + turn.z * turn.z + turn.w * turn.w
	actual =
		\\unit length: ${Str.inspect((length_squared - 1.0).abs() < 0.0001)}
		\\sends a to b: ${Str.inspect(near(Quat.rotate(a, turn), b))}
	expected =
		\\unit length: True
		\\sends a to b: True
	actual == expected
}

# Opposite vectors have no single axis. Any half turn that sends a to b will do.
expect {
	a = { x: 0.0, y: 1.0, z: 0.0 }
	near(Quat.rotate(a, Quat.between(a, Vec3.neg(a))), Vec3.neg(a))
}

expect {
	a = { x: 1.0, y: 0.0, z: 0.0 }
	near(Quat.rotate(a, Quat.between(a, Vec3.neg(a))), Vec3.neg(a))
}

expect Quat.dot({ x: 1.0, y: 2.0, z: 3.0, w: 4.0 }, { x: 5.0, y: 6.0, z: 7.0, w: 8.0 }) == 70.0

expect Quat.normalize({ x: 0.0, y: 0.0, z: 3.0, w: 4.0 }) == { x: 0.0, y: 0.0, z: 0.6, w: 0.8 }

expect Quat.normalize({ x: 0.0, y: 0.0, z: 0.0, w: 0.0 }) == Quat.identity
