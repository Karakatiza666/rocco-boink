import math.Math
import rbgpu.Cpu
import rbgpu.Rg
import rbgpu.Words
import prims.Grid
import prims.Reduce
import prims.Scan
import Field
import Settle
import "keys.wgsl" as keys_source : Str
import "follow.wgsl" as follow_source : Str
import "steer.wgsl" as steer_source : Str
import "integrate.wgsl" as integrate_source : Str

## Agents that follow a `Field` and keep off each other, in one store with the field. A step is
## the field passes, then: `keys` (the neighbour cell of each agent), the grid of `rb-gpu-prims`,
## `follow` (the wanted velocity from the field), `steer` (separation, alignment and cohesion
## with the agents of the 9 cells around, speed limit, the push out of overlaps) and `integrate`
## (move, field bounds, wall cells).
##
## Positions are in the units of the field: cell `(x, y)` covers `x * cell` to `(x + 1) * cell`.
## An agent follows the goal set `goal`; an agent with `goal` at or above the sets of the field is
## dead: it is not moved and no agent sees it. An agent stops in a cell with no direction (its
## goal, or a cell that no goal reaches).
Steer :: [].{

	## `agents`: the most agents. `cell`: the side of a field cell, at least `2 * radius`. `near`:
	## the distance at which agents see each other, at least `2 * radius`. `response` (per
	## second) pulls the velocity to the wanted one; `separation` (units per second squared),
	## `alignment` (per second) and `cohesion` (per second squared) weigh the neighbour terms.
	Config : {
		field : Field.Config,
		agents : U32,
		cell : F32,
		radius : F32,
		near : F32,
		speed : F32,
		response : F32,
		separation : F32,
		alignment : F32,
		cohesion : F32,
	}

	## One agent record (stride 24).
	Agent : { x : F32, y : F32, vx : F32, vy : F32, goal : U32, look : U32 }

	Problem : [Field(Field.Problem), BadAgents, BadSize]

	## The most agents of a store.
	max_agents : U32
	max_agents = 8192

	## The most neighbour cells.
	max_cells : U32
	max_cells = 65536

	## The kernels of both graphs: those of `Field`, those of the grid, then `keys`, `follow`,
	## `steer` and `integrate`.
	kernels : List(Rg.Kernel)
	kernels = Field.kernels.append(Reduce.kernel(Reduce.sum)).concat(Grid.kernels).concat(own_kernels)

	## The columns and rows of the neighbour grid.
	grid : Steer.Config -> { cols : U32, rows : U32 }
	grid = |c| {
		cols: cells_along(c.field.width, c.cell, c.near),
		rows: cells_along(c.field.height, c.cell, c.near),
	}

	## The doubled stream of the agents: what a draw reads (`store.current`).
	agents_stream : Steer.Config -> U32
	agents_stream = |c| {
		n = Field.cells_of(c.field)
		5 + (Reduce.levels(n).len() - 1).to_u32_wrap()
	}

	## The spec, the graph of a step with the field passes (`graph`) and the graph of a step when
	## the field is settled (`settled`). Both have the kernels of `kernels`, so they can share
	## pipelines. The store starts with the field streams of `Field`, so `Field.put_cells`,
	## `Field.params` and `Settle` work on it. Its slot count is the larger of `agents` and the
	## field cells.
	plan : Steer.Config -> Try({ spec : Rg.Spec, graph : Rg.Graph, settled : Rg.Graph }, Steer.Problem)
	plan = |c| {
		field =
			match Field.plan(c.field) {
				Ok(p) => p
				Err(e) => return Err(Field(e))
			}
		if c.agents == 0 or c.agents > Steer.max_agents {
			return Err(BadAgents)
		}
		body = 2 * c.radius
		if !(c.radius > 0 and c.cell >= body and c.near >= body and c.speed >= 0) {
			return Err(BadSize)
		}
		wide = c.field.width.to_f32() * c.cell / c.near
		high = c.field.height.to_f32() * c.cell / c.near
		if !(wide <= 65536 and high <= 65536) {
			return Err(BadSize)
		}
		g = Steer.grid(c)
		cells = g.cols.to_u64() * g.rows.to_u64()
		if cells > Steer.max_cells.to_u64() {
			return Err(BadSize)
		}
		cells32 = cells.to_u32_wrap()
		capacity = c.agents.max(Field.cells_of(c.field))
		base = Steer.agents_stream(c)
		want = base + 1
		keys = base + 2
		counts = base + 3
		starts = base + 4
		sorted = base + 5
		levels = Scan.levels(cells32 + 1)
		words = |w| { stride: Grid.stride(w, capacity), doubled: Bool.False }
		one = { stride: 4, doubled: Bool.False }
		streams = field.spec.streams
			.concat([{ stride: 24, doubled: Bool.True }, { stride: 16, doubled: Bool.False }, one, words(cells32 + 1), words(cells32 + 1), one])
			.concat(levels.map(words))
		scratch = levels.map_with_index(|_, i| Fixed(base + 6 + i.to_u32_wrap()))
		first = field.graph.kernels.len().to_u32_wrap()
		own = first + Grid.kernels.len().to_u32_wrap()
		items = Count(c.agents)
		steering = [{ kernel: own, binds: [Params(3), Cur(base), Fixed(keys)], items, repeat: 1 }]
			.concat(Grid.passes({ kernel: first, params: 2, cells: cells32, keys: Fixed(keys), counts: Fixed(counts), starts: Fixed(starts), sorted: Fixed(sorted), scratch }))
			.concat([
				{ kernel: own + 1, binds: [Params(3), Cur(base), Fixed(Field.stream_direction), Fixed(want)], items, repeat: 1 },
				{ kernel: own + 2, binds: [Params(3), Cur(base), Fixed(starts), Fixed(sorted), Fixed(want)], items, repeat: 1 },
				{ kernel: own + 3, binds: [Params(3), Cur(base), Fixed(want), Fixed(Field.stream_cells), Next(base)], items, repeat: 1 },
			])
		Ok({
			spec: { ..field.spec, capacity, streams, params_windows: 4 },
			graph: { kernels: Steer.kernels, passes: field.graph.passes.concat(steering) },
			settled: { kernels: Steer.kernels, passes: steering },
		})
	}

	## Write `agents` into slots `first` onward (before the step).
	put_agents : Rg.Store(b), e, Steer.Config, U32, List(Steer.Agent) -> e where [e.write_header : e, b, U64, U32 -> e, e.u32 : e, U32 -> e, e.f32 : e, F32 -> e]
	put_agents = |store, pen, c, first, agents|
		agents.fold(
			store.put_range(pen, Steer.agents_stream(c), first, agents.len().to_u32_wrap()),
			|p, a| p.f32(a.x).f32(a.y).f32(a.vx).f32(a.vy).u32(a.goal).u32(a.look),
		)

	## Write the params windows of the grid and of the agents, in each step. `count`: the slots in
	## use (at most `agents`). Write `Field.params` too, when the graph has the field passes.
	params : Rg.Store(b), e, Steer.Config, { count : U32, dt : F32 } -> e where [e.write_header : e, b, U64, U32 -> e, e.u32 : e, U32 -> e, e.f32 : e, F32 -> e]
	params = |store, pen, c, v| {
		g = Steer.grid(c)
		n = v.count.min(c.agents)
		first = Grid.params(store, pen, 2, { n, cells: g.cols * g.rows })
		store.params(first, 3, 60)
			.f32(v.dt)
			.f32(c.speed)
			.f32(c.radius)
			.f32(c.near)
			.f32(c.cell)
			.u32(c.field.width)
			.u32(c.field.height)
			.u32(c.field.sets)
			.u32(g.cols)
			.u32(g.rows)
			.u32(n)
			.f32(c.response)
			.f32(c.separation)
			.f32(c.alignment)
			.f32(c.cohesion)
	}
}

