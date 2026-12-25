import rbgpu.Cpu
import rbgpu.Rg
import rbgpu.Words
import Scan
import "compact.wgsl" as template : Str

## Per-slot event records into an event stream (plan C13, C14). A record is `words` words with
## `kind` first; 0 is "no event". The kept records keep the slot order, so the result is the same
## on every run (`PerSlot`). The count is the number of events, which may be over the capacity of
## the stream; `fold_events` then gives `Overflow`.
Compact :: [].{

	## With no GPU: the count, and the records that fit in `cap`.
	compact : List(U8), U32, U32 -> { count : U32, items : List(U8) }
	compact = |records, words, cap| {
		size = 4 * words.to_u64()
		var $items = []
		var $count = 0.U32
		var $at = 0.U64
		while size > 0 and $at + size <= records.len() {
			if Words.get(records, $at) != 0 {
				if $count < cap {
					$items = $items.concat(records.sublist({ start: $at, len: size }))
				}
				$count = $count + 1
			}
			$at = $at + size
		}
		{ count: $count, items: $items }
	}

	## The kernel text for records of `words` words.
	source : U32 -> Str
	source = |words| template.replace_each("const WORDS : u32 = 1u; //@words", "const WORDS : u32 = ${words.to_str()}u;")

	## The kernels for records of `words` words, numbered from 0 as `passes` takes them: `flag`,
	## `scatter`, then `Scan.kernels`.
	kernels : U32 -> List(Rg.Kernel)
	kernels = |words| {
		text = Compact.source(words)
		[
			kernel(text, "flag", [(0, Read, 4 * words), (1, ReadWrite, 4)], flag_twin(words)),
			kernel(text, "scatter", [(0, Read, 4 * words), (2, Read, 4), (3, Read, 4), (4, ReadWrite, 4), (5, ReadWrite, 4 * words)], scatter_twin(words)),
		].concat(Scan.kernels)
	}

	## The passes that compact records 0 to `len - 1` of stream `records` into event stream
	## `event` (item stride: that of the records). `at`: the number of the first of
	## `kernels(words)` in the graph. `flags` and `positions`: stride-4 streams of their own.
	## `scratch`: as for `Scan.passes`. `len` at least 1 (`Rg.check` refuses 0).
	passes : { at : U32, records : U32, len : U32, flags : U32, positions : U32, scratch : List(U32), event : U32 } -> List(Rg.Pass)
	passes = |p| {
		whole = |stream| Range({ stream, first: 0, count: p.len })
		flag = { kernel: p.at, binds: [whole(p.records), whole(p.flags)], items: Count(p.len), repeat: 1 }
		scan = Scan.passes({ at: p.at + 2, input: p.flags, len: p.len, scratch: p.scratch, out: p.positions })
		scatter = {
			kernel: p.at + 1,
			binds: [whole(p.records), whole(p.flags), whole(p.positions), Count(p.event), Items(p.event)],
			items: Count(p.len),
			repeat: 1,
		}
		[flag].concat(scan).append(scatter)
	}
}

kernel : Str, Str, List((U32, [Read, ReadWrite, Surface], U32)), Rg.Twin -> Rg.Kernel
kernel = |source, entry, bindings, twin| {
	gpu: { contract: 1, source, entry, workgroup: 64, bindings: bindings.map(|(slot, access, stride)| { slot, access, stride }) },
	twin,
}

flag_twin : U32 -> Rg.Twin
flag_twin = |words|
	|d, windows| {
		records = windows.get(0) ?? []
		flags0 = windows.get(1) ?? []
		n = flags0.len() // 4
		flags = Words.each(
			d.groups,
			d.workgroup,
			flags0,
			|o, id| {
				i = id.x.to_u64()
				if i < n {
					Words.set(o, 4 * i, if (Words.get(records, 4 * words.to_u64() * i) != 0) 1 else 0)
				} else {
					o
				}
			},
		)
		[records, flags]
	}

scatter_twin : U32 -> Rg.Twin
scatter_twin = |words|
	|d, windows| {
		records = windows.get(0) ?? []
		flags = windows.get(1) ?? []
		positions = windows.get(2) ?? []
		count0 = windows.get(3) ?? []
		kept0 = windows.get(4) ?? []
		n = flags.len() // 4
		size = 4 * words.to_u64()
		cap = if (size == 0) 0 else kept0.len() // size
		out = Words.each(
			d.groups,
			d.workgroup,
			{ count: count0, kept: kept0 },
			|o, id| {
				i = id.x.to_u64()
				if i >= n {
					o
				} else {
					at = Words.get(positions, 4 * i).to_u64()
					flag = Words.get(flags, 4 * i)
					{ count, kept } = o
					count2 = if (i + 1 == n) Words.set(count, 0, at.to_u32_wrap() + flag) else count
					if flag != 0 and at < cap {
						var $kept = kept
						var $b = 0.U64
						while $b < size {
							$kept = Words.set($kept, at * size + $b, Words.get(records, i * size + $b))
							$b = $b + 4
						}
						{ count: count2, kept: $kept }
					} else {
						{ count: count2, kept }
					}
				}
			},
		)
		[records, flags, positions, out.count, out.kept]
	}

