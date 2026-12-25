## rb-game: the glue of rocconstein's game loop and physics. `Loop` runs the fixed steps of a
## frame with the physics frame order, `Link` has the per-world steps, `Mirror` keeps proxies
## of one world's bodies in another, `Replay` notes which view each step read. It does not
## import roc-boink: the app gives the frame's input and reads `Loop.out`.
package
	[Link, Loop, Mirror, Replay]
	{
		cpu: "../rb-phys-cpu/main.roc",
		draw: "../rb-draw/main.roc",
		phys: "../rb-phys/main.roc",
		rb: "../rb-core/main.roc",
		roc: "nightly-2026-12-16-0107675",
	}
