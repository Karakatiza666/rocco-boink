## Arithmetic on 4D vectors, for homogeneous points and colors. The operations of each function
## have a fixed order, so the results are the same bits on every target.
import Math

Vec4 := [].{

	## Four `F32` parts.
	Vec4 : { x : F32, y : F32, z : F32, w : F32 }

	## (0, 0, 0, 0).
	zero : Vec4.Vec4
	zero = { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }

	## (1, 1, 1, 1).
	one : Vec4.Vec4
	one = { x: 1.0, y: 1.0, z: 1.0, w: 1.0 }

	## `a + b`, one part at a time.
	add : Vec4.Vec4, Vec4.Vec4 -> Vec4.Vec4
	add = |a, b| { x: a.x + b.x, y: a.y + b.y, z: a.z + b.z, w: a.w + b.w }

	## `a - b`, one part at a time.
	sub : Vec4.Vec4, Vec4.Vec4 -> Vec4.Vec4
	sub = |a, b| { x: a.x - b.x, y: a.y - b.y, z: a.z - b.z, w: a.w - b.w }

	## The vector that points the other way.
	neg : Vec4.Vec4 -> Vec4.Vec4
	neg = |v| { x: -v.x, y: -v.y, z: -v.z, w: -v.w }

	## Multiplies each part by `s`.
	scale : Vec4.Vec4, F32 -> Vec4.Vec4
	scale = |v, s| { x: v.x * s, y: v.y * s, z: v.z * s, w: v.w * s }

	## The dot product.
	dot : Vec4.Vec4, Vec4.Vec4 -> F32
	dot = |a, b| a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w

	## The length.
	length : Vec4.Vec4 -> F32
	length = |v| Math.sqrt(dot(v, v))

	## The vector with length 1 in the same direction. Zero stays zero.
	normalize : Vec4.Vec4 -> Vec4.Vec4
	normalize = |v| {
		len = length(v)
		if len == 0.0 {
			zero
		} else {
			scale(v, 1.0 / len)
		}
	}

	## The point a fraction `t` of the way from `a` to `b`.
	lerp : Vec4.Vec4, Vec4.Vec4, F32 -> Vec4.Vec4
	lerp = |a, b, t| add(a, scale(sub(b, a), t))
}

expect Vec4.zero == { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }

expect Vec4.one == { x: 1.0, y: 1.0, z: 1.0, w: 1.0 }

expect Vec4.add({ x: 1.0, y: 2.0, z: 3.0, w: 4.0 }, { x: 10.0, y: 20.0, z: 30.0, w: 40.0 }) == { x: 11.0, y: 22.0, z: 33.0, w: 44.0 }

expect Vec4.sub({ x: 10.0, y: 20.0, z: 30.0, w: 40.0 }, { x: 1.0, y: 2.0, z: 3.0, w: 4.0 }) == { x: 9.0, y: 18.0, z: 27.0, w: 36.0 }

expect Vec4.neg({ x: 1.0, y: -2.0, z: 3.0, w: -4.0 }) == { x: -1.0, y: 2.0, z: -3.0, w: 4.0 }

expect Vec4.scale({ x: 1.0, y: -2.0, z: 3.0, w: -4.0 }, 2.0) == { x: 2.0, y: -4.0, z: 6.0, w: -8.0 }

expect Vec4.dot({ x: 1.0, y: 2.0, z: 3.0, w: 4.0 }, { x: 5.0, y: 6.0, z: 7.0, w: 8.0 }) == 70.0

expect Vec4.length({ x: 2.0, y: -2.0, z: 2.0, w: -2.0 }) == 4.0

expect Vec4.normalize({ x: 0.0, y: 0.0, z: 0.0, w: -4.0 }) == { x: 0.0, y: 0.0, z: 0.0, w: -1.0 }

expect Vec4.normalize(Vec4.zero) == Vec4.zero

expect Vec4.lerp({ x: 0.0, y: 2.0, z: -4.0, w: 8.0 }, { x: 4.0, y: 2.0, z: 4.0, w: 0.0 }, 0.25) == { x: 1.0, y: 2.0, z: -2.0, w: 6.0 }