# ------------------------------------------------------------ tests

# Records of 2 words { kind, slot }: kind 1 + slot % 3 where `keep` gives True, else 0.
sample_records : U32, (U32 -> Bool) -> List(U32)
sample_records = |len, keep| {
	var $out = List.with_capacity(2 * len.to_u64())
	var $i = 0.U32
	while $i < len {
		$out = $out.append(if (keep($i)) 1 + $i % 3 else 0).append($i)
		$i = $i + 1
	}
	$out
}

# Stream 0: records; 1: flags; 2: positions; 3 and 4: scratch.
compact_graph : U32, U32 -> { spec : Rg.Spec, graph : Rg.Graph }
compact_graph = |len, cap| {
	spec: {
		capacity: len,
		streams: [{ stride: 8, doubled: Bool.False }].concat(List.repeat({ stride: 4, doubled: Bool.False }, 4)),
		params_windows: 0,
		events: [{ stride: 8, cap, form: PerSlot }],
		reads: [Events(0)],
		latency: Fixed(1),
		max_steps: 1,
		stall_frames: 30,
		tag: 2,
	},
	graph: {
		kernels: Compact.kernels(2),
		passes: Compact.passes({ at: 0, records: 0, len, flags: 1, positions: 2, scratch: [3, 4], event: 0 }),
	},
}

# Compaction on the CPU executor: the events of the step, and Overflow as its count.
run_compact : List(U32), U32 -> { overflow : List(U32), items : List(U32), faults : List(Str) }
run_compact = |words, cap| {
	len = (words.len() // 2).to_u32_wrap()
	g = compact_graph(len, cap)
	r = Cpu.start(g.spec, g.graph) ?? crash "run_compact"
	cpu0 = words.fold(r.store.put_range(r.cpu, 0, 0, len), |c, w| c.u32(w))
	(s0, _) = r.store.gate()
	(s1, cpu1) = s0.step(r.compiled, cpu0)
	(cpu, arrivals) = cpu1.end_frame()
	(store, _) = s1.take(arrivals).gate()
	got = store.fold_events(
		0,
		1,
		1,
		{ overflow: [], items: [] },
		|acc, event|
			match event {
				Overflow(o) => { ..acc, overflow: acc.overflow.append(o.count) }
				Item(i) => { ..acc, items: acc.items.append(store.u32_at(i.at)).append(store.u32_at(i.at + 4)) }
			},
	)
	{ overflow: got.overflow, items: got.items, faults: cpu.faults() }
}

# The same from `compact`.
want : List(U32), U32 -> { overflow : List(U32), items : List(U32), faults : List(Str) }
want = |words, cap| {
	r = Compact.compact(Words.bytes_of(words), 2, cap)
	{ overflow: if (r.count > cap) [r.count] else [], items: Words.words_of(r.items), faults: [] }
}

agrees : U32, U32, (U32 -> Bool) -> Bool
agrees = |len, cap, keep| {
	words = sample_records(len, keep)
	run_compact(words, cap) == want(words, cap)
}

expect Compact.compact([], 2, 4) == { count: 0, items: [] }

expect {
	bytes = Words.bytes_of([0, 9, 3, 8, 0, 7, 1, 6])
	r = Compact.compact(bytes, 2, 1)
	r.count == 2 and Words.words_of(r.items) == [3, 8]
}

expect want(sample_records(5, |i| i != 2), 8) == { overflow: [], items: [1, 0, 2, 1, 1, 3, 2, 4], faults: [] }

# One slot, with and without an event; no event at all.
expect agrees(1, 4, |_| Bool.True) and agrees(1, 4, |_| Bool.False)

expect agrees(130, 8, |_| Bool.False)

# More than one block, not a multiple of 64.
expect agrees(130, 128, |i| i % 3 == 0 or i == 129)

# Overflow: the count is the true one and the lowest slots are kept; an exact fit is not one.
expect agrees(70, 5, |i| i % 2 == 1) and agrees(10, 10, |_| Bool.True)

# Two levels of scratch.
expect agrees(4097, 64, |i| i % 97 == 5 or i == 4096)

# Records of 3 words keep all words.
expect {
	bytes = Words.bytes_of([1, 2, 3, 0, 4, 5, 6, 7, 8])
	Words.words_of(Compact.compact(bytes, 3, 4).items) == [1, 2, 3, 6, 7, 8]
}

expect Compact.source(6).contains("const WORDS : u32 = 6u;")

# The graph fits the default limits of WebGPU.
expect {
	g = compact_graph(200000, 1024)
	Rg.check(g.spec, g.graph, Rg.default_limits).is_ok()
}
