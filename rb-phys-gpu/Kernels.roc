import rbgpu.Rg
import rbgpu.Words
import "phys.wgsl" as source : Str

## The kernels of the step of a 2D world (`phys.wgsl`) and their Roc twins for the CPU executor.
## A twin does the operations of its entry point in the same order. Records, in words:
##
## | Stream | Words |
## | --- | --- |
## | body | x, y, vx, vy, ox, oy (the position at the start of the step) |
## | shape | kind (0 dead, 1 static, 2 kinematic, 3 dynamic), form (1 circle, 2 box), gen, flags (1 report, 2 large), layer, mask, a, b (radius or half sizes), inverse mass, cosine, sine |
## | look | z, qx, qy, qz, qw: kept from the spawn or the last `Place` |
## | drive | flags (1 push, 2 kick, 4 aim, 8 place), force (2), impulse (2), aim velocity (2), aim force, place position (2) |
## | contact | the partner slot + 1 (0: none), its generation |
## | event | kind (0: none, 1 Begin, 2 End), slot a, gen a, slot b, gen b, impulse |
## | ask | id, kind (1 ray, 2 overlap), dx, dy, len or radius, from x, y, z, mask, 0 |
Kernels :: [].{

	body_words : U32
	body_words = 6

	shape_words : U32
	shape_words = 11

	look_words : U32
	look_words = 5

	drive_words : U32
	drive_words = 10

	ask_words : U32
	ask_words = 10

	## The words of the params window of the step.
	params_words : U32
	params_words = 22

	## The kernels, in this order: integrate, cell keys, solve, finish, contacts, pose flags,
	## answer, result head.
	all : List(Rg.Kernel)
	all = [
		kernel("integrate", [(0, Read), (1, Read), (2, ReadWrite), (3, Read), (5, ReadWrite)], integrate_twin),
		kernel("cell_keys", [(0, Read), (1, Read), (3, Read), (6, ReadWrite)], keys_twin),
		kernel("solve", [(0, Read), (1, Read), (2, ReadWrite), (3, Read), (7, Read), (8, Read), (9, Read)], solve_twin),
		kernel("finish", [(0, Read), (1, Read), (2, ReadWrite), (3, Read), (4, Read), (12, ReadWrite)], finish_twin),
		kernel("contacts", [(0, Read), (1, Read), (3, Read), (7, Read), (8, Read), (9, Read), (10, ReadWrite), (11, ReadWrite)], contacts_twin),
		kernel("pose_flags", [(0, Read), (3, Read), (13, ReadWrite)], flags_twin),
		kernel("answer", [(0, Read), (1, Read), (3, Read), (14, Read), (15, ReadWrite)], answer_twin),
		kernel("result_head", [(0, Read), (16, Read), (17, Read), (18, ReadWrite)], head_twin),
	]

	## The cell of a position on one axis, as the kernels compute it.
	cell_of : F32, F32, F32 -> I32
	cell_of = |v, origin, cell| floor_cell((v - origin) / cell)

	## The cell key of a cell coordinate pair on a wrapped grid of w by h cells.
	key_of : I32, I32, U32, U32 -> U32
	key_of = |cx, cy, w, h| wrap(cy, h) * w + wrap(cx, w)

	## The normal from body i to body j and the depth (above 0: they overlap).
	contact_of : U32, Kernels.Body, Kernels.Shape, U32, Kernels.Body, Kernels.Shape -> { nx : F32, ny : F32, depth : F32 }
	contact_of = |i, bi, si, j, bj, sj|
		if si.form == 1 and sj.form == 1 {
			dx = bj.x - bi.x
			dy = bj.y - bi.y
			dist = (dx * dx + dy * dy).sqrt()
			depth = si.a + sj.a - dist
			if dist > 0.0 {
				{ nx: dx / dist, ny: dy / dist, depth }
			} else {
				{ nx: if (i < j) 1.0 else -1.0, ny: 0.0, depth }
			}
		} else if si.form == 1 {
			h = circle_box(bi.x, bi.y, si.a, bj.x, bj.y, sj)
			{ nx: -h.nx, ny: -h.ny, depth: h.depth }
		} else if sj.form == 1 {
			circle_box(bj.x, bj.y, sj.a, bi.x, bi.y, si)
		} else {
			dx = bj.x - bi.x
			dy = bj.y - bi.y
			o1 = box_axis(dx, dy, si.c, si.s, si, sj)
			o2 = box_axis(dx, dy, -si.s, si.c, si, sj)
			o3 = box_axis(dx, dy, sj.c, sj.s, si, sj)
			o4 = box_axis(dx, dy, -sj.s, sj.c, si, sj)
			(b1, u1) = (o1, { x: si.c, y: si.s })
			(b2, u2) = if (o2 < b1) (o2, { x: -si.s, y: si.c }) else (b1, u1)
			(b3, u3) = if (o3 < b2) (o3, { x: sj.c, y: sj.s }) else (b2, u2)
			(b4, u4) = if (o4 < b3) (o4, { x: -sj.s, y: sj.c }) else (b3, u3)
			k = sign1(dx * u4.x + dy * u4.y)
			{ nx: u4.x * k, ny: u4.y * k, depth: b4 }
		}

	Body : { x : F32, y : F32, vx : F32, vy : F32, ox : F32, oy : F32 }

	Shape : { kind : U32, form : U32, gen : U32, flags : U32, layer : U32, mask : U32, a : F32, b : F32, inv_mass : F32, c : F32, s : F32 }

	Params : {
		n : U32,
		step_lo : U32,
		step_hi : U32,
		epoch : U32,
		asks : U32,
		large : U32,
		gw : U32,
		gh : U32,
		dt : F32,
		gx : F32,
		gy : F32,
		cell : F32,
		ox : F32,
		oy : F32,
		skin : F32,
		pose_mode : U32,
		pose_cap : U32,
		events_cap : U32,
		pose_at : U32,
		event_at : U32,
		answer_at : U32,
		pose_words : U32,
	}

	## The params window as bytes, in the order of `Params` in the kernels.
	params_bytes : Kernels.Params -> List(U8)
	params_bytes = |p| {
		u = |b, w| b.append(w.to_u8_wrap()).append(w.shr_zf_wrap(8).to_u8_wrap()).append(w.shr_zf_wrap(16).to_u8_wrap()).append(w.shr_zf_wrap(24).to_u8_wrap())
		f = |b, x| u(b, x.to_bits())
		b0 = List.with_capacity(4 * Kernels.params_words.to_u64())
		b1 = u(u(u(u(u(u(u(u(b0, p.n), p.step_lo), p.step_hi), p.epoch), p.asks), p.large), p.gw), p.gh)
		b2 = f(f(f(f(f(f(f(b1, p.dt), p.gx), p.gy), p.cell), p.ox), p.oy), p.skin)
		u(u(u(u(u(u(u(b2, p.pose_mode), p.pose_cap), p.events_cap), p.pose_at), p.event_at), p.answer_at), p.pose_words)
	}

	params_of : List(U8) -> Kernels.Params
	params_of = |b| {
		u = |k| Words.get(b, 4 * k)
		f = |k| Words.get_f32(b, 4 * k)
		{
			n: u(0),
			step_lo: u(1),
			step_hi: u(2),
			epoch: u(3),
			asks: u(4),
			large: u(5),
			gw: u(6),
			gh: u(7),
			dt: f(8),
			gx: f(9),
			gy: f(10),
			cell: f(11),
			ox: f(12),
			oy: f(13),
			skin: f(14),
			pose_mode: u(15),
			pose_cap: u(16),
			events_cap: u(17),
			pose_at: u(18),
			event_at: u(19),
			answer_at: u(20),
			pose_words: u(21),
		}
	}

	body_at : List(U8), U64 -> Kernels.Body
	body_at = |b, i| {
		f = |k| Words.get_f32(b, 24 * i + 4 * k)
		{ x: f(0), y: f(1), vx: f(2), vy: f(3), ox: f(4), oy: f(5) }
	}

	shape_at : List(U8), U64 -> Kernels.Shape
	shape_at = |b, i| {
		u = |k| Words.get(b, 44 * i + 4 * k)
		f = |k| Words.get_f32(b, 44 * i + 4 * k)
		{ kind: u(0), form: u(1), gen: u(2), flags: u(3), layer: u(4), mask: u(5), a: f(6), b: f(7), inv_mass: f(8), c: f(9), s: f(10) }
	}

	## The shape record as words.
	shape_words_of : Kernels.Shape -> List(U32)
	shape_words_of = |s| [s.kind, s.form, s.gen, s.flags, s.layer, s.mask, s.a.to_bits(), s.b.to_bits(), s.inv_mass.to_bits(), s.c.to_bits(), s.s.to_bits()]
}

