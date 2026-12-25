import Mat4
import Vec3
import Vec4

## The six planes of a view, for culling. A plane is a `Vec4`: a unit normal that points into
## the view in `x`, `y`, `z`, and an offset in `w`. A point `p` is on the inner side when
## `dot(normal, p) + w >= 0`.
Frustum := [].{

	## The planes in world space.
	Frustum : { left : Vec4.Vec4, right : Vec4.Vec4, bottom : Vec4.Vec4, top : Vec4.Vec4, near : Vec4.Vec4, far : Vec4.Vec4 }

	## The planes of a view-projection matrix with depth 0 to 1 (`Camera.view_proj`).
	from_view_proj : Mat4.Mat4 -> Frustum.Frustum
	from_view_proj = |m| {
		rows = Mat4.transpose(m)
		x = rows.c0
		y = rows.c1
		z = rows.c2
		w = rows.c3
		{
			left: unit(Vec4.add(w, x)),
			right: unit(Vec4.sub(w, x)),
			bottom: unit(Vec4.add(w, y)),
			top: unit(Vec4.sub(w, y)),
			near: unit(z),
			far: unit(Vec4.sub(w, z)),
		}
	}

	## The signed distance of `p` from a plane, positive on the inner side.
	distance : Vec4.Vec4, Vec3.Vec3 -> F32
	distance = |plane, p| plane.x * p.x + plane.y * p.y + plane.z * p.z + plane.w

	## False when the sphere is fully outside one plane. A sphere near a corner of the view can
	## give True though it is just outside.
	sphere_visible : Frustum.Frustum, Vec3.Vec3, F32 -> Bool
	sphere_visible = |f, center, radius| {
		out = -radius
		distance(f.left, center) >= out
			and distance(f.right, center) >= out
			and distance(f.bottom, center) >= out
			and distance(f.top, center) >= out
			and distance(f.near, center) >= out
			and distance(f.far, center) >= out
	}
}

# Scales a plane so that its normal has length 1.
unit : Vec4.Vec4 -> Vec4.Vec4
unit = |p| {
	len = Vec3.length({ x: p.x, y: p.y, z: p.z })
	if len == 0.0 {
		p
	} else {
		Vec4.scale(p, 1.0 / len)
	}
}

# A camera at the origin that looks along -z, 90 degrees both ways, from 1 to 10.
test_frustum : Frustum.Frustum
test_frustum = Frustum.from_view_proj(Mat4.perspective({ fovy: 1.5707964, aspect: 1.0, near: 1.0, far: 10.0 }))

seen : F32, F32, F32, F32 -> Bool
seen = |x, y, z, radius| Frustum.sphere_visible(test_frustum, { x, y, z }, radius)

expect seen(0.0, 0.0, -5.0, 0.0)

# Each plane, just inside and just outside.
expect seen(-4.9, 0.0, -5.0, 0.0) and !(seen(-5.1, 0.0, -5.0, 0.0))

expect seen(4.9, 0.0, -5.0, 0.0) and !(seen(5.1, 0.0, -5.0, 0.0))

expect seen(0.0, -4.9, -5.0, 0.0) and !(seen(0.0, -5.1, -5.0, 0.0))

expect seen(0.0, 4.9, -5.0, 0.0) and !(seen(0.0, 5.1, -5.0, 0.0))

expect seen(0.0, 0.0, -1.1, 0.0) and !(seen(0.0, 0.0, -0.9, 0.0))

expect seen(0.0, 0.0, -9.9, 0.0) and !(seen(0.0, 0.0, -10.1, 0.0))

# The normals are unit length, so the radius is a world distance: 1 past the far plane, and
# 0.707 past the left plane.
expect seen(0.0, 0.0, -11.0, 1.1) and !(seen(0.0, 0.0, -11.0, 0.9))

expect seen(-6.0, 0.0, -5.0, 0.8) and !(seen(-6.0, 0.0, -5.0, 0.6))
