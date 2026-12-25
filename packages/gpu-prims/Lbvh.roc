import rbgpu.Cpu
import rbgpu.Rg
import rbgpu.Words
import Grid
import Scan
import Sort
import "lbvh_bounds_clear.wgsl" as clear_source : Str
import "lbvh_bounds.wgsl" as bounds_source : Str
import "lbvh_morton.wgsl" as morton_source : Str
import "lbvh_build.wgsl" as build_source : Str
import "lbvh_refit.wgsl" as refit_source : Str
import "lbvh_ray.wgsl" as ray_source : Str
import "lbvh_overlap.wgsl" as overlap_source : Str

## A linear BVH over boxes (Karras 2012), built again each step, with a refit and batched ray
## and box queries (GPGPU design 7.1, plan LB1).
##
## | Step | Kernel | Work |
## | --- | --- | --- |
## | bounds | `bounds_clear`, `bounds` | the bounds of the box centres: a fold of 256 per workgroup, then atomic min and max of order keys |
## | codes | `morton` | the 30-bit Morton code of each centre, with the slot, into the sort stream |
## | sort | `Sort` radix | stable by code (8 digits), so equal codes keep the slot order |
## | build | `build` | one invocation per item: the leaf, and for internal node i its range, split and children; parent links (one writer each) and ropes |
## | boxes | `refit` | each leaf walks up; an atomic flag per node lets the second arrival write the union |
## | queries | `ray`, `overlap` | a walk by `left` and rope links: no stack, no allocation, at most 2 n steps |
##
## Nodes 0 to n - 2 are internal (node 0 is the root); nodes n - 1 to 2 n - 2 are the leaves in
## code order. With one box, node 0 is its leaf. A node is 8 words: min x, y, z, max x, y, z,
## `left` (the first child, or the slot of a leaf) and `rope` (the next node after the subtree in
## depth-first order, or `none`). The right child of a node is the rope of its left child.
##
## The codes, the tree and the boxes are exact integer or min and max work, so they have the
## same bits on the GPU and on the CPU executor. The ray answers have the same bits on a device
## that does not flush subnormal numbers (the kernels add no product).
##
## Streams (the caller's roles):
##
## | Role | Records | Stride |
## | --- | --- | --- |
## | `boxes` | one box per slot: `box_words` words, min x at word `box_at` | the caller's |
## | `pairs` | the sort pairs (code, slot); doubled | 8 |
## | `table`, `offsets`, `scratch` | as `Sort.radix_passes` for the capacity | `Grid.stride` |
## | `bounds`, `nodes`, `parents`, `flags` | as `strides` gives | `strides` |
## | `rays`, `hits` | `ray_record` words; hits (slot or `none`, t) | 32, 8 |
## | `queries`, `results` | `box_record` words; per query the count, then `cap` slots | 24, 4 (cap + 1) |
##
## Limits: subnormal coordinates may give other bounds and codes on a device that flushes them;
## boxes with NaN are not ordered; `n`, `rays` and `queries` must not be above the capacity.
Lbvh :: [].{

	## A box: the min corner and the max corner.
	Aabb : { min : (F32, F32, F32), max : (F32, F32, F32) }

	## A ray from `origin` along `dir` (components at most 1e30 in size), hits before `tmax`.
	Ray : { origin : (F32, F32, F32), dir : (F32, F32, F32), tmax : F32 }

	## The bits of a Morton code.
	bits : U32
	bits = 30

	## No node and no slot.
	none : U32
	none = 0xFFFF_FFFF

	## The kernels, numbered from 0 as the passes take them: `bounds_clear`, `bounds`, `morton`,
	## `build`, `refit`, `ray`, `overlap`, then `Sort.radix_kernels`.
	kernels : List(Rg.Kernel)
	kernels = [
		kernel_of(clear_source, 64, [(ReadWrite, 4)], clear_twin),
		kernel_of(bounds_source, 256, [(Read, 0), (Read, 0), (ReadWrite, 4)], bounds_twin),
		kernel_of(morton_source, 64, [(Read, 0), (Read, 0), (Read, 4), (ReadWrite, 8)], morton_twin),
		kernel_of(build_source, 64, [(Read, 0), (Read, 8), (ReadWrite, 32), (ReadWrite, 4), (ReadWrite, 4)], build_twin),
		kernel_of(refit_source, 64, [(Read, 0), (Read, 0), (ReadWrite, 32), (Read, 4), (ReadWrite, 4)], refit_twin),
		kernel_of(ray_source, 64, [(Read, 0), (Read, 32), (Read, 32), (ReadWrite, 8)], ray_twin),
		kernel_of(overlap_source, 64, [(Read, 0), (Read, 32), (Read, 24), (ReadWrite, 4)], overlap_twin),
	].concat(Sort.radix_kernels)

	## The params windows of the sort (from `sort_params`): `Sort.radix_digits(bits)`.
	sort_windows : U32
	sort_windows = Sort.radix_digits(Lbvh.bits)

	## The strides of the tree streams of a capacity: `bounds` (6 words), `nodes` (2 capacity - 1
	## nodes of 8 words), `parents` (2 capacity - 1 words), `flags` (capacity - 1 words).
	strides : U32 -> { bounds : U32, nodes : U32, parents : U32, flags : U32 }
	strides = |capacity| {
		bounds: Grid.stride(6, capacity),
		nodes: if (capacity <= 1) 32 else 64,
		parents: Grid.stride(2 * capacity - 1, capacity),
		flags: Grid.stride(capacity - 1, capacity),
	}

	## The passes of one build: bounds, codes, sort, tree, refit. `kernel`: the index of
	## `kernels` in the graph. `params`: the window of `params`. `sort_params`: the first of
	## `sort_windows` windows. `pairs`: the doubled stream of the sort.
	build_passes : { kernel : U32, params : U32, sort_params : U32, boxes : Rg.Role, pairs : U32, table : Rg.Role, offsets : Rg.Role, scratch : List(Rg.Role), bounds : Rg.Role, nodes : Rg.Role, parents : Rg.Role, flags : Rg.Role, capacity : U32 } -> List(Rg.Pass)
	build_passes = |g| {
		p = Params(g.params)
		[
			{ kernel: g.kernel, binds: [g.bounds], items: Count(1), repeat: 1 },
			{ kernel: g.kernel + 1, binds: [p, g.boxes, g.bounds], items: Slots, repeat: 1 },
			{ kernel: g.kernel + 2, binds: [p, g.boxes, g.bounds, Cur(g.pairs)], items: Slots, repeat: 1 },
		]
			.concat(Sort.radix_passes({ kernel: g.kernel + 7, params: g.sort_params, stream: g.pairs, table: g.table, offsets: g.offsets, scratch: g.scratch, capacity: g.capacity, bits: Lbvh.bits }))
			.append({ kernel: g.kernel + 3, binds: [p, Cur(g.pairs), g.nodes, g.parents, g.flags], items: Slots, repeat: 1 })
			.concat(Lbvh.refit_passes({ kernel: g.kernel, params: g.params, boxes: g.boxes, nodes: g.nodes, parents: g.parents, flags: g.flags }))
	}

	## The pass that sets the node boxes from the boxes again, on the tree of the last build (the
	## same `n` and slots; the boxes may have moved).
	refit_passes : { kernel : U32, params : U32, boxes : Rg.Role, nodes : Rg.Role, parents : Rg.Role, flags : Rg.Role } -> List(Rg.Pass)
	refit_passes = |g| [{ kernel: g.kernel + 4, binds: [Params(g.params), g.boxes, g.nodes, g.parents, g.flags], items: Slots, repeat: 1 }]

	## The pass of the ray queries: record r of `hits` is the nearest box of ray r.
	ray_passes : { kernel : U32, params : U32, nodes : Rg.Role, rays : Rg.Role, hits : Rg.Role } -> List(Rg.Pass)
	ray_passes = |g| [{ kernel: g.kernel + 5, binds: [Params(g.params), g.nodes, g.rays, g.hits], items: Slots, repeat: 1 }]

	## The pass of the box queries: record q of `results` (cap + 1 words) for query q.
	overlap_passes : { kernel : U32, params : U32, nodes : Rg.Role, queries : Rg.Role, results : Rg.Role } -> List(Rg.Pass)
	overlap_passes = |g| [{ kernel: g.kernel + 6, binds: [Params(g.params), g.nodes, g.queries, g.results], items: Slots, repeat: 1 }]

	## Write params window `window`: `n` boxes in use, their layout, the rays and queries in use
	## and the slots kept per query. The window keeps its bytes, so write it when one changes.
	params : Rg.Store(b), e, U32, { n : U32, box_words : U32, box_at : U32, rays : U32, queries : U32, cap : U32 } -> e where [e.write_header : e, b, U64, U32 -> e, e.u32 : e, U32 -> e]
	params = |store, pen, window, v| store.params(pen, window, 24).u32(v.n).u32(v.box_words).u32(v.box_at).u32(v.rays).u32(v.queries).u32(v.cap)

	## Write the `sort_windows` windows from `first` for `n` boxes. Write them when `n` changes.
	sort_params : Rg.Store(b), e, U32, U32 -> e where [e.write_header : e, b, U64, U32 -> e, e.u32 : e, U32 -> e]
	sort_params = |store, pen, first, n| Sort.radix_params(store, pen, first, Lbvh.bits, n)

	## The 6 words of a box record (`boxes` with `box_words` 6 and `box_at` 0, and `queries`).
	box_record : Lbvh.Aabb -> List(U32)
	box_record = |b| {
		(lx, ly, lz) = b.min
		(hx, hy, hz) = b.max
		[lx.to_bits(), ly.to_bits(), lz.to_bits(), hx.to_bits(), hy.to_bits(), hz.to_bits()]
	}

	## The 8 words of a ray record: origin, tmax, 1 / dir (1e30 with the sign of a component
	## below 1e-30 in size), 0.
	ray_record : Lbvh.Ray -> List(U32)
	ray_record = |r| {
		(ox, oy, oz) = r.origin
		(dx, dy, dz) = r.dir
		[ox.to_bits(), oy.to_bits(), oz.to_bits(), r.tmax.to_bits(), inverse(dx).to_bits(), inverse(dy).to_bits(), inverse(dz).to_bits(), 0]
	}

	## With no GPU: the first box (by slot) of the nearest hit before `tmax`, as the `ray` kernel
	## tests a box; slot `none` and t = tmax for no hit.
	ray_of : List(Lbvh.Aabb), Lbvh.Ray -> { slot : U32, t : F32 }
	ray_of = |boxes, ray| {
		r = ray_words(Lbvh.ray_record(ray))
		var $best = ray.tmax
		var $slot = Lbvh.none
		var $i = 0.U32
		for b in boxes {
			t = enter(Words.bytes_of(Lbvh.box_record(b)), 0, r, $best)
			if t >= 0 {
				$best = t
				$slot = $i
			}
			$i = $i + 1
		}
		{ slot: $slot, t: $best }
	}

	## With no GPU: the slots of the boxes that touch `q` (a shared face counts), in slot order.
	overlap_of : List(Lbvh.Aabb), Lbvh.Aabb -> List(U32)
	overlap_of = |boxes, q| {
		qb = Words.bytes_of(Lbvh.box_record(q))
		var $out = []
		var $i = 0.U32
		for b in boxes {
			if touches(Words.bytes_of(Lbvh.box_record(b)), 0, qb, 0) {
				$out = $out.append($i)
			}
			$i = $i + 1
		}
		$out
	}
}

