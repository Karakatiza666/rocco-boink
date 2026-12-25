## Arithmetic on 2D vectors. The operations of each function have a fixed order, so the results
## are the same bits on every target.
import Math

Vec2 := [].{

	## A point or a direction in 2D.
	Vec2 : { x : F32, y : F32 }

	## (0, 0).
	zero : Vec2.Vec2
	zero = { x: 0.0, y: 0.0 }

	## (1, 1).
	one : Vec2.Vec2
	one = { x: 1.0, y: 1.0 }

	## `a + b`, one axis at a time.
	add : Vec2.Vec2, Vec2.Vec2 -> Vec2.Vec2
	add = |a, b| { x: a.x + b.x, y: a.y + b.y }

	## `a - b`, one axis at a time.
	sub : Vec2.Vec2, Vec2.Vec2 -> Vec2.Vec2
	sub = |a, b| { x: a.x - b.x, y: a.y - b.y }

	## The vector that points the other way.
	neg : Vec2.Vec2 -> Vec2.Vec2
	neg = |v| { x: -v.x, y: -v.y }

	## Multiplies each axis by `s`.
	scale : Vec2.Vec2, F32 -> Vec2.Vec2
	scale = |v, s| { x: v.x * s, y: v.y * s }

	## The dot product.
	dot : Vec2.Vec2, Vec2.Vec2 -> F32
	dot = |a, b| a.x * b.x + a.y * b.y

	## The z part of the 3D cross product: positive when `b` is counterclockwise from `a`.
	cross : Vec2.Vec2, Vec2.Vec2 -> F32
	cross = |a, b| a.x * b.y - a.y * b.x

	## The vector turned counterclockwise by `angle` radians.
	rotate : Vec2.Vec2, F32 -> Vec2.Vec2
	rotate = |v, angle| {
		c = Math.cos(angle)
		s = Math.sin(angle)
		{ x: c * v.x - s * v.y, y: s * v.x + c * v.y }
	}

	## The length.
	length : Vec2.Vec2 -> F32
	length = |v| Math.sqrt(dot(v, v))

	## The vector with length 1 in the same direction. Zero stays zero.
	normalize : Vec2.Vec2 -> Vec2.Vec2
	normalize = |v| {
		len = length(v)
		if len == 0.0 {
			zero
		} else {
			scale(v, 1.0 / len)
		}
	}

	## The point a fraction `t` of the way from `a` to `b`.
	lerp : Vec2.Vec2, Vec2.Vec2, F32 -> Vec2.Vec2
	lerp = |a, b, t| add(a, scale(sub(b, a), t))
}

expect Vec2.zero == { x: 0.0, y: 0.0 }

expect Vec2.one == { x: 1.0, y: 1.0 }

expect Vec2.add({ x: 1.0, y: 2.0 }, { x: 4.0, y: -5.0 }) == { x: 5.0, y: -3.0 }

expect Vec2.sub({ x: 1.0, y: 2.0 }, { x: 4.0, y: -5.0 }) == { x: -3.0, y: 7.0 }

expect Vec2.neg({ x: 1.0, y: -2.0 }) == { x: -1.0, y: 2.0 }

expect Vec2.scale({ x: 1.0, y: -2.0 }, 2.0) == { x: 2.0, y: -4.0 }

expect Vec2.dot({ x: 1.0, y: 2.0 }, { x: 4.0, y: -5.0 }) == -6.0

expect Vec2.cross({ x: 2.0, y: 3.0 }, { x: 5.0, y: 7.0 }) == -1.0

# A quarter turn sends +x to +y.
expect Vec2.length(Vec2.sub(Vec2.rotate({ x: 1.0, y: 0.0 }, F32.pi / 2.0), { x: 0.0, y: 1.0 })) < 0.000001

expect Vec2.length({ x: 3.0, y: -4.0 }) == 5.0

expect Vec2.normalize({ x: 0.0, y: -4.0 }) == { x: 0.0, y: -1.0 }

expect Vec2.normalize(Vec2.zero) == Vec2.zero

expect Vec2.lerp({ x: 0.0, y: 2.0 }, { x: 4.0, y: -2.0 }, 0.25) == { x: 1.0, y: 1.0 }
