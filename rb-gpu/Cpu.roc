import rbcore.Late
import Rg
import Words

## The CPU executor of a graph (CMDS 8.6): a pen with the methods of `Rg.GpuPen` and
## `Rg.GpuWriter`, which runs each record when it is complete, with the twins of the graph. Its
## readbacks come in the same frame (`end_frame`), in the layout of `core.Frame.Arrivals`, so
## `Rg.Store.take` and `Late` are the same code for the GPU and the CPU. It is the fallback with
## no GPU and the oracle of the tests of every GPU package.
##
## A record that a host would refuse (a window past the end of its buffer, an entry outside a
## dispatch, a twin that changes the length of a window) is not run; `faults` lists it.
Cpu :: {
	mem : List(U8),
	bases : List(U64),
	lens : List(U64),
	kernels : List({ twin : Rg.Twin, workgroup : U32, writes : List(Bool) }),
	pipe : U32,
	groups : { x : U32, y : U32, z : U32 },
	want : U64,
	entries : List({ id : U64, offset : U64, size : U64 }),
	write_at : U64,
	write_end : U64,
	write_left : U64,
	readbacks : List(U8),
	frame : U64,
	faults : List(Str),
}.{

	## A buffer of the executor; `len` in bytes. Ids start at 1.
	Buf := { id : U64, len : U64 }

	## The readbacks of a frame, read in place (as `core.Frame.Arrivals`).
	Arrivals :: { bytes : List(U8) }.{

		from_bytes : List(U8) -> Cpu.Arrivals
		from_bytes = |data| { bytes: data }

		bytes : Cpu.Arrivals -> List(U8)
		bytes = |arrivals| arrivals.bytes

		## The answers in order. A broken record ends the fold.
		fold : Cpu.Arrivals, s, (s, Rg.Arrival -> s) -> s
		fold = |arrivals, init, f| {
			b = arrivals.bytes
			var $acc = init
			var $at = 4.U64
			var $on = Words.get(b, 0) == 1
			while $on and $at + 32 <= b.len() {
				size = 4 * Words.get(b, $at).to_u64()
				len = Words.get(b, $at + 28)
				if size < 32 or $at + size > b.len() or len.to_u64() > size - 32 {
					$on = Bool.False
				} else {
					$acc = f(
						$acc,
						{
							tag: Words.get(b, $at + 4),
							stamp: wide(b, $at + 8),
							frame: wide(b, $at + 16),
							status: Words.get(b, $at + 24),
							at: $at + 32,
							len,
						},
					)
					$at = $at + size
				}
			}
			$acc
		}

		## The word at byte `at`; 0 past the end.
		u32_at : Cpu.Arrivals, U64 -> U32
		u32_at = |arrivals, at| Words.get(arrivals.bytes, at)

		## Copy `len` bytes from byte `at` into `into` at `to`, in place when `into` is unique.
		## Bytes past the end of either list are left out.
		copy_into : Cpu.Arrivals, U64, U32, List(U8), U64 -> List(U8)
		copy_into = |arrivals, at, len, into, to| {
			from = arrivals.bytes
			var $out = into
			var $i = 0.U64
			while $i < len.to_u64() and at + $i < from.len() and to + $i < into.len() {
				$out = poke($out, to + $i, from.get(at + $i) ?? 0)
				$i = $i + 1
			}
			$out
		}
	}

	## A store, its compiled graph and the executor, with zero bytes in every buffer.
	start : Rg.Spec, Rg.Graph -> Try({ store : Rg.Store(Cpu.Buf), compiled : Rg.Compiled(U32), cpu : Cpu }, Rg.Problem)
	start = |spec, graph| {
		sizes = Rg.layout(spec)?
		var $bases = [0]
		var $lens = [0]
		var $made = List.with_capacity(sizes.len())
		var $total = 0
		for size in sizes {
			id = $bases.len()
			$bases = $bases.append($total)
			$lens = $lens.append(size)
			buf : Cpu.Buf
			buf = { id, len: size }
			$made = $made.append({ buf, id })
			$total = $total + size
		}
		store = Rg.from_buffers(spec, $made)?
		var $pipes = List.with_capacity(graph.kernels.len())
		while $pipes.len() < graph.kernels.len() {
			$pipes = $pipes.append($pipes.len().to_u32_wrap())
		}
		compiled = Rg.compile(store, graph, Rg.cpu_limits, $pipes)?
		kernels = graph.kernels.map(|k| { twin: k.twin, workgroup: k.gpu.workgroup, writes: k.gpu.bindings.map(|b| b.access == ReadWrite) })
		Ok({
			store,
			compiled,
			cpu: {
				mem: List.repeat(0, $total),
				bases: $bases,
				lens: $lens,
				kernels,
				pipe: 0,
				groups: { x: 0, y: 0, z: 0 },
				want: 0,
				entries: [],
				write_at: 0,
				write_end: 0,
				write_left: 0,
				readbacks: [1, 0, 0, 0],
				frame: 1,
				faults: [],
			},
		})
	}

	## The readbacks of this frame; the next frame starts with none.
	end_frame : Cpu -> (Cpu, Cpu.Arrivals)
	end_frame = |cpu| {
		c = cpu.settle()
		({ ..c, readbacks: [1, 0, 0, 0], frame: c.frame + 1 }, Cpu.Arrivals.from_bytes(c.readbacks))
	}

	## The records that did not run, with the reason.
	faults : Cpu -> List(Str)
	faults = |cpu| cpu.settle().faults

	## The bytes of a buffer.
	bytes_of : Cpu, Cpu.Buf -> List(U8)
	bytes_of = |cpu, buf| cpu.mem.sublist({ start: cpu.bases.get(buf.id) ?? 0, len: cpu.lens.get(buf.id) ?? 0 })

	## The bytes of the buffer with this handle.
	bytes_at : Cpu, U64 -> List(U8)
	bytes_at = |cpu, id| cpu.bytes_of({ id, len: 0 })

	## `WriteBuffer`: `count` bytes at `offset` follow with `u32` and `f32`.
	write_header : Cpu, Cpu.Buf, U64, U32 -> Cpu
	write_header = |cpu, buf, offset, count| {
		c = cpu.settle()
		left = count.to_u64()
		match c.range(buf.id, offset, left) {
			Ok(at) => { ..c, write_at: at, write_end: at + left, write_left: left }
			Err(_) => { ..c.fault("WriteBuffer outside its buffer"), write_at: 0, write_end: 0, write_left: left }
		}
	}

	## One word of a `WriteBuffer`; the bytes past its count are padding.
	u32 : Cpu, U32 -> Cpu
	u32 = |cpu, w|
		if cpu.write_left == 0 {
			cpu.fault("a word outside a WriteBuffer")
		} else {
			at = cpu.write_at
			n = if (cpu.write_left < 4) cpu.write_left else 4
			mem =
				if at + n > cpu.write_end {
					cpu.mem
				} else if n == 4 {
					Words.set(cpu.mem, at, w)
				} else {
					var $m = cpu.mem
					var $i = 0.U64
					while $i < n {
						$m = poke($m, at + $i, w.shr_zf_wrap((8 * $i).to_u8_wrap()).to_u8_wrap())
						$i = $i + 1
					}
					$m
				}
			{ ..cpu, mem, write_at: at + 4, write_left: cpu.write_left - n }
		}

	## One word with the bits of the number.
	f32 : Cpu, F32 -> Cpu
	f32 = |cpu, x| cpu.u32(x.to_bits())

	## `DispatchGroups`: the twin of `pipe` runs when the `n` entries have come.
	dispatch_groups : Cpu, U32, { x : U32, y : U32, z : U32 }, U32 -> Cpu
	dispatch_groups = |cpu, pipe, groups, n| {
		c = cpu.settle()
		next = { ..c, pipe, groups, want: n.to_u64(), entries: c.entries.clear() }
		if (n == 0) next.run() else next
	}

	## An entry of `dispatch_groups`: handle, offset, size in bytes (0: to the end).
	bind_at : Cpu, U64, U64, U64 -> Cpu
	bind_at = |cpu, id, offset, size|
		if cpu.entries.len() >= cpu.want {
			cpu.fault("an entry outside a dispatch")
		} else {
			c = { ..cpu, entries: cpu.entries.append({ id, offset, size }) }
			if (c.entries.len() == c.want) c.run() else c
		}

	## `CopyBuffer`. Overlapping ranges of one buffer are a fault.
	copy_buffer : Cpu, Cpu.Buf, U64, Cpu.Buf, U64, U64 -> Cpu
	copy_buffer = |cpu, source, source_offset, target, target_offset, count| {
		c = cpu.settle()
		overlap = source.id == target.id and source_offset < target_offset + count and target_offset < source_offset + count
		match (c.range(source.id, source_offset, count), c.range(target.id, target_offset, count)) {
			(Ok(from), Ok(to)) =>
				if overlap or source_offset % 4 != 0 or target_offset % 4 != 0 or count % 4 != 0 {
					c.fault("CopyBuffer of overlapping or unaligned ranges")
				} else {
					var $m = c.mem
					var $i = 0.U64
					while $i < count {
						byte = $m.get(from + $i) ?? 0
						$m = poke($m, to + $i, byte)
						$i = $i + 1
					}
					{ ..c, mem: $m }
				}
			_ => c.fault("CopyBuffer outside its buffer")
		}
	}

	## `ClearBuffer`: zero bytes; a count of 0 means to the end.
	clear_buffer : Cpu, Cpu.Buf, U64, U64 -> Cpu
	clear_buffer = |cpu, buf, offset, count| {
		c = cpu.settle()
		len = c.lens.get(buf.id) ?? 0
		n = if (count == 0 and offset <= len) len - offset else count
		match c.range(buf.id, offset, n) {
			Ok(at) => {
				var $m = c.mem
				var $i = 0.U64
				while $i < n {
					$m = poke($m, at + $i, 0)
					$i = $i + 1
				}
				{ ..c, mem: $m }
			}
			Err(_) => c.fault("ClearBuffer outside its buffer")
		}
	}

	## `ReadBuffer`: the answer comes in `end_frame` of this frame, with status 200; a range
	## outside the buffer gives status 9 and a fault.
	read_buffer : Cpu, Cpu.Buf, U64, U32, { tag : U32, stamp : U64 } -> Cpu
	read_buffer = |cpu, buf, offset, count, read| {
		c = cpu.settle()
		n = count.to_u64()
		(status, from, bytes, c2) =
			match c.range(buf.id, offset, n) {
				Ok(at) => (200.U32, at, n, c)
				Err(_) => (9, 0, 0, c.fault("ReadBuffer outside its buffer"))
			}
		words = (bytes + 3) // 4
		var $out = c2.readbacks
		$out = put_word($out, (8 + words).to_u32_wrap())
		$out = put_word($out, read.tag)
		$out = put_word($out, read.stamp.to_u32_wrap())
		$out = put_word($out, read.stamp.shr_zf_wrap(32).to_u32_wrap())
		$out = put_word($out, c2.frame.to_u32_wrap())
		$out = put_word($out, c2.frame.shr_zf_wrap(32).to_u32_wrap())
		$out = put_word($out, status)
		$out = put_word($out, bytes.to_u32_wrap())
		var $i = 0.U64
		while $i < 4 * words {
			$out = $out.append(if ($i < bytes) c2.mem.get(from + $i) ?? 0 else 0)
			$i = $i + 1
		}
		{ ..c2, readbacks: $out }
	}

	# The first byte in `mem` of `count` bytes at `offset` of buffer `id`.
	range : Cpu, U64, U64, U64 -> Try(U64, [Outside])
	range = |cpu, id, offset, count| {
		len = cpu.lens.get(id) ?? 0
		if id == 0 or id >= cpu.bases.len() or offset + count > len {
			Err(Outside)
		} else {
			Ok((cpu.bases.get(id) ?? 0) + offset)
		}
	}

	# A dispatch or a write that a new record ends before it is complete is a fault.
	settle : Cpu -> Cpu
	settle = |cpu| {
		a = if (cpu.entries.len() < cpu.want) { ..cpu.fault("a dispatch with too few entries"), want: 0 } else cpu
		if (a.write_left > 0) { ..a.fault("a WriteBuffer with too few bytes"), write_left: 0 } else a
	}

	fault : Cpu, Str -> Cpu
	fault = |cpu, why| { ..cpu, faults: cpu.faults.append(why) }

	# Run the twin of the pending dispatch over the windows of its entries.
	run : Cpu -> Cpu
	run = |cpu| {
		done = { ..cpu, want: 0 }
		match cpu.kernels.get(cpu.pipe.to_u64()) {
			Err(_) => done.fault("a dispatch of a pipeline that does not exist")
			Ok(k) => {
				var $windows = List.with_capacity(cpu.entries.len())
				var $places = List.with_capacity(cpu.entries.len())
				var $ok = Bool.True
				for e in cpu.entries {
					len = cpu.lens.get(e.id) ?? 0
					size = if (e.size == 0 and e.offset <= len) len - e.offset else e.size
					match cpu.range(e.id, e.offset, size) {
						Ok(at) => {
							$windows = $windows.append(cpu.mem.sublist({ start: at, len: size }))
							$places = $places.append(at)
						}
						Err(_) => {
							$ok = Bool.False
						}
					}
				}
				if !$ok or k.writes.len() != cpu.entries.len() {
					done.fault("a dispatch window outside its buffer, or a count of entries that is not the kernel's")
				} else {
					twin = k.twin
					outs = twin({ groups: cpu.groups, workgroup: k.workgroup }, $windows)
					var $c = done
					var $i = 0.U64
					while $i < $windows.len() {
						if k.writes.get($i) ?? Bool.False {
							before = ($windows.get($i) ?? []).len()
							out = outs.get($i) ?? []
							at = $places.get($i) ?? 0
							if out.len() != before {
								$c = $c.fault("a twin changed the length of a window")
							} else {
								var $m = $c.mem
								var $j = 0.U64
								while $j < before {
									$m = poke($m, at + $j, out.get($j) ?? 0)
									$j = $j + 1
								}
								$c = { ..$c, mem: $m }
							}
						}
						$i = $i + 1
					}
					$c
				}
			}
		}
	}
}

