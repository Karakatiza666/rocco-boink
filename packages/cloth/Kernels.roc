import rbgpu.Rg
import rbgpu.Words
import math.Math
import "predict.wgsl" as predict_source : Str
import "solve.wgsl" as solve_source : Str
import "collide.wgsl" as collide_source : Str
import "velocity.wgsl" as velocity_source : Str
import "normals.wgsl" as normals_source : Str

## The five kernels of a cloth and their CPU twins. A vertex is 4 words (x, y, z, inverse
## mass; 0 is pinned), a motion or normal record 4 (x, y, z, 0), the lambdas of a vertex 12, a
## collider 12 (kind, centre, extent, radius, quaternion), and the params window 26 words (h,
## gravity, wind, damp, drag, omega, three compliances over h squared, six rest lengths,
## ground, has ground, thickness, cols, rows, colliders, 1 / h).
Kernels :: [].{

	## Binds params, vertices in, motion, vertices out, lambdas out.
	predict : Rg.Kernel
	predict = kernel(predict_source, [(Read, 0), (Read, 16), (ReadWrite, 16), (ReadWrite, 16), (ReadWrite, 48)], predict_twin)

	## Binds params, vertices in, vertices out, lambdas in, lambdas out.
	solve : Rg.Kernel
	solve = kernel(solve_source, [(Read, 0), (Read, 16), (ReadWrite, 16), (Read, 48), (ReadWrite, 48)], solve_twin)

	## Binds params, vertices in, colliders, vertices out.
	collide : Rg.Kernel
	collide = kernel(collide_source, [(Read, 0), (Read, 16), (Read, 48), (ReadWrite, 16)], collide_twin)

	## Binds params, vertices, motion, normals.
	velocity : Rg.Kernel
	velocity = kernel(velocity_source, [(Read, 0), (Read, 16), (ReadWrite, 16), (Read, 16)], velocity_twin)

	## Binds params, vertices, normals.
	normals : Rg.Kernel
	normals = kernel(normals_source, [(Read, 0), (Read, 16), (ReadWrite, 16)], normals_twin)
}

kernel : Str, List(([Read, ReadWrite, Surface], U32)), Rg.Twin -> Rg.Kernel
kernel = |source, bindings, twin| {
	gpu: { contract: 1, source, entry: "main", workgroup: 64, bindings: bindings.map_with_index(|(access, stride), i| { slot: i.to_u32_wrap(), access, stride }) },
	twin,
}

win : List(List(U8)), U64 -> List(U8)
win = |windows, i| windows.get(i) ?? []

param : List(U8), U64 -> F32
param = |params, w| Words.get_f32(params, 4 * w)

param_u : List(U8), U64 -> U64
param_u = |params, w| Words.get(params, 4 * w).to_u64()

Point : { x : F32, y : F32, z : F32 }

Vertex : { x : F32, y : F32, z : F32, w : F32 }

vertex : List(U8), U64 -> Vertex
vertex = |bytes, i| {
	x: Words.get_f32(bytes, 16 * i),
	y: Words.get_f32(bytes, 16 * i + 4),
	z: Words.get_f32(bytes, 16 * i + 8),
	w: Words.get_f32(bytes, 16 * i + 12),
}

set4 : List(U8), U64, F32, F32, F32, F32 -> List(U8)
set4 = |bytes, i, x, y, z, w| {
	b0 = Words.set_f32(bytes, 16 * i, x)
	b1 = Words.set_f32(b0, 16 * i + 4, y)
	b2 = Words.set_f32(b1, 16 * i + 8, z)
	Words.set_f32(b2, 16 * i + 12, w)
}

predict_twin : Rg.Twin
predict_twin = |d, windows| {
	params = win(windows, 0)
	input = win(windows, 1)
	n = input.len() // 16
	h = param(params, 0)
	gx = param(params, 1)
	gy = param(params, 2)
	gz = param(params, 3)
	state = Words.each(
		d.groups,
		d.workgroup,
		{ motion: win(windows, 2), out: win(windows, 3), lambdas: win(windows, 4) },
		|s, id| {
			i = id.x.to_u64()
			if i >= n {
				return s
			}
			{ motion, out, lambdas } = s
			p = vertex(input, i)
			v = vertex(motion, i)
			moved = set4(motion, i, p.x, p.y, p.z, 0)
			next =
				if p.w > 0 {
					{ x: p.x + v.x * h + gx * h * h, y: p.y + v.y * h + gy * h * h, z: p.z + v.z * h + gz * h * h, w: p.w }
				} else {
					p
				}
			var $lambdas = lambdas
			var $k = 0.U64
			while $k < 12 {
				$lambdas = Words.set($lambdas, 48 * i + 4 * $k, 0)
				$k = $k + 1
			}
			{ motion: moved, out: set4(out, i, next.x, next.y, next.z, next.w), lambdas: $lambdas }
		},
	)
	[params, input, state.motion, state.out, state.lambdas]
}

