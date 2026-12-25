## rb-phys-auto: the backend of a world that is chosen at run time. `Choose` is the pure rule:
## the Worker service for a small world (`Choose.worker_bodies`), else the GPU where a device
## opened and the world fits its caps, else the Worker service where its
## posts reach the frame, else the inline CPU world. `Auto` is the value that `Sim` runs, one of
## the three backends with their methods (`caps`, `send`, `take`). The host kind is an argument of
## `Choose`: core does not expose it.
package
	[Auto, Choose, Src]
	{
		cpu: "../rb-phys-cpu/main.roc",
		gpu: "../rb-phys-gpu/main.roc",
		phys: "../rb-phys/main.roc",
		port: "../rb-phys-worker/main.roc",
		roc: "nightly-2026-12-16-0107675",
	}
