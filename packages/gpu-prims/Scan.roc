import rbgpu.Cpu
import rbgpu.Rg
import rbgpu.Words
import Reduce
import "scan.wgsl" as source : Str

## The exclusive sum of words (wrapping at 32 bits): word i of `out` is the sum of words 0 to
## i - 1 of `input`. Blocks of 64 are summed level by level (`Reduce`), the top level is scanned,
## and each level below adds the sums before its block. Any length that the device can bind.
Scan :: [].{

	## With no GPU.
	exclusive : List(U32) -> List(U32)
	exclusive = |words| {
		var $out = List.with_capacity(words.len())
		var $total = 0.U32
		for w in words {
			$out = $out.append($total)
			$total = $total.plus_wrap(w)
		}
		$out
	}

	## The kernels, numbered from 0 as `passes` takes them: the block sum, `top`, `top_inplace`,
	## `down`, `down_inplace`.
	kernels : List(Rg.Kernel)
	kernels = [
		Reduce.kernel(Reduce.sum),
		kernel("top", [(0, Read), (1, ReadWrite)], top_twin),
		kernel("top_inplace", [(1, ReadWrite)], top_inplace_twin),
		kernel("down", [(0, Read), (1, ReadWrite), (2, Read)], down_twin),
		kernel("down_inplace", [(1, ReadWrite), (2, Read)], down_inplace_twin),
	]

	## The lengths of the scratch streams that `passes` uses for `len` words: none for at most 64.
	levels : U32 -> List(U32)
	levels = |len| {
		var $out = []
		var $n = len
		while $n > 64 {
			$n = $n // 64 + (if ($n % 64 == 0) 0 else 1)
			$out = $out.append($n)
		}
		$out
	}

	## The passes that scan records 0 to `len - 1` of stream `input` into stream `out` (stride 4,
	## `len` at least 1). `at`: the number of the first of `kernels` in the graph. `scratch`: one
	## stride-4 stream per level (`levels(len)`). A missing one is refused by `Rg.check`.
	passes : { at : U32, input : U32, len : U32, scratch : List(U32), out : U32 } -> List(Rg.Pass)
	passes = |p| {
		whole = |stream, count| Range({ stream, first: 0, count })
		scratch = Scan.levels(p.len).map_with_index(|count, i| whole(p.scratch.get(i) ?? missing, count))
		Scan.passes_on({ at: p.at, input: whole(p.input, p.len), len: p.len, scratch, out: whole(p.out, p.len) })
	}

	## `passes` on any roles, so that the words may sit in records of more than 4 bytes (`len` may
	## then be above the capacity). `input` and `out` must each hold `len` words, `scratch` role i
	## `levels(len)` word i.
	passes_on : { at : U32, input : Rg.Role, len : U32, scratch : List(Rg.Role), out : Rg.Role } -> List(Rg.Pass)
	passes_on = |p| {
		lens = Scan.levels(p.len)
		k = lens.len()
		# Window and length of level i: 0 is the input, i is scratch i - 1.
		whole = |i| if (i == 0) p.input else p.scratch.get(i - 1) ?? Fixed(missing)
		length = |i| if (i == 0) p.len else lens.get(i - 1) ?? 1
		output = p.out
		var $passes = []
		var $i = 0.U64
		while $i < k {
			$passes = $passes.append(pass(p.at, [whole($i), whole($i + 1)], length($i + 1)))
			$i = $i + 1
		}
		if k == 0 {
			$passes.append(pass(p.at + 1, [whole(0), output], 1))
		} else {
			$passes = $passes.append(pass(p.at + 2, [whole(k)], 1))
			var $j = k - 1
			while $j > 0 {
				$passes = $passes.append(pass(p.at + 4, [whole($j), whole($j + 1)], length($j + 1)))
				$j = $j - 1
			}
			$passes.append(pass(p.at + 3, [whole(0), output, whole(1)], length(1)))
		}
	}
}