own_kernels : List(Rg.Kernel)
own_kernels = [
	kernel_of(keys_source, [(Read, 0), (Read, 24), (ReadWrite, 4)], keys_twin),
	kernel_of(follow_source, [(Read, 0), (Read, 24), (Read, 8), (ReadWrite, 16)], follow_twin),
	kernel_of(steer_source, [(Read, 0), (Read, 24), (Read, 4), (Read, 4), (ReadWrite, 16)], steer_twin),
	kernel_of(integrate_source, [(Read, 0), (Read, 24), (Read, 16), (Read, 4), (ReadWrite, 24)], integrate_twin),
]

kernel_of : Str, List(([Read, ReadWrite, Surface], U32)), Rg.Twin -> Rg.Kernel
kernel_of = |source, bindings, twin| {
	gpu: { contract: 1, source, entry: "main", workgroup: 64, bindings: bindings.map_with_index(|(access, stride), i| { slot: i.to_u32_wrap(), access, stride }) },
	twin,
}

# The neighbour cells along a side of `side` field cells: enough cells of `near` to cover it.
cells_along : U32, F32, F32 -> U32
cells_along = |side, cell, near| {
	q = side.to_f32() * cell / near
	whole = q.to_u32_wrap()
	up = if (whole.to_f32() < q) whole + 1 else whole
	up.max(1)
}

# ------------------------------------------------------------------ twins

# The CPU forms run the invocations in id order, with the same float operations in the same
# order as the WGSL.

win : List(List(U8)), U64 -> List(U8)
win = |windows, i| windows.get(i) ?? []

word : List(U8), U64 -> U32
word = |bytes, i| Words.get(bytes, 4 * i)

float : List(U8), U64 -> F32
float = |bytes, i| Words.get_f32(bytes, 4 * i)

put_f : List(U8), U64, F32 -> List(U8)
put_f = |bytes, i, v| Words.set_f32(bytes, 4 * i, v)

Vec : { x : F32, y : F32 }

Params : {
	dt : F32,
	speed : F32,
	radius : F32,
	near : F32,
	cell : F32,
	width : U32,
	height : U32,
	sets : U32,
	cols : U32,
	rows : U32,
	n : U32,
	response : F32,
	separation : F32,
	alignment : F32,
	cohesion : F32,
}

params_of : List(U8) -> Params
params_of = |p| {
	dt: float(p, 0),
	speed: float(p, 1),
	radius: float(p, 2),
	near: float(p, 3),
	cell: float(p, 4),
	width: word(p, 5),
	height: word(p, 6),
	sets: word(p, 7),
	cols: word(p, 8),
	rows: word(p, 9),
	n: word(p, 10),
	response: float(p, 11),
	separation: float(p, 12),
	alignment: float(p, 13),
	cohesion: float(p, 14),
}

