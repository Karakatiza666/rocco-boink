import rbgpu.Rg
import rbgpu.Words
import "smoke_advect.wgsl" as advect_source : Str
import "smoke_diffuse.wgsl" as diffuse_source : Str
import "smoke_divergence.wgsl" as divergence_source : Str
import "smoke_pressure.wgsl" as pressure_source : Str
import "smoke_project.wgsl" as project_source : Str
import "smoke_dye.wgsl" as dye_source : Str

## The six kernels of a stable-fluids grid of `width` by `height` cells and their CPU twins. The
## velocity of cell (i, j) is the x velocity of its left face and the y velocity of its top face
## (a staggered grid); a face on a wall is 0. A dye cell is r, g, b and an unused word. The
## params window is 8 words: dt, width, height, splats, viscosity times dt, damping, fade, 0. A
## splat is 8 words: x, y, radius, vx, vy, r, g, b. The twins do the same operations in the same
## order as the WGSL.
SmokeKernels :: [].{

	## Binds params, splats, velocity in, velocity out, right side of the diffusion.
	advect : Rg.Kernel
	advect = kernel(advect_source, [(Read, 0), (Read, 32), (Read, 8), (ReadWrite, 8), (ReadWrite, 8)], advect_twin)

	## Binds params, right side, velocity in, velocity out.
	diffuse : Rg.Kernel
	diffuse = kernel(diffuse_source, [(Read, 0), (Read, 8), (Read, 8), (ReadWrite, 8)], diffuse_twin)

	## Binds params, velocity, divergence.
	divergence : Rg.Kernel
	divergence = kernel(divergence_source, [(Read, 0), (Read, 8), (ReadWrite, 4)], divergence_twin)

	## Binds params, pressure in, divergence, pressure out.
	pressure : Rg.Kernel
	pressure = kernel(pressure_source, [(Read, 0), (Read, 4), (Read, 4), (ReadWrite, 4)], pressure_twin)

	## Binds params, velocity in, pressure, velocity out.
	project : Rg.Kernel
	project = kernel(project_source, [(Read, 0), (Read, 8), (Read, 4), (ReadWrite, 8)], project_twin)

	## Binds params, splats, velocity, dye in, dye out.
	dye : Rg.Kernel
	dye = kernel(dye_source, [(Read, 0), (Read, 32), (Read, 8), (Read, 16), (ReadWrite, 16)], dye_twin)
}

kernel : Str, List(([Read, ReadWrite, Surface], U32)), Rg.Twin -> Rg.Kernel
kernel = |source, bindings, twin| {
	gpu: { contract: 1, source, entry: "main", workgroup: 64, bindings: bindings.map_with_index(|(access, stride), i| { slot: i.to_u32_wrap(), access, stride }) },
	twin,
}

win : List(List(U8)), U64 -> List(U8)
win = |windows, i| windows.get(i) ?? []

Params : { dt : F32, w : U32, h : U32, splats : U32, diffuse : F32, damp : F32, fade : F32 }

params_of : List(U8) -> Params
params_of = |b| {
	f = |i| Words.get_f32(b, 4 * i)
	u = |i| Words.get(b, 4 * i)
	{ dt: f(0), w: u(1), h: u(2), splats: u(3), diffuse: f(4), damp: f(5), fade: f(6) }
}

Vel : { x : F32, y : F32 }

vel_at : List(U8), U64 -> Vel
vel_at = |b, c| { x: Words.get_f32(b, 8 * c), y: Words.get_f32(b, 8 * c + 4) }

put_vel : List(U8), U64, F32, F32 -> List(U8)
put_vel = |out, c, u, v| Words.set_f32(Words.set_f32(out, 8 * c, u), 8 * c + 4, v)

word_at : List(U8), U64 -> F32
word_at = |b, c| Words.get_f32(b, 4 * c)

Colour : { r : F32, g : F32, b : F32, a : F32 }

colour_at : List(U8), U64 -> Colour
colour_at = |b, c| {
	f = |i| Words.get_f32(b, 16 * c + 4 * i)
	{ r: f(0), g: f(1), b: f(2), a: f(3) }
}

clamp : F32, F32, F32 -> F32
clamp = |v, lo, hi| if (v < lo) lo else if (v > hi) hi else v

min32 : U32, U32 -> U32
min32 = |a, b| if (a < b) a else b

lerp : F32, F32, F32 -> F32
lerp = |a, b, t| a + (b - a) * t

# Cell (i, j) as an index. Callers give i and j inside the grid.
at : Params, U32, U32 -> U64
at = |s, i, j| (j * s.w + i).to_u64()

# The x velocity of the face at (i, j + 0.5); the walls give 0. `i - 1` of the wall face 0 wraps
# to a large number, which is also a wall.
u_at : Params, List(U8), U32, U32 -> F32
u_at = |s, vel, i, j| if (i == 0 or i >= s.w) 0 else Words.get_f32(vel, 8 * at(s, i, j))

