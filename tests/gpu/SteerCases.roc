import rbgpu.Cpu
import rbgpu.Rg
import crowd.Field
import crowd.Steer
import Rec

## The cases of rb-crowd steering: agents that follow the flow field of `Field` over a maze.
SteerCases :: [].{}

maze : U32, U32 -> List(U32)
maze = |width, height| {
	var $out = []
	var $y = 0.U32
	while $y < height {
		var $x = 0.U32
		while $x < width {
			gap = if (($x // 4) % 2 == 0) $y + 3 > height else $y < 3
			cost = if ($x % 4 == 3 and !gap) Field.wall else 1
			goals =
				if $x == 1 and $y == 1 {
					1
				} else if $x + 2 == width and $y + 2 == height {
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

agents : U32, U32, U32 -> List(Steer.Agent)
agents = |n, width, height| {
	var $out = []
	var $i = 0.U32
	while $i < n {
		x = ($i * 7) % (width * 4)
		y = ($i * 11) % (height * 4)
		$out = $out.append({ x: x.to_f32() / 4 + 0.13, y: y.to_f32() / 4 + 0.17, vx: 0, vy: 0, goal: $i % 3, look: $i })
		$i = $i + 1
	}
	$out
}

steer : Str, U32, U32, U32, F32, F32, U64 -> Str
steer = |name, width, height, count, align, cohere, steps| {
	c = {
		field: { width, height, sets: 2, iterations: 8, count: Bool.True, latency: Fixed(1), max_steps: 4, tag: 9 },
		agents: count,
		cell: 1,
		radius: 0.25,
		near: 1,
		speed: 4,
		response: 8,
		separation: 10,
		alignment: align,
		cohesion: cohere,
	}
	p = Steer.plan(c) ?? crash "plan"
	r = Cpu.start(p.spec, p.graph) ?? crash "start"
	ids = r.store.handles()
	var $store = r.store
	cells = Field.put_cells(r.store, Rec.new(r.cpu), maze(width, height))
	var $rec = Steer.put_agents(r.store, cells, c, 0, agents(count, width, height))
	var $arrivals = Cpu.Arrivals.from_bytes([1, 0, 0, 0])
	var $frames = []
	var $step = 0.U64
	while $step < steps {
		(s1, _) = $store.turn(Vsync).take($arrivals).gate()
		written = Field.params(s1, Steer.params(s1, $rec, c, { count, dt: 1.0 / 30.0 }), c.field, $step == 0)
		(s2, rec) = s1.step(r.compiled, written)
		(cpu, arrivals) = rec.executor().end_frame()
		$arrivals = arrivals
		$rec = rec.with_cpu(cpu)
		$frames = $frames.append($rec.frame(ids))
		$rec = $rec.cleared()
		$store = s2
		$step = $step + 1
	}
	cpu = $rec.executor()
	Rec.case({ name: "rb-crowd steer ${name}", faults: cpu.faults().len(), kernels: p.graph.kernels, buffers: Rec.zeroed(cpu, ids), frames: $frames, extra: "" })
}

expect {
	dbg steer("16x10, 40 agents", 16, 10, 40, 0, 0, 40)
	dbg steer("8x6, 80 agents, flocking", 8, 6, 80, 1, 1, 20)
	Bool.True
}