# The invocations of a kernel over agents: at most the dispatch, the slots in use and the slots
# of the agents window.
invocations : Rg.Dispatch, Params, List(U8) -> U64
invocations = |d, p, agents|
	(d.groups.x.to_u64() * d.workgroup.to_u64()).min(p.n.to_u64()).min(agents.len() // 24)

agent : List(U8), U64 -> Steer.Agent
agent = |bytes, i| {
	at = 6 * i
	{ x: float(bytes, at), y: float(bytes, at + 1), vx: float(bytes, at + 2), vy: float(bytes, at + 3), goal: word(bytes, at + 4), look: word(bytes, at + 5) }
}

# The column or row of a coordinate, in 0 to count - 1.
index_of : F32, F32, U32 -> U32
index_of = |v, size, count| {
	q = v / size
	last = count - 1
	if q <= 0 {
		0
	} else if q >= last.to_f32() {
		last
	} else {
		q.to_u32_wrap()
	}
}

clamp : F32, F32, F32 -> F32
clamp = |v, low, high|
	if v < low {
		low
	} else if v > high {
		high
	} else {
		v
	}

keys_twin : Rg.Twin
keys_twin = |d, windows| {
	params = win(windows, 0)
	agents = win(windows, 1)
	p = params_of(params)
	items = invocations(d, p, agents)
	var $keys = win(windows, 2)
	var $i = 0.U64
	while $i < items {
		a = agent(agents, $i)
		key =
			if a.goal < p.sets {
				index_of(a.y, p.near, p.rows) * p.cols + index_of(a.x, p.near, p.cols)
			} else {
				0xFFFF_FFFF
			}
		$keys = Words.set($keys, 4 * $i, key)
		$i = $i + 1
	}
	[params, agents, $keys]
}

# The direction of goal set `goal` in field cell (x, y).
flow : List(U8), Params, U32, U32, U32 -> Vec
flow = |directions, p, x, y, goal| {
	at = 2 * ((y * p.width + x) * p.sets + goal).to_u64()
	{ x: float(directions, at), y: float(directions, at + 1) }
}

# The wanted velocity of a live agent.
wanted : List(U8), Params, Steer.Agent -> Vec
wanted = |directions, p, a| {
	own = flow(directions, p, index_of(a.x, p.cell, p.width), index_of(a.y, p.cell, p.height), a.goal)
	if own.x == 0 and own.y == 0 {
		return { x: 0, y: 0 }
	}
	gx = clamp(a.x / p.cell - 0.5, 0, (p.width - 1).to_f32())
	gy = clamp(a.y / p.cell - 0.5, 0, (p.height - 1).to_f32())
	x0 = gx.to_u32_wrap()
	y0 = gy.to_u32_wrap()
	x1 = (x0 + 1).min(p.width - 1)
	y1 = (y0 + 1).min(p.height - 1)
	fx = gx - x0.to_f32()
	fy = gy - y0.to_f32()
	v00 = flow(directions, p, x0, y0, a.goal)
	v10 = flow(directions, p, x1, y0, a.goal)
	v01 = flow(directions, p, x0, y1, a.goal)
	v11 = flow(directions, p, x1, y1, a.goal)
	sx = (v00.x * (1 - fx) + v10.x * fx) * (1 - fy) + (v01.x * (1 - fx) + v11.x * fx) * fy
	sy = (v00.y * (1 - fx) + v10.y * fx) * (1 - fy) + (v01.y * (1 - fx) + v11.y * fx) * fy
	len = Math.sqrt(sx * sx + sy * sy)
	way =
		if len >= 0.5 {
			{ x: sx / len, y: sy / len }
		} else {
			own
		}
	{ x: way.x * p.speed, y: way.y * p.speed }
}

follow_twin : Rg.Twin
follow_twin = |d, windows| {
	params = win(windows, 0)
	agents = win(windows, 1)
	directions = win(windows, 2)
	p = params_of(params)
	items = invocations(d, p, agents)
	var $want = win(windows, 3)
	var $i = 0.U64
	while $i < items {
		a = agent(agents, $i)
		var $v = { x: 0.F32, y: 0.F32 }
		if a.goal < p.sets {
			$v = wanted(directions, p, a)
		}
		at = 4 * $i
		$want = put_f($want, at, $v.x)
		$want = put_f($want, at + 1, $v.y)
		$want = put_f($want, at + 2, 0)
		$want = put_f($want, at + 3, 0)
		$i = $i + 1
	}
	[params, agents, directions, $want]
}

Near : { apart : Vec, push : Vec, velocity : Vec, centre : Vec, count : U32 }

# Agent j as a neighbour of agent i.
meet : Near, Params, Steer.Agent, Steer.Agent, Bool -> Near
meet = |sum, p, a, b, before| {
	dx = a.x - b.x
	dy = a.y - b.y
	d2 = dx * dx + dy * dy
	if !(d2 < p.near * p.near) {
		return sum
	}
	d = Math.sqrt(d2)
	n =
		if d > 0 {
			{ x: dx / d, y: dy / d }
		} else if before {
			{ x: -1, y: 0 }
		} else {
			{ x: 1, y: 0 }
		}
	close = 1 - d / p.near
	body = 2 * p.radius
	push =
		if d < body {
			half = (body - d) * 0.5
			{ x: sum.push.x + n.x * half, y: sum.push.y + n.y * half }
		} else {
			sum.push
		}
	{
		apart: { x: sum.apart.x + n.x * close, y: sum.apart.y + n.y * close },
		push,
		velocity: { x: sum.velocity.x + b.vx, y: sum.velocity.y + b.vy },
		centre: { x: sum.centre.x + b.x, y: sum.centre.y + b.y },
		count: sum.count + 1,
	}
}

# The neighbours of agent i: the first 32 of each of the 9 cells around it.
around : Params, List(U8), List(U8), List(U8), U64 -> Near
around = |p, agents, starts, sorted, i| {
	a = agent(agents, i)
	cx = index_of(a.x, p.near, p.cols)
	cy = index_of(a.y, p.near, p.rows)
	zero = { x: 0.F32, y: 0.F32 }
	var $sum = { apart: zero, push: zero, velocity: zero, centre: zero, count: 0.U32 }
	var $y = if (cy == 0) 0 else cy - 1
	while $y <= (cy + 1).min(p.rows - 1) {
		var $x = if (cx == 0) 0 else cx - 1
		while $x <= (cx + 1).min(p.cols - 1) {
			c = ($y * p.cols + $x).to_u64()
			first = word(starts, c).to_u64()
			end = word(starts, c + 1).to_u64().min(first + 32)
			var $k = first
			while $k < end {
				j = word(sorted, $k).to_u64()
				if j != i {
					$sum = meet($sum, p, a, agent(agents, j), i < j)
				}
				$k = $k + 1
			}
			$x = $x + 1
		}
		$y = $y + 1
	}
	$sum
}

steer_twin : Rg.Twin
steer_twin = |d, windows| {
	params = win(windows, 0)
	agents = win(windows, 1)
	starts = win(windows, 2)
	sorted = win(windows, 3)
	p = params_of(params)
	items = invocations(d, p, agents)
	var $want = win(windows, 4)
	var $i = 0.U64
	while $i < items {
		a = agent(agents, $i)
		if a.goal < p.sets {
			s = around(p, agents, starts, sorted, $i)
			at = 4 * $i
			var $fx = (float($want, at) - a.vx) * p.response + s.apart.x * p.separation
			var $fy = (float($want, at + 1) - a.vy) * p.response + s.apart.y * p.separation
			if s.count > 0 {
				k = s.count.to_f32()
				$fx = $fx + ((s.velocity.x / k - a.vx) * p.alignment + (s.centre.x / k - a.x) * p.cohesion)
				$fy = $fy + ((s.velocity.y / k - a.vy) * p.alignment + (s.centre.y / k - a.y) * p.cohesion)
			}
			var $vx = a.vx + $fx * p.dt
			var $vy = a.vy + $fy * p.dt
			len = Math.sqrt($vx * $vx + $vy * $vy)
			if len > p.speed {
				scale = p.speed / len
				$vx = $vx * scale
				$vy = $vy * scale
			}
			$want = put_f($want, at, $vx)
			$want = put_f($want, at + 1, $vy)
			$want = put_f($want, at + 2, s.push.x)
			$want = put_f($want, at + 3, s.push.y)
		}
		$i = $i + 1
	}
	[params, agents, starts, sorted, $want]
}

# The field cells: what `integrate` reads of them.
wall_at : List(U8), Params, I64, I64 -> Bool
wall_at = |cells, p, x, y|
	if x < 0 or y < 0 or x >= p.width.to_i64() or y >= p.height.to_i64() {
		Bool.False
	} else {
		word(cells, y.to_u64_wrap() * p.width.to_u64() + x.to_u64_wrap()).bitwise_and(255) == Field.wall
	}

open_at : List(U8), Params, I64, I64 -> Bool
open_at = |cells, p, x, y|
	x >= 0 and y >= 0 and x < p.width.to_i64() and y < p.height.to_i64() and !wall_at(cells, p, x, y)

# The low corner of field cell (x, y).
corner : Params, I64, I64 -> Vec
corner = |p, x, y| { x: x.to_f32() * p.cell, y: y.to_f32() * p.cell }

# A position whose cell is a wall goes out by the nearest side that has an open cell.
eject : List(U8), Params, Vec -> Vec
eject = |cells, p, at| {
	x = index_of(at.x, p.cell, p.width).to_i64()
	y = index_of(at.y, p.cell, p.height).to_i64()
	if !wall_at(cells, p, x, y) {
		return at
	}
	low = corner(p, x, y)
	high = corner(p, x + 1, y + 1)
	var $best = 3.4e38.F32
	var $out = at
	if open_at(cells, p, x - 1, y) and at.x - low.x < $best {
		$best = at.x - low.x
		$out = { x: low.x - p.radius, y: at.y }
	}
	if open_at(cells, p, x + 1, y) and high.x - at.x < $best {
		$best = high.x - at.x
		$out = { x: high.x + p.radius, y: at.y }
	}
	if open_at(cells, p, x, y - 1) and at.y - low.y < $best {
		$best = at.y - low.y
		$out = { x: at.x, y: low.y - p.radius }
	}
	if open_at(cells, p, x, y + 1) and high.y - at.y < $best {
		$best = high.y - at.y
		$out = { x: at.x, y: high.y + p.radius }
	}
	$out
}

# The neighbour `d` of a cell, the straight ones first (as `offset` of the WGSL).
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

# A circle at `at` with velocity `v` out of the wall cells around it.
clear : List(U8), Params, Vec, Vec -> (Vec, Vec)
clear = |cells, p, at, v| {
	cx = index_of(at.x, p.cell, p.width).to_i64()
	cy = index_of(at.y, p.cell, p.height).to_i64()
	var $at = at
	var $v = v
	var $d = 0.U32
	while $d < 8 {
		(ox, oy) = offset($d)
		wx = cx + ox
		wy = cy + oy
		if wall_at(cells, p, wx, wy) {
			low = corner(p, wx, wy)
			high = corner(p, wx + 1, wy + 1)
			near = { x: clamp($at.x, low.x, high.x), y: clamp($at.y, low.y, high.y) }
			dx = $at.x - near.x
			dy = $at.y - near.y
			d2 = dx * dx + dy * dy
			if d2 < p.radius * p.radius and d2 > 0 {
				far = Math.sqrt(d2)
				n = { x: dx / far, y: dy / far }
				$at = { x: near.x + n.x * p.radius, y: near.y + n.y * p.radius }
				into = $v.x * n.x + $v.y * n.y
				if into < 0 {
					$v = { x: $v.x - n.x * into, y: $v.y - n.y * into }
				}
			}
		}
		$d = $d + 1
	}
	($at, $v)
}

# A velocity against the push of the neighbours loses that part.
stopped : Vec, Vec -> Vec
stopped = |v, push| {
	len = Math.sqrt(push.x * push.x + push.y * push.y)
	if !(len > 0) {
		return v
	}
	n = { x: push.x / len, y: push.y / len }
	into = v.x * n.x + v.y * n.y
	if into < 0 {
		{ x: v.x - n.x * into, y: v.y - n.y * into }
	} else {
		v
	}
}

# One agent moved by the velocity and push of its want record.
move : List(U8), Params, Steer.Agent, Vec, Vec -> Steer.Agent
move = |cells, p, a, v0, push| {
	v = stopped(v0, push)
	var $sx = v.x * p.dt + push.x
	var $sy = v.y * p.dt + push.y
	len = Math.sqrt($sx * $sx + $sy * $sy)
	most = 0.9 * p.radius
	if len > most {
		scale = most / len
		$sx = $sx * scale
		$sy = $sy * scale
	}
	width = p.width.to_f32() * p.cell
	height = p.height.to_f32() * p.cell
	at = { x: clamp(a.x + $sx, p.radius, width - p.radius), y: clamp(a.y + $sy, p.radius, height - p.radius) }
	(out, vel) = clear(cells, p, eject(cells, p, at), v)
	{ ..a, x: out.x, y: out.y, vx: vel.x, vy: vel.y }
}

integrate_twin : Rg.Twin
integrate_twin = |d, windows| {
	params = win(windows, 0)
	input = win(windows, 1)
	want = win(windows, 2)
	cells = win(windows, 3)
	p = params_of(params)
	items = invocations(d, p, input)
	var $out = win(windows, 4)
	var $i = 0.U64
	while $i < items {
		a = agent(input, $i)
		w = 4 * $i
		var $a = a
		if a.goal < p.sets {
			v = { x: float(want, w), y: float(want, w + 1) }
			push = { x: float(want, w + 2), y: float(want, w + 3) }
			$a = move(cells, p, a, v, push)
		}
		at = 6 * $i
		$out = put_f($out, at, $a.x)
		$out = put_f($out, at + 1, $a.y)
		$out = put_f($out, at + 2, $a.vx)
		$out = put_f($out, at + 3, $a.vy)
		$out = Words.set($out, 4 * (at + 4), $a.goal)
		$out = Words.set($out, 4 * (at + 5), $a.look)
		$i = $i + 1
	}
	[params, input, want, cells, $out]
}

# ------------------------------------------------------------------ tests: the graphs on the CPU

Run : { store : Rg.Store(Cpu.Buf), full : Rg.Compiled(U32), settled : Rg.Compiled(U32), cpu : Cpu, config : Steer.Config, settle : Settle, count : U32 }

config : U32, U32, U32 -> Steer.Config
config = |width, height, sets| {
	field: { width, height, sets, iterations: 8, count: Bool.True, latency: Fixed(1), max_steps: 4, tag: 3 },
	agents: 16,
	cell: 1,
	radius: 0.3,
	near: 1,
	speed: 4,
	response: 8,
	separation: 10,
	alignment: 0,
	cohesion: 0,
}

# Cells from text rows: `#` a wall, `g` a goal of set 0, `h` of set 1, else open.
rows_of : List(Str) -> List(U32)
rows_of = |rows|
	rows.fold(
		[],
		|out, row|
			row.to_utf8().fold(
				out,
				|acc, ch| {
					w =
						if ch == '#' {
							Field.cell(Field.wall, 0)
						} else if ch == 'g' {
							Field.cell(1, 1)
						} else if ch == 'h' {
							Field.cell(1, 2)
						} else {
							Field.cell(1, 0)
						}
					acc.append(w)
				},
			),
	)

still : F32, F32 -> Steer.Agent
still = |x, y| { x, y, vx: 0, vy: 0, goal: 0, look: 7 }

start : Steer.Config, List(U32), List(Steer.Agent) -> Run
start = |c, words, agents| {
	p = Steer.plan(c) ?? crash "plan"
	r = Cpu.start(p.spec, p.graph) ?? crash "start"
	pipes = upto(p.graph.kernels.len().to_u32_wrap())
	settled = Rg.compile(r.store, p.settled, Rg.cpu_limits, pipes) ?? crash "settled"
	cpu0 = Field.put_cells(r.store, r.cpu, words)
	cpu = Steer.put_agents(r.store, cpu0, c, 0, agents)
	{ store: r.store, full: r.compiled, settled, cpu, config: c, settle: Settle.new, count: agents.len().to_u32_wrap() }
}

upto : U32 -> List(U32)
upto = |n| {
	var $out = []
	var $i = 0.U32
	while $i < n {
		$out = $out.append($i)
		$i = $i + 1
	}
	$out
}

# One step as a caller makes it: the field passes only while the field is not settled.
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
	cpu0 = Steer.params(gated, r.cpu, r.config, { count: r.count, dt: 1.0 / 60.0 })
	(stepped, cpu1, settle) =
		if read.settled() {
			(s, c) = gated.step(r.settled, cpu0)
			(s, c, read)
		} else {
			(begun, restart) = read.begin(gated.next_step())
			cpu2 = Field.params(gated, cpu0, r.config.field, restart)
			(s, c) = gated.step(r.full, cpu2)
			(s, c, begun)
		}
	(cpu3, arrivals) = cpu1.end_frame()
	{ ..r, store: stepped.take(arrivals), cpu: cpu3, settle }
}