# The byte `b` at `at`; past the end it is left out. `list.set(at, b) ?? list` would keep a
# second reference to the list, so that every write copied the whole memory.
poke : List(U8), U64, U8 -> List(U8)
poke = |bytes, at, b|
	if at < bytes.len() {
		bytes.set(at, b) ?? []
	} else {
		bytes
	}

put_word : List(U8), U32 -> List(U8)
put_word = |out, w|
	out
		.append(w.to_u8_wrap())
		.append(w.shr_zf_wrap(8).to_u8_wrap())
		.append(w.shr_zf_wrap(16).to_u8_wrap())
		.append(w.shr_zf_wrap(24).to_u8_wrap())

wide : List(U8), U64 -> U64
wide = |b, at| Words.get(b, at).to_u64() + Words.get(b, at + 4).to_u64().shl_wrap(32)

# ------------------------------------------------------------ tests: graphs run by their twins

# out = in + params word 0, per item.
add_twin : Rg.Twin
add_twin = |d, windows| {
	src = windows.get(0) ?? []
	params = windows.get(2) ?? []
	add = Words.get(params, 0)
	n = src.len() // 4
	out = Words.each(d.groups, d.workgroup, windows.get(1) ?? [], |o, id| if (id.x.to_u64() < n) Words.set(o, 4 * id.x.to_u64(), Words.get(src, 4 * id.x.to_u64()) + add) else o)
	[src, out, params]
}