missing : U32
missing = 0xFFFF_FFFF

pass : U32, List(Rg.Role), U32 -> Rg.Pass
pass = |number, binds, invocations| { kernel: number, binds, items: Count(invocations), repeat: 1 }

kernel : Str, List((U32, [Read, ReadWrite, Surface])), Rg.Twin -> Rg.Kernel
kernel = |entry, bindings, twin| {
	gpu: { contract: 1, source, entry, workgroup: 64, bindings: bindings.map(|(slot, access)| { slot, access, stride: 4 }) },
	twin,
}

# The words of `from` from index `first` below `end`, summed from `start` into `into` (exclusive).
sum_into : List(U8), List(U8), U64, U64, U32 -> List(U8)
sum_into = |from, into, first, end, start| {
	var $out = into
	var $acc = start
	var $i = first
	while $i < end {
		v = Words.get(from, 4 * $i)
		$out = Words.set($out, 4 * $i, $acc)
		$acc = $acc.plus_wrap(v)
		$i = $i + 1
	}
	$out
}

# As `sum_into`, in place.
sum_inplace : List(U8), U64, U64, U32 -> List(U8)
sum_inplace = |data, first, end, start| {
	var $out = data
	var $acc = start
	var $i = first
	while $i < end {
		v = Words.get($out, 4 * $i)
		$out = Words.set($out, 4 * $i, $acc)
		$acc = $acc.plus_wrap(v)
		$i = $i + 1
	}
	$out
}

smaller : U64, U64 -> U64
smaller = |a, b| if (a < b) a else b

top_twin : Rg.Twin
top_twin = |d, windows| {
	words = windows.get(0) ?? []
	out0 = windows.get(1) ?? []
	n = smaller(smaller(words.len(), out0.len()) // 4, 64)
	out = Words.each(d.groups, d.workgroup, out0, |o, id| if (id.x == 0) sum_into(words, o, 0, n, 0) else o)
	[words, out]
}

top_inplace_twin : Rg.Twin
top_inplace_twin = |d, windows| {
	data = windows.get(0) ?? []
	n = smaller(data.len() // 4, 64)
	[Words.each(d.groups, d.workgroup, data, |o, id| if (id.x == 0) sum_inplace(o, 0, n, 0) else o)]
}

down_twin : Rg.Twin
down_twin = |d, windows| {
	words = windows.get(0) ?? []
	out0 = windows.get(1) ?? []
	base = windows.get(2) ?? []
	n = smaller(words.len(), out0.len()) // 4
	out = Words.each(
		d.groups,
		d.workgroup,
		out0,
		|o, id| {
			b = id.x.to_u64()
			if b < base.len() // 4 {
				sum_into(words, o, b * 64, smaller(b * 64 + 64, n), Words.get(base, 4 * b))
			} else {
				o
			}
		},
	)
	[words, out, base]
}

down_inplace_twin : Rg.Twin
down_inplace_twin = |d, windows| {
	data = windows.get(0) ?? []
	base = windows.get(1) ?? []
	n = data.len() // 4
	out = Words.each(
		d.groups,
		d.workgroup,
		data,
		|o, id| {
			b = id.x.to_u64()
			if b < base.len() // 4 {
				sum_inplace(o, b * 64, smaller(b * 64 + 64, n), Words.get(base, 4 * b))
			} else {
				o
			}
		},
	)
	[out, base]
}

# ------------------------------------------------------------ tests

expect Scan.exclusive([]) == []

expect Scan.exclusive([9]) == [0]

expect Scan.exclusive([0xFFFF_FFFF, 3, 1]) == [0, 0xFFFF_FFFF, 2]

expect Scan.levels(1) == [] and Scan.levels(64) == [] and Scan.levels(65) == [2]

expect Scan.levels(4096) == [64] and Scan.levels(4097) == [65, 2]

