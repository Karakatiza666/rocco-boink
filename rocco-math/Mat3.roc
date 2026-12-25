import Mat4
import Quat
import Vec3
import Vec4

## 3 by 3 matrices of `F32`, column-major, mainly for normals. A vector is a column, so
## `mul(a, b)` applies `b` first. Each function has a fixed order of operations, so the results
## are the same bits on every target.
Mat3 := [].{

	## The three columns.
	Mat3 : { c0 : Vec3.Vec3, c1 : Vec3.Vec3, c2 : Vec3.Vec3 }

	## Changes nothing.
	identity : Mat3.Mat3
	identity = { c0: { x: 1.0, y: 0.0, z: 0.0 }, c1: { x: 0.0, y: 1.0, z: 0.0 }, c2: { x: 0.0, y: 0.0, z: 1.0 } }

	## The upper left 3 by 3 part of a `Mat4`: its turn and scale.
	from_mat4 : Mat4.Mat4 -> Mat3.Mat3
	from_mat4 = |m| { c0: xyz(m.c0), c1: xyz(m.c1), c2: xyz(m.c2) }

	## The turn of `q`, which must be unit length.
	from_quat : Quat.Quat -> Mat3.Mat3
	from_quat = |q| from_mat4(Mat4.from_quat(q))

	## `m * v`.
	mul_vec : Mat3.Mat3, Vec3.Vec3 -> Vec3.Vec3
	mul_vec = |m, v| Vec3.add(Vec3.add(Vec3.scale(m.c0, v.x), Vec3.scale(m.c1, v.y)), Vec3.scale(m.c2, v.z))

	## `a * b`: the result applies `b` first, then `a`.
	mul : Mat3.Mat3, Mat3.Mat3 -> Mat3.Mat3
	mul = |a, b| { c0: mul_vec(a, b.c0), c1: mul_vec(a, b.c1), c2: mul_vec(a, b.c2) }

	## Rows become columns.
	transpose : Mat3.Mat3 -> Mat3.Mat3
	transpose = |m| {
		c0: { x: m.c0.x, y: m.c1.x, z: m.c2.x },
		c1: { x: m.c0.y, y: m.c1.y, z: m.c2.y },
		c2: { x: m.c0.z, y: m.c1.z, z: m.c2.z },
	}

	## The matrix that turns the normals of a mesh that `model` places: the inverse transpose of
	## the upper left part. The result is not unit length under a scale, so normalize the
	## normal after the product. A `model` with a zero scale gives `identity`.
	normal : Mat4.Mat4 -> Mat3.Mat3
	normal = |model| {
		m = from_mat4(model)
		x = Vec3.cross(m.c1, m.c2)
		det = Vec3.dot(m.c0, x)
		if det == 0.0 {
			identity
		} else {
			s = 1.0 / det
			{ c0: Vec3.scale(x, s), c1: Vec3.scale(Vec3.cross(m.c2, m.c0), s), c2: Vec3.scale(Vec3.cross(m.c0, m.c1), s) }
		}
	}
}

xyz : Vec4.Vec4 -> Vec3.Vec3
xyz = |v| { x: v.x, y: v.y, z: v.z }

near : Vec3.Vec3, Vec3.Vec3 -> Bool
near = |a, b| Vec3.length(Vec3.sub(a, b)) < 0.0001

sample : Mat3.Mat3
sample = { c0: { x: 1.0, y: 2.0, z: 3.0 }, c1: { x: 4.0, y: 5.0, z: 6.0 }, c2: { x: 7.0, y: 8.0, z: 10.0 } }

expect Mat3.mul_vec(sample, { x: 1.0, y: 10.0, z: 100.0 }) == { x: 741.0, y: 852.0, z: 1063.0 }

expect Mat3.mul(sample, Mat3.identity) == sample

expect Mat3.mul(Mat3.identity, sample) == sample

expect {
	b = Mat3.transpose(sample)
	v = { x: 1.0, y: -2.0, z: 0.5 }
	Mat3.mul_vec(Mat3.mul(sample, b), v) == Mat3.mul_vec(sample, Mat3.mul_vec(b, v))
}

expect Mat3.transpose(sample).c0 == { x: 1.0, y: 4.0, z: 7.0 }

expect Mat3.transpose(sample).c1 == { x: 2.0, y: 5.0, z: 8.0 }

expect Mat3.transpose(sample).c2 == { x: 3.0, y: 6.0, z: 10.0 }

expect {
	q = Quat.from_axis_angle({ x: 1.0, y: 2.0, z: 3.0 }, 0.8)
	v = { x: 0.3, y: -1.0, z: 2.0 }
	near(Mat3.mul_vec(Mat3.from_quat(q), v), Quat.rotate(v, q))
}

# A normal stays at a right angle to its surface under a turn and an uneven scale.
expect {
	q = Quat.from_axis_angle({ x: 1.0, y: 2.0, z: 3.0 }, 0.8)
	model = Mat4.mul(Mat4.from_pose({ pos: { x: 5.0, y: 6.0, z: 7.0 }, rot: q }), Mat4.scaling({ x: 2.0, y: 1.0, z: 0.5 }))
	tangent = { x: 1.0, y: -1.0, z: 0.5 }
	normal = { x: 1.0, y: 1.0, z: 0.0 }
	moved = Mat4.transform_dir(model, tangent)
	turned = Mat3.mul_vec(Mat3.normal(model), normal)
	Vec3.dot(moved, turned).abs() < 0.0001
}

expect Mat3.normal(Mat4.scaling({ x: 2.0, y: 4.0, z: 8.0 })) == { c0: { x: 0.5, y: 0.0, z: 0.0 }, c1: { x: 0.0, y: 0.25, z: 0.0 }, c2: { x: 0.0, y: 0.0, z: 0.125 } }

expect Mat3.normal(Mat4.scaling({ x: 0.0, y: 1.0, z: 1.0 })) == Mat3.identity
