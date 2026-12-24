platform ""
	requires {
		main! : U32 => {}
	}
	exposes [Out]
	packages {
		roc: "nightly-2026-12-16-0107675",
	}
	provides {
		"roc_det_main": main_for_host!,
	}
	hosted {
		"roc_det_emit": Out.emit!,
	}
	targets: {
		inputs_dir: "targets/",
		# The hosts (host/host.zig), built by run.sh: no C library.
		x64musl: {
			inputs: ["libhost.a", app],
			output: Exe,
		},
		arm64musl: {
			inputs: ["libhost.a", app],
			output: Exe,
		},
		wasm32: {
			inputs: ["host.wasm", app],
			output: Shared,
			exports: ["det_run"],
		},
	}

import Out

main_for_host! : U32 => I32
main_for_host! = |seed| {
	main!(seed)
	0
}
