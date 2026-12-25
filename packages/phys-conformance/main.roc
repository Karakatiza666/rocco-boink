## phys-conformance: the suite that a physics backend of `phys` must pass to be a drop-in.
## `Scenes` is the list of scripted games with the claim of each. `Rig` runs a scene on a backend
## in a fake host with a delay for each result. `Compare` says when two runs agree: the same bits
## (`Inline`, `Port`, `Auto`), or within a named tolerance (`GpuBack` on its CPU executor, in 2D
## and in 3D with contacts).
## `Conformance`, `Latency` and `Admission` hold the expects. It is a test package only.
package
	[Admission, Compare, Conformance, Latency, Rig, Scenes]
	{
		auto: "../phys-auto/main.roc",
		cpu: "../phys-cpu/main.roc",
		gpu: "../phys-gpu/main.roc",
		math: "../math/main.roc",
		phys: "../phys/main.roc",
		port: "../phys-worker/main.roc",
		rbgpu: "../gpu/main.roc",
		roc: "nightly-2026-12-16-0107675",
	}
