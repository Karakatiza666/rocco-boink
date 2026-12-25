import rbgpu.Cpu
import rbgpu.Rg
import rbgpu.Words
import prims.Reduce
import Settle
import "relax.wgsl" as relax_source : Str
import "direction.wgsl" as direction_source : Str

## A flow field on a grid of `width` by `height` cells: an integer distance to the goals of each
## of 1 to 4 goal sets, and a unit vector per cell that leads there. Cell `(x, y)` is number
## `y * width + x`.
##
## A cell word is `Field.cell(cost, goals)`: the cost of a step from the cell (1 to 254, 0 as 1,
## 255 is a wall) and a bit per goal set. A step costs 5 straight and 7 diagonal, times the cost;
## a diagonal step needs both cells beside it open. `relax` is one Jacobi pass, so a new goal
## settles over a few steps (`iterations` passes a step). After a change of cells, restart the
## field for one step (`Settle`): the distances then start again from the goals.
Field :: [].{

	## `count`: read the number of changed cells of each step (`Settle`).
	Config : { width : U32, height : U32, sets : U32, iterations : U32, count : Bool, latency : Rg.Latency, max_steps : U32, tag : U32 }

	Problem : [BadSize, BadSets, BadIterations]

	## The distance of a cell that no goal reaches (also of a wall).
	unreached : U32
	unreached = 0xFFFF_FFFF

	## The cost of a wall cell.
	wall : U32
	wall = 255

	## The longest side of a grid.
	max_side : U32
	max_side = 256

	## The streams of the store.
	stream_cells : U32
	stream_cells = 0

	## Doubled: `sets` distances per cell (stride `4 * sets`).
	stream_distance : U32
	stream_distance = 1

	stream_changed : U32
	stream_changed = 2

	## `sets` vectors of 2 floats per cell (stride `8 * sets`).
	stream_direction : U32
	stream_direction = 3

	## Word 0: the changed cells of the step.
	stream_count : U32
	stream_count = 4

	## The word of a cell: `cost` (255 is a wall) and the goal sets `goals` (bits 0 to 3).
	cell : U32, U32 -> U32
	cell = |cost, goals| cost.min(Field.wall).bitwise_or(goals.bitwise_and(15).shl_wrap(8))

	## The number of cells of a grid.
	cells_of : Field.Config -> U32
	cells_of = |c| c.width * c.height

	## The kernels of `passes`, then those that count. Put them at index 0 of the graph.
	kernels : List(Rg.Kernel)
	kernels = [
		kernel_of(relax_source, [(Read, 0), (Read, 4), (Read, 4), (ReadWrite, 4), (ReadWrite, 4)], relax_twin),
		kernel_of(direction_source, [(Read, 0), (Read, 4), (Read, 4), (ReadWrite, 8)], direction_twin),
	]

	## The passes of one step: `iterations` relaxations, then the directions. `kernel` is the
	## index of `kernels`; `params` is the first of two params windows (`params`); the streams
	## are stream indices, `distance` a doubled one.
	passes : { kernel : U32, params : U32, items : U32, iterations : U32, cells : U32, distance : U32, changed : U32, direction : U32 } -> List(Rg.Pass)
	passes = |p| {
		bind = |w| [Params(p.params + w), Fixed(p.cells), Cur(p.distance), Next(p.distance), Fixed(p.changed)]
		first = { kernel: p.kernel, binds: bind(0), items: Count(p.items), repeat: 1 }
		rest =
			if p.iterations > 1 {
				[{ kernel: p.kernel, binds: bind(1), items: Count(p.items), repeat: p.iterations - 1 }]
			} else {
				[]
			}
		[first].concat(rest).append({ kernel: p.kernel + 1, binds: [Params(p.params + 1), Fixed(p.cells), Cur(p.distance), Fixed(p.direction)], items: Count(p.items), repeat: 1 })
	}

	## The spec and graph of a field store (`Rg.new!`, `Rg.compile!` or `Cpu.start`).
	plan : Field.Config -> Try({ spec : Rg.Spec, graph : Rg.Graph }, Field.Problem)
	plan = |c| {
		if c.width == 0 or c.height == 0 or c.width > Field.max_side or c.height > Field.max_side {
			return Err(BadSize)
		}
		if c.sets == 0 or c.sets > 4 {
			return Err(BadSets)
		}
		if c.iterations == 0 {
			return Err(BadIterations)
		}
		n = Field.cells_of(c)
		one = { stride: 4, doubled: Bool.False }
		levels = Reduce.levels(n)
		scratch_count = levels.len() - 1
		main = [
			one,
			{ stride: 4 * c.sets, doubled: Bool.True },
			one,
			{ stride: 8 * c.sets, doubled: Bool.False },
			one,
		]
		scratch = List.repeat(one, scratch_count)
		ids = scratch.map_with_index(|_, i| 5 + i.to_u32_wrap())
		field = Field.passes({ kernel: 0, params: 0, items: n, iterations: c.iterations, cells: Field.stream_cells, distance: Field.stream_distance, changed: Field.stream_changed, direction: Field.stream_direction })
		counting =
			if c.count {
				Reduce.passes({ kernel: 2, input: Field.stream_changed, len: n, scratch: ids, out: Field.stream_count })
			} else {
				[]
			}
		reads =
			if c.count {
				[Records({ role: Fixed(Field.stream_count), first: 0, count: 1 })]
			} else {
				[]
			}
		Ok({
			spec: {
				capacity: n,
				streams: main.concat(scratch),
				params_windows: 2,
				events: [],
				reads,
				latency: c.latency,
				max_steps: c.max_steps,
				stall_frames: 30,
				tag: c.tag,
			},
			graph: { kernels: Field.kernels.append(Reduce.kernel(Reduce.sum)), passes: field.concat(counting) },
		})
	}

	## Write the cell words (`cells_of` of them, row by row). After it, restart the field.
	put_cells : Rg.Store(b), e, List(U32) -> e where [e.write_header : e, b, U64, U32 -> e, e.u32 : e, U32 -> e]
	put_cells = |store, pen, words|
		words.fold(store.put_range(pen, Field.stream_cells, 0, words.len().to_u32_wrap()), |p, w| p.u32(w))

	## Write the two params windows of a step. `restart`: the distances start from the goals.
	## Write them in each step: the restart is for one step only.
	params : Rg.Store(b), e, Field.Config, Bool -> e where [e.write_header : e, b, U64, U32 -> e, e.u32 : e, U32 -> e]
	params = |store, pen, c, restart| {
		flag = if (restart) 1 else 0
		first = store.params(pen, 0, 16).u32(c.width).u32(c.height).u32(c.sets).u32(flag)
		store.params(first, 1, 16).u32(c.width).u32(c.height).u32(c.sets).u32(0)
	}
}