# The neighbour of slot k; slot k ^ 1 of the neighbour is the same constraint.
offset : U64 -> (I64, I64)
offset = |k|
	match k {
		0 => (-1, 0)
		1 => (1, 0)
		2 => (0, -1)
		3 => (0, 1)
		4 => (-1, -1)
		5 => (1, 1)
		6 => (1, -1)
		7 => (-1, 1)
		8 => (-2, 0)
		9 => (2, 0)
		10 => (0, -2)
		_ => (0, 2)
	}

inside : I64, I64, I64, I64 -> Bool
inside = |c, r, cols, rows| c >= 0 and r >= 0 and c < cols and r < rows

degree : I64, I64, I64, I64 -> U32
degree = |c, r, cols, rows| {
	var $n = 0.U32
	var $k = 0.U64
	while $k < 12 {
		(dc, dr) = offset($k)
		if inside(c + dc, r + dr, cols, rows) {
			$n = $n + 1
		}
		$k = $k + 1
	}
	$n
}

# The rest length of slot k, from the params words 13 to 18.
rest_of : List(U8), U64 -> F32
rest_of = |params, k| param(params, 13 + k // 2)

compliance_of : List(U8), U64 -> F32
compliance_of = |params, k| param(params, if (k < 4) 10 else if (k < 8) 11 else 12)

solve_twin : Rg.Twin
solve_twin = |d, windows| {
	params = win(windows, 0)
	input = win(windows, 1)
	lambda_in = win(windows, 3)
	n = input.len() // 16
	omega = param(params, 9)
	cols = param_u(params, 22)
	cols_i = cols.to_i64_wrap()
	rows_i = param_u(params, 23).to_i64_wrap()
	state = Words.each(
		d.groups,
		d.workgroup,
		{ out: win(windows, 2), lambdas: win(windows, 4) },
		|s, id| {
			i = id.x.to_u64()
			if i >= n {
				return s
			}
			{ out, lambdas } = s
			p = vertex(input, i)
			var $lambdas = lambdas
			var $k = 0.U64
			while $k < 12 {
				$lambdas = Words.set($lambdas, 48 * i + 4 * $k, Words.get(lambda_in, 48 * i + 4 * $k))
				$k = $k + 1
			}
			var $sx = 0.F32
			var $sy = 0.F32
			var $sz = 0.F32
			if p.w > 0 {
				c = (i % cols).to_i64_wrap()
				r = (i // cols).to_i64_wrap()
				own = degree(c, r, cols_i, rows_i)
				var $slot = 0.U64
				while $slot < 12 {
					(dc, dr) = offset($slot)
					nc = c + dc
					nr = r + dr
					if inside(nc, nr, cols_i, rows_i) {
						j = (nr * cols_i + nc).to_u64_wrap()
						lo = i.min(j)
						a = vertex(input, lo)
						b = vertex(input, i.max(j))
						weight = a.w + b.w
						dx = b.x - a.x
						dy = b.y - a.y
						dz = b.z - a.z
						len = Math.sqrt(dx * dx + dy * dy + dz * dz)
						if len > 0 and weight > 0 {
							alpha = compliance_of(params, $slot)
							old = Words.get_f32(lambda_in, 48 * i + 4 * $slot)
							dl = (-(len - rest_of(params, $slot)) - alpha * old) / (weight + alpha)
							share = omega / own.max(degree(nc, nr, cols_i, rows_i)).to_f32()
							$lambdas = Words.set_f32($lambdas, 48 * i + 4 * $slot, old + share * dl)
							t = p.w * (share * dl / len)
							if i == lo {
								$sx = $sx - t * dx
								$sy = $sy - t * dy
								$sz = $sz - t * dz
							} else {
								$sx = $sx + t * dx
								$sy = $sy + t * dy
								$sz = $sz + t * dz
							}
						}
					}
					$slot = $slot + 1
				}
			}
			{ out: set4(out, i, p.x + $sx, p.y + $sy, p.z + $sz, p.w), lambdas: $lambdas }
		},
	)
	[params, input, state.out, lambda_in, state.lambdas]
}

# v turned by the unit quaternion (qx, qy, qz, w), as `turn` of collide.wgsl.
turn : Point, F32, F32, F32, F32 -> Point
turn = |v, qx, qy, qz, w| {
	tx = 2 * (qy * v.z - qz * v.y)
	ty = 2 * (qz * v.x - qx * v.z)
	tz = 2 * (qx * v.y - qy * v.x)
	{
		x: v.x + w * tx + (qy * tz - qz * ty),
		y: v.y + w * ty + (qz * tx - qx * tz),
		z: v.z + w * tz + (qx * ty - qy * tx),
	}
}

from_point : Point, Point, F32 -> Point
from_point = |p, c, reach| {
	dx = p.x - c.x
	dy = p.y - c.y
	dz = p.z - c.z
	d2 = dx * dx + dy * dy + dz * dz
	if d2 >= reach * reach {
		p
	} else {
		d = Math.sqrt(d2)
		if d > 0 {
			{ x: c.x + dx / d * reach, y: c.y + dy / d * reach, z: c.z + dz / d * reach }
		} else {
			{ x: c.x, y: c.y + reach, z: c.z }
		}
	}
}

absolute : F32 -> F32
absolute = |v| if (v < 0) -v else v

# A face of size e on the side of v.
face_of : F32, F32 -> F32
face_of = |v, e| if (v < 0) -e else e

# p out of the box at collider byte `at`.
from_box : Point, List(U8), U64, F32 -> Point
from_box = |p, o, at, thickness| {
	f = |w| Words.get_f32(o, at + 4 * w)
	cx = f(1)
	cy = f(2)
	cz = f(3)
	qx = f(8)
	qy = f(9)
	qz = f(10)
	qw = f(11)
	v = turn({ x: p.x - cx, y: p.y - cy, z: p.z - cz }, -qx, -qy, -qz, qw)
	ex = f(4) + thickness
	ey = f(5) + thickness
	ez = f(6) + thickness
	gx = ex - absolute(v.x)
	gy = ey - absolute(v.y)
	gz = ez - absolute(v.z)
	if gx <= 0 or gy <= 0 or gz <= 0 {
		p
	} else {
		out =
			if gx <= gy and gx <= gz {
				{ ..v, x: face_of(v.x, ex) }
			} else if gy <= gz {
				{ ..v, y: face_of(v.y, ey) }
			} else {
				{ ..v, z: face_of(v.z, ez) }
			}
		back = turn(out, qx, qy, qz, qw)
		{ x: cx + back.x, y: cy + back.y, z: cz + back.z }
	}
}

# p out of collider m.
meet : Point, List(U8), U64, F32 -> Point
meet = |p, o, m, thickness| {
	at = 48 * m
	f = |w| Words.get_f32(o, at + 4 * w)
	kind = Words.get(o, at)
	if kind == 0 {
		from_point(p, { x: f(1), y: f(2), z: f(3) }, f(7) + thickness)
	} else if kind == 1 {
		cx = f(1)
		cy = f(2)
		cz = f(3)
		abx = f(4) - cx
		aby = f(5) - cy
		abz = f(6) - cz
		long = abx * abx + aby * aby + abz * abz
		t =
			if long > 0 {
				(((p.x - cx) * abx + (p.y - cy) * aby + (p.z - cz) * abz) / long).max(0).min(1)
			} else {
				0
			}
		from_point(p, { x: cx + abx * t, y: cy + aby * t, z: cz + abz * t }, f(7) + thickness)
	} else {
		from_box(p, o, at, thickness)
	}
}

collide_twin : Rg.Twin
collide_twin = |d, windows| {
	params = win(windows, 0)
	input = win(windows, 1)
	colliders = win(windows, 2)
	n = input.len() // 16
	ground = param(params, 19)
	has_ground = param_u(params, 20) != 0
	thickness = param(params, 21)
	count = param_u(params, 24).min(colliders.len() // 48)
	out = Words.each(
		d.groups,
		d.workgroup,
		win(windows, 3),
		|o, id| {
			i = id.x.to_u64()
			if i >= n {
				return o
			}
			v = vertex(input, i)
			var $p = { x: v.x, y: v.y, z: v.z }
			if v.w > 0 {
				var $m = 0.U64
				while $m < count {
					$p = meet($p, colliders, $m, thickness)
					$m = $m + 1
				}
				if has_ground and $p.y < ground + thickness {
					$p = { ..$p, y: ground + thickness }
				}
			}
			set4(o, i, $p.x, $p.y, $p.z, v.w)
		},
	)
	[params, input, colliders, out]
}

velocity_twin : Rg.Twin
velocity_twin = |d, windows| {
	params = win(windows, 0)
	input = win(windows, 1)
	normals = win(windows, 3)
	n = input.len() // 16
	wx = param(params, 4)
	wy = param(params, 5)
	wz = param(params, 6)
	damp = param(params, 7)
	drag = param(params, 8)
	inv_h = param(params, 25)
	motion = Words.each(
		d.groups,
		d.workgroup,
		win(windows, 2),
		|m, id| {
			i = id.x.to_u64()
			if i >= n {
				return m
			}
			p = vertex(input, i)
			old = vertex(m, i)
			if p.w > 0 {
				vx = (p.x - old.x) * inv_h * damp
				vy = (p.y - old.y) * inv_h * damp
				vz = (p.z - old.z) * inv_h * damp
				normal = vertex(normals, i)
				into = ((wx - vx) * normal.x + (wy - vy) * normal.y + (wz - vz) * normal.z) * drag
				set4(m, i, vx + normal.x * into, vy + normal.y * into, vz + normal.z * into, 0)
			} else {
				set4(m, i, 0, 0, 0, 0)
			}
		},
	)
	[params, input, motion, normals]
}

# sum + cross(a - p, b - p).
face : Point, Vertex, Vertex, Vertex -> Point
face = |sum, p, a, b| {
	ax = a.x - p.x
	ay = a.y - p.y
	az = a.z - p.z
	bx = b.x - p.x
	by = b.y - p.y
	bz = b.z - p.z
	{ x: sum.x + (ay * bz - az * by), y: sum.y + (az * bx - ax * bz), z: sum.z + (ax * by - ay * bx) }
}

normals_twin : Rg.Twin
normals_twin = |d, windows| {
	params = win(windows, 0)
	input = win(windows, 1)
	n = input.len() // 16
	cols = param_u(params, 22)
	rows = param_u(params, 23)
	out = Words.each(
		d.groups,
		d.workgroup,
		win(windows, 2),
		|o, id| {
			i = id.x.to_u64()
			if i >= n {
				return o
			}
			p = vertex(input, i)
			c = i % cols
			r = i // cols
			right = c + 1 < cols
			down = r + 1 < rows
			left = c > 0
			up = r > 0
			var $s = { x: 0.F32, y: 0.F32, z: 0.F32 }
			if right and down {
				$s = face($s, p, vertex(input, i + cols), vertex(input, i + 1))
			}
			if down and left {
				$s = face($s, p, vertex(input, i - 1), vertex(input, i + cols))
			}
			if left and up {
				$s = face($s, p, vertex(input, i - cols), vertex(input, i - 1))
			}
			if up and right {
				$s = face($s, p, vertex(input, i + 1), vertex(input, i - cols))
			}
			len = Math.sqrt($s.x * $s.x + $s.y * $s.y + $s.z * $s.z)
			if len > 0 {
				set4(o, i, $s.x / len, $s.y / len, $s.z / len, 0)
			} else {
				set4(o, i, 0, 0, 0, 0)
			}
		},
	)
	[params, input, out]
}

expect Kernels.solve.gpu.bindings.len() == 5 and Kernels.predict.gpu.bindings.len() == 5

expect Kernels.predict.gpu.source.contains("fn main(") and Kernels.normals.gpu.source.contains("fn main(")

# Slot k ^ 1 points back.
expect {
	back = |k| {
		(dc, dr) = offset(k)
		(ec, er) = offset(k.bitwise_xor(1))
		dc + ec == 0 and dr + er == 0
	}
	back(0) and back(1) and back(2) and back(3) and back(4) and back(5) and back(6) and back(7) and back(8) and back(9) and back(10) and back(11)
}

expect degree(0, 0, 8, 8) == 5 and degree(3, 3, 8, 8) == 12 and degree(1, 0, 8, 8) == 7

# A quarter turn about z sends x to y.
expect {
	h = Math.sqrt(0.5)
	v = turn({ x: 1, y: 0, z: 0 }, 0, 0, h, h)
	absolute(v.x) < 0.0001 and absolute(v.y - 1) < 0.0001 and absolute(v.z) < 0.0001
}

# Stretch for slots 0 to 3, shear 4 to 7, bend 8 to 11; two slots per rest length.
expect {
	words = Words.bytes_of([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, F32.to_bits(1), F32.to_bits(2), F32.to_bits(3), F32.to_bits(4), F32.to_bits(5), F32.to_bits(6), F32.to_bits(7), F32.to_bits(8), F32.to_bits(9)])
	compliance_of(words, 0) == 1 and compliance_of(words, 3) == 1 and compliance_of(words, 4) == 2 and compliance_of(words, 7) == 2 and compliance_of(words, 8) == 3 and compliance_of(words, 11) == 3 and rest_of(words, 0) == 4 and rest_of(words, 3) == 5 and rest_of(words, 11) == 9
}