kernel : Str, List((U32, [Read, ReadWrite, Surface])), Rg.Twin -> Rg.Kernel
kernel = |entry, bindings, twin| {
	gpu: { contract: 1, source, entry, workgroup: 64, bindings: bindings.map(|(slot, access)| { slot, access, stride: 0 }) },
	twin,
}

none : U32
none = 0xFFFF_FFFF

far : F32
far = 3.0e38

win : List(List(U8)), U64 -> List(U8)
win = |windows, i| windows.get(i) ?? []

floor_cell : F32 -> I32
floor_cell = |v| {
	c = v.max(-1.0e9).min(1.0e9)
	t = c.to_i32_wrap()
	if (c < t.to_f32()) t - 1 else t
}

wrap : I32, U32 -> U32
wrap = |c, w| {
	m = w.to_i32_wrap()
	if (m <= 0) 0 else (((c % m) + m) % m).to_u32_wrap()
}

sign1 : F32 -> F32
sign1 = |v| if (v < 0.0) -1.0 else 1.0

clamp : F32, F32, F32 -> F32
clamp = |v, lo, hi| v.max(lo).min(hi)

collides : Kernels.Shape, Kernels.Shape -> Bool
collides = |a, b| a.mask.bitwise_and(b.layer) != 0 and b.mask.bitwise_and(a.layer) != 0

