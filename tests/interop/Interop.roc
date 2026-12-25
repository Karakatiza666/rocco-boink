import draw.Solid
import math.Camera
import math.Pose
import math.Quat
import math.Std140
import math.Vec3
import Rocco

## The values of rocco-engine that rocconstein takes, and the other way: a rocco value
## in a math function, and a math value in a rocco function, give the same records.
Interop := [].{

	## The words of a byte list, little-endian, as in `draw`.
	words_of : List(U8) -> List(U32)
	words_of = |b| {
		var $out = []
		var $at = 0.U64
		while $at + 4 <= b.len() {
			$out = $out.append(U32.from_le_bytes(b, $at) ?? 0)
			$at = $at + 4
		}
		$out
	}

	## The camera of rocco as a math camera: `fov_y` is `fovy`, and the planes are set here.
	to_math : { eye : { x : F32, y : F32, z : F32 }, target : { x : F32, y : F32, z : F32 }, up : { x : F32, y : F32, z : F32 }, fov_y : F32 } -> Camera.Camera
	to_math = |v| { eye: v.eye, target: v.target, up: v.up, fovy: v.fov_y, near: 0.1, far: 1000.0 }

	## The scene of the frame: the same targets as the tests of `draw`.
	scene : Solid.Scene
	scene = { target: 11, depth: 12, pipeline: 13, group: 14, camera: 15, instances: 16, vertices: 17, indices: 18, clear: { r: 0, g: 0, b: 0, a: 1 } }
}

# A Vec3 from rocco goes to math, and math's Vec3 goes back to rocco: the same record.
expect {
	z = Rocco.cross({ x: 1.0, y: 0.0, z: 0.0 }, { x: 0.0, y: 1.0, z: 0.0 })
	z == { x: 0.0, y: 0.0, z: 1.0 } and Vec3.add(z, Vec3.one) == Rocco.add(z, Vec3.one) and Vec3.dot(z, z) == 1.0
}

# A Quat from rocco turns a vector in math as math turns it.
expect {
	q = Rocco.from_yaw(0.5)
	v = { x: 1.0, y: 2.0, z: 3.0 }
	Quat.rotate(v, q) == Rocco.rotate(v, q) and Quat.dot(q, q) == 1.0
}

# A Pose from rocco composes in math as it does in rocco, and math's identity passes to rocco.
expect {
	p = Rocco.compose(Rocco.identity, { pos: { x: 1.0, y: 2.0, z: 3.0 }, rot: Quat.from_yaw(0.25) })
	Pose.compose(p, Pose.identity) == Rocco.compose(p, Pose.identity) and Rocco.compose(Pose.identity, p) == Pose.compose(Pose.identity, p)
		and Pose.relative(p, p).pos == Vec3.zero
}

# The camera of rocco is the view of a math camera: the target is at the centre of the screen.
expect {
	v = Rocco.look_at({ x: 0.0, y: 2.0, z: 5.0 }, { x: 0.0, y: 0.0, z: 0.0 })
	cam = Interop.to_math(v)
	match Camera.project(cam, v.target, { width: 8.0, height: 4.0 }) {
		Screen(p) => p.x == 4.0 and p.y == 2.0
		Behind => False
	}
}

# A rocco camera gives the frame of `draw`'s Solid as the math camera it was built from.
expect {
	base = Rocco.look_at({ x: 0.0, y: 2.0, z: 5.0 }, { x: 0.0, y: 0.0, z: 0.0 })
	v = { ..base, fov_y: 1.047 }
	literal : Camera.Camera
	literal = { eye: { x: 0.0, y: 2.0, z: 5.0 }, target: { x: 0.0, y: 0.0, z: 0.0 }, up: { x: 0.0, y: 1.0, z: 0.0 }, fovy: 1.047, near: 0.1, far: 1000.0 }
	from_rocco = Solid.new(1024).ready(Interop.scene).begin(Interop.to_math(v), { width: 8, height: 4 }, Solid.sun).finish()
	from_math = Solid.new(1024).ready(Interop.scene).begin(literal, { width: 8, height: 4 }, Solid.sun).finish()
	from_rocco.commands() == from_math.commands() and Interop.words_of(from_rocco.commands()).len() > 0
}
