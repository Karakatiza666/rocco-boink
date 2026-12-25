import Frustum
import Mat3
import Mat4
import Vec3
import Vec4

## Packs values into the words of a WGSL uniform block, in the std140 layout that `var<uniform>`
## uses. Each function appends to `words`, so one list can hold a whole block and keep its
## capacity across frames. Every value here starts at a multiple of 16 bytes.
Std140 := [].{

	## A `vec4f`: 4 words.
	vec4 : List(U32), Vec4.Vec4 -> List(U32)
	vec4 = |words, v|
		words
			.append(F32.to_bits(v.x))
			.append(F32.to_bits(v.y))
			.append(F32.to_bits(v.z))
			.append(F32.to_bits(v.w))

	## A `vec3f` with `w` in the word after it, for a `vec3f` and an `f32`, or a `vec4f`:
	## 4 words.
	vec3 : List(U32), Vec3.Vec3, F32 -> List(U32)
	vec3 = |words, v, w| vec4(words, { x: v.x, y: v.y, z: v.z, w })

	## A `mat3x3f`: 12 words, each column followed by a zero.
	mat3 : List(U32), Mat3.Mat3 -> List(U32)
	mat3 = |words, m| vec3(vec3(vec3(words, m.c0, 0.0), m.c1, 0.0), m.c2, 0.0)

	## A `mat4x4f`: 16 words, column by column.
	mat4 : List(U32), Mat4.Mat4 -> List(U32)
	mat4 = |words, m| vec4(vec4(vec4(vec4(words, m.c0), m.c1), m.c2), m.c3)

	## An `array<vec4f, 6>`: left, right, bottom, top, near, far.
	frustum : List(U32), Frustum.Frustum -> List(U32)
	frustum = |words, f|
		vec4(vec4(vec4(vec4(vec4(vec4(words, f.left), f.right), f.bottom), f.top), f.near), f.far)
}

floats : List(U32) -> List(F32)
floats = |words| words.map(F32.from_bits)

expect floats(Std140.vec4([], { x: 1.0, y: 2.0, z: 3.0, w: 4.0 })) == [1.0, 2.0, 3.0, 4.0]

expect floats(Std140.vec3(Std140.vec3([], { x: 1.0, y: 2.0, z: 3.0 }, 4.0), { x: 5.0, y: 6.0, z: 7.0 }, 8.0)) == [1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0]

expect {
	m = { c0: { x: 1.0, y: 2.0, z: 3.0 }, c1: { x: 4.0, y: 5.0, z: 6.0 }, c2: { x: 7.0, y: 8.0, z: 9.0 } }
	floats(Std140.mat3([], m)) == [1.0, 2.0, 3.0, 0.0, 4.0, 5.0, 6.0, 0.0, 7.0, 8.0, 9.0, 0.0]
}

expect {
	m = {
		c0: { x: 1.0, y: 2.0, z: 3.0, w: 4.0 },
		c1: { x: 5.0, y: 6.0, z: 7.0, w: 8.0 },
		c2: { x: 9.0, y: 10.0, z: 11.0, w: 12.0 },
		c3: { x: 13.0, y: 14.0, z: 15.0, w: 16.0 },
	}
	floats(Std140.mat4([], m)) == [1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0, 9.0, 10.0, 11.0, 12.0, 13.0, 14.0, 15.0, 16.0]
}

expect {
	plane = |n| { x: n, y: n, z: n, w: n }
	f = { left: plane(1.0), right: plane(2.0), bottom: plane(3.0), top: plane(4.0), near: plane(5.0), far: plane(6.0) }
	floats(Std140.frustum([], f)) == [1.0, 1.0, 1.0, 1.0, 2.0, 2.0, 2.0, 2.0, 3.0, 3.0, 3.0, 3.0, 4.0, 4.0, 4.0, 4.0, 5.0, 5.0, 5.0, 5.0, 6.0, 6.0, 6.0, 6.0]
}
