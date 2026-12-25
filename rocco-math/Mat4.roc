import Math
import Pose
import Quat
import Vec3
import Vec4

## 4 by 4 matrices of `F32`, column-major as WGSL `mat4x4f` reads them. A vector is a column, so
## `mul(a, b)` applies `b` first. Views are right-handed: the camera looks along its own `-z`,
## `+x` is right and `+y` is up. Depth is 0 to 1, as in WebGPU. Each function has a fixed order
## of operations, so the results are the same bits on every target.
Mat4 := [].{

	## The four columns. The translation is in `c3`.
	Mat4 : { c0 : Vec4.Vec4, c1 : Vec4.Vec4, c2 : Vec4.Vec4, c3 : Vec4.Vec4 }

	## Changes nothing.
	identity : Mat4.Mat4
	identity = {
		c0: { x: 1.0, y: 0.0, z: 0.0, w: 0.0 },
		c1: { x: 0.0, y: 1.0, z: 0.0, w: 0.0 },
		c2: { x: 0.0, y: 0.0, z: 1.0, w: 0.0 },
		c3: { x: 0.0, y: 0.0, z: 0.0, w: 1.0 },
	}

	## `m * v`.
	mul_vec : Mat4.Mat4, Vec4.Vec4 -> Vec4.Vec4
	mul_vec = |m, v|
		Vec4.add(Vec4.add(Vec4.add(Vec4.scale(m.c0, v.x), Vec4.scale(m.c1, v.y)), Vec4.scale(m.c2, v.z)), Vec4.scale(m.c3, v.w))

	## `a * b`: the result applies `b` first, then `a`.
	mul : Mat4.Mat4, Mat4.Mat4 -> Mat4.Mat4
	mul = |a, b| { c0: mul_vec(a, b.c0), c1: mul_vec(a, b.c1), c2: mul_vec(a, b.c2), c3: mul_vec(a, b.c3) }

	## Rows become columns.
	transpose : Mat4.Mat4 -> Mat4.Mat4
	transpose = |m| {
		c0: { x: m.c0.x, y: m.c1.x, z: m.c2.x, w: m.c3.x },
		c1: { x: m.c0.y, y: m.c1.y, z: m.c2.y, w: m.c3.y },
		c2: { x: m.c0.z, y: m.c1.z, z: m.c2.z, w: m.c3.z },
		c3: { x: m.c0.w, y: m.c1.w, z: m.c2.w, w: m.c3.w },
	}

	## Moves a point by `m`, a matrix with no projection (last row 0 0 0 1).
	transform_point : Mat4.Mat4, Vec3.Vec3 -> Vec3.Vec3
	transform_point = |m, p| {
		out = mul_vec(m, { x: p.x, y: p.y, z: p.z, w: 1.0 })
		{ x: out.x, y: out.y, z: out.z }
	}

	## Turns and scales a direction by `m`, without the translation.
	transform_dir : Mat4.Mat4, Vec3.Vec3 -> Vec3.Vec3
	transform_dir = |m, d| {
		out = mul_vec(m, { x: d.x, y: d.y, z: d.z, w: 0.0 })
		{ x: out.x, y: out.y, z: out.z }
	}

	## A move by `t`.
	translation : Vec3.Vec3 -> Mat4.Mat4
	translation = |t| { ..identity, c3: { x: t.x, y: t.y, z: t.z, w: 1.0 } }

	## A scale of each axis.
	scaling : Vec3.Vec3 -> Mat4.Mat4
	scaling = |s| {
		c0: { x: s.x, y: 0.0, z: 0.0, w: 0.0 },
		c1: { x: 0.0, y: s.y, z: 0.0, w: 0.0 },
		c2: { x: 0.0, y: 0.0, z: s.z, w: 0.0 },
		c3: { x: 0.0, y: 0.0, z: 0.0, w: 1.0 },
	}

	## The turn of `q`, which must be unit length.
	from_quat : Quat.Quat -> Mat4.Mat4
	from_quat = |q| {
		xx = q.x * q.x
		yy = q.y * q.y
		zz = q.z * q.z
		xy = q.x * q.y
		xz = q.x * q.z
		yz = q.y * q.z
		wx = q.w * q.x
		wy = q.w * q.y
		wz = q.w * q.z
		{
			c0: { x: 1.0 - 2.0 * (yy + zz), y: 2.0 * (xy + wz), z: 2.0 * (xz - wy), w: 0.0 },
			c1: { x: 2.0 * (xy - wz), y: 1.0 - 2.0 * (xx + zz), z: 2.0 * (yz + wx), w: 0.0 },
			c2: { x: 2.0 * (xz + wy), y: 2.0 * (yz - wx), z: 1.0 - 2.0 * (xx + yy), w: 0.0 },
			c3: { x: 0.0, y: 0.0, z: 0.0, w: 1.0 },
		}
	}

	## The model matrix of a `Pose`: the turn, then the move.
	from_pose : Pose.Pose -> Mat4.Mat4
	from_pose = |{ pos, rot }| { ..from_quat(rot), c3: { x: pos.x, y: pos.y, z: pos.z, w: 1.0 } }

	## The inverse of a turn and a move (no scale, no projection), at much less cost than a
	## general inverse.
	inverse_rigid : Mat4.Mat4 -> Mat4.Mat4
	inverse_rigid = |m| {
		t = { x: m.c3.x, y: m.c3.y, z: m.c3.z }
		x = { x: m.c0.x, y: m.c0.y, z: m.c0.z }
		y = { x: m.c1.x, y: m.c1.y, z: m.c1.z }
		z = { x: m.c2.x, y: m.c2.y, z: m.c2.z }
		basis_view(x, y, z, t)
	}

	## The view matrix of a camera at `eye` that looks at `target`, with `up` toward the top of
	## the picture. `eye` and `target` must differ. An `up` along the line of sight is replaced
	## by `+z`, or `+x` for a line of sight along `z`.
	look_at : Vec3.Vec3, Vec3.Vec3, Vec3.Vec3 -> Mat4.Mat4
	look_at = |eye, target, up| {
		forward = Vec3.normalize(Vec3.sub(target, eye))
		side = Vec3.cross(forward, up)
		right =
			if Vec3.dot(side, side) > 0.000001 {
				Vec3.normalize(side)
			} else if forward.z.abs() < 0.9 {
				Vec3.normalize(Vec3.cross(forward, { x: 0.0, y: 0.0, z: 1.0 }))
			} else {
				Vec3.normalize(Vec3.cross(forward, { x: 1.0, y: 0.0, z: 0.0 }))
			}
		basis_view(right, Vec3.cross(right, forward), Vec3.neg(forward), eye)
	}

	## A perspective projection. `fovy` is the vertical field of view in radians, `aspect` is
	## width over height, and `near` and `far` are distances in front of the camera
	## (`0 < near < far`). A point at `near` gets depth 0 and a point at `far` gets depth 1.
	perspective : { fovy : F32, aspect : F32, near : F32, far : F32 } -> Mat4.Mat4
	perspective = |{ fovy, aspect, near, far }| {
		half = fovy / 2.0
		f = Math.cos(half) / Math.sin(half)
		range = far / (near - far)
		{
			c0: { x: f / aspect, y: 0.0, z: 0.0, w: 0.0 },
			c1: { x: 0.0, y: f, z: 0.0, w: 0.0 },
			c2: { x: 0.0, y: 0.0, z: range, w: -1.0 },
			c3: { x: 0.0, y: 0.0, z: range * near, w: 0.0 },
		}
	}
}