kernel_of : Str, U32, List(([Read, ReadWrite, Surface], U32)), Rg.Twin -> Rg.Kernel
kernel_of = |source, workgroup, bindings, twin| {
	gpu: { contract: 1, source, entry: "main", workgroup, bindings: bindings.map_with_index(|(access, stride), i| { slot: i.to_u32_wrap(), access, stride }) },
	twin,
}

inverse : F32 -> F32
inverse = |d|
	if d.abs() < 1.0e-30 {
		if (d.to_bits() >= 0x8000_0000) -1.0e30 else 1.0e30
	} else {
		1.0 / d
	}

# ------------------------------------------------------------------ the math of the kernels

win : List(List(U8)), U64 -> List(U8)
win = |windows, i| windows.get(i) ?? []

word : List(U8), U64 -> U32
word = |bytes, i| Words.get(bytes, 4 * i)

fw : List(U8), U64 -> F32
fw = |bytes, i| Words.get_f32(bytes, 4 * i)

put : List(U8), U64, U32 -> List(U8)
put = |bytes, i, v| Words.set(bytes, 4 * i, v)

# The order key of float bits: an integer order that is the float order (-0 below +0).
key : U32 -> U32
key = |b| if (b >= 0x8000_0000) b.bitwise_not() else b.bitwise_or(0x8000_0000)

