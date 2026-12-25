import Frustum
import Mat4
import Math
import Vec3
import Vec4

## A perspective camera. It is written from the standard formulas; it holds no rocco code. The
## function names `look_at`, `orbit_step` and `project` follow the camera of rocco.
##
## Yaw is a turn about `+y`, as in `Quat.from_yaw`: yaw 0 looks along `+z`, and a larger yaw
## turns to the left. So a mouse move to the right lowers the yaw. Pitch is positive upward and
## stays within `max_pitch`.
Camera := [].{

	## `fovy` is the vertical field of view in radians.
	Camera : { eye : Vec3.Vec3, target : Vec3.Vec3, up : Vec3.Vec3, fovy : F32, near : F32, far : F32 }

	## The largest pitch, just short of straight up.
	max_pitch : F32
	max_pitch = 1.55

	## A camera at `eye` that looks at `target`: up `+y`, 60 degrees, from 0.1 to 1000. Change
	## the fields of the record for other values. `eye` and `target` must differ.
	look_at : Vec3.Vec3, Vec3.Vec3 -> Camera.Camera
	look_at = |eye, target| { eye, target, up: { x: 0.0, y: 1.0, z: 0.0 }, fovy: 1.0471976, near: 0.1, far: 1000.0 }

	## The unit direction of a yaw and a pitch.
	forward : F32, F32 -> Vec3.Vec3
	forward = |yaw, pitch| {
		level = Math.cos(pitch)
		{ x: level * Math.sin(yaw), y: Math.sin(pitch), z: level * Math.cos(yaw) }
	}

	## The level unit direction to the right of a yaw, for side steps.
	right : F32 -> Vec3.Vec3
	right = |yaw| { x: -Math.cos(yaw), y: 0.0, z: Math.sin(yaw) }

	## A first person camera at `eye`. The pitch is clamped to `max_pitch`.
	fly : Vec3.Vec3, F32, F32 -> Camera.Camera
	fly = |eye, yaw, pitch| look_at(eye, Vec3.add(eye, forward(yaw, clamp_pitch(pitch))))

	## Moves the eye on a sphere about the target: adds `yaw` to its angle about `+y` and
	## `pitch` to its height angle, which is clamped to `max_pitch`. The distance stays.
	orbit_step : Camera.Camera, F32, F32 -> Camera.Camera
	orbit_step = |cam, yaw, pitch| {
		offset = Vec3.sub(cam.eye, cam.target)
		radius = Vec3.length(offset)
		level = Math.sqrt(offset.x * offset.x + offset.z * offset.z)
		turn = Math.atan2({ x: offset.z, y: offset.x }) + yaw
		height = clamp_pitch(Math.atan2({ x: level, y: offset.y }) + pitch)
		{ ..cam, eye: Vec3.add(cam.target, Vec3.scale(forward(turn, height), radius)) }
	}

	## The view matrix.
	view : Camera.Camera -> Mat4.Mat4
	view = |cam| Mat4.look_at(cam.eye, cam.target, cam.up)

	## Projection times view. `aspect` is width over height of the target.
	view_proj : Camera.Camera, F32 -> Mat4.Mat4
	view_proj = |cam, aspect|
		Mat4.mul(Mat4.perspective({ fovy: cam.fovy, aspect, near: cam.near, far: cam.far }), view(cam))

	## The culling planes of the camera.
	frustum : Camera.Camera, F32 -> Frustum.Frustum
	frustum = |cam, aspect| Frustum.from_view_proj(view_proj(cam, aspect))

	## Where a world point lands on a target of `width` by `height` pixels: `x` to the right and
	## `y` down from the top left corner, and `depth` 0 at `near` to 1 at `far`. The point can
	## be off the target. A point behind the eye gives `Behind`.
	project : Camera.Camera, Vec3.Vec3, { width : F32, height : F32 } -> [Screen({ x : F32, y : F32, depth : F32 }), Behind]
	project = |cam, p, { width, height }| {
		clip = Mat4.mul_vec(view_proj(cam, width / height), { x: p.x, y: p.y, z: p.z, w: 1.0 })
		if clip.w <= 0.0 {
			Behind
		} else {
			s = 1.0 / clip.w
			Screen({ x: (clip.x * s + 1.0) * 0.5 * width, y: (1.0 - clip.y * s) * 0.5 * height, depth: clip.z * s })
		}
	}
}

