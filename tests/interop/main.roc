## tests/interop: rocco-engine `v0.18.0` (`linalg`, `camera`, by URL) passes its values to the math
## and draw packages of rocconstein. The records have the same shape, so a `Vec3`, `Quat` or `Pose`
## of one goes to the other with no conversion; the camera needs a field map (`fov_y` is `fovy`,
## and `near` and `far` are added). Run by CI in the `repo` job: roc test tests/interop/main.roc.
package
	[Interop, Rocco]
	{
		camera: "https://github.com/Pixelsprout/rocco-engine/releases/download/v0.18.0/camera-HLS76Hv8JbDs36cekdTAA8jgx3qmQi7nPtxFuaAo1Yim.tar.zst",
		draw: "../../packages/draw/main.roc",
		linalg: "https://github.com/Pixelsprout/rocco-engine/releases/download/v0.18.0/linalg-AUvBrZDyCmb8ytBYHDnUKaQKydkHYEDSpC7V91He1vg9.tar.zst",
		math: "../../packages/math/main.roc",
		roc: "nightly-2026-12-16-0107675",
	}