kernel_of : Str, List(([Read, ReadWrite, Surface], U32)), Rg.Twin -> Rg.Kernel
kernel_of = |source, bindings, twin| {
	gpu: { contract: 1, source, entry: "main", workgroup: 64, bindings: bindings.map_with_index(|(access, stride), i| { slot: i.to_u32_wrap(), access, stride }) },
	twin,
}

# ------------------------------------------------------------------ twins

win : List(List(U8)), U64 -> List(U8)
win = |windows, i| windows.get(i) ?? []

word : List(U8), U64 -> U32
word = |bytes, i| Words.get(bytes, 4 * i)

put : List(U8), U64, U32 -> List(U8)
put = |bytes, i, v| Words.set(bytes, 4 * i, v)

Grid : { width : U64, height : U64, cells : List(U8) }

# The neighbour `d` of cell (x, y): straight ones 0 to 3, diagonal ones 4 to 7.
offset : U32 -> (I64, I64)
offset = |d|
	match d {
		0 => (1, 0)
		1 => (-1, 0)
		2 => (0, 1)
		3 => (0, -1)
		4 => (1, 1)
		5 => (-1, 1)
		6 => (1, -1)
		_ => (-1, -1)
	}

open : Grid, I64, I64 -> Bool
open = |g, x, y|
	if x < 0 or y < 0 or x >= g.width.to_i64_wrap() or y >= g.height.to_i64_wrap() {
		Bool.False
	} else {
		word(g.cells, y.to_u64_wrap() * g.width + x.to_u64_wrap()).bitwise_and(255) != Field.wall
	}

