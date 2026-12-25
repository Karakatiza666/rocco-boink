import rbgpu.Cpu
import rbgpu.Rg
import prims.Compact
import prims.Grid
import prims.Reduce
import prims.Scan
import prims.Sort
import Rec

## The cases of gpu-prims: scan, reduce, compaction, the grid and its cell sort, the bitonic
## and the radix sort.
PrimsCases :: [].{}

Run : { store : Rg.Store(Cpu.Buf), compiled : Rg.Compiled(U32), cpu : Cpu }

base : U32, List(Rg.StreamSpec) -> Rg.Spec
base = |capacity, streams| {
	capacity,
	streams,
	params_windows: 0,
	events: [],
	reads: [],
	latency: Fixed(1),
	max_steps: 1,
	stall_frames: 30,
	tag: 1,
}

s4 : Rg.StreamSpec
s4 = { stride: 4, doubled: Bool.False }

# Words for the first records of a stream.
fill : Run, U32, List(U32) -> Cpu
fill = |r, stream, words| fill_on(r.store, r.cpu, stream, words)

fill_on : Rg.Store(Cpu.Buf), Cpu, U32, List(U32) -> Cpu
fill_on = |store, cpu, stream, words| {
	buf = store.current(stream) ?? crash "fill"
	cpu1 = cpu.write_header(buf.buf, 0, 4 * words.len().to_u32_wrap())
	words.fold(cpu1, |c, w| c.u32(w))
}

# One step per entry of `inputs`, which writes the streams and params of that step, from the
# filled buffers of the first.
emit : Str, Rg.Spec, Rg.Graph, List(Run -> Cpu) -> Str
emit = |name, spec, graph, inputs| {
	made = Cpu.start(spec, graph) ?? crash "start"
	handles = made.store.handles()
	var $r = made
	var $frames = []
	var $init = []
	for input in inputs {
		cpu0 = input($r)
		(store, rec) = $r.store.step($r.compiled, Rec.new(cpu0))
		# The writes of a step are applied before its commands, on both sides.
		if $init.is_empty() {
			$init = Rec.filled(cpu0, handles)
			$frames = [rec.frame(handles)]
		} else {
			writes = handles.map(|id| "[\"write\",${id.to_str()},0,\"${Rec.hex(cpu0.bytes_at(id))}\"]")
			$frames = $frames.append(rec.frame_after(writes, handles))
		}
		$r = { store, compiled: $r.compiled, cpu: rec.executor() }
	}
	Rec.case({ name: "gpu-prims ${name}", faults: $r.cpu.faults().len(), kernels: graph.kernels, buffers: $init, frames: $frames, extra: "" })
}

values : U32 -> List(U32)
values = |len| {
	var $out = List.with_capacity(len.to_u64())
	var $i = 0.U32
	while $i < len {
		$out = $out.append(if ($i == 0) 0xFFFF_FF00 else ($i.times_wrap(2654435761)).shr_wrap(20) + 1)
		$i = $i + 1
	}
	$out
}

scan_case : U32 -> Str
scan_case = |len| emit("scan ${len.to_str()}", base(len, List.repeat(s4, 4)), { kernels: Scan.kernels, passes: Scan.passes({ at: 0, input: 0, len, scratch: [2, 3], out: 1 }) }, [|r| fill(r, 0, values(len))])

# A scan of `len` words with roles that are whole streams of 6000 words: the top pass stops
# after its block.
wide_scan_case : U32 -> Str
wide_scan_case = |len| {
	graph = { kernels: Scan.kernels, passes: Scan.passes_on({ at: 0, input: Fixed(0), len, scratch: [Fixed(2), Fixed(3)], out: Fixed(1) }) }
	emit("scan wide ${len.to_str()}", base(6000, List.repeat(s4, 4)), graph, [|r| fill(r, 0, values(6000))])
}

reduce_case : Str, Reduce.Op, U32 -> Str
reduce_case = |label, op, len| emit("reduce ${label} ${len.to_str()}", base(len, List.repeat(s4, 4)), { kernels: [Reduce.kernel(op)], passes: Reduce.passes({ kernel: 0, input: 0, len, scratch: [2, 3], out: 1 }) }, [|r| fill(r, 0, values(len))])