unkey : U32 -> U32
unkey = |k| if (k >= 0x8000_0000) k.bitwise_and(0x7FFF_FFFF) else k.bitwise_not()

lower : U32, U32 -> U32
lower = |a, b| if (key(a) < key(b)) a else b

upper : U32, U32 -> U32
upper = |a, b| if (key(a) > key(b)) a else b

# The centre on one axis of the box whose min of that axis is word `at`.
centre : List(U8), U64 -> F32
centre = |boxes, at| (fw(boxes, at) + fw(boxes, at + 3)) * 0.5

# 1024 / 2^k for the smallest 2^k at or above the extent; 0 below 2^-40, for infinity or none.
scale : F32 -> F32
scale = |extent| {
	b = extent.to_bits()
	e = b.shr_zf_wrap(23).bitwise_and(255)
	if e < 87 or e == 255 or b >= 0x8000_0000 {
		0.0
	} else {
		up = if (b.bitwise_and(0x7F_FFFF) != 0) 1 else 0
		F32.from_bits((264 - e - up).shl_wrap(23))
	}
}

cell : F32, F32, F32 -> U32
cell = |c, lo, s|
	if s.to_bits() == 0 {
		0
	} else {
		(((c - lo) * s).floor_to_u32_try() ?? 0).min(1023)
	}

# The 10 low bits of v, two zero bits after each.
spread : U32 -> U32
spread = |v| {
	x0 = v.bitwise_and(0x3FF)
	x1 = x0.bitwise_or(x0.shl_wrap(16)).bitwise_and(0x0300_00FF)
	x2 = x1.bitwise_or(x1.shl_wrap(8)).bitwise_and(0x0300_F00F)
	x3 = x2.bitwise_or(x2.shl_wrap(4)).bitwise_and(0x030C_30C3)
	x3.bitwise_or(x3.shl_wrap(2)).bitwise_and(0x0924_9249)
}

# The Morton code of the box whose min x is word `at`, in the bounds of the order keys.
code_at : List(U8), U64, List(U8) -> U32
code_at = |boxes, at, bounds| {
	q = |a| {
		lo = F32.from_bits(unkey(word(bounds, a)))
		hi = F32.from_bits(unkey(word(bounds, a + 3)))
		cell(centre(boxes, at + a), lo, scale(hi - lo))
	}
	spread(q(0)).shl_wrap(2).bitwise_or(spread(q(1)).shl_wrap(1)).bitwise_or(spread(q(2)))
}

# Ray words as numbers.
R : { ox : F32, oy : F32, oz : F32, tmax : F32, ix : F32, iy : F32, iz : F32 }

ray_words : List(U32) -> R
ray_words = |ws| {
	f = |i| F32.from_bits(ws.get(i) ?? 0)
	{ ox: f(0), oy: f(1), oz: f(2), tmax: f(3), ix: f(4), iy: f(5), iz: f(6) }
}

flo : F32, F32 -> F32
flo = |a, b| if (a < b) a else b

fhi : F32, F32 -> F32
fhi = |a, b| if (a > b) a else b

# The t where the ray enters the box at word `at`, or -1 when it misses it or enters at or
# after `best` (the `enter` of lbvh_ray.wgsl).
enter : List(U8), U64, R, F32 -> F32
enter = |bytes, at, r, best| {
	x0 = (fw(bytes, at) - r.ox) * r.ix
	x1 = (fw(bytes, at + 3) - r.ox) * r.ix
	y0 = (fw(bytes, at + 1) - r.oy) * r.iy
	y1 = (fw(bytes, at + 4) - r.oy) * r.iy
	z0 = (fw(bytes, at + 2) - r.oz) * r.iz
	z1 = (fw(bytes, at + 5) - r.oz) * r.iz
	near = fhi(fhi(fhi(flo(x0, x1), flo(y0, y1)), flo(z0, z1)), 0.0)
	far = flo(flo(fhi(x0, x1), fhi(y0, y1)), fhi(z0, z1))
	if (near <= far and near < best) near else -1.0
}

# True when the box at word `a` of `bytes` and the box at word `b` of `q` touch.
touches : List(U8), U64, List(U8), U64 -> Bool
touches = |bytes, a, q, b| {
	axis = |k| fw(bytes, a + k) <= fw(q, b + k + 3) and fw(q, b + k) <= fw(bytes, a + k + 3)
	axis(0) and axis(1) and axis(2)
}

# The length of the common prefix of the codes of sorted items i and j (with the place after
# equal codes), or -1 when j is outside.
delta : List(U8), I64, I64, I64 -> I64
delta = |pairs, i, j, n|
	if j < 0 or j >= n {
		-1
	} else {
		a = word(pairs, 2 * i.to_u64_wrap())
		b = word(pairs, 2 * j.to_u64_wrap())
		if a == b {
			32 + i.to_u32_wrap().bitwise_xor(j.to_u32_wrap()).count_leading_zero_bits().to_i64()
		} else {
			a.bitwise_xor(b).count_leading_zero_bits().to_i64()
		}
	}

direction : List(U8), I64, I64 -> I64
direction = |pairs, i, n| if (delta(pairs, i, i + 1, n) > delta(pairs, i, i - 1, n)) 1 else -1