agents_of : Run -> List(Steer.Agent)
agents_of = |r| {
	bytes =
		match r.store.current(Steer.agents_stream(r.config)) {
			Ok(c) => r.cpu.bytes_of(c.buf)
			Err(_) => []
		}
	upto(r.count).map(|i| agent(bytes, i.to_u64()))
}

# Steps `n` times; `ok` must hold of the agents after each step.
watch : Run, U64, (List(Steer.Agent) -> Bool) -> (Run, Bool)
watch = |r0, n, ok| {
	var $r = r0
	var $good = Bool.True
	var $i = 0.U64
	while $i < n {
		$r = turn($r)
		$good = $good and ok(agents_of($r))
		$i = $i + 1
	}
	($r, $good)
}

run : Run, U64 -> Run
run = |r, n| watch(r, n, |_| Bool.True).0

# No agent circle reaches into a wall cell or past the field, within `slop`.
outside_walls : List(U32), Steer.Config, List(Steer.Agent) -> Bool
outside_walls = |words, c, agents| {
	slop = 0.001.F32
	w = c.field.width
	h = c.field.height
	agents.all(
		|a| {
			var $ok = a.x >= c.radius - slop and a.y >= c.radius - slop and a.x <= w.to_f32() * c.cell - c.radius + slop and a.y <= h.to_f32() * c.cell - c.radius + slop
			var $i = 0.U32
			while $i < w * h {
				if (words.get($i.to_u64()) ?? 0).bitwise_and(255) == Field.wall {
					x0 = ($i % w).to_f32() * c.cell
					y0 = ($i // w).to_f32() * c.cell
					dx = a.x - clamp(a.x, x0, x0 + c.cell)
					dy = a.y - clamp(a.y, y0, y0 + c.cell)
					$ok = $ok and Math.sqrt(dx * dx + dy * dy) >= c.radius - slop
				}
				$i = $i + 1
			}
			$ok
		},
	)
}

# The least distance of two agents.
closest : List(Steer.Agent) -> F32
closest = |agents| {
	var $best = 1000.F32
	var $i = 0.U64
	while $i < agents.len() {
		var $j = $i + 1
		while $j < agents.len() {
			a = agents.get($i) ?? still(0, 0)
			b = agents.get($j) ?? still(0, 0)
			d = Math.sqrt((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y))
			$best = $best.min(d)
			$j = $j + 1
		}
		$i = $i + 1
	}
	$best
}

speed_of : Steer.Agent -> F32
speed_of = |a| Math.sqrt(a.vx * a.vx + a.vy * a.vy)

first_of : List(Steer.Agent) -> Steer.Agent
first_of = |l| l.get(0) ?? still(-1, -1)

cell_of : Steer.Agent -> (U32, U32)
cell_of = |a| (a.x.to_u32_wrap(), a.y.to_u32_wrap())

# One agent goes along a row to its goal cell and stops there.
expect {
	r = start(config(6, 3, 1), rows_of(["......", ".....g", "......"]), [still(0.5, 1.5)])
	(end, limited) = watch(r, 140, |l| speed_of(first_of(l)) <= 4.001)
	a = first_of(agents_of(end))
	limited and cell_of(a) == (5, 1) and speed_of(a) < 0.2 and a.look == 7 and end.settle.settled() and end.cpu.faults() == []
}

# Agents go round a wall through its gap to the goal; no circle reaches into a wall, and two
# agents never overlap deeper than a third of a radius once they have left the same spot.
maze_rows : List(U32)
maze_rows = rows_of([
	"...#....",
	"...#..g.",
	"...#....",
	"...#....",
	"........",
])

crowd : List(Steer.Agent)
crowd = [still(0.5, 0.5), still(1.5, 0.5), still(0.5, 1.5), still(1.5, 1.5), still(0.5, 2.5)]

expect {
	c = config(8, 5, 1)
	r = start(c, maze_rows, crowd)
	(end, safe) = watch(r, 210, |l| outside_walls(maze_rows, c, l) and closest(l) > 0.5)
	safe and agents_of(end).all(|a| a.x > 4 and a.y < 3) and end.cpu.faults() == []
}

# A corridor one cell wide: agents queue with overlaps no deeper than a slop.
expect {
	c = config(7, 1, 1)
	words = rows_of(["......g"])
	r = start(c, words, [still(0.5, 0.5), still(1.2, 0.5), still(1.9, 0.5), still(2.6, 0.5)])
	(end, safe) = watch(r, 120, |l| outside_walls(words, c, l) and closest(l) >= 0.5)
	safe and agents_of(end).all(|a| a.x > 3 and a.y == 0.5)
}

# Two agents at one spot go apart, the first to the west. Without a goal nothing else moves them.
expect {
	c = config(5, 5, 1)
	r = run(start(c, List.repeat(1, 25), [still(2.5, 2.5), still(2.5, 2.5)]), 30)
	a = agents_of(r)
	left = first_of(a)
	right = a.get(1) ?? left
	left.x < 2.3 and right.x > 2.7 and closest(a) >= 0.6 and left.y == 2.5 and right.y == 2.5
}

# Each agent follows the goal set of its own; a dead one is not moved and others pass through it.
expect {
	c = config(6, 1, 2)
	words = rows_of(["g....h"])
	ghost = { ..still(2.5, 0.5), goal: 2 }
	r = run(start(c, words, [{ ..still(2.5, 0.5), goal: 0 }, { ..still(3.5, 0.5), goal: 1 }, ghost]), 90)
	a = agents_of(r)
	west = first_of(a)
	east = a.get(1) ?? west
	cell_of(west) == (0, 0) and cell_of(east) == (5, 0) and a.get(2) == Ok(ghost) and r.cpu.faults() == []
}

# Once the field is settled, the steps run the steering passes only, and agents still move.
expect {
	c = config(6, 1, 1)
	words = rows_of([".....g"])
	a = run(start(c, words, [still(0.5, 0.5)]), 10)
	put = Steer.put_agents(a.store, a.cpu, c, 0, [still(1.5, 0.5)])
	b = run({ ..a, cpu: put }, 60)
	a.settle.settled() and a.full.dispatches() > a.settled.dispatches() and cell_of(first_of(agents_of(b))) == (5, 0)
}

# An agent in a wall goes out by the nearest open side.
expect {
	c = config(5, 3, 1)
	words = rows_of([".....", "..#..", "....."])
	east = first_of(agents_of(run(start(c, words, [still(2.9, 1.5)]), 1)))
	north = first_of(agents_of(run(start(c, words, [still(2.5, 1.1)]), 1)))
	near4((east.x, east.y), (3.3, 1.5)) and near4((north.x, north.y), (2.5, 0.7))
}

# ------------------------------------------------------------------ tests: the kernels alone

bytes_of_params : Params -> List(U8)
bytes_of_params = |p|
	Words.bytes_of([
		p.dt.to_bits(),
		p.speed.to_bits(),
		p.radius.to_bits(),
		p.near.to_bits(),
		p.cell.to_bits(),
		p.width,
		p.height,
		p.sets,
		p.cols,
		p.rows,
		p.n,
		p.response.to_bits(),
		p.separation.to_bits(),
		p.alignment.to_bits(),
		p.cohesion.to_bits(),
	])

unit : Params
unit = { dt: 1, speed: 100, radius: 0.3, near: 1, cell: 1, width: 4, height: 4, sets: 1, cols: 1, rows: 1, n: 2, response: 0, separation: 0, alignment: 0, cohesion: 0 }

bytes_of_agents : List(Steer.Agent) -> List(U8)
bytes_of_agents = |agents|
	Words.bytes_of(agents.fold([], |out, a| out.concat([a.x.to_bits(), a.y.to_bits(), a.vx.to_bits(), a.vy.to_bits(), a.goal, a.look])))

one_group : Rg.Dispatch
one_group = { groups: { x: 1, y: 1, z: 1 }, workgroup: 64 }

near4 : (F32, F32), (F32, F32) -> Bool
near4 = |a, b| (a.0 - b.0) < 0.0001 and (b.0 - a.0) < 0.0001 and (a.1 - b.1) < 0.0001 and (b.1 - a.1) < 0.0001

# Two agents 0.5 apart, the second going east: the steer kernel on the first one.
pair : Params -> ((F32, F32), (F32, F32))
pair = |p| {
	agents = bytes_of_agents([still(1, 1), { ..still(1.5, 1), vx: 2 }])
	got = steer_twin(one_group, [bytes_of_params(p), agents, Words.bytes_of([0, 2]), Words.bytes_of([0, 1]), List.repeat(0, 32)])
	want = win(got, 4)
	((float(want, 0), float(want, 1)), (float(want, 2), float(want, 3)))
}

# Each term alone. The separation is 0.5 (away), the alignment 2 (east), the cohesion 0.5
# (to the other one), and the push half of the 0.1 overlap.
expect near4(pair({ ..unit, separation: 1 }).0, (-0.5, 0))

expect near4(pair({ ..unit, alignment: 1 }).0, (2, 0))

expect near4(pair({ ..unit, cohesion: 1 }).0, (0.5, 0))

expect near4(pair({ ..unit, separation: 1 }).1, (-0.05, 0))

# The speed limit, and time scales the force.
expect near4(pair({ ..unit, alignment: 100, speed: 3 }).0, (3, 0))

expect near4(pair({ ..unit, alignment: 1, dt: 0.5 }).0, (1, 0))

# Agents at the distance `near` or more do not see each other.
expect pair({ ..unit, separation: 1, near: 0.5 }) == ((0, 0), (0, 0))

# The neighbour cell is in `near` units, row by row; a dead agent gets none.
expect {
	p = { ..unit, cols: 3, rows: 3, near: 2, n: 3 }
	got = keys_twin(one_group, [bytes_of_params(p), bytes_of_agents([still(5, 3), { ..still(1, 1), goal: 1 }, still(9, 0)]), List.repeat(0, 12)])
	Words.words_of(win(got, 2)) == [5, 0xFFFF_FFFF, 2]
}

# The wanted velocity blends the directions of the four cell centres around the agent, at the
# speed limit. Here two cells east and two south, halfway between the four.
expect {
	p = { ..unit, width: 2, height: 2, speed: 2, n: 1 }
	east = { x: 1.F32, y: 0.F32 }
	south = { x: 0.F32, y: 1.F32 }
	words = [east, south, east, south].fold([], |out, v| out.concat([v.x.to_bits(), v.y.to_bits()]))
	v = wanted(Words.bytes_of(words), p, still(1, 1))
	near4((v.x, v.y), (1.41421356, 1.41421356))
}

# Where the directions around cancel, the agent keeps the one of its own cell.
expect {
	p = { ..unit, width: 2, height: 1, speed: 2 }
	words = [1.F32, 0, -1, 0].map(|f| f.to_bits())
	v = wanted(Words.bytes_of(words), p, still(1, 0.5))
	(v.x, v.y) == (-2, 0)
}

# A velocity into a wall is lost, the part along the wall stays.
expect {
	p = { ..unit, width: 2, height: 2 }
	cells = Words.bytes_of([1, Field.wall, 1, 1])
	(at, v) = clear(cells, p, { x: 0.8, y: 0.5 }, { x: 3, y: 1 })
	near4((at.x, at.y), (0.7, 0.5)) and near4((v.x, v.y), (0, 1))
}

# A long step is cut to 0.9 radius, so no agent crosses a wall in one step.
expect {
	p = { ..unit, width: 8, height: 1, radius: 0.5 }
	a = move(Words.bytes_of(List.repeat(1, 8)), p, still(1, 0.5), { x: 100, y: 0 }, { x: 0, y: 0 })
	near4((a.x, a.y), (1.45, 0.5))
}

# A velocity into a neighbour is lost, the rest stays.
expect {
	v = stopped({ x: 3, y: 1 }, { x: -0.1, y: 0 })
	w = stopped({ x: -3, y: 1 }, { x: -0.1, y: 0 })
	near4((v.x, v.y), (0, 1)) and near4((w.x, w.y), (-3, 1)) and stopped({ x: 1, y: 2 }, { x: 0, y: 0 }) == { x: 1, y: 2 }
}

# The push moves an agent that stands still.
expect {
	p = { ..unit, width: 4, height: 4, radius: 0.5 }
	a = move(Words.bytes_of(List.repeat(1, 16)), p, still(1, 1), { x: 0, y: 0 }, { x: 0.1, y: -0.2 })
	near4((a.x, a.y), (1.1, 0.8))
}

# Only the slots in use are moved.
expect {
	agents = bytes_of_agents([still(1, 1), still(2, 2)])
	want = Words.bytes_of([F32.to_bits(1), 0, 0, 0, F32.to_bits(1), 0, 0, 0])
	got = integrate_twin(one_group, [bytes_of_params({ ..unit, n: 1, radius: 2 }), agents, want, List.repeat(0, 64), List.repeat(0, 48)])
	out = win(got, 4)
	agent(out, 0).x > 1 and agent(out, 1) == { x: 0, y: 0, vx: 0, vy: 0, goal: 0, look: 0 }
}

# The neighbour grid covers the field.
expect Steer.grid({ ..config(8, 5, 1), near: 2 }) == { cols: 4, rows: 3 }

# The plans that are refused.
refusal : Steer.Config -> Str
refusal = |c|
	match Steer.plan(c) {
		Ok(_) => "ok"
		Err(BadAgents) => "agents"
		Err(BadSize) => "size"
		Err(Field(_)) => "field"
	}

expect [{ ..config(4, 4, 1), agents: 0 }, { ..config(4, 4, 1), agents: 8193 }, { ..config(4, 4, 1), agents: 8192 }].map(refusal) == ["agents", "agents", "ok"]

expect [{ ..config(4, 4, 1), cell: 0.5 }, { ..config(4, 4, 1), near: 0.5 }, { ..config(4, 4, 1), radius: 0 }, { ..config(4, 4, 1), speed: -1 }, config(0, 4, 1)].map(refusal) == ["size", "size", "size", "size", "field"]

# The neighbour grid has at most `max_cells` cells.
expect [{ ..config(256, 256, 1), near: 0.9 }, config(256, 256, 1)].map(refusal) == ["size", "ok"]

# Both graphs pass the checks of a WebGPU device at the largest size, with 5 storage buffers a
# stage.
expect {
	c = { ..config(256, 256, 4), agents: 8192 }
	p = Steer.plan(c) ?? crash "plan"
	limits = { ..Rg.default_limits, storage_buffers: 5 }
	Rg.check(p.spec, p.graph, limits).is_ok() and Rg.check(p.spec, p.settled, limits).is_ok()
}