# A per-slot event record { kind, slot }: kind 1 for a value below 10, else 0 (no event).
flag_twin : Rg.Twin
flag_twin = |d, windows| {
	src = windows.get(0) ?? []
	n = src.len() // 4
	out = Words.each(
		d.groups,
		d.workgroup,
		windows.get(1) ?? [],
		|o, id| {
			i = id.x.to_u64()
			if i < n {
				Words.set(Words.set(o, 8 * i, if (Words.get(src, 4 * i) < 10) 1 else 0), 8 * i + 4, id.x)
			} else {
				o
			}
		},
	)
	[src, out]
}

# Compaction: the count of records with kind != 0, and the first ones in slot order.
compact_twin : Rg.Twin
compact_twin = |_, windows| {
	src = windows.get(0) ?? []
	items0 = windows.get(2) ?? []
	cap = items0.len() // 8
	var $count = 0.U64
	var $items = items0
	var $i = 0.U64
	while 8 * $i < src.len() {
		if Words.get(src, 8 * $i) != 0 {
			if $count < cap {
				$items = Words.set(Words.set($items, 8 * $count, Words.get(src, 8 * $i)), 8 * $count + 4, Words.get(src, 8 * $i + 4))
			}
			$count = $count + 1
		}
		$i = $i + 1
	}
	[src, Words.set(windows.get(1) ?? [], 0, $count.to_u32_wrap()), $items]
}

