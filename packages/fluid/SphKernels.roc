import rbgpu.Rg
import rbgpu.Words
import math.Math
import "sph_keys.wgsl" as keys_source : Str
import "sph_density.wgsl" as density_source : Str
import "sph_force.wgsl" as force_source : Str
import "sph_integrate.wgsl" as integrate_source : Str

## The four kernels of an SPH fluid and their CPU twins. A particle is 8 words (x, y, z, vx, vy,
## vz, rho, p) and is live when rho is above 0. A collider is 10 words (kind, x, y, z, ex, ey,
## ez, vx, vy, vz): kind 0 is a sphere of radius ex, else a box of half sizes. The params window
## is 24 words: dt, gx, gy, gz, width, height, depth, bounce, radius, h, mass, rho0, stiffness,
## viscosity, poly6, spiky, cell, cols, rows, deps, colliders, max_speed, flat_z, damp. The twins do
## the same operations in the same order as the WGSL.
SphKernels :: [].{

	## Particles of one cell beyond this count are not seen as neighbours.
	per_cell : U64
	per_cell = 64

	## Binds params, particles, keys.
	keys : Rg.Kernel
	keys = kernel(keys_source, [(Read, 0), (Read, 32), (ReadWrite, 4)], keys_twin)

	## Binds params, particles in, starts, sorted, particles out.
	density : Rg.Kernel
	density = kernel(density_source, [(Read, 0), (Read, 32), (Read, 4), (Read, 4), (ReadWrite, 32)], density_twin)

	## Binds params, particles in, starts, sorted, particles out.
	force : Rg.Kernel
	force = kernel(force_source, [(Read, 0), (Read, 32), (Read, 4), (Read, 4), (ReadWrite, 32)], force_twin)

	## Binds params, particles in, colliders, particles out.
	integrate : Rg.Kernel
	integrate = kernel(integrate_source, [(Read, 0), (Read, 32), (Read, 40), (ReadWrite, 32)], integrate_twin)
}

kernel : Str, List(([Read, ReadWrite, Surface], U32)), Rg.Twin -> Rg.Kernel
kernel = |source, bindings, twin| {
	gpu: { contract: 1, source, entry: "main", workgroup: 64, bindings: bindings.map_with_index(|(access, stride), i| { slot: i.to_u32_wrap(), access, stride }) },
	twin,
}

win : List(List(U8)), U64 -> List(U8)
win = |windows, i| windows.get(i) ?? []

Body : { x : F32, y : F32, z : F32, vx : F32, vy : F32, vz : F32, rho : F32, p : F32 }

Params : {
	dt : F32,
	gx : F32,
	gy : F32,
	gz : F32,
	width : F32,
	height : F32,
	depth : F32,
	bounce : F32,
	radius : F32,
	h : F32,
	mass : F32,
	rho0 : F32,
	stiffness : F32,
	viscosity : F32,
	poly6 : F32,
	spiky : F32,
	cell : F32,
	cols : U32,
	rows : U32,
	deps : U32,
	colliders : U32,
	max_speed : F32,
	flat_z : U32,
	damp : F32,
}

params_of : List(U8) -> Params
params_of = |b| {
	f = |w| Words.get_f32(b, 4 * w)
	u = |w| Words.get(b, 4 * w)
	{
		dt: f(0),
		gx: f(1),
		gy: f(2),
		gz: f(3),
		width: f(4),
		height: f(5),
		depth: f(6),
		bounce: f(7),
		radius: f(8),
		h: f(9),
		mass: f(10),
		rho0: f(11),
		stiffness: f(12),
		viscosity: f(13),
		poly6: f(14),
		spiky: f(15),
		cell: f(16),
		cols: u(17),
		rows: u(18),
		deps: u(19),
		colliders: u(20),
		max_speed: f(21),
		flat_z: u(22),
		damp: f(23),
	}
}

body_at : List(U8), U64 -> Body
body_at = |b, i| {
	f = |w| Words.get_f32(b, 32 * i + 4 * w)
	{ x: f(0), y: f(1), z: f(2), vx: f(3), vy: f(4), vz: f(5), rho: f(6), p: f(7) }
}

put_body : List(U8), U64, Body -> List(U8)
put_body = |out, i, p| {
	at = 32 * i
	o0 = Words.set_f32(out, at, p.x)
	o1 = Words.set_f32(o0, at + 4, p.y)
	o2 = Words.set_f32(o1, at + 8, p.z)
	o3 = Words.set_f32(o2, at + 12, p.vx)
	o4 = Words.set_f32(o3, at + 16, p.vy)
	o5 = Words.set_f32(o4, at + 20, p.vz)
	o6 = Words.set_f32(o5, at + 24, p.rho)
	Words.set_f32(o6, at + 28, p.p)
}