clamp_pitch : F32 -> F32
clamp_pitch = |pitch|
	if pitch > Camera.max_pitch {
		Camera.max_pitch
	} else if pitch < -Camera.max_pitch {
		-Camera.max_pitch
	} else {
		pitch
	}

near3 : Vec3.Vec3, Vec3.Vec3 -> Bool
near3 = |a, b| Vec3.length(Vec3.sub(a, b)) < 0.001

at : F32, F32, F32 -> Vec3.Vec3
at = |x, y, z| { x, y, z }

half_pi : F32
half_pi = 1.5707964

screen_at : Camera.Camera, Vec3.Vec3, F32, F32 -> Bool
screen_at = |cam, p, x, y|
	match Camera.project(cam, p, { width: 800.0, height: 400.0 }) {
		Screen(s) => (s.x - x).abs() < 0.01 and (s.y - y).abs() < 0.01
		Behind => False
	}

expect near3(Camera.forward(0.0, 0.0), at(0.0, 0.0, 1.0))

expect near3(Camera.forward(half_pi, 0.0), at(1.0, 0.0, 0.0))

expect near3(Camera.forward(0.0, half_pi), at(0.0, 1.0, 0.0))

# right is forward cross up.
expect near3(Camera.right(0.7), Vec3.cross(Camera.forward(0.7, 0.0), at(0.0, 1.0, 0.0)))

expect {
	cam = Camera.fly(at(1.0, 2.0, 3.0), half_pi, 0.0)
	cam.eye == at(1.0, 2.0, 3.0) and near3(cam.target, at(2.0, 2.0, 3.0))
}

expect near3(Camera.fly(Vec3.zero, 0.0, 3.0).target, Camera.forward(0.0, Camera.max_pitch))

expect near3(Camera.fly(Vec3.zero, 0.0, -3.0).target, Camera.forward(0.0, -Camera.max_pitch))

# A zero step keeps the eye.
expect {
	cam = Camera.look_at(at(4.0, 5.0, -6.0), at(1.0, 1.0, 1.0))
	near3(Camera.orbit_step(cam, 0.0, 0.0).eye, cam.eye)
}

expect {
	cam = Camera.look_at(at(1.0, 0.0, 5.0), at(1.0, 0.0, 0.0))
	near3(Camera.orbit_step(cam, half_pi, 0.0).eye, at(6.0, 0.0, 0.0))
}

expect {
	cam = Camera.look_at(at(0.0, 0.0, 5.0), Vec3.zero)
	near3(Camera.orbit_step(cam, 0.0, 0.5).eye, Vec3.scale(Camera.forward(0.0, 0.5), 5.0))
}

# The pitch of an orbit stops at max_pitch.
expect {
	cam = Camera.look_at(at(0.0, 0.0, 5.0), Vec3.zero)
	near3(Camera.orbit_step(cam, 0.0, 9.0).eye, Vec3.scale(Camera.forward(0.0, Camera.max_pitch), 5.0))
}

# The target lands in the middle; a point to the right and up lands right and up.
expect screen_at(Camera.look_at(at(0.0, 0.0, 5.0), Vec3.zero), Vec3.zero, 400.0, 200.0)

expect {
	cam = { ..Camera.look_at(at(0.0, 0.0, 5.0), Vec3.zero), fovy: half_pi }
	screen_at(cam, at(5.0, 2.5, 0.0), 600.0, 100.0)
}

expect Camera.project(Camera.look_at(at(0.0, 0.0, 5.0), Vec3.zero), at(0.0, 0.0, 6.0), { width: 800.0, height: 400.0 }) == Behind

expect {
	cam = { ..Camera.look_at(Vec3.zero, at(0.0, 0.0, -1.0)), near: 1.0, far: 3.0 }
	match Camera.project(cam, at(0.0, 0.0, -3.0), { width: 2.0, height: 2.0 }) {
		Screen(s) => (s.depth - 1.0).abs() < 0.0001
		Behind => False
	}
}

# The frustum of the camera keeps what it looks at and drops what is behind it.
expect {
	f = Camera.frustum(Camera.look_at(at(0.0, 0.0, 5.0), Vec3.zero), 2.0)
	Frustum.sphere_visible(f, Vec3.zero, 0.1) and !(Frustum.sphere_visible(f, at(0.0, 0.0, 9.0), 0.1))
}
