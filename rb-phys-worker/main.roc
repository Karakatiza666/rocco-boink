## rb-phys-worker: the CPU world of `rb-phys-cpu` in a Worker service. `Port` is the backend
## that `Sim` runs on the main thread: it posts each batch to the service and reads the results
## from the frame's mail. `Service` is the code of the service thread. The package does not
## import roc-boink: the app gives `Service` to `Worker.service`, and `Port` takes the frame's
## encoder and mail by their methods.
package
	[Port, Service]
	{
		cpu: "../rb-phys-cpu/main.roc",
		math: "../rocco-math/main.roc",
		phys: "../rb-phys/main.roc",
		roc: "nightly-2026-12-16-0107675",
	}
