import rbgpu.Cpu
import rbgpu.Rg
import rbgpu.Words
import Grid
import Scan
import "sort_bitonic.wgsl" as bitonic_source : Str
import "sort_radix_count.wgsl" as count_source : Str
import "sort_radix_scatter.wgsl" as scatter_source : Str

## Sorts of pairs `{ key : U32, value : U32 }` (stride 8) in a doubled stream. After a step the
## `Cur` buffer holds the pairs below `n` in order; the pairs at or above `n` are stale.
##
## `bitonic_passes`: by key, then value. So equal keys are in value order: with the item index
## as the value, the sort is stable. One pass and one params window per stage,
## log m (log m + 1) / 2 stages for m the power of two at or above the capacity.
##
## `radix_passes`: stable by key, 4 bits per digit, one params window per digit: a count, the
## passes of `Scan` and a scatter. It needs two more streams of `table_words` words (the table
## and the offsets) and one scratch stream per word count of `Scan.levels(table_words)`, none
## doubled (`Grid.stride` gives their strides).
Sort :: [].{

	## The kernel of `bitonic_passes`.
	bitonic_kernels : List(Rg.Kernel)
	bitonic_kernels = [kernel_of(bitonic_source, 64, [(Read, 0), (Read, 8), (ReadWrite, 8)], bitonic_twin)]

	## The stages of a capacity: also the params windows and the passes that `bitonic_passes` takes.
	bitonic_stages : U32 -> U32
	bitonic_stages = |capacity| masks(capacity).len().to_u32_wrap()

	## `kernel`: the index of `bitonic_kernels` in the graph. `params`: the first of
	## `bitonic_stages` windows. `stream`: the pairs.
	bitonic_passes : { kernel : U32, params : U32, stream : U32, capacity : U32 } -> List(Rg.Pass)
	bitonic_passes = |g|
		masks(g.capacity).map_with_index(
			|_, s| { kernel: g.kernel, binds: [Params(g.params + s.to_u32_wrap()), Cur(g.stream), Next(g.stream)], items: Slots, repeat: 1 },
		)

	## Write every stage window for a sort of `n` pairs. The windows keep their bytes, so write
	## them only when `n` changes.
	bitonic_params : Rg.Store(b), e, U32, U32, U32 -> e where [e.write_header : e, b, U64, U32 -> e, e.u32 : e, U32 -> e]
	bitonic_params = |store, pen, first, capacity, n| {
		var $pen = pen
		var $w = first
		for mask in masks(capacity) {
			$pen = store.params($pen, $w, 8).u32(mask).u32(n)
			$w = $w + 1
		}
		$pen
	}

	## The kernels of `radix_passes`: the count, the scatter, then `Scan.kernels`.
	radix_kernels : List(Rg.Kernel)
	radix_kernels = [
		kernel_of(count_source, 16, [(Read, 0), (Read, 8), (ReadWrite, 4)], count_twin),
		kernel_of(scatter_source, 256, [(Read, 0), (Read, 8), (Read, 4), (ReadWrite, 8)], scatter_twin),
	].concat(Scan.kernels)

	## The digits of keys that are below `2^bits`: also the params windows that `radix_passes`
	## takes. At least 1, at most 8.
	radix_digits : U32 -> U32
	radix_digits = |bits| if (bits == 0) 1 else if (bits >= 32) 8 else (bits + 3) // 4

	## The words of the digit table of a capacity.
	table_words : U32 -> U32
	table_words = |capacity| 16 * ((capacity + 255) // 256)

	## `kernel`: the index of `radix_kernels` in the graph. `params`: the first of `radix_digits`
	## windows. `stream`: the pairs.
	radix_passes : { kernel : U32, params : U32, stream : U32, table : Rg.Role, offsets : Rg.Role, scratch : List(Rg.Role), capacity : U32, bits : U32 } -> List(Rg.Pass)
	radix_passes = |g| {
		words = Sort.table_words(g.capacity)
		var $passes = []
		var $d = 0.U32
		while $d < Sort.radix_digits(g.bits) {
			p = Params(g.params + $d)
			$passes = $passes
				.append({ kernel: g.kernel, binds: [p, Cur(g.stream), g.table], items: Count(words), repeat: 1 })
				.concat(Scan.passes_on({ at: g.kernel + 2, input: g.table, len: words, scratch: g.scratch, out: g.offsets }))
				.append({ kernel: g.kernel + 1, binds: [p, Cur(g.stream), g.offsets, Next(g.stream)], items: Slots, repeat: 1 })
			$d = $d + 1
		}
		$passes
	}

	## Write every digit window for a sort of `n` pairs (at most the capacity). The windows keep
	## their bytes, so write them only when `n` changes.
	radix_params : Rg.Store(b), e, U32, U32, U32 -> e where [e.write_header : e, b, U64, U32 -> e, e.u32 : e, U32 -> e]
	radix_params = |store, pen, first, bits, n| {
		var $pen = pen
		var $d = 0.U32
		while $d < Sort.radix_digits(bits) {
			$pen = store.params($pen, first + $d, 8).u32(n).u32(4 * $d)
			$d = $d + 1
		}
		$pen
	}
}

kernel_of : Str, U32, List(([Read, ReadWrite, Surface], U32)), Rg.Twin -> Rg.Kernel
kernel_of = |source, workgroup, bindings, twin| {
	gpu: { contract: 1, source, entry: "main", workgroup, bindings: bindings.map_with_index(|(access, stride), i| { slot: i.to_u32_wrap(), access, stride }) },
	twin,
}

# The partner mask of each stage: for a block of k items, the flip (k - 1), then k/4 down to 1.
masks : U32 -> List(U32)
masks = |capacity| {
	var $out = []
	var $k = 1.U32
	while $k < capacity {
		$k = $k * 2
		$out = $out.append($k - 1)
		var $j = $k // 4
		while $j > 0 {
			$out = $out.append($j)
			$j = $j // 2
		}
	}
	$out
}

# ------------------------------------------------------------------ twins

win : List(List(U8)), U64 -> List(U8)
win = |windows, i| windows.get(i) ?? []

word : List(U8), U64 -> U32
word = |bytes, i| Words.get(bytes, 4 * i)

put : List(U8), U64, U32 -> List(U8)
put = |bytes, i, v| Words.set(bytes, 4 * i, v)

# The number of pairs in use, at most those of the window.
used : U32, List(U8) -> U64
used = |n, pairs| n.to_u64().min(pairs.len() // 8)

bitonic_twin : Rg.Twin
bitonic_twin = |_, windows| {
	params = win(windows, 0)
	src = win(windows, 1)
	mask = word(params, 0).to_u64()
	n = used(word(params, 1), src)
	var $out = win(windows, 2)
	var $i = 0.U64
	while $i < n {
		other = $i.bitwise_xor(mask)
		var $from = $i
		if other < n {
			(mk, mv) = (word(src, 2 * $i), word(src, 2 * $i + 1))
			(tk, tv) = (word(src, 2 * other), word(src, 2 * other + 1))
			before = tk < mk or (tk == mk and tv < mv)
			after = mk < tk or (mk == tk and mv < tv)
			if ($i < other and before) or ($i > other and after) {
				$from = other
			}
		}
		$out = put(put($out, 2 * $i, word(src, 2 * $from)), 2 * $i + 1, word(src, 2 * $from + 1))
		$i = $i + 1
	}
	[params, src, $out]
}

digit_of : U32, U32 -> U32
digit_of = |key, shift| key.shr_zf_wrap(shift.to_u8_wrap()).bitwise_and(15)

# `list` with `v` at `i`; past the end it is left out. `list.set(i, v) ?? list` would keep a
# second reference to the list, so that every write copied the whole list.
poke : List(a), U64, a -> List(a)
poke = |list, i, v|
	if i < list.len() {
		list.set(i, v) ?? []
	} else {
		list
	}

count_twin : Rg.Twin
count_twin = |_, windows| {
	params = win(windows, 0)
	src = win(windows, 1)
	n = used(word(params, 0), src)
	shift = word(params, 1)
	blocks = (n + 255) // 256
	var $table = win(windows, 2)
	var $b = 0.U64
	while $b < blocks {
		var $counts = List.repeat(0.U32, 16)
		var $i = 256 * $b
		while $i < n.min(256 * $b + 256) {
			d = digit_of(word(src, 2 * $i), shift).to_u64()
			seen = $counts.get(d) ?? 0
			$counts = poke($counts, d, seen + 1)
			$i = $i + 1
		}
		var $d = 0.U64
		for count in $counts {
			$table = put($table, $d * blocks + $b, count)
			$d = $d + 1
		}
		$b = $b + 1
	}
	[params, src, $table]
}

scatter_twin : Rg.Twin
scatter_twin = |_, windows| {
	params = win(windows, 0)
	src = win(windows, 1)
	offsets = win(windows, 2)
	n = used(word(params, 0), src)
	shift = word(params, 1)
	blocks = (n + 255) // 256
	var $out = win(windows, 3)
	var $next = List.repeat(0.U32, 16)
	var $i = 0.U64
	while $i < n {
		if $i % 256 == 0 {
			$next = List.repeat(0.U32, 16)
		}
		d = digit_of(word(src, 2 * $i), shift).to_u64()
		rank = $next.get(d) ?? 0
		$next = poke($next, d, rank + 1)
		to = (word(offsets, d * blocks + $i // 256) + rank).to_u64()
		$out = put(put($out, 2 * to, word(src, 2 * $i)), 2 * to + 1, word(src, 2 * $i + 1))
		$i = $i + 1
	}
	[params, src, offsets, $out]
}

# ------------------------------------------------------------------ tests: the graphs on the CPU

Run : { store : Rg.Store(Cpu.Buf), cpu : Cpu }

# The streams and graph of one sort: bitonic when `bits` is 0, else radix of `bits`. Stream 0:
# the pairs; then for radix the table, the offsets and the scratch of the scan.
sort_of : U32, U32 -> { spec : Rg.Spec, graph : Rg.Graph }
sort_of = |capacity, bits| {
	words = Sort.table_words(capacity)
	wide = |n| { stride: Grid.stride(n, capacity), doubled: Bool.False }
	levels = Scan.levels(words)
	spec = {
		capacity,
		streams: [{ stride: 8, doubled: Bool.True }, wide(words), wide(words)].concat(levels.map(wide)),
		params_windows: if (bits == 0) Sort.bitonic_stages(capacity).max(1) else Sort.radix_digits(bits),
		events: [],
		reads: [],
		latency: Fixed(1),
		max_steps: 1,
		stall_frames: 30,
		tag: 0,
	}
	scratch = levels.map_with_index(|_, i| Fixed(3 + i.to_u32_wrap()))
	graph =
		if bits == 0 {
			{ kernels: Sort.bitonic_kernels, passes: Sort.bitonic_passes({ kernel: 0, params: 0, stream: 0, capacity }) }
		} else {
			{ kernels: Sort.radix_kernels, passes: Sort.radix_passes({ kernel: 0, params: 0, stream: 0, table: Fixed(1), offsets: Fixed(2), scratch, capacity, bits }) }
		}
	{ spec, graph }
}

# One sort of `pairs` with `n` in use.
sorted : U32, U32, List((U32, U32)), U32 -> Run
sorted = |capacity, n, pairs, bits| {
	g = sort_of(capacity, bits)
	r = Cpu.start(g.spec, g.graph) ?? crash "sorted"
	cpu0 = r.store.put_range(r.cpu, 0, 0, pairs.len().to_u32_wrap())
	cpu1 = pairs.fold(cpu0, |c, (k, v)| c.u32(k).u32(v))
	cpu2 =
		if bits == 0 {
			Sort.bitonic_params(r.store, cpu1, 0, capacity, n)
		} else {
			Sort.radix_params(r.store, cpu1, 0, bits, n)
		}
	(store, cpu3) = r.store.step(r.compiled, cpu2)
	{ store, cpu: cpu3 }
}

pairs_of : Run, U64 -> List((U32, U32))
pairs_of = |r, count| {
	buf = r.store.current(0) ?? crash "pairs_of"
	words = Words.words_of(r.cpu.bytes_at(buf.id))
	var $out = []
	var $i = 0.U64
	while $i < count {
		$out = $out.append((words.get(2 * $i) ?? 0, words.get(2 * $i + 1) ?? 0))
		$i = $i + 1
	}
	$out
}

# Pairs with the index as value and keys that repeat and spread over 32 bits.
sample : U32, U32 -> List((U32, U32))
sample = |n, spread| {
	var $out = []
	var $i = 0.U32
	while $i < n {
		$out = $out.append((($i * 37 + 11) % 23 * spread, $i))
		$i = $i + 1
	}
	$out
}

# The order of a stable sort by key.
stable : List((U32, U32)) -> List((U32, U32))
stable = |pairs| pairs.sort_with(|(a, i), (b, j)| if (a < b) Before else if (a > b) After else if (i < j) Before else if (i > j) After else Same)

both : U32, List((U32, U32)), U32 -> Bool
both = |capacity, pairs, bits| {
	n = pairs.len().to_u32_wrap()
	want = stable(pairs)
	a = sorted(capacity, n, pairs, 0)
	b = sorted(capacity, n, pairs, bits)
	pairs_of(a, pairs.len()) == want and pairs_of(b, pairs.len()) == want and a.cpu.faults() == [] and b.cpu.faults() == []
}

expect Sort.bitonic_stages(1) == 0 and Sort.bitonic_stages(2) == 1 and Sort.bitonic_stages(5) == 6 and Sort.bitonic_stages(8) == 6 and masks(8) == [1, 3, 1, 7, 2, 1]

expect Sort.radix_digits(0) == 1 and Sort.radix_digits(4) == 1 and Sort.radix_digits(5) == 2 and Sort.radix_digits(32) == 8 and Sort.radix_digits(99) == 8

expect Sort.table_words(1) == 16 and Sort.table_words(256) == 16 and Sort.table_words(257) == 32

# Empty.
expect {
	a = sorted(4, 0, [(3, 0), (1, 1)], 0)
	b = sorted(4, 0, [(3, 0), (1, 1)], 8)
	a.cpu.faults() == [] and b.cpu.faults() == []
}

# One pair, in a store of one slot and of more.
expect both(1, [(5, 0)], 4) and both(4, [(5, 0)], 8)

# Equal keys keep their order.
expect both(6, [(2, 0), (1, 1), (2, 2), (1, 3), (2, 4), (2, 5)], 4)

# Every length up to 9 in a capacity that is not a power of two.
expect {
	var $ok = Bool.True
	var $n = 1.U32
	while $n <= 9 {
		$ok = $ok and both(9, sample($n, 1), 8)
		$n = $n + 1
	}
	$ok
}

# Keys that use the high bits, and fewer pairs than slots.
expect both(40, sample(31, 0x0B00_0001), 32)

# The pairs at or above n do not move into the sorted part.
expect {
	pairs = [(9, 0), (4, 1), (7, 2), (1, 3), (2, 4)]
	want = [(4, 1), (7, 2), (9, 0)]
	pairs_of(sorted(5, 3, pairs, 0), 3) == want and pairs_of(sorted(5, 3, pairs, 8), 3) == want
}

# Three blocks of the radix table.
expect both(600, sample(600, 3), 8)

# Five blocks: a table of 80 words, so the scan takes a level of scratch.
expect {
	pairs = sample(1030, 3)
	run = sorted(1100, 1030, pairs, 8)
	Scan.levels(Sort.table_words(1100)) == [2] and pairs_of(run, 1030) == stable(pairs) and run.cpu.faults() == []
}

# The key is compared before the value.
expect {
	pairs = [(2, 0), (1, 9), (1, 3)]
	pairs_of(sorted(3, 3, pairs, 0), 3) == [(1, 3), (1, 9), (2, 0)] and pairs_of(sorted(3, 3, pairs, 4), 3) == [(1, 9), (1, 3), (2, 0)]
}

# Both graphs pass the checks of a WebGPU device with the default limits.
expect {
	bitonic = sort_of(1000, 0)
	radix = sort_of(5000, 32)
	Sort.bitonic_stages(1000) == 55 and radix.graph.passes.len() == 40 and Rg.check(bitonic.spec, bitonic.graph, Rg.default_limits) == Ok({}) and Rg.check(radix.spec, radix.graph, Rg.default_limits) == Ok({})
}