circle_box : F32, F32, F32, F32, F32, Kernels.Shape -> { nx : F32, ny : F32, depth : F32 }
circle_box = |cx, cy, r, bx, by, b| {
	rx = cx - bx
	ry = cy - by
	lx = b.c * rx + b.s * ry
	ly = b.c * ry - b.s * rx
	qx = clamp(lx, -b.a, b.a)
	qy = clamp(ly, -b.b, b.b)
	dx = lx - qx
	dy = ly - qy
	d2 = dx * dx + dy * dy
	(nx, ny, depth) =
		if d2 > 0.0 {
			dist = d2.sqrt()
			(dx / dist, dy / dist, r - dist)
		} else {
			px = b.a - lx.abs()
			py = b.b - ly.abs()
			if (px < py) (sign1(lx), 0.0, r + px) else (0.0, sign1(ly), r + py)
		}
	{ nx: b.c * nx - b.s * ny, ny: b.s * nx + b.c * ny, depth }
}

box_axis : F32, F32, F32, F32, Kernels.Shape, Kernels.Shape -> F32
box_axis = |dx, dy, ux, uy, a, b| {
	ra = a.a * (a.c * ux + a.s * uy).abs() + a.b * (a.c * uy - a.s * ux).abs()
	rb = b.a * (b.c * ux + b.s * uy).abs() + b.b * (b.c * uy - b.s * ux).abs()
	ra + rb - (dx * ux + dy * uy).abs()
}

put_body : List(U8), U64, Kernels.Body -> List(U8)
put_body = |bytes, i, b| {
	at = 24 * i
	f = |bs, k, x| Words.set_f32(bs, at + 4 * k, x)
	f(f(f(f(f(f(bytes, 0, b.x), 1, b.y), 2, b.vx), 3, b.vy), 4, b.ox), 5, b.oy)
}

