import rbgpu.Cpu
import rbgpu.Rg
import rbgpu.Words
import "reduce.wgsl" as template : Str

## A fold of words with an associative `op` (design: aggregates of a step). One pass folds blocks
## of 64 words; a chain of passes folds `len` words to one, so the streams are stride 4.
Reduce :: [].{

	## `wgsl` is `fn op(a : u32, b : u32) -> u32 { ... }`; `apply` is its Roc twin. `op` must be
	## associative, with `identity`.
	Op : { wgsl : Str, identity : U32, apply : U32, U32 -> U32 }

	## The sum, wrapping at 32 bits.
	sum : Reduce.Op
	sum = { wgsl: "fn op(a : u32, b : u32) -> u32 { return a + b; }", identity: 0, apply: |a, b| a.plus_wrap(b) }

	## The smallest word; `0xFFFF_FFFF` for no words.
	min : Reduce.Op
	min = { wgsl: "fn op(a : u32, b : u32) -> u32 { return min(a, b); }", identity: 0xFFFF_FFFF, apply: |a, b| if (a < b) a else b }

	## The largest word; 0 for no words.
	max : Reduce.Op
	max = { wgsl: "fn op(a : u32, b : u32) -> u32 { return max(a, b); }", identity: 0, apply: |a, b| if (a > b) a else b }

	## The words of a block and the workgroup size of the kernels.
	block : U32
	block = 64

	## The fold of the words, with no GPU.
	of : List(U32), Reduce.Op -> U32
	of = |words, op| words.fold(op.identity, |acc, w| (op.apply)(acc, w))

	## The kernel text of `op`.
	source : Reduce.Op -> Str
	source = |op|
		template
			.replace_each("const IDENTITY : u32 = 0u; //@identity", "const IDENTITY : u32 = ${op.identity.to_str()}u;")
			.replace_each("fn op(a : u32, b : u32) -> u32 { return a + b; } //@op", op.wgsl)

	## One block fold: bindings in (read), out (read_write).
	kernel : Reduce.Op -> Rg.Kernel
	kernel = |op| {
		identity = op.identity
		apply = op.apply
		{
			gpu: {
				contract: 1,
				source: Reduce.source(op),
				entry: "reduce",
				workgroup: Reduce.block,
				bindings: [{ slot: 0, access: Read, stride: 4 }, { slot: 1, access: ReadWrite, stride: 4 }],
			},
			twin: |d, windows| {
				words = windows.get(0) ?? []
				out0 = windows.get(1) ?? []
				n = words.len() // 4
				blocks = out0.len() // 4
				out = Words.each(
					d.groups,
					d.workgroup,
					out0,
					|o, id| {
						b = id.x.to_u64()
						if b >= blocks {
							o
						} else {
							var $acc = identity
							var $i = b * 64
							while $i < n and $i < b * 64 + 64 {
								$acc = apply($acc, Words.get(words, 4 * $i))
								$i = $i + 1
							}
							Words.set(o, 4 * b, $acc)
						}
					},
				)
				[words, out]
			},
		}
	}

	## The lengths that the passes of `passes` write, ending with 1; `len` at least 1.
	levels : U32 -> List(U32)
	levels = |len| {
		var $out = []
		var $n = len
		var $on = Bool.True
		while $on {
			$n = $n // 64 + (if ($n % 64 == 0) 0 else 1)
			$out = $out.append($n)
			$on = $n > 1
		}
		$out
	}

	## The passes that fold records 0 to `len - 1` of stream `input` into record 0 of stream
	## `out`, with kernel number `kernel`. `scratch`: one stream per level but the last
	## (`levels(len).len() - 1`). `len` at least 1; 0 or a missing scratch stream is refused by `Rg.check`.
	passes : { kernel : U32, input : U32, len : U32, scratch : List(U32), out : U32 } -> List(Rg.Pass)
	passes = |p| {
		lens = Reduce.levels(p.len)
		var $passes = List.with_capacity(lens.len())
		var $from = p.input
		var $from_len = p.len
		var $i = 0.U64
		for next in lens {
			to = if ($i + 1 == lens.len()) p.out else p.scratch.get($i) ?? missing
			$passes = $passes.append({
				kernel: p.kernel,
				binds: [Range({ stream: $from, first: 0, count: $from_len }), Range({ stream: to, first: 0, count: next })],
				items: Count(next),
				repeat: 1,
			})
			$from = to
			$from_len = next
			$i = $i + 1
		}
		$passes
	}
}

