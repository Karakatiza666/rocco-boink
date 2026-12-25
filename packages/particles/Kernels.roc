import rbgpu.Rg
import rbgpu.Words
import math.Math
import "step.wgsl" as step_source : Str
import "keys.wgsl" as keys_source : Str
import "push.wgsl" as push_source : Str

## The three kernels of a population and their CPU twins. A particle is 8 words (x, y, vx, vy,
## age, ttl, look, 0), a mirror 5 (x, y, r, vx, vy), and the params window 13 words (dt, gx, gy,
## damp, bounce, width, height, radius, mirrors, kick, cell, cols, rows).
Kernels :: [].{

	## Binds params, particles in, mirrors, particles out.
	step : Rg.Kernel
	step = kernel(step_source, [(Read, 0), (Read, 32), (Read, 20), (ReadWrite, 32)], step_twin)

	## Binds params, particles, keys.
	keys : Rg.Kernel
	keys = kernel(keys_source, [(Read, 0), (Read, 32), (ReadWrite, 4)], keys_twin)

	## Binds params, particles in, starts, sorted, particles out.
	push : Rg.Kernel
	push = kernel(push_source, [(Read, 0), (Read, 32), (Read, 4), (Read, 4), (ReadWrite, 32)], push_twin)
}

kernel : Str, List(([Read, ReadWrite, Surface], U32)), Rg.Twin -> Rg.Kernel
kernel = |source, bindings, twin| {
	gpu: { contract: 1, source, entry: "main", workgroup: 64, bindings: bindings.map_with_index(|(access, stride), i| { slot: i.to_u32_wrap(), access, stride }) },
	twin,
}

win : List(List(U8)), U64 -> List(U8)
win = |windows, i| windows.get(i) ?? []

# The float in word w of record i of a stream of `stride` bytes.
at : List(U8), U64, U64, U64 -> F32
at = |bytes, stride, i, w| Words.get_f32(bytes, stride * i + 4 * w)

param : List(U8), U64 -> F32
param = |params, w| Words.get_f32(params, 4 * w)

Body : { x : F32, y : F32, vx : F32, vy : F32 }

# One mirror against one particle of radius `radius`.
meet : Body, List(U8), U64, F32, F32 -> Body
meet = |p, mirrors, m, radius, bounce| {
	cx = at(mirrors, 20, m, 0)
	cy = at(mirrors, 20, m, 1)
	reach = at(mirrors, 20, m, 2) + radius
	dx = p.x - cx
	dy = p.y - cy
	d2 = dx * dx + dy * dy
	if d2 < reach * reach {
		d = Math.sqrt(d2)
		nx = if (d > 0) dx / d else 0
		ny = if (d > 0) dy / d else -1
		into = (p.vx - at(mirrors, 20, m, 3)) * nx + (p.vy - at(mirrors, 20, m, 4)) * ny
		k = if (into < 0) (1 + bounce) * into else 0
		{ x: cx + nx * reach, y: cy + ny * reach, vx: p.vx - k * nx, vy: p.vy - k * ny }
	} else {
		p
	}
}

# A position and speed kept between `radius` and `size - radius`.
wall : F32, F32, F32, F32, F32 -> (F32, F32)
wall = |x, v, size, radius, bounce|
	if x < radius {
		(radius, abs(v) * bounce)
	} else if x > size - radius {
		(size - radius, 0 - abs(v) * bounce)
	} else {
		(x, v)
	}

abs : F32 -> F32
abs = |v| if (v < 0) 0 - v else v