# The slots to visit around body i: the 3 by 3 cells, then the large bodies; every slot when
# i is large. The same order as the kernels.
fold_near : { p : Kernels.Params, starts : List(U8), sorted : List(U8), large : List(U8) }, Kernels.Body, Kernels.Shape, a, (a, U32 -> a) -> a
fold_near = |g, b, s, init, f| {
	p = g.p
	var $acc = init
	if s.flags.bitwise_and(2) != 0 {
		var $j = 0.U32
		while $j < p.n {
			$acc = f($acc, $j)
			$j = $j + 1
		}
	} else {
		cx = Kernels.cell_of(b.x, p.ox, p.cell)
		cy = Kernels.cell_of(b.y, p.oy, p.cell)
		var $dy = -1.I32
		while $dy <= 1 {
			var $dx = -1.I32
			while $dx <= 1 {
				c = Kernels.key_of(cx + $dx, cy + $dy, p.gw, p.gh).to_u64()
				var $k = Words.get(g.starts, 4 * c)
				end = Words.get(g.starts, 4 * c + 4)
				while $k < end {
					$acc = f($acc, Words.get(g.sorted, 4 * $k.to_u64()))
					$k = $k + 1
				}
				$dx = $dx + 1
			}
			$dy = $dy + 1
		}
		var $l = 0.U32
		while $l < p.large {
			$acc = f($acc, Words.get(g.large, 4 * $l.to_u64()))
			$l = $l + 1
		}
	}
	$acc
}

integrate_twin : Rg.Twin
integrate_twin = |_, w| {
	pw = win(w, 0)
	cur = win(w, 1)
	shapes = win(w, 3)
	p = Kernels.params_of(pw)
	dt = p.dt
	var $next = win(w, 2)
	var $drive = win(w, 4)
	var $i = 0.U64
	while $i < p.n.to_u64() {
		b = Kernels.body_at(cur, $i)
		s = Kernels.shape_at(shapes, $i)
		dg = |k| Words.get_f32($drive, 40 * $i + 4 * k)
		dflags = Words.get($drive, 40 * $i)
		place = dflags.bitwise_and(8) != 0
		aim = dflags.bitwise_and(4) != 0
		(px, py) = (dg(8), dg(9))
		moved =
			if s.kind == 1 {
				(ox, oy) = if (place) (px, py) else (b.x, b.y)
				{ x: ox, y: oy, vx: 0.0, vy: 0.0, ox, oy }
			} else if s.kind == 2 {
				# A drive lasts one step: with no Place the body stays. Aim is for dynamic bodies.
				if place {
					{ x: px, y: py, vx: (px - b.x) / dt, vy: (py - b.y) / dt, ox: b.x, oy: b.y }
				} else {
					{ x: b.x, y: b.y, vx: 0.0, vy: 0.0, ox: b.x, oy: b.y }
				}
			} else if s.kind == 3 {
				(ox, oy, v0x, v0y) = if (place) (px, py, 0.0, 0.0) else (b.x, b.y, b.vx, b.vy)
				m = s.inv_mass
				v1x = v0x + (p.gx + dg(1) * m) * dt + dg(3) * m
				v1y = v0y + (p.gy + dg(2) * m) * dt + dg(4) * m
				(vx, vy) =
					if aim {
						dvx = dg(5) - v1x
						dvy = dg(6) - v1y
						amax = dg(7)
						lim = amax * m * dt
						len = (dvx * dvx + dvy * dvy).sqrt()
						(ex, ey) =
							if amax > 0.0 and len > lim {
								k = lim / len
								(dvx * k, dvy * k)
							} else {
								(dvx, dvy)
							}
						(v1x + ex, v1y + ey)
					} else {
						(v1x, v1y)
					}
				{ x: ox + vx * dt, y: oy + vy * dt, vx, vy, ox, oy }
			} else {
				{ ..b, ox: b.x, oy: b.y }
			}
		$next = put_body($next, $i, moved)
		var $k = 0.U64
		while $k < 10 {
			$drive = Words.set($drive, 40 * $i + 4 * $k, 0)
			$k = $k + 1
		}
		$i = $i + 1
	}
	[pw, cur, $next, shapes, $drive]
}