missing : U32
missing = 0xFFFF_FFFF

expect Reduce.of([], Reduce.sum) == 0 and Reduce.of([], Reduce.min) == 0xFFFF_FFFF and Reduce.of([], Reduce.max) == 0

expect Reduce.of([5], Reduce.sum) == 5 and Reduce.of([0xFFFF_FFFF, 3], Reduce.sum) == 2

expect Reduce.of([7, 3, 9], Reduce.min) == 3 and Reduce.of([7, 9, 3], Reduce.max) == 9

expect Reduce.levels(1) == [1] and Reduce.levels(64) == [1] and Reduce.levels(65) == [2, 1]

expect Reduce.levels(4096) == [64, 1] and Reduce.levels(4097) == [65, 2, 1]

expect Reduce.source(Reduce.min).contains("return min(a, b);") and Reduce.source(Reduce.min).contains("const IDENTITY : u32 = 4294967295u;")

expect !Reduce.source(Reduce.max).contains("return a + b;")

# ------------------------------------------------------------ tests: the passes on the CPU

# Words that differ from place to place; the large one near the end makes a sum wrap.
sample : U32 -> List(U32)
sample = |len| {
	var $out = List.with_capacity(len.to_u64())
	var $i = 0.U32
	while $i < len {
		$out = $out.append(if ($i + 1 == len) 0xFFFF_FF00 else 100 + $i % 13 + $i // 64)
		$i = $i + 1
	}
	$out
}

# Stream 0: the input; 1: the result; 2 and 3: scratch.
reduce_graph : U32, Reduce.Op -> { spec : Rg.Spec, graph : Rg.Graph }
reduce_graph = |len, op| {
	spec: {
		capacity: len,
		streams: List.repeat({ stride: 4, doubled: Bool.False }, 4),
		params_windows: 0,
		events: [],
		reads: [],
		latency: Fixed(1),
		max_steps: 1,
		stall_frames: 30,
		tag: 3,
	},
	graph: { kernels: [Reduce.kernel(op)], passes: Reduce.passes({ kernel: 0, input: 0, len, scratch: [2, 3], out: 1 }) },
}

# The result of the passes on the CPU executor, and its faults.
run_reduce : List(U32), Reduce.Op -> { out : U32, faults : List(Str) }
run_reduce = |words, op| {
	len = words.len().to_u32_wrap()
	g = reduce_graph(len, op)
	r = Cpu.start(g.spec, g.graph) ?? crash "run_reduce"
	cpu0 = words.fold(r.store.put_range(r.cpu, 0, 0, len), |c, w| c.u32(w))
	(store, cpu) = r.store.step(r.compiled, cpu0)
	out =
		match store.current(1) {
			Ok(c) => Words.get(cpu.bytes_of(c.buf), 0)
			Err(_) => 0
		}
	{ out, faults: cpu.faults() }
}

reduces : U32, Reduce.Op -> Bool
reduces = |len, op| run_reduce(sample(len), op) == { out: Reduce.of(sample(len), op), faults: [] }

# One item, one block, one more than a block and two levels of scratch.
expect reduces(1, Reduce.sum) and reduces(64, Reduce.min) and reduces(65, Reduce.max)

expect reduces(130, Reduce.sum) and reduces(4097, Reduce.sum)

expect reduces(4097, Reduce.min) and reduces(4097, Reduce.max)