rope : List(U8), I64, I64 -> U32
rope = |pairs, last, n|
	if last >= n - 1 {
		Lbvh.none
	} else if last + 1 < n - 1 and direction(pairs, last + 1, n) == 1 {
		(last + 1).to_u32_wrap()
	} else {
		(n + last).to_u32_wrap()
	}

# ------------------------------------------------------------------ twins

clear_twin : Rg.Twin
clear_twin = |_, windows| {
	b0 = win(windows, 0)
	b1 = put(put(put(b0, 0, 0xFFFF_FFFF), 1, 0xFFFF_FFFF), 2, 0xFFFF_FFFF)
	[put(put(put(b1, 3, 0), 4, 0), 5, 0)]
}

bounds_twin : Rg.Twin
bounds_twin = |_, windows| {
	params = win(windows, 0)
	boxes = win(windows, 1)
	n = word(params, 0).to_u64()
	(bw, ba) = (word(params, 1).to_u64(), word(params, 2).to_u64())
	var $bounds = win(windows, 2)
	var $i = 0.U64
	while $i < n {
		var $a = 0.U64
		while $a < 3 {
			k = key(centre(boxes, $i * bw + ba + $a).to_bits())
			lo = word($bounds, $a).min(k)
			hi = word($bounds, $a + 3).max(k)
			$bounds = put(put($bounds, $a, lo), $a + 3, hi)
			$a = $a + 1
		}
		$i = $i + 1
	}
	[params, boxes, $bounds]
}

morton_twin : Rg.Twin
morton_twin = |_, windows| {
	params = win(windows, 0)
	boxes = win(windows, 1)
	bounds = win(windows, 2)
	n = word(params, 0).to_u64()
	(bw, ba) = (word(params, 1).to_u64(), word(params, 2).to_u64())
	var $pairs = win(windows, 3)
	var $i = 0.U64
	while $i < n {
		$pairs = put(put($pairs, 2 * $i, code_at(boxes, $i * bw + ba, bounds)), 2 * $i + 1, $i.to_u32_wrap())
		$i = $i + 1
	}
	[params, boxes, bounds, $pairs]
}

build_twin : Rg.Twin
build_twin = |_, windows| {
	params = win(windows, 0)
	pairs = win(windows, 1)
	n = word(params, 0).to_u64().to_i64_wrap()
	var $nodes = win(windows, 2)
	var $parents = win(windows, 3)
	var $flags = win(windows, 4)
	var $i = 0.I64
	while $i < n {
		i = $i
		if i == 0 {
			$parents = put($parents, 0, Lbvh.none)
		}
		leaf = (n - 1 + i).to_u64_wrap()
		$nodes = put(put($nodes, 8 * leaf + 6, word(pairs, 2 * i.to_u64_wrap() + 1)), 8 * leaf + 7, rope(pairs, i, n))
		if i < n - 1 {
			$flags = put($flags, i.to_u64_wrap(), 0)
			d = direction(pairs, i, n)
			d_min = delta(pairs, i, i - d, n)
			var $l_max = 2.I64
			while delta(pairs, i, i + $l_max * d, n) > d_min {
				$l_max = $l_max * 2
			}
			var $l = 0.I64
			var $t = $l_max // 2
			while $t >= 1 {
				if delta(pairs, i, i + ($l + $t) * d, n) > d_min {
					$l = $l + $t
				}
				$t = $t // 2
			}
			j = i + $l * d
			d_node = delta(pairs, i, j, n)
			var $s = 0.I64
			var $u = $l
			var $on = Bool.True
			while $on {
				$u = ($u + 1) // 2
				if delta(pairs, i, i + ($s + $u) * d, n) > d_node {
					$s = $s + $u
				}
				$on = $u > 1
			}
			split = i + $s * d + d.min(0)
			left = if (i.min(j) == split) (n - 1 + split).to_u32_wrap() else split.to_u32_wrap()
			right = if (i.max(j) == split + 1) (n + split).to_u32_wrap() else (split + 1).to_u32_wrap()
			$nodes = put(put($nodes, 8 * i.to_u64_wrap() + 6, left), 8 * i.to_u64_wrap() + 7, rope(pairs, i.max(j), n))
			$parents = put(put($parents, left.to_u64(), i.to_u32_wrap()), right.to_u64(), i.to_u32_wrap())
		}
		$i = $i + 1
	}
	[params, pairs, $nodes, $parents, $flags]
}

refit_twin : Rg.Twin
refit_twin = |_, windows| {
	params = win(windows, 0)
	boxes = win(windows, 1)
	parents = win(windows, 3)
	n = word(params, 0).to_u64()
	(bw, ba) = (word(params, 1).to_u64(), word(params, 2).to_u64())
	var $nodes = win(windows, 2)
	var $flags = win(windows, 4)
	var $j = 0.U64
	while $j < n {
		leaf = n - 1 + $j
		at = word($nodes, 8 * leaf + 6).to_u64() * bw + ba
		var $k = 0.U64
		while $k < 6 {
			$nodes = put($nodes, 8 * leaf + $k, word(boxes, at + $k))
			$k = $k + 1
		}
		var $p = word(parents, leaf)
		while $p != Lbvh.none {
			p = $p.to_u64()
			old = word($flags, p)
			$flags = put($flags, p, old + 1)
			if old.bitwise_and(1) == 0 {
				$p = Lbvh.none
			} else {
				a = word($nodes, 8 * p + 6).to_u64()
				b = word($nodes, 8 * a + 7).to_u64()
				var $c = 0.U64
				while $c < 3 {
					lo = lower(word($nodes, 8 * a + $c), word($nodes, 8 * b + $c))
					hi = upper(word($nodes, 8 * a + $c + 3), word($nodes, 8 * b + $c + 3))
					$nodes = put(put($nodes, 8 * p + $c, lo), 8 * p + $c + 3, hi)
					$c = $c + 1
				}
				$p = word(parents, p)
			}
		}
		$j = $j + 1
	}
	[params, boxes, $nodes, parents, $flags]
}