records : U32, U32, (U32 -> Bool) -> List(U32)
records = |len, words, keep| {
	var $out = List.with_capacity((len * words).to_u64())
	var $i = 0.U32
	while $i < len {
		$out = $out.append(if (keep($i)) 1 + $i % 3 else 0)
		var $w = 1.U32
		while $w < words {
			$out = $out.append($i * 16 + $w)
			$w = $w + 1
		}
		$i = $i + 1
	}
	$out
}

compact_case : Str, U32, U32, U32, (U32 -> Bool) -> Str
compact_case = |label, len, words, cap, keep| {
	spec = {
		..base(len, [{ stride: 4 * words, doubled: Bool.False }, s4, s4, s4, s4]),
		events: [{ stride: 4 * words, cap, form: PerSlot }],
		reads: [Events(0)],
	}
	graph = { kernels: Compact.kernels(words), passes: Compact.passes({ at: 0, records: 0, len, flags: 1, positions: 2, scratch: [3, 4], event: 0 }) }
	emit("compact ${label} ${len.to_str()}", spec, graph, [|r| fill(r, 0, records(len, words, keep))])
}

# A grid build for each list of keys in turn, over the same streams. Stream 0: the keys, then
# counts, starts, sorted and the scratch of the scan.
grid_case : Str, U32, U32, List({ n : U32, keys : List(U32) }) -> Str
grid_case = |label, capacity, cells, builds| {
	wide = { stride: Grid.stride(cells + 1, capacity), doubled: Bool.False }
	levels = Scan.levels(cells + 1)
	spec = {
		..base(capacity, [s4, wide, wide, s4].concat(levels.map(|words| { stride: Grid.stride(words, capacity), doubled: Bool.False }))),
		params_windows: 1,
	}
	scratch = levels.map_with_index(|_, i| Fixed(4 + i.to_u32_wrap()))
	graph = { kernels: Grid.kernels, passes: Grid.passes({ kernel: 0, params: 0, cells, keys: Fixed(0), counts: Fixed(1), starts: Fixed(2), sorted: Fixed(3), scratch }) }
	emit("grid ${label}", spec, graph, builds.map(|b| |r| Grid.params(r.store, fill(r, 0, b.keys), 0, { n: b.n, cells })))
}

keys : U32, U32 -> List(U32)
keys = |n, cells| {
	var $out = List.with_capacity(n.to_u64())
	var $i = 0.U32
	while $i < n {
		$out = $out.append(if ($i % 17 == 5) 0xFFFF_FFFF else ($i.times_wrap(2654435761)).shr_wrap(12) % cells)
		$i = $i + 1
	}
	$out
}

# The kernel of the cell sort on runs that are long and in the wrong order.
cell_sort_case : {} -> Str
cell_sort_case = |{}| {
	lens = [200.U32, 0, 1, 2, 90, 40, 3, 33]
	total = lens.fold(0, |a, b| a + b)
	starts = lens.fold([0.U32], |s, len| s.append((s.last() ?? 0) + len))
	var $sorted = []
	var $i = 0.U32
	while $i < total {
		$sorted = $sorted.append(($i.times_wrap(2654435761)).shr_wrap(4))
		$i = $i + 1
	}
	spec = { ..base(total, [{ stride: 4, doubled: Bool.False }, s4]), params_windows: 1 }
	kernel = Grid.kernels.get(4) ?? crash "cell sort"
	graph = { kernels: [kernel], passes: [{ kernel: 0, binds: [Params(0), Fixed(0), Fixed(1)], items: Count(lens.len().to_u32_wrap()), repeat: 1 }] }
	emit("cell sort long runs", spec, graph, [|r| Grid.params(r.store, fill_on(r.store, fill(r, 0, starts), 1, $sorted), 0, { n: total, cells: lens.len().to_u32_wrap() })])
}

# Pairs with the index as value. `spread` keys that repeat, over all 32 bits.
pairs : U32, U32 -> List(U32)
pairs = |n, spread| {
	var $out = List.with_capacity(2 * n.to_u64())
	var $i = 0.U32
	while $i < n {
		k = ($i.times_wrap(2654435761)).shr_wrap(7) % spread
		$out = $out.append(k.times_wrap(0x9E3779B1)).append($i)
		$i = $i + 1
	}
	$out
}