step_twin : Rg.Twin
step_twin = |d, windows| {
	params = win(windows, 0)
	input = win(windows, 1)
	mirrors = win(windows, 2)
	n = input.len() // 32
	dt = param(params, 0)
	gx = param(params, 1)
	gy = param(params, 2)
	damp = param(params, 3)
	bounce = param(params, 4)
	width = param(params, 5)
	height = param(params, 6)
	radius = param(params, 7)
	count = Words.get(params, 32).to_u64().min(mirrors.len() // 20)
	out = Words.each(
		d.groups,
		d.workgroup,
		win(windows, 3),
		|o0, id| {
			i = id.x.to_u64()
			if i >= n {
				return o0
			}
			var $o = o0
			var $w = 0.U64
			while $w < 8 {
				$o = Words.set($o, 32 * i + 4 * $w, Words.get(input, 32 * i + 4 * $w))
				$w = $w + 1
			}
			age = at(input, 32, i, 4)
			if age < at(input, 32, i, 5) {
				vx = (at(input, 32, i, 2) + gx * dt) * damp
				vy = (at(input, 32, i, 3) + gy * dt) * damp
				var $p = { x: at(input, 32, i, 0) + vx * dt, y: at(input, 32, i, 1) + vy * dt, vx, vy }
				var $m = 0.U64
				while $m < count {
					$p = meet($p, mirrors, $m, radius, bounce)
					$m = $m + 1
				}
				if width > 0 and height > 0 {
					(x, wx) = wall($p.x, $p.vx, width, radius, bounce)
					(y, wy) = wall($p.y, $p.vy, height, radius, bounce)
					$p = { x, y, vx: wx, vy: wy }
				}
				$o = Words.set_f32($o, 32 * i, $p.x)
				$o = Words.set_f32($o, 32 * i + 4, $p.y)
				$o = Words.set_f32($o, 32 * i + 8, $p.vx)
				$o = Words.set_f32($o, 32 * i + 12, $p.vy)
				$o = Words.set_f32($o, 32 * i + 16, age + dt)
			}
			$o
		},
	)
	[params, input, mirrors, out]
}

# The column or row of a coordinate, in 0 to count - 1.
index_of : F32, F32, U32 -> U32
index_of = |v, cell, count| {
	q = v / cell
	last = count - 1
	if q <= 0 {
		0
	} else if q >= last.to_f32() {
		last
	} else {
		q.to_u32_wrap()
	}
}

keys_twin : Rg.Twin
keys_twin = |d, windows| {
	params = win(windows, 0)
	input = win(windows, 1)
	n = input.len() // 32
	cell = param(params, 10)
	cols = Words.get(params, 44)
	rows = Words.get(params, 48)
	out = Words.each(
		d.groups,
		d.workgroup,
		win(windows, 2),
		|o, id| {
			i = id.x.to_u64()
			if i >= n {
				o
			} else if at(input, 32, i, 4) < at(input, 32, i, 5) {
				key = index_of(at(input, 32, i, 1), cell, rows) * cols + index_of(at(input, 32, i, 0), cell, cols)
				Words.set(o, 4 * i, key)
			} else {
				Words.set(o, 4 * i, 0xFFFF_FFFF)
			}
		},
	)
	[params, input, out]
}

# The push on particle i from the first 32 of cell c.
from_cell : (F32, F32), List(U8), List(U8), List(U8), U64, U64, F32 -> (F32, F32)
from_cell = |sum, input, starts, sorted, c, i, near| {
	first = Words.get(starts, 4 * c).to_u64()
	end = Words.get(starts, 4 * c + 4).to_u64().min(first + 32)
	var $px = sum.0
	var $py = sum.1
	var $k = first
	while $k < end {
		j = Words.get(sorted, 4 * $k).to_u64()
		if j != i {
			dx = at(input, 32, i, 0) - at(input, 32, j, 0)
			dy = at(input, 32, i, 1) - at(input, 32, j, 1)
			d2 = dx * dx + dy * dy
			if d2 < near * near {
				d = Math.sqrt(d2)
				nx = if (d > 0) dx / d else if (i < j) -1 else 1
				ny = if (d > 0) dy / d else 0
				$px = $px + nx * (near - d) * 0.5
				$py = $py + ny * (near - d) * 0.5
			}
		}
		$k = $k + 1
	}
	($px, $py)
}

push_twin : Rg.Twin
push_twin = |d, windows| {
	params = win(windows, 0)
	input = win(windows, 1)
	starts = win(windows, 2)
	sorted = win(windows, 3)
	n = input.len() // 32
	near = 2 * param(params, 7)
	kick = param(params, 9)
	cell = param(params, 10)
	cols = Words.get(params, 44)
	rows = Words.get(params, 48)
	out = Words.each(
		d.groups,
		d.workgroup,
		win(windows, 4),
		|o0, id| {
			i = id.x.to_u64()
			if i >= n {
				return o0
			}
			var $o = o0
			var $w = 0.U64
			while $w < 8 {
				$o = Words.set($o, 32 * i + 4 * $w, Words.get(input, 32 * i + 4 * $w))
				$w = $w + 1
			}
			if at(input, 32, i, 4) < at(input, 32, i, 5) {
				cx = index_of(at(input, 32, i, 0), cell, cols)
				cy = index_of(at(input, 32, i, 1), cell, rows)
				var $sum = (0.F32, 0.F32)
				var $y = if (cy == 0) 0 else cy - 1
				while $y <= (cy + 1).min(rows - 1) {
					var $x = if (cx == 0) 0 else cx - 1
					while $x <= (cx + 1).min(cols - 1) {
						$sum = from_cell($sum, input, starts, sorted, ($y * cols + $x).to_u64(), i, near)
						$x = $x + 1
					}
					$y = $y + 1
				}
				(px, py) = $sum
				$o = Words.set_f32($o, 32 * i, at(input, 32, i, 0) + px)
				$o = Words.set_f32($o, 32 * i + 4, at(input, 32, i, 1) + py)
				$o = Words.set_f32($o, 32 * i + 8, at(input, 32, i, 2) + px * kick)
				$o = Words.set_f32($o, 32 * i + 12, at(input, 32, i, 3) + py * kick)
			}
			$o
		},
	)
	[params, input, starts, sorted, out]
}