ray_twin : Rg.Twin
ray_twin = |_, windows| {
	params = win(windows, 0)
	nodes = win(windows, 1)
	rays = win(windows, 2)
	n = word(params, 0)
	count = word(params, 3).to_u64()
	first_leaf = if (n > 0) n - 1 else 0
	var $hits = win(windows, 3)
	var $q = 0.U64
	while $q < count {
		r = ray_words(Words.words_of(rays.sublist({ start: 32 * $q, len: 32 })))
		var $best = r.tmax
		var $slot = Lbvh.none
		var $node = if (n > 0) 0 else Lbvh.none
		var $steps = 2 * n
		while $node != Lbvh.none and $steps > 0 {
			$steps = $steps - 1
			at = 8 * $node.to_u64()
			t = enter(nodes, at, r, $best)
			if t < 0 {
				$node = word(nodes, at + 7)
			} else if $node >= first_leaf {
				$best = t
				$slot = word(nodes, at + 6)
				$node = word(nodes, at + 7)
			} else {
				$node = word(nodes, at + 6)
			}
		}
		$hits = put(put($hits, 2 * $q, $slot), 2 * $q + 1, $best.to_bits())
		$q = $q + 1
	}
	[params, nodes, rays, $hits]
}

overlap_twin : Rg.Twin
overlap_twin = |_, windows| {
	params = win(windows, 0)
	nodes = win(windows, 1)
	queries = win(windows, 2)
	n = word(params, 0)
	count = word(params, 4).to_u64()
	cap = word(params, 5)
	first_leaf = if (n > 0) n - 1 else 0
	var $results = win(windows, 3)
	var $q = 0.U64
	while $q < count {
		base = $q * (cap.to_u64() + 1)
		var $found = 0.U32
		var $node = if (n > 0) 0 else Lbvh.none
		var $steps = 2 * n
		while $node != Lbvh.none and $steps > 0 {
			$steps = $steps - 1
			at = 8 * $node.to_u64()
			if !touches(nodes, at, queries, 6 * $q) {
				$node = word(nodes, at + 7)
			} else if $node >= first_leaf {
				if $found < cap {
					$results = put($results, base + 1 + $found.to_u64(), word(nodes, at + 6))
				}
				$found = $found + 1
				$node = word(nodes, at + 7)
			} else {
				$node = word(nodes, at + 6)
			}
		}
		$results = put($results, base, $found)
		$q = $q + 1
	}
	[params, nodes, queries, $results]
}

# ------------------------------------------------------------------ tests: the math

expect spread(0x3FF) == 0x0924_9249 and spread(1) == 1 and spread(2) == 8 and spread(0x7FF) == 0x0924_9249

expect scale(1.0) == 1024.0 and scale(3.0) == 256.0 and scale(0.75) == 1024.0 and scale(0.0).to_bits() == 0 and scale(1.0e-20).to_bits() == 0

expect key(bits_of(-1.0)) < key(bits_of(-0.0)) and key(bits_of(-0.0)) < key(bits_of(0.0)) and key(bits_of(0.0)) < key(bits_of(2.0))

expect unkey(key(bits_of(-3.5))) == bits_of(-3.5) and unkey(key(bits_of(7.0))) == bits_of(7.0)

expect cell(5.0, 1.0, 256.0) == 1023 and cell(1.0, 1.0, 256.0) == 0 and cell(2.0, 1.0, 256.0) == 256 and cell(9.0, 1.0, 0.0) == 0

expect {
	ws = Lbvh.ray_record({ origin: (1.0, 2.0, 3.0), dir: (0.0, -2.0, -0.0), tmax: 9.0 })
	ws == [bits_of(1.0), bits_of(2.0), bits_of(3.0), bits_of(9.0), bits_of(1.0e30), bits_of(-0.5), bits_of(-1.0e30), 0]
}

# The ray test of a box: enter t, 0 from inside, misses behind and at tmax; equal t keeps the
# first slot.
expect {
	unit = { min: (0.0, 0.0, 0.0), max: (1.0, 1.0, 1.0) }
	along = |o, d, tmax| Lbvh.ray_of([unit, { min: (3.0, 0.0, 0.0), max: (4.0, 1.0, 1.0) }], { origin: o, dir: d, tmax })
	a = along((-1.0, 0.5, 0.5), (1.0, 0.0, 0.0), 10.0) == { slot: 0, t: 1.0 }
	b = along((0.5, 0.5, 0.5), (1.0, 0.0, 0.0), 10.0) == { slot: 0, t: 0.0 }
	c = along((2.0, 0.5, 0.5), (1.0, 0.0, 0.0), 10.0) == { slot: 1, t: 1.0 }
	d = along((-1.0, 0.5, 0.5), (-1.0, 0.0, 0.0), 10.0) == { slot: Lbvh.none, t: 10.0 }
	e = along((-1.0, 0.5, 0.5), (1.0, 0.0, 0.0), 1.0) == { slot: Lbvh.none, t: 1.0 }
	f = Lbvh.ray_of([unit, unit], { origin: (0.5, 0.5, -2.0), dir: (0.0, 0.0, 2.0), tmax: 9.0 }) == { slot: 0, t: 1.0 }
	a and b and c and d and e and f
}

# Closed boxes: a shared face touches, a gap does not.
expect {
	unit = { min: (0.0, 0.0, 0.0), max: (1.0, 1.0, 1.0) }
	Lbvh.overlap_of([unit], { min: (1.0, 0.0, 0.0), max: (2.0, 1.0, 1.0) }) == [0] and Lbvh.overlap_of([unit], { min: (1.001, 0.0, 0.0), max: (2.0, 1.0, 1.0) }) == [] and Lbvh.overlap_of([unit], { min: (-2.0, 0.2, 0.2), max: (0.0, 0.3, 0.3) }) == [0]
}

# ------------------------------------------------------------------ tests: the graphs on the CPU