# The column of a coordinate, in 0 to count - 1.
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
	s = params_of(params)
	n = input.len() // 32
	out = Words.each(
		d.groups,
		d.workgroup,
		win(windows, 2),
		|o, id| {
			i = id.x.to_u64()
			if i >= n {
				o
			} else {
				p = body_at(input, i)
				if p.rho > 0 {
					key = (index_of(p.z, s.cell, s.deps) * s.rows + index_of(p.y, s.cell, s.rows)) * s.cols + index_of(p.x, s.cell, s.cols)
					Words.set(o, 4 * i, key)
				} else {
					Words.set(o, 4 * i, 0xFFFF_FFFF)
				}
			}
		},
	)
	[params, input, out]
}

low : U32 -> U32
low = |c| if (c == 0) 0 else c - 1

# The slots of the 27 cells around the particle, in z, y, x, slot order, at most `per_cell`
# of a cell.
around : Params, List(U8), List(U8), Body, a, (a, U64 -> a) -> a
around = |s, starts, sorted, p, init, f| {
	cx = index_of(p.x, s.cell, s.cols)
	cy = index_of(p.y, s.cell, s.rows)
	cz = index_of(p.z, s.cell, s.deps)
	var $acc = init
	var $z = low(cz)
	while $z <= (cz + 1).min(s.deps - 1) {
		var $y = low(cy)
		while $y <= (cy + 1).min(s.rows - 1) {
			var $x = low(cx)
			while $x <= (cx + 1).min(s.cols - 1) {
				c = (($z * s.rows + $y) * s.cols + $x).to_u64()
				first = Words.get(starts, 4 * c).to_u64()
				end = Words.get(starts, 4 * c + 4).to_u64().min(first + SphKernels.per_cell)
				var $k = first
				while $k < end {
					$acc = f($acc, Words.get(sorted, 4 * $k).to_u64())
					$k = $k + 1
				}
				$x = $x + 1
			}
			$y = $y + 1
		}
		$z = $z + 1
	}
	$acc
}

density_twin : Rg.Twin
density_twin = |d, windows| {
	params = win(windows, 0)
	input = win(windows, 1)
	starts = win(windows, 2)
	sorted = win(windows, 3)
	s = params_of(params)
	n = input.len() // 32
	out = Words.each(
		d.groups,
		d.workgroup,
		win(windows, 4),
		|o, id| {
			i = id.x.to_u64()
			if i >= n {
				return o
			}
			p = body_at(input, i)
			if p.rho > 0 {
				h2 = s.h * s.h
				sum = around(
					s,
					starts,
					sorted,
					p,
					h2 * h2 * h2,
					|acc, j| {
						if j == i {
							return acc
						}
						q = body_at(input, j)
						dx = p.x - q.x
						dy = p.y - q.y
						dz = p.z - q.z
						d2 = dx * dx + dy * dy + dz * dz
						if d2 < h2 {
							near = h2 - d2
							acc + near * near * near
						} else {
							acc
						}
					},
				)
				rho = s.mass * s.poly6 * sum
				excess = s.stiffness * (rho - s.rho0)
				put_body(o, i, { ..p, rho, p: if (excess > 0) excess else 0 })
			} else {
				put_body(o, i, p)
			}
		},
	)
	[params, input, starts, sorted, out]
}

force_twin : Rg.Twin
force_twin = |d, windows| {
	params = win(windows, 0)
	input = win(windows, 1)
	starts = win(windows, 2)
	sorted = win(windows, 3)
	s = params_of(params)
	n = input.len() // 32
	out = Words.each(
		d.groups,
		d.workgroup,
		win(windows, 4),
		|o, id| {
			i = id.x.to_u64()
			if i >= n {
				return o
			}
			p = body_at(input, i)
			if p.rho > 0 {
				h = s.h
				(ax, ay, az) = around(
					s,
					starts,
					sorted,
					p,
					(0.F32, 0.F32, 0.F32),
					|acc, j| {
						if j == i {
							return acc
						}
						q = body_at(input, j)
						dx = p.x - q.x
						dy = p.y - q.y
						dz = p.z - q.z
						d2 = dx * dx + dy * dy + dz * dz
						if d2 < h * h {
							r = Math.sqrt(d2)
							(nx, ny, nz) =
								if r > 0 {
									(dx / r, dy / r, dz / r)
								} else {
									(if (i < j) -1 else 1, 0, 0)
								}
							near = h - r
							both = s.mass / (p.rho * q.rho)
							push = both * (p.p + q.p) * 0.5 * s.spiky * near * near
							drag = both * s.viscosity * s.spiky * near
							(
								acc.0 + push * nx + drag * (q.vx - p.vx),
								acc.1 + push * ny + drag * (q.vy - p.vy),
								acc.2 + push * nz + drag * (q.vz - p.vz),
							)
						} else {
							acc
						}
					},
				)
				put_body(o, i, { ..p, vx: p.vx + (ax + s.gx) * s.dt, vy: p.vy + (ay + s.gy) * s.dt, vz: p.vz + (az + s.gz) * s.dt })
			} else {
				put_body(o, i, p)
			}
		},
	)
	[params, input, starts, sorted, out]
}