v_at : Params, List(U8), U32, U32 -> F32
v_at = |s, vel, i, j| if (j == 0 or j >= s.h) 0 else Words.get_f32(vel, 8 * at(s, i, j) + 4)

sample_u : Params, List(U8), F32, F32 -> F32
sample_u = |s, vel, x, y| {
	gx = clamp(x, 0, s.w.to_f32())
	gy = clamp(y - 0.5, 0, (s.h - 1).to_f32())
	i = min32(gx.to_u32_wrap(), s.w - 1)
	j = min32(gy.to_u32_wrap(), s.h - 1)
	k = min32(j + 1, s.h - 1)
	fx = gx - i.to_f32()
	lerp(lerp(u_at(s, vel, i, j), u_at(s, vel, i + 1, j), fx), lerp(u_at(s, vel, i, k), u_at(s, vel, i + 1, k), fx), gy - j.to_f32())
}

sample_v : Params, List(U8), F32, F32 -> F32
sample_v = |s, vel, x, y| {
	gx = clamp(x - 0.5, 0, (s.w - 1).to_f32())
	gy = clamp(y, 0, s.h.to_f32())
	i = min32(gx.to_u32_wrap(), s.w - 1)
	k = min32(i + 1, s.w - 1)
	j = min32(gy.to_u32_wrap(), s.h - 1)
	fx = gx - i.to_f32()
	lerp(lerp(v_at(s, vel, i, j), v_at(s, vel, k, j), fx), lerp(v_at(s, vel, i, j + 1), v_at(s, vel, k, j + 1), fx), gy - j.to_f32())
}

Splat : { x : F32, y : F32, radius : F32, vx : F32, vy : F32, r : F32, g : F32, b : F32 }

splats_of : Params, List(U8) -> List(Splat)
splats_of = |s, b| {
	var $out = []
	var $i = 0.U64
	while $i < s.splats.to_u64() {
		f = |k| Words.get_f32(b, 32 * $i + 4 * k)
		$out = $out.append({ x: f(0), y: f(1), radius: f(2), vx: f(3), vy: f(4), r: f(5), g: f(6), b: f(7) })
		$i = $i + 1
	}
	$out
}

falloff : Splat, F32, F32 -> F32
falloff = |s, x, y| {
	dx = x - s.x
	dy = y - s.y
	d2 = dx * dx + dy * dy
	r2 = s.radius * s.radius
	if d2 < r2 {
		q = 1 - d2 / r2
		q * q
	} else {
		0
	}
}