# The number of the neighbour `d` of (x, y), when a step there is allowed.
step_to : Grid, I64, I64, U32 -> Try(U64, [Closed])
step_to = |g, x, y, d| {
	(dx, dy) = offset(d)
	if open(g, x + dx, y + dy) and open(g, x + dx, y) and open(g, x, y + dy) {
		Ok((y + dy).to_u64_wrap() * g.width + (x + dx).to_u64_wrap())
	} else {
		Err(Closed)
	}
}

weight : U32 -> U32
weight = |d| if (d >= 4) 7 else 5

relax_twin : Rg.Twin
relax_twin = |dispatch, windows| {
	params = win(windows, 0)
	cells = win(windows, 1)
	input = win(windows, 2)
	width = word(params, 0).to_u64()
	height = word(params, 1).to_u64()
	sets = word(params, 2).to_u64()
	restart = word(params, 3)
	g = { width, height, cells }
	# Plain loops, not `Words.each`: two lists in one state would be copied at each write.
	items = (dispatch.groups.x.to_u64() * dispatch.workgroup.to_u64()).min(width * height)
	var $out = win(windows, 3)
	var $changed = win(windows, 4)
	var $i = 0.U64
	while $i < items {
		i = $i
		own = word(cells, i)
		blocked = own.bitwise_and(255) == Field.wall
		cost = own.bitwise_and(255).max(1)
		x = (i % width).to_i64_wrap()
		y = (i // width).to_i64_wrap()
		var $flag = restart
		var $k = 0.U64
		while $k < sets {
			j = i * sets + $k
			old = word(input, j)
			var $best = Field.unreached
			if !blocked {
				if own.bitwise_and((256.U32).shl_wrap($k.to_u8_wrap())) != 0 {
					$best = 0
				} else if restart == 0 {
					$best = old
					var $d = 0.U32
					while $d < 8 {
						match step_to(g, x, y, $d) {
							Ok(n) => {
								v = word(input, n * sets + $k)
								if v != Field.unreached {
									$best = $best.min(v + weight($d) * cost)
								}
							}
							Err(_) => {}
						}
						$d = $d + 1
					}
				}
			}
			$out = put($out, j, $best)
			if $best != old {
				$flag = 1
			}
			$k = $k + 1
		}
		$changed = put($changed, i, $flag)
		$i = $i + 1
	}
	[params, cells, input, $out, $changed]
}

direction_twin : Rg.Twin
direction_twin = |dispatch, windows| {
	params = win(windows, 0)
	cells = win(windows, 1)
	dist = win(windows, 2)
	width = word(params, 0).to_u64()
	height = word(params, 1).to_u64()
	sets = word(params, 2).to_u64()
	g = { width, height, cells }
	items = (dispatch.groups.x.to_u64() * dispatch.workgroup.to_u64()).min(width * height)
	var $out = win(windows, 3)
	var $i = 0.U64
	while $i < items {
		i = $i
		cost = word(cells, i).bitwise_and(255).max(1)
		x = (i % width).to_i64_wrap()
		y = (i // width).to_i64_wrap()
		var $k = 0.U64
		while $k < sets {
			own = word(dist, i * sets + $k)
			var $best = Field.unreached
			var $vx = 0.F32
			var $vy = 0.F32
			if own != Field.unreached {
				var $d = 0.U32
				while $d < 8 {
					match step_to(g, x, y, $d) {
						Ok(n) => {
							v = word(dist, n * sets + $k)
							if v < own {
								through = v + weight($d) * cost
								if through < $best {
									$best = through
									(dx, dy) = offset($d)
									scale = if ($d >= 4) 0.70710677.F32 else 1.F32
									$vx = dx.to_f32() * scale
									$vy = dy.to_f32() * scale
								}
							}
						}
						Err(_) => {}
					}
					$d = $d + 1
				}
			}
			at = i * sets + $k
			$out = Words.set_f32($out, 8 * at, $vx)
			$out = Words.set_f32($out, 8 * at + 4, $vy)
			$k = $k + 1
		}
		$i = $i + 1
	}
	[params, cells, dist, $out]
}

# ------------------------------------------------------------------ tests: the graph on the CPU

Run : { store : Rg.Store(Cpu.Buf), compiled : Rg.Compiled(U32), cpu : Cpu, config : Field.Config, settle : Settle, steps : U64 }

config : U32, U32, U32, U32 -> Field.Config
config = |width, height, sets, iterations| { width, height, sets, iterations, count: Bool.True, latency: Fixed(1), max_steps: 4, tag: 9 }

start : Field.Config, List(U32) -> Run
start = |c, words| {
	p = Field.plan(c) ?? crash "plan"
	r = Cpu.start(p.spec, p.graph) ?? crash "start"
	cpu = Field.put_cells(r.store, r.cpu, words)
	{ store: r.store, compiled: r.compiled, cpu, config: c, settle: Settle.new, steps: 0 }
}

# One step as a caller makes it: the gate, the settle answers, the params, the step.
turn : Run -> Run
turn = |r| {
	(gated, g) = r.store.gate()
	(from, to) =
		match g {
			Ready(x) => (x.from, x.to)
			Lost(x) => (x.from, x.to)
			Hold => crash "hold"
		}
	read = r.settle.answers(gated, from, to)
	if read.settled() {
		{ ..r, store: gated, settle: read }
	} else {
		(settle, restart) = read.begin(gated.next_step())
		cpu0 = Field.params(gated, r.cpu, r.config, restart)
		(stepped, cpu1) = gated.step(r.compiled, cpu0)
		(cpu2, arrivals) = cpu1.end_frame()
		{ ..r, store: stepped.take(arrivals), cpu: cpu2, settle, steps: r.steps + 1 }
	}
}

# Steps until the field is settled, at most `limit`.
run : Run, U64 -> Run
run = |r0, limit| {
	var $r = r0
	var $i = 0.U64
	while $i < limit and !$r.settle.settled() {
		$r = turn($r)
		$i = $i + 1
	}
	$r
}

buffer : Run, U32 -> List(U32)
buffer = |r, stream|
	match r.store.current(stream) {
		Ok(c) => Words.words_of(r.cpu.bytes_of(c.buf))
		Err(_) => []
	}

distances : Run -> List(U32)
distances = |r| buffer(r, Field.stream_distance)

# The direction (x, y) of cell i of set k.
direction_of : Run, U32, U32 -> (F32, F32)
direction_of = |r, i, k| {
	words = buffer(r, Field.stream_direction)
	at = 2 * (i * r.config.sets + k).to_u64()
	(F32.from_bits(words.get(at) ?? 0), F32.from_bits(words.get(at + 1) ?? 0))
}

# ------------------------------------------------------------------ tests: the Dijkstra oracle

# Independent of the twins: an ordinary Dijkstra from the goals of set `k`, over a list of the
# open cells, with the same step costs.
oracle : U32, U32, List(U32), U32 -> List(U32)
oracle = |width, height, words, k| {
	w = width.to_u64()
	h = height.to_u64()
	free = |x, y| x < w and y < h and (words.get(y * w + x) ?? 255).bitwise_and(255) != 255
	var $dist = List.repeat(Field.unreached, w * h)
	var $open = []
	var $i = 0.U64
	while $i < w * h {
		c = words.get($i) ?? 255
		if c.bitwise_and(255) != 255 and c.bitwise_and((256.U32).shl_wrap(k.to_u8_wrap())) != 0 {
			$dist = poke($dist, $i, 0)
			$open = $open.append($i)
		}
		$i = $i + 1
	}
	var $done = List.repeat(Bool.False, w * h)
	while !$open.is_empty() {
		var $best = 0.U64
		var $j = 1.U64
		while $j < $open.len() {
			if ($dist.get($open.get($j) ?? 0) ?? 0) < ($dist.get($open.get($best) ?? 0) ?? 0) {
				$best = $j
			}
			$j = $j + 1
		}
		u = $open.get($best) ?? 0
		$open = $open.drop_at($best)
		if !($done.get(u) ?? Bool.True) {
			$done = poke($done, u, Bool.True)
			ux = u % w
			uy = u // w
			for (dx, dy, len) in [(2, 1, 5), (0, 1, 5), (1, 2, 5), (1, 0, 5), (2, 2, 7), (0, 2, 7), (2, 0, 7), (0, 0, 7)] {
				# `dx` and `dy` are offsets plus 1.
				vx = ux + dx
				vy = uy + dy
				if vx >= 1 and vy >= 1 {
					x = vx - 1
					y = vy - 1
					if free(x, y) and free(x, uy) and free(ux, y) {
						v = y * w + x
						cost = (words.get(v) ?? 1).bitwise_and(255).max(1)
						through = ($dist.get(u) ?? 0) + len * cost
						if through < ($dist.get(v) ?? 0) {
							$dist = poke($dist, v, through)
							$open = $open.append(v)
						}
					}
				}
			}
		}
	}
	$dist
}

# `list` with `v` at `i`; past the end it is left out. `list.set(i, v) ?? list` would keep a
# second reference to the list, so that every write copied the whole list.
poke : List(a), U64, a -> List(a)
poke = |list, i, v|
	if i < list.len() {
		list.set(i, v) ?? []
	} else {
		list
	}

# The words of set `k` of each cell.
of_set : List(U32), U32, U32 -> List(U32)
of_set = |words, sets, k| {
	var $out = []
	var $i = k.to_u64()
	while $i < words.len() {
		$out = $out.append(words.get($i) ?? 0)
		$i = $i + sets.to_u64()
	}
	$out
}

# A maze from text rows: `#` a wall, `g` a goal of set 0, `h` of set 1, a digit a cost, else 1.
maze : List(Str) -> List(U32)
maze = |rows|
	rows.fold(
		[],
		|out, row|
			row.to_utf8().fold(
				out,
				|acc, ch| {
					word1 =
						if ch == '#' {
							Field.cell(Field.wall, 0)
						} else if ch == 'g' {
							Field.cell(1, 1)
						} else if ch == 'h' {
							Field.cell(1, 2)
						} else if ch >= '2' and ch <= '9' {
							Field.cell((ch - '0').to_u32(), 0)
						} else {
							Field.cell(1, 0)
						}
					acc.append(word1)
				},
			),
	)

# A wall with one gap, a slow patch, a closed room, two goals.
small : List(Str)
small = [
	"...........#....",
	".g.........#..h.",
	"...####....#....",
	"...#999....#....",
	"...#999....#....",
	"...####.........",
	"...........#....",
	"...........####.",
	"..#####....#..#.",
	"..#...#....#..#.",
	"..#.#.#....####.",
	"..#...#.........",
	"..#####.........",
	"................",
]

# A 32 by 32 maze: walls of every fourth column with a gap at alternate ends, a few costs.
big : List(U32)
big = {
	var $out = []
	var $y = 0.U32
	while $y < 32 {
		var $x = 0.U32
		while $x < 32 {
			gap =
				if ($x // 4) % 2 == 0 {
					$y > 28
				} else {
					$y < 3
				}
			cost =
				if $x % 4 == 3 and !gap {
					Field.wall
				} else if ($x * 7 + $y * 13) % 11 == 0 {
					4
				} else {
					1
				}
			goals =
				if $x == 1 and $y == 1 {
					1
				} else if $x == 29 and $y == 30 {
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

matches : Run, List(U32), U32 -> Bool
matches = |r, words, k| of_set(distances(r), r.config.sets, k) == oracle(r.config.width, r.config.height, words, k)

# The settled field equals Dijkstra, in each set, and no fault.
expect {
	r = run(start(config(16, 14, 2, 8), maze(small)), 60)
	r.settle.settled() and matches(r, maze(small), 0) and matches(r, maze(small), 1) and r.cpu.faults() == []
}

# A 32 by 32 maze.
expect {
	r = run(start(config(32, 32, 1, 32), big), 30)
	r.settle.settled() and matches(r, big, 0) and r.cpu.faults() == []
}

# The oracle itself on a known field: a corridor of costs, and a wall that closes it.
expect oracle(4, 1, maze(["g3.#"]), 0) == [0, 15, 20, Field.unreached]

expect {
	# A diagonal costs 7; a corner of two walls is not squeezed through.
	open_grid = oracle(2, 2, maze(["g.", ".."]), 0)
	corner = oracle(2, 2, maze(["g#", "#."]), 0)
	open_grid == [0, 5, 5, 7] and corner == [0, Field.unreached, Field.unreached, Field.unreached]
}

# The corner rule in the kernels, and the unit vectors.
expect {
	r = run(start(config(2, 2, 1, 4), maze(["g#", "#."])), 20)
	distances(r) == [0, Field.unreached, Field.unreached, Field.unreached] and direction_of(r, 3, 0) == (0, 0)
}

expect {
	r = run(start(config(3, 3, 1, 4), maze(["g..", "...", "..."])), 20)
	d = 0.70710677.F32
	n = 0.F32 - d
	distances(r) == [0, 5, 10, 5, 7, 12, 10, 12, 14]
		and direction_of(r, 0, 0) == (0, 0)
		and direction_of(r, 1, 0) == (-1, 0)
		and direction_of(r, 3, 0) == (0, -1)
		and direction_of(r, 4, 0) == (n, n)
		and direction_of(r, 8, 0) == (n, n)
		and direction_of(r, 5, 0) == (-1, 0)
}

# A tie goes to the first neighbour: east before west.
expect {
	r = run(start(config(3, 3, 1, 4), maze(["...", "g.g", "..."])), 20)
	direction_of(r, 4, 0) == (1, 0)
}

# Every reached cell but a goal leads to a cell that is one step nearer: walking the directions
# from each cell ends at a goal in no wall.
walk_ok : Run, List(U32), U32 -> Bool
walk_ok = |r, words, k| {
	dist = of_set(distances(r), r.config.sets, k)
	vectors = buffer(r, Field.stream_direction)
	width = r.config.width
	var $ok = Bool.True
	var $i = 0.U32
	while $i < Field.cells_of(r.config) {
		own = dist.get($i.to_u64()) ?? 0
		at = 2 * ($i * r.config.sets + k).to_u64()
		(vx, vy) = (F32.from_bits(vectors.get(at) ?? 0), F32.from_bits(vectors.get(at + 1) ?? 0))
		if own == 0 or own == Field.unreached {
			$ok = $ok and vx == 0 and vy == 0
		} else {
			sign = |v|
				if v > 0 {
					1.U32
				} else if v < 0 {
					0xFFFF_FFFF
				} else {
					0
				}
			x = ($i % width).plus_wrap(sign(vx))
			y = ($i // width).plus_wrap(sign(vy))
			n = y * width + x
			len =
				if vx != 0 and vy != 0 {
					7
				} else {
					5
				}
			cost = (words.get($i.to_u64()) ?? 1).bitwise_and(255)
			$ok = $ok and (vx != 0 or vy != 0) and x < width and y < r.config.height and (dist.get(n.to_u64()) ?? 0) + len * cost == own
		}
		$i = $i + 1
	}
	$ok
}

expect {
	r = run(start(config(16, 14, 2, 8), maze(small)), 60)
	walk_ok(r, maze(small), 0) and walk_ok(r, maze(small), 1)
}

# Settle: the count of a step is 0 only when nothing moved. A goal that moves restarts the field.
count_of : Run -> U32
count_of = |r| buffer(r, Field.stream_count).get(0) ?? 0

expect {
	r = run(start(config(16, 14, 2, 8), maze(small)), 60)
	count_of(r) == 0 and r.steps > 2 and r.steps < 20 and turn(r).steps == r.steps
}

# One pass a step settles too, after more steps; the first answer is not 0.
expect {
	r = run(start(config(16, 14, 2, 1), maze(small)), 100)
	first = turn(start(config(16, 14, 2, 1), maze(small)))
	r.settle.settled() and matches(r, maze(small), 0) and r.steps > 20 and count_of(first) == 16 * 14
}

# A restart step never settles: two restarts in a row give the same words.
expect {
	a = turn(start(config(16, 14, 2, 1), maze(small)))
	b = turn({ ..a, settle: a.settle.touch() })
	c = turn(b)
	count_of(b) == 16 * 14 and !c.settle.settled()
}

# The restart is for the first pass of its step only: the other passes relax.
expect {
	r = turn(start(config(5, 1, 1, 4), maze(["g...."])))
	distances(r) == [0, 5, 10, 15, Field.unreached]
}

# `iterations` relaxations, the directions and one count pass.
expect start(config(3, 1, 1, 4), maze(["g.."])).compiled.dispatches() == 6 and start(config(3, 1, 1, 1), maze(["g.."])).compiled.dispatches() == 3

# With a later latency, an answer of a step before the restart does not settle the field.
expect {
	a = run(start({ ..config(9, 3, 1, 8), latency: Fixed(2) }, maze(["g........", ".........", "........."])), 20)
	words = maze([".........", ".........", "........g"])
	cpu = Field.put_cells(a.store, a.cpu, words)
	b = run({ ..a, cpu, settle: a.settle.touch(), steps: 0 }, 20)
	a.settle.settled() and b.settle.settled() and matches(b, words, 0)
}

# A new goal after the field settled: the touch restarts it, and it settles on the new goals.
expect {
	a = run(start(config(16, 14, 2, 8), maze(small)), 60)
	moved = maze(small).set(16 + 1, Field.cell(1, 0)) ?? []
	words = moved.set(13 * 16 + 15, Field.cell(1, 1)) ?? []
	cpu = Field.put_cells(a.store, a.cpu, words)
	b = run({ ..a, cpu, settle: a.settle.touch(), steps: 0 }, 60)
	b.settle.settled() and b.steps > 2 and matches(b, words, 0) and matches(b, words, 1) and b.cpu.faults() == []
}

# A wall that closes the gap: cells beyond it are unreached, not left with old distances.
expect {
	a = run(start(config(16, 14, 2, 8), maze(small)), 60)
	words = (maze(small).set(5 * 16 + 11, Field.cell(Field.wall, 0)) ?? []).set(6 * 16 + 12, Field.cell(Field.wall, 0)) ?? []
	cpu = Field.put_cells(a.store, a.cpu, words)
	b = run({ ..a, cpu, settle: a.settle.touch(), steps: 0 }, 80)
	b.settle.settled() and matches(b, words, 0) and matches(b, words, 1)
}

# A field with no goal is all unreached, with no direction.
expect {
	r = run(start(config(4, 3, 1, 4), maze(["....", "....", "...."])), 10)
	r.settle.settled() and distances(r) == List.repeat(Field.unreached, 12) and direction_of(r, 5, 0) == (0, 0)
}

# Cost 0 counts as 1.
expect {
	r = run(start(config(3, 1, 1, 4), [Field.cell(0, 1), Field.cell(0, 0), Field.cell(0, 0)]), 10)
	distances(r) == [0, 5, 10]
}

# Cell words.
expect Field.cell(1, 0) == 1 and Field.cell(300, 0) == 255 and Field.cell(7, 0x1F) == 0x0F07

# The limits of a plan.
expect Field.plan(config(0, 1, 1, 1)).is_err() and Field.plan(config(1, 0, 1, 1)).is_err() and Field.plan(config(257, 1, 1, 1)).is_err() and Field.plan(config(1, 257, 1, 1)).is_err()

expect Field.plan(config(1, 1, 0, 1)).is_err() and Field.plan(config(1, 1, 5, 1)).is_err() and Field.plan(config(1, 1, 1, 0)).is_err()

expect Field.plan(config(256, 256, 4, 8)).is_ok()

# The graph passes the checks of a WebGPU device at the largest size.
expect {
	p = Field.plan(config(256, 256, 4, 8)) ?? crash "plan"
	Rg.check(p.spec, p.graph, { ..Rg.default_limits, storage_buffers: 5 }).is_ok()
}

# A grid with more than 64 cells counts in two levels.
expect {
	words = List.repeat(1, 72).set(0, Field.cell(1, 1)) ?? []
	r = run(start(config(9, 8, 1, 10), words), 20)
	r.settle.settled() and matches(r, words, 0)
}

# With no count: no read, and the caller restarts by hand.
expect {
	c = { ..config(3, 1, 1, 4), count: Bool.False }
	p = Field.plan(c) ?? crash "plan"
	p.spec.reads.is_empty() and p.graph.passes.len() == 3 and (Field.plan(config(3, 1, 1, 4)) ?? crash "plan").graph.passes.len() == 4
}