# The matrix that takes world points into the frame with the unit axes `x`, `y`, `z` at `origin`.
basis_view : Vec3.Vec3, Vec3.Vec3, Vec3.Vec3, Vec3.Vec3 -> Mat4.Mat4
basis_view = |x, y, z, origin| {
	c0: { x: x.x, y: y.x, z: z.x, w: 0.0 },
	c1: { x: x.y, y: y.y, z: z.y, w: 0.0 },
	c2: { x: x.z, y: y.z, z: z.z, w: 0.0 },
	c3: { x: -Vec3.dot(x, origin), y: -Vec3.dot(y, origin), z: -Vec3.dot(z, origin), w: 1.0 },
}

near3 : Vec3.Vec3, Vec3.Vec3 -> Bool
near3 = |a, b| Vec3.length(Vec3.sub(a, b)) < 0.0001

near4 : Vec4.Vec4, Vec4.Vec4 -> Bool
near4 = |a, b| Vec4.length(Vec4.sub(a, b)) < 0.0001

near_identity : Mat4.Mat4 -> Bool
near_identity = |m|
	near4(m.c0, Mat4.identity.c0) and near4(m.c1, Mat4.identity.c1) and near4(m.c2, Mat4.identity.c2) and near4(m.c3, Mat4.identity.c3)

test_pose : Pose.Pose
test_pose = { pos: { x: 1.0, y: 2.0, z: 3.0 }, rot: Quat.from_axis_angle({ x: 1.0, y: 2.0, z: 3.0 }, 0.8) }

sample : Mat4.Mat4
sample = {
	c0: { x: 1.0, y: 2.0, z: 3.0, w: 4.0 },
	c1: { x: 5.0, y: 6.0, z: 7.0, w: 8.0 },
	c2: { x: 9.0, y: 10.0, z: 11.0, w: 12.0 },
	c3: { x: 13.0, y: 14.0, z: 15.0, w: 16.0 },
}

