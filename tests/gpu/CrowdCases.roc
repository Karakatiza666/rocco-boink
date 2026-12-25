import rbgpu.Cpu
import crowd.Field
import Rec

## The cases of rb-crowd: flow fields over a maze with costs, with 1 and 2 goal sets, whose goal
## moves and restarts the field half way.
CrowdCases :: [].{}

# Walls in every fourth column with a gap at alternate ends, a few costs, and a goal per set.
# `moved` puts the first goal elsewhere.
maze : U32, U32, U32, Bool -> List(U32)
maze = |width, height, sets, moved| {
	var $out = []
	var $y = 0.U32
	while $y < height {
		var $x = 0.U32
		while $x < width {
			gap = if (($x // 4) % 2 == 0) $y + 4 > height else $y < 3
			cost = if ($x % 4 == 3 and !gap) Field.wall else if (($x * 7 + $y * 13) % 11 == 0) 4 else 1
			first = if (moved) $x + 3 == width and $y == 1 else $x == 1 and $y == 1
			goals =
				if first {
					1
				} else if sets > 1 and $x + 2 == width and $y + 2 == height {
					2
				} else {
					0
				}
			$out = $out.append(Field.cell(cost, goals))
			$x = $x + 1
		}
		$y = $y + 1
	}
	$out
}

flow : Str, U32, U32, U32, U32, U64 -> Str
flow = |name, width, height, sets, iterations, steps| {
	config = { width, height, sets, iterations, count: Bool.True, latency: Fixed(1), max_steps: 4, tag: 9 }
	p = Field.plan(config) ?? crash "plan"
	r = Cpu.start(p.spec, p.graph) ?? crash "start"
	ids = r.store.handles()
	var $store = r.store
	var $rec = Field.put_cells(r.store, Rec.new(r.cpu), maze(width, height, sets, Bool.False))
	var $arrivals = Cpu.Arrivals.from_bytes([1, 0, 0, 0])
	var $frames = []
	var $step = 0.U64
	while $step < steps {
		(s1, _) = $store.turn(Vsync).take($arrivals).gate()
		moved = $step == steps // 2
		if moved {
			$rec = Field.put_cells(s1, $rec, maze(width, height, sets, Bool.True))
		}
		(s2, rec) = s1.step(r.compiled, Field.params(s1, $rec, config, $step == 0 or moved))
		(cpu, arrivals) = rec.executor().end_frame()
		$arrivals = arrivals
		$rec = rec.with_cpu(cpu)
		$frames = $frames.append($rec.frame(ids))
		$rec = $rec.cleared()
		$store = s2
		$step = $step + 1
	}
	cpu = $rec.executor()
	Rec.case({ name: "rb-crowd ${name}", faults: cpu.faults().len(), kernels: p.graph.kernels, buffers: Rec.zeroed(cpu, ids), frames: $frames, extra: "" })
}

expect {
	dbg flow("16x14, 2 sets", 16, 14, 2, 8, 10)
	dbg flow("32x32", 32, 32, 1, 16, 8)
	Bool.True
}
