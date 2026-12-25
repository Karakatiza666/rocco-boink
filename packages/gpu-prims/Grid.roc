import rbgpu.Cpu
import rbgpu.Rg
import rbgpu.Words
import Scan
import "grid_clear.wgsl" as clear_source : Str
import "grid_count.wgsl" as count_source : Str
import "grid_cursor.wgsl" as cursor_source : Str
import "grid_scatter.wgsl" as scatter_source : Str
import "grid_cell_sort.wgsl" as cell_sort_source : Str

## A uniform grid from one cell key per slot (GPGPU design 4 and 5): count, scan, scatter, then
## a sort inside each cell. After a step, the slots of cell c are
## `sorted[starts[c]]` to `sorted[starts[c + 1] - 1]`, in slot order, and `starts[cells]` is the
## number of slots in the grid. A slot at or above `n`, or with a key at or above `cells` (a
## dead slot: use 0xFFFF_FFFF), is in no cell. Words of `sorted` past `starts[cells]` are stale.
##
## Streams, none doubled: keys (stride 4, the caller's), counts and starts (`cells + 1` words
## each), sorted (stride 4), and one scratch stream per word count of `Scan.levels(cells + 1)`.
## `stride` gives the stride of a stream of so many words. The sort of one long cell runs in one
## invocation.
Grid :: [].{

	## The stride of a stream that holds at least `words` words with `capacity` records.
	stride : U32, U32 -> U32
	stride = |words, capacity|
		if capacity == 0 {
			4
		} else {
			per = ((words.to_u64() + capacity.to_u64() - 1) // capacity.to_u64()).to_u32_wrap()
			4 * (if (per == 0) 1 else per)
		}

	## The kernels of the passes: five of the grid, then `Scan.kernels`. Put them at index
	## `kernel` of the graph.
	kernels : List(Rg.Kernel)
	kernels = [
		kernel_of(clear_source, 64, [(Read, 0), (ReadWrite, 4)], clear_twin),
		kernel_of(count_source, 64, [(Read, 0), (Read, 4), (ReadWrite, 4)], count_twin),
		kernel_of(cursor_source, 64, [(Read, 0), (Read, 4), (ReadWrite, 4)], cursor_twin),
		kernel_of(scatter_source, 64, [(Read, 0), (Read, 4), (ReadWrite, 4), (ReadWrite, 4)], scatter_twin),
		kernel_of(cell_sort_source, 64, [(Read, 0), (Read, 4), (ReadWrite, 4)], cell_sort_twin),
	].concat(Scan.kernels)

	## The passes of one build. `kernel`: the index of `kernels` in the graph. `params`: the
	## params window that `params` writes. `cells` as in that window.
	passes : { kernel : U32, params : U32, cells : U32, keys : Rg.Role, counts : Rg.Role, starts : Rg.Role, sorted : Rg.Role, scratch : List(Rg.Role) } -> List(Rg.Pass)
	passes = |g| {
		p = Params(g.params)
		[
			{ kernel: g.kernel, binds: [p, g.counts], items: Count(g.cells), repeat: 1 },
			{ kernel: g.kernel + 1, binds: [p, g.keys, g.counts], items: Slots, repeat: 1 },
		]
			.concat(Scan.passes_on({ at: g.kernel + 5, input: g.counts, len: g.cells + 1, scratch: g.scratch, out: g.starts }))
			.concat([
				{ kernel: g.kernel + 2, binds: [p, g.starts, g.counts], items: Count(g.cells), repeat: 1 },
				{ kernel: g.kernel + 3, binds: [p, g.keys, g.counts, g.sorted], items: Slots, repeat: 1 },
				{ kernel: g.kernel + 4, binds: [p, g.starts, g.sorted], items: Count(g.cells), repeat: 1 },
			])
	}

	## Write params window `window`: `n` slots in use and `cells` cells. The window keeps its
	## bytes, so write it only when one of them changes. `cells` must not be above the one of
	## `passes`, and the counts and starts streams must hold it.
	params : Rg.Store(b), e, U32, { n : U32, cells : U32 } -> e where [e.write_header : e, b, U64, U32 -> e, e.u32 : e, U32 -> e]
	params = |store, pen, window, v| store.params(pen, window, 8).u32(v.n).u32(v.cells)
}

kernel_of : Str, U32, List(([Read, ReadWrite, Surface], U32)), Rg.Twin -> Rg.Kernel
kernel_of = |source, workgroup, bindings, twin| {
	gpu: { contract: 1, source, entry: "main", workgroup, bindings: bindings.map_with_index(|(access, stride), i| { slot: i.to_u32_wrap(), access, stride }) },
	twin,
}

# ------------------------------------------------------------------ twins

# The CPU forms run the invocations in id order. The dispatch size does not matter to them:
# each kernel guards by the params.

win : List(List(U8)), U64 -> List(U8)
win = |windows, i| windows.get(i) ?? []

word : List(U8), U64 -> U32
word = |bytes, i| Words.get(bytes, 4 * i)

put : List(U8), U64, U32 -> List(U8)
put = |bytes, i, v| Words.set(bytes, 4 * i, v)

clear_twin : Rg.Twin
clear_twin = |_, windows| {
	params = win(windows, 0)
	cells = word(params, 1).to_u64()
	var $counts = win(windows, 1)
	var $c = 0.U64
	while $c < cells {
		$counts = put($counts, $c, 0)
		$c = $c + 1
	}
	[params, $counts]
}

# The number of slots in use, at most the slots of the keys window.
used : List(U8), List(U8) -> U64
used = |params, keys| word(params, 0).to_u64().min(keys.len() // 4)

count_twin : Rg.Twin
count_twin = |_, windows| {
	params = win(windows, 0)
	keys = win(windows, 1)
	cells = word(params, 1)
	n = used(params, keys)
	var $counts = win(windows, 2)
	var $i = 0.U64
	while $i < n {
		key = word(keys, $i)
		if key < cells {
			$counts = put($counts, key.to_u64(), word($counts, key.to_u64()) + 1)
		}
		$i = $i + 1
	}
	[params, keys, $counts]
}

cursor_twin : Rg.Twin
cursor_twin = |_, windows| {
	params = win(windows, 0)
	starts = win(windows, 1)
	cells = word(params, 1).to_u64()
	var $counts = win(windows, 2)
	var $c = 0.U64
	while $c < cells {
		$counts = put($counts, $c, word(starts, $c))
		$c = $c + 1
	}
	[params, starts, $counts]
}

scatter_twin : Rg.Twin
scatter_twin = |_, windows| {
	params = win(windows, 0)
	keys = win(windows, 1)
	cells = word(params, 1)
	n = used(params, keys)
	var $cursor = win(windows, 2)
	var $sorted = win(windows, 3)
	var $i = 0.U64
	while $i < n {
		key = word(keys, $i)
		if key < cells {
			at = word($cursor, key.to_u64())
			$cursor = put($cursor, key.to_u64(), at + 1)
			$sorted = put($sorted, at.to_u64(), $i.to_u32_wrap())
		}
		$i = $i + 1
	}
	[params, keys, $cursor, $sorted]
}

cell_sort_twin : Rg.Twin
cell_sort_twin = |_, windows| {
	params = win(windows, 0)
	starts = win(windows, 1)
	cells = word(params, 1).to_u64()
	var $sorted = win(windows, 2)
	var $c = 0.U64
	while $c < cells {
		first = word(starts, $c).to_u64()
		end = word(starts, $c + 1).to_u64()
		if end > first + 1 {
			var $run = List.with_capacity(end - first)
			var $i = first
			while $i < end {
				$run = $run.append(word($sorted, $i))
				$i = $i + 1
			}
			var $at = first
			for slot in $run.sort_with(|a, b| if (a < b) Before else if (a > b) After else Same) {
				$sorted = put($sorted, $at, slot)
				$at = $at + 1
			}
		}
		$c = $c + 1
	}
	[params, starts, $sorted]
}

# ------------------------------------------------------------------ tests: the graph on the CPU

Run : { store : Rg.Store(Cpu.Buf), compiled : Rg.Compiled(U32), cpu : Cpu }

# The streams of a grid (keys, counts, starts, sorted, then the scratch of the scan) and the
# graph of its build.
grid_of : U32, U32 -> { spec : Rg.Spec, graph : Rg.Graph }
grid_of = |capacity, cells| {
	wide = { stride: Grid.stride(cells + 1, capacity), doubled: Bool.False }
	levels = Scan.levels(cells + 1)
	spec = {
		capacity,
		streams: [{ stride: 4, doubled: Bool.False }, wide, wide, { stride: 4, doubled: Bool.False }]
			.concat(levels.map(|words| { stride: Grid.stride(words, capacity), doubled: Bool.False })),
		params_windows: 1,
		events: [],
		reads: [],
		latency: Fixed(1),
		max_steps: 1,
		stall_frames: 30,
		tag: 0,
	}
	scratch = levels.map_with_index(|_, i| Fixed(4 + i.to_u32_wrap()))
	graph = { kernels: Grid.kernels, passes: Grid.passes({ kernel: 0, params: 0, cells, keys: Fixed(0), counts: Fixed(1), starts: Fixed(2), sorted: Fixed(3), scratch }) }
	{ spec, graph }
}

# A build of the grid over `keys` (one per slot), with `n` slots in use.
build : U32, U32, U32, List(U32) -> Run
build = |capacity, cells, n, keys| {
	g = grid_of(capacity, cells)
	r = Cpu.start(g.spec, g.graph) ?? crash "build"
	cpu0 = r.store.put_range(r.cpu, 0, 0, keys.len().to_u32_wrap())
	cpu1 = keys.fold(cpu0, |c, k| c.u32(k))
	cpu2 = Grid.params(r.store, cpu1, 0, { n, cells })
	(store, cpu3) = r.store.step(r.compiled, cpu2)
	{ store, compiled: r.compiled, cpu: cpu3 }
}

words_at : Run, U32, U64 -> List(U32)
words_at = |r, stream, count| {
	buf = r.store.current(stream) ?? crash "words"
	Words.words_of(r.cpu.bytes_at(buf.id)).take_first(count)
}

starts_of : Run, U64 -> List(U32)
starts_of = |r, cells| words_at(r, 2, cells + 1)

sorted_of : Run, U64 -> List(U32)
sorted_of = |r, count| words_at(r, 3, count)

expect Grid.stride(5, 16) == 4 and Grid.stride(16, 16) == 4 and Grid.stride(17, 16) == 8 and Grid.stride(0, 4) == 4 and Grid.stride(9, 0) == 4

# Keys 2 0 2 1 0 in 3 cells, 5 slots (not a power of two): runs in slot order.
expect {
	r = build(5, 3, 5, [2, 0, 2, 1, 0])
	starts_of(r, 3) == [0, 2, 3, 5] and sorted_of(r, 5) == [1, 4, 3, 0, 2] and r.cpu.faults() == []
}

# No slot in use: every cell is empty.
expect {
	r = build(4, 3, 0, [1, 1, 1, 1])
	starts_of(r, 3) == [0, 0, 0, 0] and sorted_of(r, 4) == [0, 0, 0, 0]
}

# One slot.
expect {
	r = build(1, 4, 1, [2])
	starts_of(r, 4) == [0, 0, 0, 1, 1] and sorted_of(r, 1) == [0]
}

# Dead slots and keys past the last cell are in no cell. The key at `cells` is not counted.
expect {
	r = build(6, 2, 5, [0xFFFF_FFFF, 1, 0, 1, 2, 0])
	starts_of(r, 2) == [0, 1, 3] and sorted_of(r, 3) == [2, 1, 3] and words_at(r, 1, 3) == [1, 3, 0]
}

# All in one cell, a run longer than a short sort, and more cells than slots.
expect {
	r = build(40, 90, 40, List.repeat(77, 40))
	starts = starts_of(r, 90)
	starts.take_first(78) == List.repeat(0, 78) and starts.drop_first(78) == List.repeat(40, 13) and sorted_of(r, 40) == upto(40) and r.cpu.faults() == []
}

# A second build over new keys leaves no count of the first one, past the first workgroup of
# cells too.
expect {
	r = build(3, 100, 3, [90, 90, 90])
	cpu0 = r.store.put_range(r.cpu, 0, 0, 3)
	cpu1 = cpu0.u32(0).u32(90).u32(0)
	(store, cpu2) = r.store.step(r.compiled, cpu1)
	again = { ..r, store, cpu: cpu2 }
	starts = starts_of(again, 100)
	starts.take_first(2) == [0, 2] and starts.drop_first(90) == [2, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3] and sorted_of(again, 3) == [0, 2, 1]
}

# The clear, the cursor and the cell sort run once per cell, the count and the scatter once per
# slot (the twins do not see the dispatch size).
expect {
	passes = Grid.passes({ kernel: 0, params: 0, cells: 30, keys: Fixed(0), counts: Fixed(1), starts: Fixed(2), sorted: Fixed(3), scratch: [] })
	passes.map(|p| p.items) == [Count(30), Slots, Count(1), Count(30), Slots, Count(30)]
}

# The graph passes the checks of a WebGPU device with the default limits.
expect {
	g = grid_of(1000, 16384)
	Grid.stride(16385, 1000) == 68 and Rg.check(g.spec, g.graph, Rg.default_limits) == Ok({})
}

# The cell sort puts a run in slot order whatever order the scatter left, and keeps the runs apart.
expect {
	params = Words.bytes_of([0, 3])
	starts = Words.bytes_of([0, 3, 3, 5])
	got = cell_sort_twin({ groups: { x: 1, y: 1, z: 1 }, workgroup: 64 }, [params, starts, Words.bytes_of([9, 4, 6, 8, 2, 1])])
	Words.words_of(got.get(2) ?? []) == [4, 6, 9, 2, 8, 1]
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
