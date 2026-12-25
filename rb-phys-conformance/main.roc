## rb-phys-conformance: the suite that a physics backend of `rb-phys` must pass to be a drop-in.
## `Scenes` is the list of scripted games with the claim of each. `Rig` runs a scene on a backend
## in a fake host with a delay for each result. `Compare` says when two runs agree: the same bits
## (`Inline`, `Port`, `Auto`), or within a named tolerance (`GpuBack` on its CPU executor, in 2D
## and in 3D with contacts).
## `Conformance`, `Latency` and `Admission` hold the expects. It is a test package only.
package
	[Admission, Compare, Conformance, Latency, Rig, Scenes]
	{
		auto: "../rb-phys-auto/main.roc",
		cpu: "../rb-phys-cpu/main.roc",
		gpu: "../rb-phys-gpu/main.roc",
		math: "../rocco-math/main.roc",
		phys: "../rb-phys/main.roc",
		port: "../rb-phys-worker/main.roc",
		rbgpu: "../rb-gpu/main.roc",
		roc: "nightly-2026-12-16-0107675",
	}