# Every cell of the grid that the dispatch covers, with its column and row.
cells : Rg.Dispatch, Params, List(U8), (List(U8), U64, U32, U32 -> List(U8)) -> List(U8)
cells = |d, s, out, f|
	Words.each(
		d.groups,
		d.workgroup,
		out,
		|o, id| if (id.x < s.w * s.h) f(o, id.x.to_u64(), id.x % s.w, id.x // s.w) else o,
	)

advect_twin : Rg.Twin
advect_twin = |d, windows| {
	params = win(windows, 0)
	splat_bytes = win(windows, 1)
	vel = win(windows, 2)
	s = params_of(params)
	splats = splats_of(s, splat_bytes)
	move = |o, c, i, j| {
		old = vel_at(vel, c)
		u =
			if i > 0 {
				x = i.to_f32()
				y = j.to_f32() + 0.5
				carried = s.damp * sample_u(s, vel, x - s.dt * old.x, y - s.dt * sample_v(s, vel, x, y))
				splats.fold(carried, |sum, p| sum + falloff(p, x, y) * p.vx)
			} else {
				0
			}
		v =
			if j > 0 {
				x = i.to_f32() + 0.5
				y = j.to_f32()
				carried = s.damp * sample_v(s, vel, x - s.dt * sample_u(s, vel, x, y), y - s.dt * old.y)
				splats.fold(carried, |sum, p| sum + falloff(p, x, y) * p.vy)
			} else {
				0
			}
		put_vel(o, c, u, v)
	}
	[params, splat_bytes, vel, cells(d, s, win(windows, 3), move), cells(d, s, win(windows, 4), move)]
}

diffuse_twin : Rg.Twin
diffuse_twin = |d, windows| {
	params = win(windows, 0)
	rhs = win(windows, 1)
	vel = win(windows, 2)
	s = params_of(params)
	a = s.diffuse
	out = cells(
		d,
		s,
		win(windows, 3),
		|o, c, i, j| {
			b = vel_at(rhs, c)
			u =
				if i > 0 {
					var $sum = u_at(s, vel, i - 1, j) + u_at(s, vel, i + 1, j)
					var $n = 2.F32
					if j > 0 {
						$sum = $sum + u_at(s, vel, i, j - 1)
						$n = $n + 1
					}
					if j + 1 < s.h {
						$sum = $sum + u_at(s, vel, i, j + 1)
						$n = $n + 1
					}
					(b.x + a * $sum) / (1 + a * $n)
				} else {
					0
				}
			v =
				if j > 0 {
					var $sum = v_at(s, vel, i, j - 1) + v_at(s, vel, i, j + 1)
					var $n = 2.F32
					if i > 0 {
						$sum = $sum + v_at(s, vel, i - 1, j)
						$n = $n + 1
					}
					if i + 1 < s.w {
						$sum = $sum + v_at(s, vel, i + 1, j)
						$n = $n + 1
					}
					(b.y + a * $sum) / (1 + a * $n)
				} else {
					0
				}
			put_vel(o, c, u, v)
		},
	)
	[params, rhs, vel, out]
}

divergence_twin : Rg.Twin
divergence_twin = |d, windows| {
	params = win(windows, 0)
	vel = win(windows, 1)
	s = params_of(params)
	out = cells(d, s, win(windows, 2), |o, c, i, j| Words.set_f32(o, 4 * c, u_at(s, vel, i + 1, j) - u_at(s, vel, i, j) + v_at(s, vel, i, j + 1) - v_at(s, vel, i, j)))
	[params, vel, out]
}

pressure_twin : Rg.Twin
pressure_twin = |d, windows| {
	params = win(windows, 0)
	p = win(windows, 1)
	div = win(windows, 2)
	s = params_of(params)
	w = s.w.to_u64()
	out = cells(
		d,
		s,
		win(windows, 3),
		|o, c, i, j| {
			var $sum = 0.F32
			var $n = 0.F32
			if i > 0 {
				$sum = $sum + word_at(p, c - 1)
				$n = $n + 1
			}
			if i + 1 < s.w {
				$sum = $sum + word_at(p, c + 1)
				$n = $n + 1
			}
			if j > 0 {
				$sum = $sum + word_at(p, c - w)
				$n = $n + 1
			}
			if j + 1 < s.h {
				$sum = $sum + word_at(p, c + w)
				$n = $n + 1
			}
			old = word_at(p, c)
			next = if ($n > 0) old + 0.8 * (($sum - word_at(div, c)) / $n - old) else 0
			Words.set_f32(o, 4 * c, next)
		},
	)
	[params, p, div, out]
}

project_twin : Rg.Twin
project_twin = |d, windows| {
	params = win(windows, 0)
	vel = win(windows, 1)
	p = win(windows, 2)
	s = params_of(params)
	w = s.w.to_u64()
	out = cells(
		d,
		s,
		win(windows, 3),
		|o, c, i, j| {
			old = vel_at(vel, c)
			u = if (i > 0) old.x - (word_at(p, c) - word_at(p, c - 1)) else 0
			v = if (j > 0) old.y - (word_at(p, c) - word_at(p, c - w)) else 0
			put_vel(o, c, u, v)
		},
	)
	[params, vel, p, out]
}

dye_twin : Rg.Twin
dye_twin = |d, windows| {
	params = win(windows, 0)
	splat_bytes = win(windows, 1)
	vel = win(windows, 2)
	dye = win(windows, 3)
	s = params_of(params)
	splats = splats_of(s, splat_bytes)
	out = cells(
		d,
		s,
		win(windows, 4),
		|o, c, i, j| {
			x = i.to_f32() + 0.5
			y = j.to_f32() + 0.5
			u = 0.5 * (u_at(s, vel, i, j) + u_at(s, vel, i + 1, j))
			v = 0.5 * (v_at(s, vel, i, j) + v_at(s, vel, i, j + 1))
			gx = clamp(x - s.dt * u - 0.5, 0, (s.w - 1).to_f32())
			gy = clamp(y - s.dt * v - 0.5, 0, (s.h - 1).to_f32())
			i0 = min32(gx.to_u32_wrap(), s.w - 1)
			j0 = min32(gy.to_u32_wrap(), s.h - 1)
			i1 = min32(i0 + 1, s.w - 1)
			j1 = min32(j0 + 1, s.h - 1)
			fx = gx - i0.to_f32()
			fy = gy - j0.to_f32()
			a = colour_at(dye, at(s, i0, j0))
			b = colour_at(dye, at(s, i1, j0))
			e = colour_at(dye, at(s, i0, j1))
			g = colour_at(dye, at(s, i1, j1))
			mix = |p0, p1, q0, q1| {
				top = p0 + (p1 - p0) * fx
				bottom = q0 + (q1 - q0) * fx
				s.fade * (top + (bottom - top) * fy)
			}
			add = splats.fold(
				{ r: mix(a.r, b.r, e.r, g.r), g: mix(a.g, b.g, e.g, g.g), b: mix(a.b, b.b, e.b, g.b), a: mix(a.a, b.a, e.a, g.a) },
				|sum, p| {
					f = falloff(p, x, y)
					{ r: sum.r + f * p.r, g: sum.g + f * p.g, b: sum.b + f * p.b, a: sum.a }
				},
			)
			o0 = Words.set_f32(o, 16 * c, add.r)
			o1 = Words.set_f32(o0, 16 * c + 4, add.g)
			o2 = Words.set_f32(o1, 16 * c + 8, add.b)
			Words.set_f32(o2, 16 * c + 12, add.a)
		},
	)
	[params, splat_bytes, vel, dye, out]
}