# Streams: 0 boxes (8 words: a tag, the box, a free word), 1 pairs, 2 table, 3 offsets,
# 4 bounds, 5 nodes, 6 parents, 7 flags, 8 rays, 9 hits, 10 queries, 11 results, then scratch.
spec_of : U32, U32 -> Rg.Spec
spec_of = |capacity, cap| {
	words = Sort.table_words(capacity)
	wide = |n| { stride: Grid.stride(n, capacity), doubled: Bool.False }
	fixed = |stride| { stride, doubled: Bool.False }
	s = Lbvh.strides(capacity)
	{
		capacity,
		streams: [fixed(32), { stride: 8, doubled: Bool.True }, wide(words), wide(words), fixed(s.bounds), fixed(s.nodes), fixed(s.parents), fixed(s.flags), fixed(32), fixed(8), fixed(24), fixed(4 * (cap + 1))].concat(Scan.levels(words).map(wide)),
		params_windows: 1 + Lbvh.sort_windows,
		events: [],
		reads: [],
		latency: Fixed(1),
		max_steps: 1,
		stall_frames: 30,
		tag: 0,
	}
}

queries_passes : List(Rg.Pass)
queries_passes =
	Lbvh.ray_passes({ kernel: 0, params: 0, nodes: Fixed(5), rays: Fixed(8), hits: Fixed(9) })
		.concat(Lbvh.overlap_passes({ kernel: 0, params: 0, nodes: Fixed(5), queries: Fixed(10), results: Fixed(11) }))

build_graph : U32 -> Rg.Graph
build_graph = |capacity| {
	scratch = Scan.levels(Sort.table_words(capacity)).map_with_index(|_, i| Fixed(12 + i.to_u32_wrap()))
	roles = { kernel: 0, params: 0, sort_params: 1, boxes: Fixed(0), pairs: 1, table: Fixed(2), offsets: Fixed(3), scratch, bounds: Fixed(4), nodes: Fixed(5), parents: Fixed(6), flags: Fixed(7), capacity }
	{ kernels: Lbvh.kernels, passes: Lbvh.build_passes(roles).concat(queries_passes) }
}

refit_graph : Rg.Graph
refit_graph = {
	kernels: Lbvh.kernels,
	passes: Lbvh.refit_passes({ kernel: 0, params: 0, boxes: Fixed(0), nodes: Fixed(5), parents: Fixed(6), flags: Fixed(7) }).concat(queries_passes),
}

Input : { capacity : U32, cap : U32, boxes : List(Lbvh.Aabb), rays : List(Lbvh.Ray), queries : List(Lbvh.Aabb), tree : List({ stream : U32, bytes : List(U8) }) }

Out : { pairs : List(U32), bounds : List(U32), nodes : List(U8), parents : List(U32), flags : List(U32), hits : List(U32), results : List(U32), faults : List(Str) }

# One step of `graph` on the input; `tree` puts the bytes of tree streams first.
run : Input, Rg.Graph -> Out
run = |inp, graph| {
	r = Cpu.start(spec_of(inp.capacity, inp.cap), graph) ?? crash "run"
	n = inp.boxes.len().to_u32_wrap()
	put_words = |c, stream, count, words| words.fold(r.store.put_range(c, stream, 0, count), |c2, w| c2.u32(w))
	box_words = inp.boxes.fold([], |acc, b| acc.append(0xB0).concat(Lbvh.box_record(b)).append(0))
	ray_words_in = inp.rays.fold([], |acc, ray| acc.concat(Lbvh.ray_record(ray)))
	query_words = inp.queries.fold([], |acc, q| acc.concat(Lbvh.box_record(q)))
	cpu0 = put_words(r.cpu, 0, n, box_words)
	cpu1 = put_words(cpu0, 8, inp.rays.len().to_u32_wrap(), ray_words_in)
	cpu2 = put_words(cpu1, 10, inp.queries.len().to_u32_wrap(), query_words)
	cpu3 = inp.tree.fold(cpu2, |c, t| put_words(c, t.stream, inp.capacity, Words.words_of(t.bytes)))
	cpu4 = Lbvh.params(r.store, cpu3, 0, { n, box_words: 8, box_at: 1, rays: inp.rays.len().to_u32_wrap(), queries: inp.queries.len().to_u32_wrap(), cap: inp.cap })
	cpu5 = Lbvh.sort_params(r.store, cpu4, 1, n)
	(store, cpu) = r.store.step(r.compiled, cpu5)
	bytes = |i|
		match store.current(i) {
			Ok(c) => cpu.bytes_of(c.buf)
			Err(_) => []
		}
	{
		pairs: Words.words_of(bytes(1)),
		bounds: Words.words_of(bytes(4)),
		nodes: bytes(5),
		parents: Words.words_of(bytes(6)),
		flags: Words.words_of(bytes(7)),
		hits: Words.words_of(bytes(9)),
		results: Words.words_of(bytes(11)),
		faults: cpu.faults(),
	}
}

# A number from 0 to 1 for item `i` of `seed` and `salt`.
noise : U32, U64, U32 -> F32
noise = |seed, i, salt| {
	a = i.to_u32_wrap().times_wrap(2654435761).bitwise_xor(seed.times_wrap(40503)).bitwise_xor(salt.times_wrap(0x9E3779B9))
	b = a.bitwise_xor(a.shr_zf_wrap(15)).times_wrap(2246822519)
	c = b.bitwise_xor(b.shr_zf_wrap(13)).times_wrap(3266489917)
	c.bitwise_xor(c.shr_zf_wrap(16)).shr_zf_wrap(8).to_f32() / 16777216
}

around : (F32, F32, F32), (F32, F32, F32) -> Lbvh.Aabb
around = |(x, y, z), (a, b, c)| { min: (x - a, y - b, z - c), max: (x + a, y + b, z + c) }

# Boxes with centres in a cube of side `side` and half sizes from 0.1 to `size`.
sample : U64, U32, F32, F32 -> List(Lbvh.Aabb)
sample = |n, seed, side, size|
	upto(n)
		.map(|i| around((side * noise(seed, i, 1), side * noise(seed, i, 2), side * noise(seed, i, 3)), (0.1 + size * noise(seed, i, 4), 0.1 + size * noise(seed, i, 5), 0.1 + size * noise(seed, i, 6))))

