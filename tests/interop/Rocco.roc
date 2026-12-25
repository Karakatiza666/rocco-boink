import camera.Camera
import linalg.Pose
import linalg.Quat
import linalg.Vec3

## The functions of rocco-engine `v0.18.0` that this test calls. Each takes the records of
## `rocconstein-math` as they are, so a value of either package goes in and comes out as the
## same record.
Rocco := [].{

	## `a + b`, from `linalg.Vec3`.
	add : { x : F32, y : F32, z : F32 }, { x : F32, y : F32, z : F32 } -> { x : F32, y : F32, z : F32 }
	add = |a, b| Vec3.add(a, b)

	## `a x b`, from `linalg.Vec3`.
	cross : { x : F32, y : F32, z : F32 }, { x : F32, y : F32, z : F32 } -> { x : F32, y : F32, z : F32 }
	cross = |a, b| Vec3.cross(a, b)

	## A turn about `+y` by `yaw`, from `linalg.Quat`.
	from_yaw : F32 -> { x : F32, y : F32, z : F32, w : F32 }
	from_yaw = |yaw| Quat.from_yaw(yaw)

	## `v` turned by `q`, from `linalg.Quat`.
	rotate : { x : F32, y : F32, z : F32 }, { x : F32, y : F32, z : F32, w : F32 } -> { x : F32, y : F32, z : F32 }
	rotate = |v, q| Quat.rotate(v, q)

	## `a` then `b`, from `linalg.Pose`.
	compose : { pos : { x : F32, y : F32, z : F32 }, rot : { x : F32, y : F32, z : F32, w : F32 } }, { pos : { x : F32, y : F32, z : F32 }, rot : { x : F32, y : F32, z : F32, w : F32 } } -> { pos : { x : F32, y : F32, z : F32 }, rot : { x : F32, y : F32, z : F32, w : F32 } }
	compose = |a, b| Pose.compose(a, b)

	## The identity pose, from `linalg.Pose`.
	identity : { pos : { x : F32, y : F32, z : F32 }, rot : { x : F32, y : F32, z : F32, w : F32 } }
	identity = Pose.identity

	## A view from `eye` to `target`, from `camera.Camera`: `{ eye, target, up, fov_y }`.
	look_at : { x : F32, y : F32, z : F32 }, { x : F32, y : F32, z : F32 } -> { eye : { x : F32, y : F32, z : F32 }, target : { x : F32, y : F32, z : F32 }, up : { x : F32, y : F32, z : F32 }, fov_y : F32 }
	look_at = |eye, target| Camera.look_at(eye, target)
}