keys_twin : Rg.Twin
keys_twin = |_, w| {
	pw = win(w, 0)
	cur = win(w, 1)
	shapes = win(w, 2)
	p = Kernels.params_of(pw)
	var $keys = win(w, 3)
	var $i = 0.U64
	while $i < p.n.to_u64() {
		s = Kernels.shape_at(shapes, $i)
		key =
			if s.kind == 0 or s.flags.bitwise_and(2) != 0 {
				none
			} else {
				b = Kernels.body_at(cur, $i)
				Kernels.key_of(Kernels.cell_of(b.x, p.ox, p.cell), Kernels.cell_of(b.y, p.oy, p.cell), p.gw, p.gh)
			}
		$keys = Words.set($keys, 4 * $i, key)
		$i = $i + 1
	}
	[pw, cur, shapes, $keys]
}

solve_twin : Rg.Twin
solve_twin = |_, w| {
	pw = win(w, 0)
	cur = win(w, 1)
	shapes = win(w, 3)
	p = Kernels.params_of(pw)
	g = { p, starts: win(w, 4), sorted: win(w, 5), large: win(w, 6) }
	var $next = win(w, 2)
	var $i = 0.U64
	while $i < p.n.to_u64() {
		b = Kernels.body_at(cur, $i)
		s = Kernels.shape_at(shapes, $i)
		i = $i.to_u32_wrap()
		moved =
			if s.kind != 3 {
				b
			} else {
				acc = fold_near(
					g,
					b,
					s,
					{ x: 0.0, y: 0.0, n: 0.0 },
					|a, j| {
						sj = Kernels.shape_at(shapes, j.to_u64())
						if j == i or sj.kind == 0 or !collides(s, sj) {
							a
						} else {
							h = Kernels.contact_of(i, b, s, j, Kernels.body_at(cur, j.to_u64()), sj)
							wsum = s.inv_mass + sj.inv_mass
							if h.depth <= 0.0 or wsum <= 0.0 {
								a
							} else {
								k = h.depth * (s.inv_mass / wsum)
								{ x: a.x - h.nx * k, y: a.y - h.ny * k, n: a.n + 1.0 }
							}
						}
					},
				)
				if (acc.n > 0.0) { ..b, x: b.x + acc.x / acc.n, y: b.y + acc.y / acc.n } else b
			}
		$next = put_body($next, $i, moved)
		$i = $i + 1
	}
	[pw, cur, $next, shapes, g.starts, g.sorted, g.large]
}

finish_twin : Rg.Twin
finish_twin = |_, w| {
	pw = win(w, 0)
	cur = win(w, 1)
	shapes = win(w, 3)
	look = win(w, 4)
	p = Kernels.params_of(pw)
	pose_words = p.pose_words.to_u64()
	var $next = win(w, 2)
	var $poses = win(w, 5)
	var $i = 0.U64
	while $i < p.n.to_u64() {
		b = Kernels.body_at(cur, $i)
		s = Kernels.shape_at(shapes, $i)
		(vx, vy) = if (s.kind == 3) ((b.x - b.ox) / p.dt, (b.y - b.oy) / p.dt) else (b.vx, b.vy)
		$next = put_body($next, $i, { ..b, vx, vy })
		at = 4 * pose_words * $i
		$poses = Words.set(Words.set_f32(Words.set_f32(Words.set($poses, at, $i.to_u32_wrap()), at + 4, b.x), at + 8, b.y), at + 12, Words.get(look, 20 * $i))
		var $k = 1.U64
		while $k < 5 {
			$poses = Words.set($poses, at + 12 + 4 * $k, Words.get(look, 20 * $i + 4 * $k))
			$k = $k + 1
		}
		if pose_words == 14 {
			$poses = Words.set_f32(Words.set_f32($poses, at + 32, vx), at + 36, vy)
			var $z = 10.U64
			while $z < 14 {
				$poses = Words.set($poses, at + 4 * $z, 0)
				$z = $z + 1
			}
		}
		$i = $i + 1
	}
	[pw, cur, $next, shapes, look, $poses]
}