abs : F32 -> F32
abs = |v| if (v < 0) 0 - v else v

sign : F32 -> F32
sign = |v| if (v >= 0) 1 else -1

# The speed to take off along a unit normal, for a speed `v` and a surface speed `u` along it.
bounced : Params, F32, F32 -> F32
bounced = |s, v, u| {
	rel = v - u
	(if (rel < 0) rel else 0) * (1 + s.bounce)
}

meet : Params, Body, List(U8), U64 -> Body
meet = |s, p, colliders, c| {
	f = |w| Words.get_f32(colliders, 40 * c + 4 * w)
	kind = Words.get(colliders, 40 * c)
	cx = f(1)
	cy = f(2)
	cz = f(3)
	ex = f(4)
	ey = f(5)
	ez = f(6)
	cvx = f(7)
	cvy = f(8)
	cvz = f(9)
	dx = p.x - cx
	dy = p.y - cy
	dz = p.z - cz
	if kind == 0 {
		reach = ex + s.radius
		d2 = dx * dx + dy * dy + dz * dz
		if d2 < reach * reach {
			d = Math.sqrt(d2)
			(nx, ny, nz) = if (d > 0) (dx / d, dy / d, dz / d) else (0, 1, 0)
			into = bounced(s, (p.vx - cvx) * nx + (p.vy - cvy) * ny + (p.vz - cvz) * nz, 0)
			{ ..p, x: cx + nx * reach, y: cy + ny * reach, z: cz + nz * reach, vx: p.vx - into * nx, vy: p.vy - into * ny, vz: p.vz - into * nz }
		} else {
			p
		}
	} else {
		ox = ex + s.radius - abs(dx)
		oy = ey + s.radius - abs(dy)
		oz = ez + s.radius - abs(dz)
		flat = s.flat_z != 0
		if ox <= 0 or oy <= 0 or oz <= 0 {
			p
		} else if ox <= oy and (ox <= oz or flat) {
			n = sign(dx)
			{ ..p, x: cx + n * (ex + s.radius), vx: p.vx - n * bounced(s, n * p.vx, n * cvx) }
		} else if oy <= oz or flat {
			n = sign(dy)
			{ ..p, y: cy + n * (ey + s.radius), vy: p.vy - n * bounced(s, n * p.vy, n * cvy) }
		} else {
			n = sign(dz)
			{ ..p, z: cz + n * (ez + s.radius), vz: p.vz - n * bounced(s, n * p.vz, n * cvz) }
		}
	}
}

# A position and speed kept between the radius and `size` minus the radius.
wall : Params, F32, F32, F32 -> (F32, F32)
wall = |s, x, v, size|
	if x < s.radius {
		(s.radius, abs(v) * s.bounce)
	} else if x > size - s.radius {
		(size - s.radius, 0 - abs(v) * s.bounce)
	} else {
		(x, v)
	}

# One live particle of the integrate pass.
moved : Params, Body, List(U8), U64 -> Body
moved = |s, p0, colliders, count| {
	flat = if (s.flat_z != 0) { ..p0, vz: 0 } else p0
	p1 = { ..flat, vx: flat.vx * s.damp, vy: flat.vy * s.damp, vz: flat.vz * s.damp }
	s2 = p1.vx * p1.vx + p1.vy * p1.vy + p1.vz * p1.vz
	p2 =
		if s2 > s.max_speed * s.max_speed {
			k = s.max_speed / Math.sqrt(s2)
			{ ..p1, vx: p1.vx * k, vy: p1.vy * k, vz: p1.vz * k }
		} else {
			p1
		}
	var $p = { ..p2, x: p2.x + p2.vx * s.dt, y: p2.y + p2.vy * s.dt, z: p2.z + p2.vz * s.dt }
	var $c = 0.U64
	while $c < count {
		$p = meet(s, $p, colliders, $c)
		$c = $c + 1
	}
	(x, vx) = wall(s, $p.x, $p.vx, s.width)
	(y, vy) = wall(s, $p.y, $p.vy, s.height)
	walled = { ..$p, x, y, vx, vy }
	if s.flat_z == 0 {
		(z, vz) = wall(s, walled.z, walled.vz, s.depth)
		{ ..walled, z, vz }
	} else {
		walled
	}
}

integrate_twin : Rg.Twin
integrate_twin = |d, windows| {
	params = win(windows, 0)
	input = win(windows, 1)
	colliders = win(windows, 2)
	s = params_of(params)
	n = input.len() // 32
	count = s.colliders.to_u64().min(colliders.len() // 40)
	out = Words.each(
		d.groups,
		d.workgroup,
		win(windows, 3),
		|o, id| {
			i = id.x.to_u64()
			if i >= n {
				return o
			}
			p = body_at(input, i)
			put_body(o, i, if (p.rho > 0) moved(s, p, colliders, count) else p)
		},
	)
	[params, input, colliders, out]
}