expect Scan.levels(200000) == [3125, 49]

# Words that differ from place to place; the large first one makes the sums wrap.
sample : U32 -> List(U32)
sample = |len| {
	var $out = List.with_capacity(len.to_u64())
	var $i = 0.U32
	while $i < len {
		$out = $out.append(if ($i == 0) 0xFFFF_FF00 else $i % 7 + 1)
		$i = $i + 1
	}
	$out
}

# Stream 0: the input; 1: the output; 2 and 3: scratch. All of `len` records.
scan_graph : U32 -> { spec : Rg.Spec, graph : Rg.Graph }
scan_graph = |len| {
	spec: {
		capacity: len,
		streams: List.repeat({ stride: 4, doubled: Bool.False }, 4),
		params_windows: 0,
		events: [],
		reads: [],
		latency: Fixed(1),
		max_steps: 1,
		stall_frames: 30,
		tag: 1,
	},
	graph: { kernels: Scan.kernels, passes: Scan.passes({ at: 0, input: 0, len, scratch: [2, 3], out: 1 }) },
}

# The output of the passes on the CPU executor, and its faults.
run_scan : List(U32) -> { out : List(U32), faults : List(Str) }
run_scan = |words| {
	len = words.len().to_u32_wrap()
	g = scan_graph(len)
	r = Cpu.start(g.spec, g.graph) ?? crash "run_scan"
	cpu0 = words.fold(r.store.put_range(r.cpu, 0, 0, len), |c, w| c.u32(w))
	(store, cpu) = r.store.step(r.compiled, cpu0)
	out =
		match store.current(1) {
			Ok(c) => Words.words_of(cpu.bytes_of(c.buf))
			Err(_) => []
		}
	{ out, faults: cpu.faults() }
}

scans : U32 -> Bool
scans = |len| run_scan(sample(len)) == { out: Scan.exclusive(sample(len)), faults: [] }

# One item, one block, one more than a block, a few blocks and two levels of scratch.
expect scans(1) and scans(64)

expect scans(65) and scans(130)

# The top level holds a full block.
expect scans(4096)

expect scans(4097)

# The top pass is one thread: it stops after one block, also when the bound stream is longer.
# `wide` scans `len` words with roles that are whole streams of 200 words, and gives stream `of`.
wide : U32, U32 -> List(U32)
wide = |len, of| {
	g = scan_graph(200)
	role = |stream| Fixed(stream)
	graph = { ..g.graph, passes: Scan.passes_on({ at: 0, input: role(0), len, scratch: [role(2), role(3)], out: role(1) }) }
	r = Cpu.start(g.spec, graph) ?? crash "wide"
	cpu0 = sample(200).fold(r.store.put_range(r.cpu, 0, 0, 200), |c, w| c.u32(w))
	(store, cpu) = r.store.step(r.compiled, cpu0)
	match store.current(of) {
		Ok(c) => Words.words_of(cpu.bytes_of(c.buf))
		Err(_) => []
	}
}

# No scratch: `top` writes the output. 65 words: `top_inplace` scans stream 2.
expect wide(10, 1).take_first(64) == Scan.exclusive(sample(200).take_first(64)) and wide(10, 1).drop_first(64) == List.repeat(0, 136)

expect wide(65, 1).take_first(65) == Scan.exclusive(sample(65)) and wide(65, 2).drop_first(64) == List.repeat(0, 136)

# A missing scratch stream is refused.
expect {
	g = scan_graph(65)
	bad = { ..g.graph, passes: Scan.passes({ at: 0, input: 0, len: 65, scratch: [], out: 1 }) }
	Rg.check(g.spec, bad, Rg.default_limits) == Err(Role(0, 1, NoStream))
}

# The graph of a long scan fits the default limits of WebGPU.
expect {
	g = scan_graph(200000)
	Rg.check(g.spec, g.graph, Rg.default_limits).is_ok()
}