# Append from the counter in the window, in falling slot order (an order a GPU may take).
append_twin : Rg.Twin
append_twin = |_, windows| {
	src = windows.get(0) ?? []
	items0 = windows.get(2) ?? []
	cap = items0.len() // 8
	var $count = Words.get(windows.get(1) ?? [], 0).to_u64()
	var $items = items0
	var $i = src.len() // 8
	while $i > 0 {
		$i = $i - 1
		if Words.get(src, 8 * $i) != 0 {
			if $count < cap {
				$items = Words.set(Words.set($items, 8 * $count, Words.get(src, 8 * $i)), 8 * $count + 4, Words.get(src, 8 * $i + 4))
			}
			$count = $count + 1
		}
	}
	[src, Words.set(windows.get(1) ?? [], 0, $count.to_u32_wrap()), $items]
}

# Sort the kept items by slot.
sort_twin : Rg.Twin
sort_twin = |_, windows| {
	count = windows.get(0) ?? []
	items0 = windows.get(1) ?? []
	n = Words.get(count, 0).to_u64().min(items0.len() // 8)
	var $pairs = []
	var $i = 0.U64
	while $i < n {
		$pairs = $pairs.append((Words.get(items0, 8 * $i), Words.get(items0, 8 * $i + 4)))
		$i = $i + 1
	}
	sorted = $pairs.sort_with(|(_, a), (_, b)| if (a < b) Before else if (a > b) After else Same)
	var $items = items0
	var $j = 0.U64
	for (kind, slot) in sorted {
		$items = Words.set(Words.set($items, 8 * $j, kind), 8 * $j + 4, slot)
		$j = $j + 1
	}
	[count, $items]
}

kernel : List(([Read, ReadWrite, Surface], U32)), Rg.Twin -> Rg.Kernel
kernel = |bindings, twin| {
	gpu: { contract: 1, source: "", entry: "main", workgroup: 4, bindings: bindings.map_with_index(|(access, stride), i| { slot: i.to_u32_wrap(), access, stride }) },
	twin,
}

test_kernels : List(Rg.Kernel)
test_kernels = [
	kernel([(Read, 4), (ReadWrite, 4), (Read, 4)], add_twin),
	kernel([(Read, 4), (ReadWrite, 8)], flag_twin),
	kernel([(Read, 8), (ReadWrite, 4), (ReadWrite, 8)], compact_twin),
	kernel([(Read, 8), (ReadWrite, 4), (ReadWrite, 8)], append_twin),
	kernel([(ReadWrite, 4), (ReadWrite, 8)], sort_twin),
]

spec16 : Rg.Spec
spec16 = {
	capacity: 16,
	streams: [{ stride: 4, doubled: Bool.True }, { stride: 8, doubled: Bool.False }],
	params_windows: 1,
	events: [{ stride: 8, cap: 4, form: PerSlot }],
	reads: [Records({ role: Cur(0), first: 0, count: 16 }), Events(0)],
	latency: Fixed(1),
	max_steps: 4,
	stall_frames: 30,
	tag: 7,
}

add3 : List(Rg.Pass)
add3 = [{ kernel: 0, binds: [Cur(0), Next(0), Params(0)], items: Slots, repeat: 3 }]

per_slot : List(Rg.Pass)
per_slot = [{ kernel: 1, binds: [Cur(0), Fixed(1)], items: Slots, repeat: 1 }, { kernel: 2, binds: [Fixed(1), Count(0), Items(0)], items: Slots, repeat: 1 }]

appended : List(Rg.Pass)
appended = [{ kernel: 1, binds: [Cur(0), Fixed(1)], items: Slots, repeat: 1 }, { kernel: 3, binds: [Fixed(1), Count(0), Items(0)], items: Slots, repeat: 1 }]

Run : { store : Rg.Store(Cpu.Buf), compiled : Rg.Compiled(U32), cpu : Cpu }

run_of : Rg.Spec, List(Rg.Pass) -> Run
run_of = |spec, passes| {
	r = Cpu.start(spec, { kernels: test_kernels, passes }) ?? crash "run_of"
	# Values 0 to 15 in stream 0, and 10 in params window 0.
	cpu0 = r.store.put_range(r.cpu, 0, 0, 16)
	cpu1 = upto(0, 16).fold(cpu0, |c, v| c.u32(v))
	cpu2 : Cpu
	cpu2 = r.store.params(cpu1, 0, 4)
	{ ..r, cpu: cpu2.u32(10) }
}

# One step on the CPU: the gate, then the step and the answers of the frame (`settle`), or not.
one : Run, Bool -> (Run, Late.Gate)
one = |r, settle| {
	(s1, g) = r.store.gate()
	if g == Hold {
		({ ..r, store: s1 }, g)
	} else {
		(s2, cpu) = s1.step(r.compiled, r.cpu)
		if settle {
			(cpu2, arrivals) = cpu.end_frame()
			({ ..r, store: s2.take(arrivals), cpu: cpu2 }, g)
		} else {
			({ ..r, store: s2, cpu }, g)
		}
	}
}

steps : Run, U64, Bool -> (Run, List(Late.Gate))
steps = |r, n, settle| {
	var $r = r
	var $gates = []
	var $i = 0
	while $i < n {
		(r2, g) = one($r, settle)
		$r = r2
		$gates = $gates.append(g)
		$i = $i + 1
	}
	($r, $gates)
}

values_of : Run, U64 -> List(U32)
values_of = |r, step| {
	at = r.store.at_of(step, 0) ?? 0
	upto(0, 16).map(|i| r.store.u32_at(at + 4 * i.to_u64()))
}

# Overflow as 1000 + count; an item as its slot.
events_of : Run, Late.Gate -> List(U32)
events_of = |r, g| {
	(from, to) =
		match g {
			Ready(x) => (x.from, x.to)
			Lost(x) => (x.from, x.to)
			Hold => (1, 0)
		}
	r.store.fold_events(
		1,
		from,
		to,
		[],
		|l, e|
			match e {
				Overflow(o) => l.append(1000 + o.count)
				Item(i) => l.append(r.store.u32_at(i.at + 4))
			},
	)
}

# A pass run 3 times flips the parity 3 times: the answer is the values plus 3 times 10.
expect {
	(r, gates) = steps(run_of(spec16, add3), 2, Bool.True)
	gates == [Ready({ view: 0, from: 1, to: 0 }), Ready({ view: 1, from: 1, to: 1 })] and values_of(r, 1) == upto(30, 46) and r.cpu.faults() == []
}

# The second step goes on from the first one's Cur buffer.
expect {
	(r, _) = steps(run_of(spec16, add3), 3, Bool.True)
	values_of(r, 2) == upto(60, 76) and (r.store.current(0) ?? { buf: { id: 0, len: 0 }, id: 0 }).id == 2
}

# The answers are in the stream buffers too (the Cur buffer after an odd number of flips).
expect {
	(r, _) = steps(run_of(spec16, add3), 1, Bool.True)
	cur = r.store.current(0) ?? { buf: { id: 0, len: 0 }, id: 0 }
	Words.words_of(r.cpu.bytes_of(cur.buf)) == upto(30, 46)
}

# The CPU answers in the same frame, so Fixed(1) never holds when each step settles (L5).
expect {
	(r, gates) = steps(run_of(spec16, add3), 4, Bool.True)
	gates.len() == 4 and !gates.contains(Hold) and r.store.hold_count() == 0 and r.store.next_step() == 5
}

# With no take between steps, the second step holds and the store asks for an arrival turn.
expect {
	(r, gates) = steps(run_of(spec16, add3), 2, Bool.False)
	gates == [Ready({ view: 0, from: 1, to: 0 }), Hold] and r.store.held() and !r.store.can_run() and !r.store.turn(Arrival).held()
}

# Fixed(2): step m reads m - 2.
expect {
	(_, gates) = steps(run_of({ ..spec16, latency: Fixed(2) }, add3), 3, Bool.True)
	gates == [Ready({ view: 0, from: 1, to: 0 }), Ready({ view: 0, from: 1, to: 0 }), Ready({ view: 1, from: 1, to: 1 })]
}

# Per-slot events: 10 events into a cap of 4 give Overflow(10) and the 4 lowest slots.
expect {
	(r, gates) = steps(run_of(spec16, per_slot), 2, Bool.True)
	events_of(r, gates.get(1) ?? Hold) == [1010, 0, 1, 2, 3] and r.cpu.faults() == []
}

# The count is cleared at each step: an Append counter counts again from 0.
expect {
	(r, gates) = steps(run_of({ ..spec16, events: [{ stride: 8, cap: 4, form: Append }] }, appended), 3, Bool.True)
	events_of(r, gates.get(2) ?? Hold) == [1010, 9, 8, 7, 6]
}

# A sorted Append gives the events of the per-slot form.
expect {
	spec = { ..spec16, events: [{ stride: 8, cap: 16, form: AppendSorted }] }
	sorted = appended.append({ kernel: 4, binds: [Count(0), Items(0)], items: Count(1), repeat: 1 })
	(a, ga) = steps(run_of(spec, sorted), 2, Bool.True)
	(b, gb) = steps(run_of(spec, per_slot), 2, Bool.True)
	(c, gc) = steps(run_of(spec, appended), 2, Bool.True)
	x = events_of(a, ga.get(1) ?? Hold)
	x == events_of(b, gb.get(1) ?? Hold) and x == [0, 1, 2, 3, 4, 5, 6, 7, 8, 9] and events_of(c, gc.get(1) ?? Hold) != x
}

# Events of several steps come once each, in step order.
expect {
	(r, gates) = steps(run_of({ ..spec16, latency: WhenReady({ max: 2 }) }, per_slot), 3, Bool.False)
	(cpu, arrivals) = r.cpu.end_frame()
	(_, g) = r.store.take(arrivals).gate()
	events = events_of({ ..r, cpu, store: r.store.take(arrivals) }, g)
	gates == [Ready({ view: 0, from: 1, to: 0 }), Ready({ view: 0, from: 1, to: 0 }), Hold] and g == Ready({ view: 2, from: 1, to: 2 }) and events == [1010, 0, 1, 2, 3, 1010, 0, 1, 2, 3]
}

# An answer record for a step of this store.
record : U32, U64, U32, List(U8) -> Cpu.Arrivals
record = |tag, stamp, status, data| {
	words = (data.len() + 3) // 4
	head = Words.bytes_of([1, (8 + words).to_u32_wrap(), tag, stamp.to_u32_wrap(), 0, 1, 0, status, data.len().to_u32_wrap()])
	Cpu.Arrivals.from_bytes(head.concat(data).concat(List.repeat(0, 4 * words - data.len())))
}

# A refused answer (status 12) is Lost at the next step, with no stall.
expect {
	(r, _) = steps(run_of(spec16, add3), 1, Bool.False)
	(_, g) = r.store.take(record(7, 1, 12, [])).gate()
	g == Lost({ step: 1, view: 0, from: 1, to: 1 })
}

# A record of another length than the answer is a loss.
expect {
	(r, _) = steps(run_of(spec16, add3), 1, Bool.False)
	(_, g) = r.store.take(record(7, 1, 200, [1, 2, 3, 4])).gate()
	g == Lost({ step: 1, view: 0, from: 1, to: 1 })
}

# A record of another store is left for it.
expect {
	(r, _) = steps(run_of(spec16, add3), 1, Bool.False)
	(cpu, arrivals) = r.cpu.end_frame()
	bytes = arrivals.bytes()
	other = Cpu.Arrivals.from_bytes(Words.set(bytes, 8, 8))
	(_, g1) = r.store.take(other).gate()
	(s2, g2) = r.store.take(arrivals).gate()
	g1 == Hold and g2 == Ready({ view: 1, from: 1, to: 1 }) and cpu.faults() == [] and (s2.at_of(1, 0) ?? 1) % 4 == 0
}

# Full answer areas: the step runs with no read, and its answer is lost (Fixed(1), 1 step: 4 areas).
expect {
	r0 = run_of({ ..spec16, max_steps: 1 }, add3)
	var $r = r0
	var $i = 0
	while $i < 5 {
		(s, cpu) = $r.store.step($r.compiled, $r.cpu)
		$r = { ..$r, store: s, cpu }
		$i = $i + 1
	}
	(_, arrivals) = $r.cpu.end_frame()
	$r.store.dropped_count() == 1 and arrivals.fold(0, |n, _| n + 1) == 4
}

# Records that a host refuses do not run, and the executor says why.
expect {
	r = run_of(spec16, add3)
	buf : Cpu.Buf
	buf = { id: 1, len: 64 }
	a = r.cpu.bind_at(1, 0, 4)
	b = r.cpu.write_header(buf, 60, 8).u32(1).u32(2)
	c = r.cpu.u32(5)
	d = r.cpu.copy_buffer(buf, 0, buf, 4, 8)
	e = r.cpu.dispatch_groups(0, { x: 1, y: 1, z: 1 }, 3).bind_at(1, 0, 0).write_header(buf, 0, 4).u32(1)
	(_, f) = r.cpu.read_buffer(buf, 60, 8, { tag: 1, stamp: 1 }).end_frame()
	g = r.cpu.dispatch_groups(0, { x: 1, y: 1, z: 1 }, 3).bind_at(1, 0, 0).bind_at(1, 0, 0).bind_at(9, 0, 4)
	h = r.cpu.write_header(buf, 0, 8).u32(1)
	a.faults().len() == 1 and b.faults().len() == 1 and c.faults().len() == 1 and d.faults().len() == 1 and e.faults().len() == 1 and f.fold([], |l, x| l.append(x.status)) == [9] and g.faults().len() == 1 and h.faults().len() == 1 and r.cpu.faults() == []
}

# WriteBuffer, ClearBuffer, CopyBuffer and ReadBuffer on the executor's bytes.
expect {
	r = run_of(spec16, add3)
	buf : Cpu.Buf
	buf = { id: 3, len: 128 }
	c = r.cpu.write_header(buf, 4, 6).u32(0x04030201).u32(0x0605).clear_buffer(buf, 4, 4).copy_buffer(buf, 8, buf, 32, 4)
	(_, arrivals) = c.read_buffer(buf, 0, 10, { tag: 3, stamp: 0x1_0000_0002 }).end_frame()
	got = arrivals.fold([], |l, x| l.append(x))
	bytes = c.bytes_of(buf)
	bytes.take_first(12) == [0, 0, 0, 0, 0, 0, 0, 0, 5, 6, 0, 0] and bytes.sublist({ start: 32, len: 4 }) == [5, 6, 0, 0] and got == [{ tag: 3, stamp: 0x1_0000_0002, frame: 1, status: 200, at: 36, len: 10 }] and arrivals.u32_at(44) == 0x0605 and c.clear_buffer(buf, 8, 0).bytes_of(buf) == List.repeat(0, 128)
}

# A broken record ends the fold; a list with another contract has no answers.
expect {
	good = record(7, 1, 200, [1, 2, 3, 4])
	bad = Cpu.Arrivals.from_bytes(Words.set(good.bytes(), 4, 3))
	other = Cpu.Arrivals.from_bytes(Words.set(good.bytes(), 0, 2))
	good.fold(0, |n, _| n + 1) == 1 and bad.fold(0, |n, _| n + 1) == 0 and other.fold(0, |n, _| n + 1) == 0 and good.copy_into(36, 4, [9, 9, 9], 1) == [9, 1, 2]
}

# A graph that the checks refuse makes no executor.
expect Cpu.start(spec16, { kernels: test_kernels, passes: [{ kernel: 0, binds: [Next(0), Next(0), Params(0)], items: Slots, repeat: 1 }] }).is_err()

upto : U32, U32 -> List(U32)
upto = |a, b| {
	var $out = []
	var $i = a
	while $i < b {
		$out = $out.append($i)
		$i = $i + 1
	}
	$out
}

# A twin that writes into a Read window changes nothing; the frame of a readback is the frame of its list.
expect {
	scribble = kernel([(Read, 4)], |_, windows| windows.map(|w| List.repeat(9, w.len())))
	r = Cpu.start(spec16, { kernels: [scribble], passes: [{ kernel: 0, binds: [Cur(0)], items: Slots, repeat: 1 }] }) ?? crash "scribble"
	buf : Cpu.Buf
	buf = { id: 1, len: 64 }
	c1 = r.cpu.write_header(buf, 0, 4).u32(5)
	(s, c2) = r.store.step(r.compiled, c1)
	(c3, a1) = c2.end_frame()
	(_, c4) = s.step(r.compiled, c3)
	(_, a2) = c4.end_frame()
	frames = a1.fold([], |l, x| l.append(x.frame)).concat(a2.fold([], |l, x| l.append(x.frame)))
	Words.get(c2.bytes_of(buf), 0) == 5 and frames == [1, 2] and c4.faults() == []
}