contacts_twin : Rg.Twin
contacts_twin = |_, w| {
	pw = win(w, 0)
	cur = win(w, 1)
	shapes = win(w, 2)
	p = Kernels.params_of(pw)
	g = { p, starts: win(w, 3), sorted: win(w, 4), large: win(w, 5) }
	var $contact = win(w, 6)
	var $events = win(w, 7)
	var $i = 0.U64
	while $i < p.n.to_u64() {
		i = $i.to_u32_wrap()
		s = Kernels.shape_at(shapes, $i)
		e = 24 * $i
		if s.kind == 0 {
			var $k = 0.U64
			while $k < 6 {
				$events = Words.set($events, e + 4 * $k, 0)
				$k = $k + 1
			}
			$contact = Words.set(Words.set($contact, 8 * $i, 0), 8 * $i + 4, 0)
		} else {
			b = Kernels.body_at(cur, $i)
			touches = |j, sj| Kernels.contact_of(i, b, s, j, Kernels.body_at(cur, j.to_u64()), sj).depth > -p.skin
			held = Words.get($contact, 8 * $i)
			(kind, other, other_gen) =
				if held != 0 {
					q = held - 1
					gen = Words.get($contact, 8 * $i + 4)
					sp = Kernels.shape_at(shapes, q.to_u64())
					if sp.kind != 0 and sp.gen == gen and touches(q, sp) {
						(0, 0, 0)
					} else {
						$contact = Words.set(Words.set($contact, 8 * $i, 0), 8 * $i + 4, 0)
						(2, q, gen)
					}
				} else {
					best = fold_near(
						g,
						b,
						s,
						none,
						|lo, j| {
							if j <= i or j >= lo {
								lo
							} else {
								sj = Kernels.shape_at(shapes, j.to_u64())
								if sj.kind == 0 or !collides(s, sj) or s.flags.bitwise_or(sj.flags).bitwise_and(1) == 0 {
									lo
								} else if touches(j, sj) {
									j
								} else {
									lo
								}
							}
						},
					)
					if best != none {
						gen = Kernels.shape_at(shapes, best.to_u64()).gen
						$contact = Words.set(Words.set($contact, 8 * $i, best + 1), 8 * $i + 4, gen)
						(1, best, gen)
					} else {
						(0, 0, 0)
					}
				}
			$events = Words.set(Words.set(Words.set(Words.set(Words.set(Words.set($events, e, kind), e + 4, i), e + 8, s.gen), e + 12, other), e + 16, other_gen), e + 20, 0)
		}
		$i = $i + 1
	}
	[pw, cur, shapes, g.starts, g.sorted, g.large, $contact, $events]
}

flags_twin : Rg.Twin
flags_twin = |_, w| {
	pw = win(w, 0)
	shapes = win(w, 1)
	p = Kernels.params_of(pw)
	var $flags = win(w, 2)
	var $i = 0.U64
	while $i < p.n.to_u64() {
		s = Kernels.shape_at(shapes, $i)
		keep = s.kind != 0 and (p.pose_mode == 0 or s.flags.bitwise_and(1) != 0)
		$flags = Words.set($flags, 4 * $i, if (keep) 1 else 0)
		$i = $i + 1
	}
	[pw, shapes, $flags]
}

Hit : { t : F32, x : F32, y : F32, nx : F32, ny : F32 }

ray_circle : F32, F32, F32, F32, F32, F32, F32 -> { nx : F32, ny : F32, t : F32 }
ray_circle = |ox, oy, dx, dy, cx, cy, r| {
	mx = ox - cx
	my = oy - cy
	b = mx * dx + my * dy
	c = mx * mx + my * my - r * r
	disc = b * b - c
	if c <= 0.0 or b > 0.0 or disc < 0.0 {
		{ nx: 0.0, ny: 0.0, t: far }
	} else {
		t = -b - disc.sqrt()
		nx = mx + dx * t
		ny = my + dy * t
		len = (nx * nx + ny * ny).sqrt()
		if (len > 0.0) { nx: nx / len, ny: ny / len, t } else { nx: 0.0, ny: 0.0, t }
	}
}