# A sort of `n` pairs: bitonic when `bits` is 0, else radix of `bits`.
sort_case : Str, U32, U32, U32, U32 -> Str
sort_case = |label, capacity, n, spread, bits| {
	words = Sort.table_words(capacity)
	wide = |len| { stride: Grid.stride(len, capacity), doubled: Bool.False }
	levels = Scan.levels(words)
	spec = {
		..base(capacity, [{ stride: 8, doubled: Bool.True }, wide(words), wide(words)].concat(levels.map(wide))),
		params_windows: if (bits == 0) Sort.bitonic_stages(capacity).max(1) else Sort.radix_digits(bits),
	}
	scratch = levels.map_with_index(|_, i| Fixed(3 + i.to_u32_wrap()))
	graph =
		if bits == 0 {
			{ kernels: Sort.bitonic_kernels, passes: Sort.bitonic_passes({ kernel: 0, params: 0, stream: 0, capacity }) }
		} else {
			{ kernels: Sort.radix_kernels, passes: Sort.radix_passes({ kernel: 0, params: 0, stream: 0, table: Fixed(1), offsets: Fixed(2), scratch, capacity, bits }) }
		}
	input = |r| {
		cpu = fill(r, 0, pairs(capacity, spread))
		if bits == 0 {
			Sort.bitonic_params(r.store, cpu, 0, capacity, n)
		} else {
			Sort.radix_params(r.store, cpu, 0, bits, n)
		}
	}
	emit("sort ${label}", spec, graph, [input])
}

expect {
	dbg scan_case(1)
	dbg scan_case(64)
	dbg scan_case(65)
	dbg scan_case(4096)
	dbg scan_case(4097)
	dbg scan_case(20000)
	dbg wide_scan_case(10)
	dbg wide_scan_case(65)
	dbg wide_scan_case(5000)
	dbg reduce_case("sum", Reduce.sum, 1)
	dbg reduce_case("sum", Reduce.sum, 65)
	dbg reduce_case("min", Reduce.min, 4097)
	dbg reduce_case("max", Reduce.max, 20000)
	dbg compact_case("none", 1, 2, 4, |_| Bool.False)
	dbg compact_case("one", 1, 2, 4, |_| Bool.True)
	dbg compact_case("some", 130, 6, 128, |i| i % 3 == 0 or i == 129)
	dbg compact_case("overflow", 700, 2, 5, |i| i % 2 == 1)
	dbg compact_case("levels", 4097, 3, 64, |i| i % 97 == 5 or i == 4096)
	dbg grid_case("random", 3000, 90, [{ n: 3000, keys: keys(3000, 90) }])
	dbg grid_case("one cell of 5000", 5000, 4, [{ n: 5000, keys: List.repeat(2, 5000) }])
	dbg grid_case("empty", 64, 30, [{ n: 0, keys: keys(64, 30) }])
	dbg grid_case("one slot", 1, 1, [{ n: 1, keys: [0] }])
	dbg grid_case("rebuild", 500, 100, [{ n: 500, keys: keys(500, 100) }, { n: 3, keys: [1, 9, 1] }])
	dbg grid_case("two scan levels", 6000, 5000, [{ n: 6000, keys: keys(6000, 5000) }])
	dbg grid_case("more cells than slots", 40, 900, [{ n: 40, keys: keys(40, 900) }])
	dbg cell_sort_case({})
	dbg sort_case("bitonic 3000", 3000, 3000, 500, 0)
	dbg sort_case("bitonic 9", 9, 9, 3, 0)
	dbg sort_case("bitonic 1", 1, 1, 1, 0)
	dbg sort_case("radix 32 bit", 900, 900, 100000, 32)
	dbg sort_case("radix 32 bit with scan levels", 3000, 2900, 100000, 32)
	dbg sort_case("radix equal keys", 700, 700, 1, 32)
	dbg sort_case("radix empty", 64, 0, 9, 8)
	dbg sort_case("radix capacity 5", 5, 4, 3, 4)
	Bool.True
}