expect Mat4.mul_vec(sample, { x: 1.0, y: 10.0, z: 100.0, w: 1000.0 }) == { x: 13951.0, y: 15062.0, z: 16173.0, w: 17284.0 }

expect Mat4.mul(sample, Mat4.identity) == sample

expect Mat4.mul(Mat4.identity, sample) == sample

# mul(a, b) applies b first: scale, then move.
expect {
	m = Mat4.mul(Mat4.translation({ x: 10.0, y: 0.0, z: 0.0 }), Mat4.scaling({ x: 2.0, y: 3.0, z: 4.0 }))
	Mat4.transform_point(m, { x: 1.0, y: 1.0, z: 1.0 }) == { x: 12.0, y: 3.0, z: 4.0 }
}

expect Mat4.transform_dir(Mat4.translation({ x: 10.0, y: 1.0, z: 2.0 }), { x: 1.0, y: 2.0, z: 3.0 }) == { x: 1.0, y: 2.0, z: 3.0 }

expect Mat4.transpose(sample).c0 == { x: 1.0, y: 5.0, z: 9.0, w: 13.0 }

expect Mat4.transpose(Mat4.transpose(sample)) == sample

expect {
	p = { x: -0.4, y: 0.9, z: 1.7 }
	posed = Vec3.add(test_pose.pos, Quat.rotate(p, test_pose.rot))
	near3(Mat4.transform_point(Mat4.from_pose(test_pose), p), posed)
}

expect near_identity(Mat4.mul(Mat4.inverse_rigid(Mat4.from_pose(test_pose)), Mat4.from_pose(test_pose)))

expect near_identity(Mat4.mul(Mat4.from_pose(test_pose), Mat4.inverse_rigid(Mat4.from_pose(test_pose))))

# The eye goes to the origin, the target onto -z, and world up stays up.
expect {
	eye = { x: 3.0, y: 4.0, z: 5.0 }
	view = Mat4.look_at(eye, { x: 3.0, y: 4.0, z: -5.0 }, { x: 0.0, y: 1.0, z: 0.0 })
	near3(Mat4.transform_point(view, eye), Vec3.zero)
		and near3(Mat4.transform_point(view, { x: 3.0, y: 4.0, z: 3.0 }), { x: 0.0, y: 0.0, z: -2.0 })
		and near3(Mat4.transform_point(view, { x: 4.0, y: 6.0, z: 5.0 }), { x: 1.0, y: 2.0, z: 0.0 })
}

# Off every axis: the target is straight ahead at its distance, and the matrix is rigid.
expect {
	eye = { x: 1.0, y: 2.0, z: 3.0 }
	target = { x: -2.0, y: 0.0, z: 9.0 }
	view = Mat4.look_at(eye, target, { x: 0.0, y: 1.0, z: 0.0 })
	near3(Mat4.transform_point(view, target), { x: 0.0, y: 0.0, z: -7.0 })
		and near_identity(Mat4.mul(view, Mat4.inverse_rigid(view)))
}

# Looking straight down with up +y still gives a rigid view.
expect {
	view = Mat4.look_at({ x: 0.0, y: 5.0, z: 0.0 }, Vec3.zero, { x: 0.0, y: 1.0, z: 0.0 })
	near3(Mat4.transform_point(view, Vec3.zero), { x: 0.0, y: 0.0, z: -5.0 })
		and near_identity(Mat4.mul(view, Mat4.inverse_rigid(view)))
}

# Looking along z with up along z.
expect {
	view = Mat4.look_at({ x: 0.0, y: 0.0, z: 5.0 }, Vec3.zero, { x: 0.0, y: 0.0, z: 1.0 })
	near_identity(Mat4.mul(view, Mat4.inverse_rigid(view)))
}

# Depth is 0 at near and 1 at far; the edges of the view reach -1 and 1.
expect {
	p = Mat4.perspective({ fovy: 1.5707964, aspect: 2.0, near: 1.0, far: 11.0 })
	at_near = Mat4.mul_vec(p, { x: 2.0, y: 1.0, z: -1.0, w: 1.0 })
	at_far = Mat4.mul_vec(p, { x: 0.0, y: 0.0, z: -11.0, w: 1.0 })
	near4(Vec4.scale(at_near, 1.0 / at_near.w), { x: 1.0, y: 1.0, z: 0.0, w: 1.0 })
		and near4(Vec4.scale(at_far, 1.0 / at_far.w), { x: 0.0, y: 0.0, z: 1.0, w: 1.0 })
}