# Rays from points around the cube of side `side` towards points in it; one in four from inside.
rays_of : U64, U32, F32 -> List(Lbvh.Ray)
rays_of = |n, seed, side|
	upto(n)
		.map(
			|i| {
				far = if (i % 4 == 0) 0.5 else 2.0
				o = (side * (0.5 + far * (noise(seed, i, 7) - 0.5)), side * (0.5 + far * (noise(seed, i, 8) - 0.5)), side * (-0.5 + far * noise(seed, i, 9)))
				(ox, oy, oz) = o
				to = (side * noise(seed, i, 10), side * noise(seed, i, 11), side * noise(seed, i, 12))
				(tx, ty, tz) = to
				dir = if (i == 5) (0.0, 0.0, 1.0) else (tx - ox, ty - oy, tz - oz)
				{ origin: o, dir, tmax: if (i % 7 == 3) 0.3 else 1000.0 }
			},
		)

bits_of : F32 -> U32
bits_of = |x| x.to_bits()

upto : U64 -> List(U64)
upto = |n| {
	var $out = List.with_capacity(n)
	var $i = 0.U64
	while $i < n {
		$out = $out.append($i)
		$i = $i + 1
	}
	$out
}

words_in : List(U8) -> List(U32)
words_in = |bytes| Words.words_of(bytes)

# The tree is a binary tree over every slot: each node once in a walk from the root, the parent
# links and ropes as the walk gives them, each leaf box the box of its slot, and each internal
# box the exact union of its children.
valid : List(Lbvh.Aabb), Out -> Bool
valid = |boxes, out| {
	n = boxes.len()
	nodes = words_in(out.nodes)
	node_word = |node, k| nodes.get(8 * node + k) ?? 0
	if n == 0 {
		return Bool.True
	}
	total = 2 * n - 1
	var $seen = List.repeat(0.U32, total)
	var $slots = List.repeat(0.U32, n)
	var $order = []
	var $stack = [0.U64]
	var $ok = (out.parents.get(0) ?? 0) == Lbvh.none
	while !$stack.is_empty() and $order.len() <= total {
		node = $stack.last() ?? 0
		$stack = $stack.drop_last(1)
		$seen = $seen.set(node, ($seen.get(node) ?? 0) + 1) ?? []
		$order = $order.append(node)
		if node >= n - 1 {
			slot = node_word(node, 6).to_u64()
			$slots = $slots.set(slot, ($slots.get(slot) ?? 0) + 1) ?? []
			$ok = $ok and slot < n and nodes.sublist({ start: 8 * node, len: 6 }) == Lbvh.box_record(boxes.get(slot) ?? around((0, 0, 0), (0, 0, 0)))
		} else {
			a = node_word(node, 6).to_u64()
			b = node_word(a, 7).to_u64()
			union = [0, 1, 2].map(|k| lower(node_word(a, k), node_word(b, k))).concat([3, 4, 5].map(|k| upper(node_word(a, k), node_word(b, k))))
			$ok = $ok and a < total and b < total and (out.parents.get(a) ?? 0).to_u64() == node and (out.parents.get(b) ?? 0).to_u64() == node and nodes.sublist({ start: 8 * node, len: 6 }) == union
			$stack = $stack.append(b).append(a)
		}
	}
	# The size of each subtree, from the last node of the walk back.
	var $size = List.repeat(1.U64, total)
	var $back = $order.len()
	while $back > 0 {
		$back = $back - 1
		node = $order.get($back) ?? 0
		if node < n - 1 {
			a = node_word(node, 6).to_u64()
			b = node_word(a, 7).to_u64()
			$size = $size.set(node, 1 + ($size.get(a) ?? 0) + ($size.get(b) ?? 0)) ?? []
		}
	}
	var $k = 0.U64
	for node in $order {
		next = ($order.get($k + ($size.get(node) ?? 0)) ?? Lbvh.none.to_u64()).to_u32_wrap()
		$ok = $ok and node_word(node, 7) == next
		$k = $k + 1
	}
	$ok and $order.len() == total and $seen.all(|c| c == 1) and $slots.all(|c| c == 1)
}

# Each hit equals the brute force: the same t, and the same slot or a box entered at that t.
rays_right : List(Lbvh.Aabb), List(Lbvh.Ray), Out -> Bool
rays_right = |boxes, rays, out| {
	var $ok = Bool.True
	var $i = 0.U64
	for ray in rays {
		want = Lbvh.ray_of(boxes, ray)
		slot = out.hits.get(2 * $i) ?? 0
		t = out.hits.get(2 * $i + 1) ?? 0
		same_t = t == want.t.to_bits()
		same_slot = slot == want.slot or (slot != Lbvh.none and Lbvh.ray_of(boxes.sublist({ start: slot.to_u64(), len: 1 }), ray).t.to_bits() == t)
		$ok = $ok and same_t and same_slot
		$i = $i + 1
	}
	$ok
}

# Each count equals the brute force; the kept slots are all of them, or `cap` of them.
queries_right : List(Lbvh.Aabb), List(Lbvh.Aabb), U32, Out -> Bool
queries_right = |boxes, queries, cap, out| {
	var $ok = Bool.True
	var $q = 0.U64
	for query in queries {
		want = Lbvh.overlap_of(boxes, query)
		base = $q * (cap.to_u64() + 1)
		count = out.results.get(base) ?? 0
		kept = out.results.sublist({ start: base + 1, len: count.min(cap).to_u64() })
		sorted = kept.sort_with(|a, b| if (a < b) Before else if (a > b) After else Same)
		$ok = $ok and count.to_u64() == want.len() and (if (count <= cap) sorted == want else kept.all(|s| want.contains(s)))
		$q = $q + 1
	}
	$ok
}

input : U32, U32, List(Lbvh.Aabb), List(Lbvh.Ray), List(Lbvh.Aabb) -> Input
input = |capacity, cap, boxes, rays, queries| { capacity, cap, boxes, rays, queries, tree: [] }

checks : Input -> Bool
checks = |inp| {
	out = run(inp, build_graph(inp.capacity))
	out.faults == [] and valid(inp.boxes, out) and rays_right(inp.boxes, inp.rays, out) and queries_right(inp.boxes, inp.queries, inp.cap, out)
}