# One slab of a ray in the frame of a box: entry and exit, or Outside.
slab : F32, F32, F32 -> [Outside, Span(F32, F32)]
slab = |o, d, h|
	if d == 0.0 {
		if (o.abs() > h) Outside else Span(-far, far)
	} else {
		a = (-h - o) / d
		b = (h - o) / d
		Span(a.min(b), a.max(b))
	}

ray_box : F32, F32, F32, F32, F32, F32, Kernels.Shape -> { nx : F32, ny : F32, t : F32 }
ray_box = |ox, oy, dx, dy, bx, by, s| {
	rx = ox - bx
	ry = oy - by
	lox = s.c * rx + s.s * ry
	loy = s.c * ry - s.s * rx
	ldx = s.c * dx + s.s * dy
	ldy = s.c * dy - s.s * dx
	miss = { nx: 0.0, ny: 0.0, t: far }
	match (slab(lox, ldx, s.a), slab(loy, ldy, s.b)) {
		(Span(x0, x1), Span(y0, y1)) => {
			enter = x0.max(y0)
			exit = x1.min(y1)
			if enter > exit or enter < 0.0 {
				miss
			} else {
				(nx, ny) = if (enter == x0) (if (ldx > 0.0) -1.0 else 1.0, 0.0) else (0.0, if (ldy > 0.0) -1.0 else 1.0)
				{ nx: s.c * nx - s.s * ny, ny: s.s * nx + s.c * ny, t: enter }
			}
		}
		_ => miss
	}
}

# The hit of one ask on body j, or None.
hit_of : { what : U32, w : F32, fx : F32, fy : F32, dx : F32, dy : F32 }, Kernels.Body, Kernels.Shape -> Hit
hit_of = |q, bj, sj|
	if q.what == 1 {
		h = if (sj.form == 1) ray_circle(q.fx, q.fy, q.dx, q.dy, bj.x, bj.y, sj.a) else ray_box(q.fx, q.fy, q.dx, q.dy, bj.x, bj.y, sj)
		if (h.t <= q.w) { t: h.t, x: q.fx + q.dx * h.t, y: q.fy + q.dy * h.t, nx: h.nx, ny: h.ny } else { t: far, x: 0.0, y: 0.0, nx: 0.0, ny: 0.0 }
	} else {
		rx = q.fx - bj.x
		ry = q.fy - bj.y
		boxed = sj.form == 2
		(lx, ly, radius, qx, qy) =
			if boxed {
				lx0 = sj.c * rx + sj.s * ry
				ly0 = sj.c * ry - sj.s * rx
				(lx0, ly0, 0.0, clamp(lx0, -sj.a, sj.a), clamp(ly0, -sj.b, sj.b))
			} else {
				(rx, ry, sj.a, 0.0, 0.0)
			}
		ax = lx - qx
		ay = ly - qy
		dist = (ax * ax + ay * ay).sqrt()
		gap = dist - radius
		if gap <= q.w {
			(lnx, lny) = if (dist > 0.0) (ax / dist, ay / dist) else (0.0, 0.0)
			(sx, sy) = if (gap > 0.0) (qx + lnx * radius, qy + lny * radius) else (lx, ly)
			t = gap.max(0.0)
			if boxed {
				{ t, x: bj.x + (sj.c * sx - sj.s * sy), y: bj.y + (sj.s * sx + sj.c * sy), nx: sj.c * lnx - sj.s * lny, ny: sj.s * lnx + sj.c * lny }
			} else {
				{ t, x: bj.x + sx, y: bj.y + sy, nx: lnx, ny: lny }
			}
		} else {
			{ t: far, x: 0.0, y: 0.0, nx: 0.0, ny: 0.0 }
		}
	}