# No boxes: every ray misses with t = tmax, every count is 0.
expect {
	rays = rays_of(3, 1, 10)
	out = run(input(4, 2, [], rays, sample(2, 9, 10, 2)), build_graph(4))
	out.faults == [] and out.hits.take_first(6) == [Lbvh.none, bits_of(1000.0), Lbvh.none, bits_of(1000.0), Lbvh.none, bits_of(1000.0)] and out.results.get(0) == Ok(0) and out.results.get(3) == Ok(0)
}

# One box: node 0 is its leaf.
expect {
	boxes = [around((1, 2, 3), (1, 1, 1))]
	out = run(input(1, 2, boxes, [{ origin: (1, 2, -5), dir: (0, 0, 1), tmax: 100 }], [around((2, 2, 2), (0.5, 0.5, 0.5))]), build_graph(1))
	out.faults == [] and valid(boxes, out) and out.hits == [0, bits_of(7.0)] and out.results.take_first(2) == [1, 0]
}

# Two boxes, a capacity of more.
expect checks(input(9, 4, sample(2, 3, 10, 3), rays_of(8, 3, 10), sample(4, 4, 10, 4)))

# The 8 corners of a cube: the Morton codes in sorted order, and the bounds.
expect {
	corners = upto(8).map(|i| around((if (i % 2 == 1) 1.0 else 0.0, if (i // 2 % 2 == 1) 1.0 else 0.0, if (i // 4 == 1) 1.0 else 0.0), (0.25, 0.25, 0.25)))
	out = run(input(8, 1, corners, [], []), build_graph(8))
	codes = upto(8).map(|i| out.pairs.get(2 * i) ?? 0)
	one = 0x0924_9249.U32
	want = [0, one, one.shl_wrap(1), one.shl_wrap(1).bitwise_or(one), one.shl_wrap(2), one.shl_wrap(2).bitwise_or(one), one.shl_wrap(2).bitwise_or(one.shl_wrap(1)), one.shl_wrap(2).bitwise_or(one.shl_wrap(1)).bitwise_or(one)]
	values = upto(8).map(|i| out.pairs.get(2 * i + 1) ?? 0)
	bounds = [key(0), key(0), key(0), key(bits_of(1.0)), key(bits_of(1.0)), key(bits_of(1.0))]
	codes == want and values == [0, 4, 2, 6, 1, 5, 3, 7] and out.bounds.take_first(6) == bounds and valid(corners, out)
}

# Equal boxes: every code is equal, so the place in the order splits them.
expect checks(input(6, 8, List.repeat(around((3, 3, 3), (1, 1, 1)), 6), rays_of(6, 2, 6), [around((3, 3, 3), (0.1, 0.1, 0.1)), around((9, 9, 9), (1, 1, 1))]))

# Some equal boxes among others.
expect checks(input(40, 3, sample(30, 5, 20, 2).concat(List.repeat(around((5, 5, 5), (1, 1, 1)), 9)), rays_of(16, 5, 20), sample(12, 6, 20, 5)))

# Two workgroups of bounds, a flat scene (no extent in z), and kept slots past the cap.
expect {
	flat = sample(300, 7, 50, 2).map(|b| { ..b, min: (b.min.0, b.min.1, 0.0), max: (b.max.0, b.max.1, 0.0) })
	checks(input(300, 2, flat, rays_of(24, 7, 50).map(|r| { ..r, origin: (r.origin.0, r.origin.1, -1.0) }), sample(20, 8, 50, 10)))
}

# Three blocks of the radix table, rays and queries; most rays hit and some queries keep `cap`.
expect {
	inp = input(700, 3, sample(650, 11, 100, 3), rays_of(64, 11, 100), sample(40, 12, 100, 8))
	out = run(inp, build_graph(inp.capacity))
	hits = upto(64).count_if(|i| out.hits.get(2 * i) != Ok(Lbvh.none))
	full = upto(40).count_if(|q| (out.results.get(4 * q) ?? 0) > 3)
	out.faults == [] and valid(inp.boxes, out) and rays_right(inp.boxes, inp.rays, out) and queries_right(inp.boxes, inp.queries, inp.cap, out) and hits >= 24 and full >= 2
}

# Refit: the boxes move; the tree of the build keeps its links, the boxes are the new unions,
# and each flag is 4 after two refits.
expect {
	boxes = sample(200, 13, 40, 2)
	first = run(input(200, 5, boxes, [], []), build_graph(200))
	moved = boxes.map_with_index(|b, i| around(((b.min.0 + b.max.0) / 2 + 6 * noise(14, i, 1) - 3, (b.min.1 + b.max.1) / 2, (b.min.2 + b.max.2) / 2), (1.0, 2.0 * noise(14, i, 2) + 0.1, 0.5)))
	rays = rays_of(32, 14, 40)
	queries = sample(16, 15, 40, 6)
	tree = [{ stream: 5, bytes: first.nodes }, { stream: 6, bytes: Words.bytes_of(first.parents) }, { stream: 7, bytes: Words.bytes_of(first.flags) }]
	second = run({ ..input(200, 5, moved, rays, queries), tree }, refit_graph)
	links = |out| upto(399).map(|i| (words_in(out.nodes).get(8 * i + 6) ?? 0, words_in(out.nodes).get(8 * i + 7) ?? 0))
	first.faults == [] and second.faults == [] and valid(boxes, first) and valid(moved, second) and links(first) == links(second) and second.parents == first.parents and second.flags.take_first(199).all(|f| f == 4) and rays_right(moved, rays, second) and queries_right(moved, queries, 5, second)
}

# The graph passes the checks of a WebGPU device with the default limits at 262,144 boxes.
expect {
	big = spec_of(262144, 8)
	graph = build_graph(262144)
	Rg.check(big, graph, Rg.default_limits) == Ok({}) and graph.passes.len() == 3 + 8 * 7 + 2 + 2 and Rg.check(spec_of(1, 1), build_graph(1), Rg.default_limits) == Ok({})
}