answer_twin : Rg.Twin
answer_twin = |_, w| {
	pw = win(w, 0)
	cur = win(w, 1)
	shapes = win(w, 2)
	asks = win(w, 3)
	p = Kernels.params_of(pw)
	var $answers = win(w, 4)
	var $k = 0.U64
	while $k < p.asks.to_u64() {
		at = 40 * $k
		u = |i| Words.get(asks, at + 4 * i)
		f = |i| Words.get_f32(asks, at + 4 * i)
		what = u(1)
		(dx0, dy0) = (f(2), f(3))
		dlen = (dx0 * dx0 + dy0 * dy0).sqrt()
		(dx, dy) = if (dlen > 0.0) (dx0 / dlen, dy0 / dlen) else (dx0, dy0)
		q = { what, w: f(4), fx: f(5), fy: f(6), dx, dy }
		mask = u(8)
		var $best = none
		var $hit = { t: far, x: 0.0, y: 0.0, nx: 0.0, ny: 0.0 }
		if what != 1 or dlen > 0.0 {
			var $j = 0.U64
			while $j < p.n.to_u64() {
				sj = Kernels.shape_at(shapes, $j)
				if sj.kind != 0 and mask.bitwise_and(sj.layer) != 0 {
					h = hit_of(q, Kernels.body_at(cur, $j), sj)
					if h.t < $hit.t {
						$hit = h
						$best = $j.to_u32_wrap()
					}
				}
				$j = $j + 1
			}
		}
		$answers = Words.set($answers, at, u(0))
		if $best == none {
			var $z = 1.U64
			while $z < 10 {
				$answers = Words.set($answers, at + 4 * $z, 0)
				$z = $z + 1
			}
		} else {
			gen = Kernels.shape_at(shapes, $best.to_u64()).gen
			a1 = Words.set(Words.set(Words.set($answers, at + 4, 1), at + 8, $best), at + 12, gen)
			a2 = Words.set_f32(Words.set_f32(a1, at + 16, $hit.x), at + 20, $hit.y)
			a3 = Words.set_f32(Words.set_f32(Words.set(a2, at + 24, u(7)), at + 28, $hit.nx), at + 32, $hit.ny)
			$answers = Words.set(a3, at + 36, 0)
		}
		$k = $k + 1
	}
	[pw, cur, shapes, asks, $answers]
}

head_twin : Rg.Twin
head_twin = |_, w| {
	pw = win(w, 0)
	poses = win(w, 1)
	evs = win(w, 2)
	p = Kernels.params_of(pw)
	words = [
		0x314F4850,
		p.step_lo,
		p.step_hi,
		p.epoch,
		0,
		0,
		Words.get(poses, 0).min(p.pose_cap),
		Words.get(evs, 0).min(p.events_cap),
		p.asks,
		p.pose_at,
		p.event_at,
		p.answer_at,
		0,
	]
	var $head = win(w, 3)
	var $i = 0.U64
	for word in words {
		$head = Words.set($head, 4 * $i, word)
		$i = $i + 1
	}
	[pw, poses, evs, $head]
}

# Cells round down, also below 0; keys wrap on both axes.
expect Kernels.cell_of(-0.5, 0.0, 1.0) == -1 and Kernels.cell_of(2.5, 1.0, 0.5) == 3 and Kernels.cell_of(-2.0, 0.0, 1.0) == -2
expect Kernels.key_of(-1, 0, 8, 4) == 7 and Kernels.key_of(8, -1, 8, 4) == 24 and Kernels.key_of(3, 2, 8, 4) == 19

# The params window round-trips.
expect {
	p = { n: 3, step_lo: 4, step_hi: 5, epoch: 6, asks: 7, large: 8, gw: 9, gh: 10, dt: 0.5, gx: 1.5, gy: -2.5, cell: 3.0, ox: 4.0, oy: 5.0, skin: 0.25, pose_mode: 1, pose_cap: 11, events_cap: 12, pose_at: 256, event_at: 512, answer_at: 768, pose_words: 14 }
	b = Kernels.params_bytes(p)
	b.len() == 88 and Kernels.params_of(b) == p
}
