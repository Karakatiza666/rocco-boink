import rbcore.Late
import Words

## GPU stores, streams, roles and graphs (rocconstein GPGPU design 4 and 7.4; plan C11, C13).
##
## A store holds the buffers of one population: streams of fixed records (one record per slot,
## two buffers for a doubled stream), a params buffer of 256-byte windows, event streams, and an
## answer buffer. A graph is the fixed list of passes of one step. A pass names buffers by role
## (`Cur`, `Next`, ...), never directly, so the parity of each doubled stream picks the buffer.
##
## Each fixed step, in this order:
## 1. `turn` at the start of each turn of the frame loop, then `take` of the readbacks.
## 2. `gate`. On `Hold`, stop: this step and the later ones do not run in this turn, and the
##    turn sets `Frame.Out.on_arrival` from `held`. With several stores (or a `Sim`), call
##    `can_run` on all of them before the first `gate`.
## 3. Gameplay reads the answers (`at_of`, `fold_events`) and writes records (`put`, `params`).
## 4. `step`: the passes, then one `ReadBuffer` of the answers with the step as its stamp.
## Put the records of every store before the render records of the frame list, so that a host
## can end the compute submit before the first render pass (host rule R13).
Rg :: [].{

	## `Fixed(k)` or `WhenReady({ max })`, as `rb-core` `Late` (k and max at least 1).
	Latency : Late.Latency

	## Records of `stride` bytes (a multiple of 4), one per slot. A doubled stream has two
	## buffers: a pass reads `Cur` and writes `Next`, and the parity flips after the pass.
	StreamSpec : { stride : U32, doubled : Bool }

	## An event stream: one buffer with the count word at byte 0 and up to `cap` items of
	## `stride` bytes from byte 256 (two windows, `Count` and `Items`). `step` clears the count
	## first. `PerSlot`: a compaction of per-slot records (slot order). `Append`: an atomic
	## counter (any order). `AppendSorted`: `Append`, then a sort by slot.
	EventSpec : { stride : U32, cap : U32, form : [PerSlot, Append, AppendSorted] }

	## A role: a buffer of the store, or a window of one. `Cur(i)` and `Next(i)` are the two
	## buffers of doubled stream i, by parity. `Fixed(i)`: the buffer of a stream that is not
	## doubled. `Params(w)`: bytes `256 w` to `256 w + 255` of the params buffer.
	## `Range`: `count` records of a stream from record `first` (`Cur` when doubled); the byte
	## offset must be a multiple of 256. `Count(e)` and `Items(e)`: the windows of event stream e.
	Role : [
		Cur(U32),
		Next(U32),
		Fixed(U32),
		Params(U32),
		Range({ stream : U32, first : U32, count : U32 }),
		Count(U32),
		Items(U32),
	]

	## What a step reads back: `count` records from `first` of `Cur(i)` or `Fixed(i)`, or a
	## whole event stream (count word and items).
	Read : [Records({ role : Rg.Role, first : U32, count : U32 }), Events(U32)]

	## `capacity`: slots of every stream. `tag`: the tag of the readbacks of this store, below
	## 65536. `max_steps`: that of `Frame.Clock`. `stall_frames`: `Late` gives `Lost` after
	## that many vsync turns of a stall.
	Spec : {
		capacity : U32,
		streams : List(Rg.StreamSpec),
		params_windows : U32,
		events : List(Rg.EventSpec),
		reads : List(Rg.Read),
		latency : Rg.Latency,
		max_steps : U32,
		stall_frames : U32,
		tag : U32,
	}

	## The items of a pass: every slot, a count, or a grid of invocations. The workgroups are
	## `ceil(x / workgroup)` by `y` by `z`.
	Items : [Slots, Count(U32), Grid({ x : U32, y : U32, z : U32 })]

	## `binds`: one role per binding of the kernel, in binding order. `repeat`: the pass runs
	## that many times; the parity flips after each run.
	Pass : { kernel : U32, binds : List(Rg.Role), items : Rg.Items, repeat : U32 }

	## A kernel as `core.Gpu.Kernel`.
	GpuKernel : { contract : U32, source : Str, entry : Str, workgroup : U32, bindings : List(Rg.Binding) }

	## A binding as `core.Gpu.Binding`. `stride`: bytes per item (0: no rule).
	Binding : { slot : U32, access : [Read, ReadWrite, Surface], stride : U32 }

	## The workgroups of one run of a pass and the invocations of one workgroup.
	Dispatch : { groups : { x : U32, y : U32, z : U32 }, workgroup : U32 }

	## The CPU form of a kernel. It gets the windows of the bindings in binding order and gives
	## them back with its `ReadWrite` windows written, at the same lengths. It runs invocations
	## in global id order (`Words.each`).
	Twin : Rg.Dispatch, List(List(U8)) -> List(List(U8))

	Kernel : { gpu : Rg.GpuKernel, twin : Rg.Twin }

	Graph : { kernels : List(Rg.Kernel), passes : List(Rg.Pass) }

	## As `core.Gpu.Limits`.
	Limits : {
		storage_buffers : U32,
		storage_binding : U64,
		buffer : U64,
		storage_offset : U32,
		workgroups : U32,
		invocations : U32,
		workgroup_bytes : U32,
		readback_bytes : U64,
		readback_records : U32,
		indirect : Bool,
		timestamps : Bool,
	}

	## Why a spec or a graph is refused. Pass errors give the pass index, then the entry.
	Problem : [
		Capacity,
		Stride(U32),
		TooManyStreams,
		EventStride(U32),
		EventCap(U32),
		Tag,
		Latency,
		ReadNext(U32),
		ReadRole(U32),
		ReadRange(U32),
		ReadEvents(U32),
		NoKernel(U32),
		Workgroup(U32),
		Bindings(U32),
		TooManyBindings(U32),
		TooManyGroups(U32),
		Role(U32, U32, [NoStream, NotDoubled, Doubled, NoParams, NoEvents, Range]),
		Access(U32, U32),
		UsageScope(U32),
		Window(U32, U32),
		BufferTooLarge(U32),
		ReadbackTooLarge,
		Buffers,
		Pipelines,
	]

	## A slot and its generation. A removed slot gets a new generation when it is taken again.
	Slot : { slot : U32, gen : U32 }

	## One answer of a readback, as `core.Frame.Arrival`.
	Arrival : { tag : U32, stamp : U64, frame : U64, status : U32, at : U64, len : U32 }

	## What `fold_events` gives: `Overflow` first when more than `cap` events happened (the
	## items are then the first `cap`), then each item; `at` is its byte in the answers.
	Event : [Overflow({ step : U64, count : U32 }), Item({ step : U64, index : U32, at : U64 })]

	## The methods of a pen that `step` uses: `core.Encoder` has them, so has `Cpu`.
	e.GpuPen(b, p) :
		where [
			e.dispatch_groups : e, p, { x : U32, y : U32, z : U32 }, U32 -> e,
			e.bind_at : e, U64, U64, U64 -> e,
			e.copy_buffer : e, b, U64, b, U64, U64 -> e,
			e.clear_buffer : e, b, U64, U64 -> e,
			e.read_buffer : e, b, U64, U32, { tag : U32, stamp : U64 } -> e,
		]

	## The method of a pen that `put`, `put_range` and `params` use; the caller then appends
	## the bytes with `u32` and `f32`.
	e.GpuWriter(b) :
		where [
			e.write_header : e, b, U64, U32 -> e,
		]

	## The readbacks of a frame: `core.Frame.Arrivals` and `Cpu.Arrivals` have these methods.
	r.GpuArrivals(s) :
		where [
			r.fold : r, s, (s, Rg.Arrival -> s) -> s,
			r.copy_into : r, U64, U32, List(U8), U64 -> List(U8),
		]

	## The buffer maker of a load task: `core.Gpu` has it.
	g.GpuMaker(b, sf, e) :
		where [
			g.buffer! : g, { size : U64, usage : List([Storage, Uniform, Vertex, Index, CopySrc, CopyDst, Indirect]), owner : [Task, App, Surface(sf)] } => Try(b, e),
		]

	## The pipeline maker of a load task: `core.Gpu` has it.
	g.GpuCompiler(p, e) :
		where [
			g.limits! : g => Try(Rg.Limits, e),
			g.pipeline! : g, Rg.GpuKernel => Try(p, e),
		]

	## The WebGPU default limits.
	default_limits : Rg.Limits
	default_limits = {
		storage_buffers: 8,
		storage_binding: 134217728,
		buffer: 268435456,
		storage_offset: 256,
		workgroups: 65535,
		invocations: 256,
		workgroup_bytes: 16384,
		readback_bytes: 4194304,
		readback_records: 256,
		indirect: Bool.False,
		timestamps: Bool.False,
	}

	## The limits of the CPU executor: as the defaults, with no binding, buffer or readback limit.
	cpu_limits : Rg.Limits
	cpu_limits = {
		..Rg.default_limits,
		storage_buffers: 0xFFFF_FFFF,
		storage_binding: 0xFFFF_FFFF_FFFF_FFFF,
		buffer: 0xFFFF_FFFF_FFFF_FFFF,
		workgroups: 0xFFFF_FFFF,
		invocations: 0xFFFF_FFFF,
		readback_bytes: 0xFFFF_FFFF_FFFF_FFFF,
		readback_records: 0xFFFF_FFFF,
	}

	## The order of an event stream on one adapter (plan C15): `Device` when runs give the same
	## items in the same order, `Loose` when they do not.
	order_of : Rg.EventSpec, U32 -> [Device, Loose]
	order_of = |spec, capacity|
		match spec.form {
			PerSlot => Device
			Append => Loose
			AppendSorted => if (spec.cap >= capacity) Device else Loose
		}

	## The size in bytes of each buffer of a store, in the order that `from_buffers` takes:
	## per stream its buffer (and the second one of a doubled stream), the params buffer when
	## there are windows, each event stream, the answer buffer when there are reads.
	layout : Rg.Spec -> Try(List(U64), Rg.Problem)
	layout = |spec| {
		check_spec(spec)?
		cap = spec.capacity.to_u64()
		var $sizes = []
		for s in spec.streams {
			size = cap * s.stride.to_u64()
			$sizes = $sizes.append(size)
			if s.doubled {
				$sizes = $sizes.append(size)
			}
		}
		if spec.params_windows > 0 {
			$sizes = $sizes.append(256 * spec.params_windows.to_u64())
		}
		for ev in spec.events {
			$sizes = $sizes.append(event_bytes(ev))
		}
		if !spec.reads.is_empty() {
			$sizes = $sizes.append(answer_size(spec))
		}
		Ok($sizes)
	}

	## The bytes of the answer of one step: the reads at sections of a multiple of 256.
	answer_size : Rg.Spec -> U64
	answer_size = |spec| sections_of(spec).fold(0, |_end, s| s.at + s.bytes)

	## The rules of a spec and a graph against the limits of a device (CMDS 8.5, R3 to R7).
	check : Rg.Spec, Rg.Graph, Rg.Limits -> Try({}, Rg.Problem)
	check = |spec, graph, limits| {
		sizes = layout(spec)?
		var $i = 0
		for size in sizes {
			if size > limits.buffer {
				return Err(BufferTooLarge($i))
			}
			$i = $i + 1
		}
		if !spec.reads.is_empty() and (answer_size(spec) * spec.max_steps.to_u64() > limits.readback_bytes or spec.max_steps > limits.readback_records) {
			return Err(ReadbackTooLarge)
		}
		var $k = 0
		for kernel in graph.kernels {
			wg = kernel.gpu.workgroup
			if wg == 0 or wg > limits.invocations {
				return Err(Workgroup($k))
			}
			$k = $k + 1
		}
		var $p = 0
		for pass in graph.passes {
			check_pass(spec, graph, limits, pass, $p)?
			$p = $p + 1
		}
		Ok({})
	}

	## A graph ready to walk on this store, with one pipeline per kernel (in kernel order).
	compile : Rg.Store(b), Rg.Graph, Rg.Limits, List(p) -> Try(Rg.Compiled(p), Rg.Problem)
	compile = |store, graph, limits, pipes| {
		spec = store.spec
		check(spec, graph, limits)?
		if pipes.len() != graph.kernels.len() {
			return Err(Pipelines)
		}
		var $plans = List.with_capacity(graph.passes.len())
		for pass in graph.passes {
			kernel = graph.kernels.get(pass.kernel.to_u64())
			pipe = pipes.get(pass.kernel.to_u64())
			match (kernel, pipe) {
				(Ok(k), Ok(pp)) => {
					var $binds = List.with_capacity(pass.binds.len())
					var $flips = 0
					for role in pass.binds {
						match window_of(spec, role) {
							Ok(w) => {
								ids = store.ids
								pair = store.streams.get(w.stream) ?? { a: w.buf, b: w.buf, stride: 0, doubled: Bool.False }
								(a, bb) = if (w.side == fixed_side) (w.buf, w.buf) else (pair.a, pair.b)
								bit = (1.U64).shl_wrap(w.stream.to_u8_wrap())
								if w.side == next_side {
									$flips = $flips.bitwise_or(bit)
								}
								$binds = $binds.append({ side: w.side, bit, a: ids.get(a) ?? 0, b: ids.get(bb) ?? 0, offset: w.offset, size: w.size })
							}
							Err(_) => {}
						}
					}
					$plans = $plans.append({ pipe: pp, groups: groups_of(spec, pass.items, k.gpu.workgroup), n: pass.binds.len().to_u32_wrap(), binds: $binds, repeat: pass.repeat, flips: $flips })
				}
				_ => {}
			}
		}
		Ok({ plans: $plans })
	}

	## The store of `spec` on buffers that a load task made in the order of `layout`.
	from_buffers : Rg.Spec, List({ buf : b, id : U64 }) -> Try(Rg.Store(b), Rg.Problem)
	from_buffers = |spec, made| {
		sizes = layout(spec)?
		if made.len() != sizes.len() {
			return Err(Buffers)
		}
		late = Late.new({ latency: spec.latency, max_steps: spec.max_steps, stall_frames: spec.stall_frames }) ?? return Err(Latency)
		var $at = 0
		var $streams = List.with_capacity(spec.streams.len())
		for s in spec.streams {
			second = if (s.doubled) $at + 1 else $at
			$streams = $streams.append({ a: $at, b: second, stride: s.stride.to_u64(), doubled: s.doubled })
			$at = second + 1
		}
		params_buf = $at
		if spec.params_windows > 0 {
			$at = $at + 1
		}
		var $events = List.with_capacity(spec.events.len())
		for ev in spec.events {
			$events = $events.append({ buf: $at, stride: ev.stride.to_u64(), cap: ev.cap.to_u64() })
			$at = $at + 1
		}
		out = $at
		size = answer_size(spec)
		Ok({
			spec,
			bufs: made.map(|m| m.buf),
			ids: made.map(|m| m.id),
			streams: $streams,
			params_buf,
			events: $events,
			out,
			sections: sections_of(spec).map(|s| place(s, $streams, $events)),
			out_size: size,
			parity: 0,
			live: List.repeat(0, spec.capacity.to_u64()),
			gens: List.repeat(0, spec.capacity.to_u64()),
			low: 0,
			alive: 0,
			next: 1,
			late,
			area: List.repeat(0, late.capacity() * size),
			dropped: 0,
		})
	}

	## Load task: make the buffers of `spec` (owner `App`) and the store. `id` gives the
	## handle of a buffer (`|b| b.id` for `core.GpuDevice.Buffer`).
	new! : g, Rg.Spec, (b -> U64) => Try(Rg.Store(b), [Refused(Rg.Problem), Failed(e)])
		where [g.GpuMaker(b, sf, e)]
	new! = |gpu, spec, id| {
		sizes = match layout(spec) {
			Ok(s) => s
			Err(p) => return Err(Refused(p))
		}
		var $made = List.with_capacity(sizes.len())
		for size in sizes {
			match gpu.buffer!({ size, usage: [Storage, Vertex, CopySrc, CopyDst], owner: App }) {
				Ok(buf) => {
					$made = $made.append({ buf, id: id(buf) })
				}
				Err(e) => return Err(Failed(e))
			}
		}
		match from_buffers(spec, $made) {
			Ok(store) => Ok(store)
			Err(p) => Err(Refused(p))
		}
	}

	## Load task: check the graph against the limits of the device, then make one pipeline per
	## kernel. A refused graph makes no pipeline.
	compile! : g, Rg.Store(b), Rg.Graph => Try(Rg.Compiled(p), [Refused(Rg.Problem), Failed(e)])
		where [g.GpuCompiler(p, e)]
	compile! = |gpu, store, graph| {
		limits = match gpu.limits!() {
			Ok(l) => l
			Err(e) => return Err(Failed(e))
		}
		match check(store.spec, graph, limits) {
			Ok({}) => {}
			Err(p) => return Err(Refused(p))
		}
		var $pipes = List.with_capacity(graph.kernels.len())
		for kernel in graph.kernels {
			match gpu.pipeline!(kernel.gpu) {
				Ok(pipe) => {
					$pipes = $pipes.append(pipe)
				}
				Err(e) => return Err(Failed(e))
			}
		}
		match compile(store, graph, limits, $pipes) {
			Ok(c) => Ok(c)
			Err(p) => Err(Refused(p))
		}
	}

	## A graph walked on one store: per pass its pipeline, workgroups and windows.
	Compiled(p) :: {
		plans : List({ pipe : p, groups : { x : U32, y : U32, z : U32 }, n : U32, binds : List({ side : U8, bit : U64, a : U64, b : U64, offset : U64, size : U64 }), repeat : U32, flips : U64 }),
	}.{

		## The dispatch records of one step.
		dispatches : Rg.Compiled(p) -> U64
		dispatches = |c| c.plans.fold(0, |n, plan| n + plan.repeat.to_u64())
	}

	## The buffers, slots, parity and answers of one population.
	Store(b) :: {
		spec : Rg.Spec,
		bufs : List(b),
		ids : List(U64),
		streams : List({ a : U64, b : U64, stride : U64, doubled : Bool }),
		params_buf : U64,
		events : List({ buf : U64, stride : U64, cap : U64 }),
		out : U64,
		sections : List({ events : Bool, side : U8, bit : U64, a : U64, b : U64, src : U64, bytes : U64, at : U64, cap : U64, stride : U64 }),
		out_size : U64,
		parity : U64,
		live : List(U8),
		gens : List(U32),
		low : U64,
		alive : U64,
		next : U64,
		late : Late,
		area : List(U8),
		dropped : U64,
	}.{

		## Take the lowest free slot; its generation goes up by 1.
		spawn : Rg.Store(b) -> (Rg.Store(b), Try(Rg.Slot, [Full]))
		spawn = |store| {
			var $i = store.low
			while $i < store.live.len() and (store.live.get($i) ?? 1) != 0 {
				$i = $i + 1
			}
			i = $i
			{ spec, bufs, ids, streams, params_buf, events, out, sections, out_size, parity, live, gens, low: _, alive, next, late, area, dropped } = store
			if i >= live.len() {
				({ spec, bufs, ids, streams, params_buf, events, out, sections, out_size, parity, live, gens, low: i, alive, next, late, area, dropped }, Err(Full))
			} else {
				gen = (gens.get(i) ?? 0) + 1
				live2 = poke(live, i, 1)
				gens2 = poke(gens, i, gen)
				({ spec, bufs, ids, streams, params_buf, events, out, sections, out_size, parity, live: live2, gens: gens2, low: i + 1, alive: alive + 1, next, late, area, dropped }, Ok({ slot: i.to_u32_wrap(), gen }))
			}
		}

		## Free a slot. A slot of an older generation changes nothing.
		remove : Rg.Store(b), Rg.Slot -> Rg.Store(b)
		remove = |store, s| {
			i = s.slot.to_u64()
			if store.is_live(s) {
				{ spec, bufs, ids, streams, params_buf, events, out, sections, out_size, parity, live, gens, low, alive, next, late, area, dropped } = store
				live2 = poke(live, i, 0)
				{ spec, bufs, ids, streams, params_buf, events, out, sections, out_size, parity, live: live2, gens, low: if (i < low) i else low, alive: alive - 1, next, late, area, dropped }
			} else {
				store
			}
		}

		## True when the slot is taken and of this generation.
		is_live : Rg.Store(b), Rg.Slot -> Bool
		is_live = |store, s| {
			i = s.slot.to_u64()
			(store.live.get(i) ?? 0) == 1 and (store.gens.get(i) ?? 0) == s.gen
		}

		## The slots that are taken.
		alive_count : Rg.Store(b) -> U64
		alive_count = |store| store.alive

		## The step that the next `step` seals (from 1).
		next_step : Rg.Store(b) -> U64
		next_step = |store| store.next

		## The buffer of stream i that the next pass reads (`Cur`), and its handle: what a draw
		## reads after the step.
		current : Rg.Store(b), U32 -> Try({ buf : b, id : U64 }, [NoStream])
		current = |store, stream| {
			index = store.cur_index(stream.to_u64())
			match (store.bufs.get(index), store.ids.get(index)) {
				(Ok(buf), Ok(id)) => Ok({ buf, id })
				_ => Err(NoStream)
			}
		}

		## The handles of every buffer, in the order of `layout`.
		handles : Rg.Store(b) -> List(U64)
		handles = |store| store.ids

		## A `WriteBuffer` header for the record of `slot` in stream i (in its `Cur` buffer). The
		## caller appends `stride` bytes. A stream or slot that does not exist gives no header.
		put : Rg.Store(b), e, U32, U32 -> e where [e.GpuWriter(b)]
		put = |store, pen, stream, slot| store.put_range(pen, stream, slot, 1)

		## A `WriteBuffer` header for `count` records of stream i from record `first`.
		put_range : Rg.Store(b), e, U32, U32, U32 -> e where [e.GpuWriter(b)]
		put_range = |store, pen, stream, first, count| {
			i = stream.to_u64()
			match store.streams.get(i) {
				Ok(s) =>
					if count == 0 or first.to_u64() + count.to_u64() > store.spec.capacity.to_u64() {
						pen
					} else {
						match store.bufs.get(store.cur_index(i)) {
							Ok(buf) => pen.write_header(buf, first.to_u64() * s.stride, (count.to_u64() * s.stride).to_u32_wrap())
							Err(_) => pen
						}
					}
				Err(_) => pen
			}
		}

		## A `WriteBuffer` header for `count` bytes (at most 256) at the start of params window w.
		params : Rg.Store(b), e, U32, U32 -> e where [e.GpuWriter(b)]
		params = |store, pen, window, count|
			if window >= store.spec.params_windows {
				pen
			} else {
				match store.bufs.get(store.params_buf) {
					Ok(buf) => pen.write_header(buf, 256 * window.to_u64(), count.min(256))
					Err(_) => pen
				}
			}

		## Seal the next step: clear the count of each event stream, walk the passes, then copy
		## each read into its section of the answer buffer and read that buffer with one
		## `ReadBuffer` (tag of the spec, stamp = the step). If the answer areas are full, the
		## step runs with no read; its answer is then lost (`dropped_count`).
		step : Rg.Store(b), Rg.Compiled(p), e -> (Rg.Store(b), e) where [e.GpuPen(b, p)]
		step = |store, compiled, pen| {
			var $pen = pen
			for ev in store.events {
				$pen =
					match store.bufs.get(ev.buf) {
						Ok(buf) => $pen.clear_buffer(buf, 0, 4)
						Err(_) => $pen
					}
			}
			var $parity = store.parity
			for plan in compiled.plans {
				var $r = 0
				while $r < plan.repeat {
					$pen = $pen.dispatch_groups(plan.pipe, plan.groups, plan.n)
					for w in plan.binds {
						$pen = $pen.bind_at(id_at(w, $parity), w.offset, w.size)
					}
					$parity = $parity.bitwise_xor(plan.flips)
					$r = $r + 1
				}
			}
			{ spec, bufs, ids, streams, params_buf, events, out, sections, out_size, parity: _, live, gens, low, alive, next: stamp, late, area, dropped } = store
			if sections.is_empty() {
				({ spec, bufs, ids, streams, params_buf, events, out, sections, out_size, parity: $parity, live, gens, low, alive, next: stamp + 1, late, area, dropped }, $pen)
			} else {
				match late.ask(stamp) {
					Ok(late2) => {
						match bufs.get(out) {
							Ok(target) => {
								for x in sections {
									src = if (x.side == cur_side and $parity.bitwise_and(x.bit) != 0) x.b else x.a
									$pen =
										match bufs.get(src) {
											Ok(from) => $pen.copy_buffer(from, x.src, target, x.at, x.bytes)
											Err(_) => $pen
										}
								}
								$pen = $pen.read_buffer(target, 0, out_size.to_u32_wrap(), { tag: spec.tag, stamp })
							}
							Err(_) => {}
						}
						({ spec, bufs, ids, streams, params_buf, events, out, sections, out_size, parity: $parity, live, gens, low, alive, next: stamp + 1, late: late2, area, dropped }, $pen)
					}
					Err(_) => ({ spec, bufs, ids, streams, params_buf, events, out, sections, out_size, parity: $parity, live, gens, low, alive, next: stamp + 1, late, area, dropped: dropped + 1 }, $pen)
				}
			}
		}

		## Steps whose answer was not asked because the answer areas were full.
		dropped_count : Rg.Store(b) -> U64
		dropped_count = |store| store.dropped

		## Start a turn of the frame loop (`Late.turn`).
		turn : Rg.Store(b), [Vsync, Arrival] -> Rg.Store(b)
		turn = |store, kind| {
			{ spec, bufs, ids, streams, params_buf, events, out, sections, out_size, parity, live, gens, low, alive, next, late, area, dropped } = store
			{ spec, bufs, ids, streams, params_buf, events, out, sections, out_size, parity, live, gens, low, alive, next, late: late.turn(kind), area, dropped }
		}

		## Copy the answers of this store (its tag) into their areas, in place. A record of
		## another length than the answer is a loss.
		take : Rg.Store(b), r -> Rg.Store(b) where [r.GpuArrivals(Rg.Store(b))]
		take = |store, arrivals|
			if store.sections.is_empty() {
				store
			} else {
				arrivals.fold(
					store,
					|st, a| {
						{ spec, bufs, ids, streams, params_buf, events, out, sections, out_size, parity, live, gens, low, alive, next, late, area, dropped } = st
						if a.tag != spec.tag {
							{ spec, bufs, ids, streams, params_buf, events, out, sections, out_size, parity, live, gens, low, alive, next, late, area, dropped }
						} else {
							status = if (a.status == Late.status_done and a.len.to_u64() != out_size) 0 else a.status
							(late2, kept) = late.arrive(a.stamp, status)
							match kept {
								Keep(slot) => { spec, bufs, ids, streams, params_buf, events, out, sections, out_size, parity, live, gens, low, alive, next, late: late2, area: arrivals.copy_into(a.at, a.len, area, slot * out_size), dropped }
								Drop => { spec, bufs, ids, streams, params_buf, events, out, sections, out_size, parity, live, gens, low, alive, next, late: late2, area, dropped }
							}
						}
					},
				)
			}

		## True when `gate` does not hold. Changes nothing. A store with no reads never holds.
		can_run : Rg.Store(b) -> Bool
		can_run = |store| store.sections.is_empty() or store.late.can_run(store.next)

		## The gate of the next step (`Late.gate`). A store with no reads is always `Ready`.
		gate : Rg.Store(b) -> (Rg.Store(b), Late.Gate)
		gate = |store|
			if store.sections.is_empty() {
				(store, Ready({ view: 0, from: 1, to: 0 }))
			} else {
				{ spec, bufs, ids, streams, params_buf, events, out, sections, out_size, parity, live, gens, low, alive, next, late, area, dropped } = store
				(late2, g) = late.gate(next)
				({ spec, bufs, ids, streams, params_buf, events, out, sections, out_size, parity, live, gens, low, alive, next, late: late2, area, dropped }, g)
			}

		## A step held in this turn: set `Frame.Out.on_arrival`.
		held : Rg.Store(b) -> Bool
		held = |store| store.late.held()

		## Holds of vsync turns.
		hold_count : Rg.Store(b) -> U64
		hold_count = |store| store.late.hold_count()

		## Steps that ran in an arrival turn.
		late_count : Rg.Store(b) -> U64
		late_count = |store| store.late.late_count()

		## True when the answer of `step` is in its area.
		arrived : Rg.Store(b), U64 -> Bool
		arrived = |store, s| !store.sections.is_empty() and store.late.arrived(s)

		## The byte of read r of the answer of `step` (for `u32_at`, `f32_at`).
		at_of : Rg.Store(b), U64, U32 -> Try(U64, [Missing])
		at_of = |store, s, read|
			match store.sections.get(read.to_u64()) {
				Ok(sec) => if (store.arrived(s)) Ok(store.late.slot_of(s) * store.out_size + sec.at) else Err(Missing)
				Err(_) => Err(Missing)
			}

		## The word at byte `at` of the answers.
		u32_at : Rg.Store(b), U64 -> U32
		u32_at = |store, at| Words.get(store.area, at)

		## The number with the bits of the word at byte `at` of the answers.
		f32_at : Rg.Store(b), U64 -> F32
		f32_at = |store, at| Words.get_f32(store.area, at)

		## The events of read r (an `Events` read) of the steps `from` to `to` that arrived, in
		## step order, then item order. Use the `from` and `to` of the gate.
		fold_events : Rg.Store(b), U32, U64, U64, a, (a, Rg.Event -> a) -> a
		fold_events = |store, read, from, to, init, f|
			match store.sections.get(read.to_u64()) {
				Ok(sec) =>
					if !sec.events {
						init
					} else {
						var $acc = init
						var $s = from
						while $s <= to {
							if store.arrived($s) {
								base = store.late.slot_of($s) * store.out_size + sec.at
								count = Words.get(store.area, base)
								n = if (count.to_u64() > sec.cap) sec.cap else count.to_u64()
								if count.to_u64() > sec.cap {
									$acc = f($acc, Overflow({ step: $s, count }))
								}
								var $i = 0
								while $i < n {
									$acc = f($acc, Item({ step: $s, index: $i.to_u32_wrap(), at: base + 256 + $i * sec.stride }))
									$i = $i + 1
								}
							}
							$s = $s + 1
						}
						$acc
					}
				Err(_) => init
			}

		# The index in `bufs` of the `Cur` buffer of stream i.
		cur_index : Rg.Store(b), U64 -> U64
		cur_index = |store, i|
			match store.streams.get(i) {
				Ok(s) => if (s.doubled and store.parity.bitwise_and((1.U64).shl_wrap(i.to_u8_wrap())) != 0) s.b else s.a
				Err(_) => store.bufs.len()
			}
	}
}

fixed_side : U8
fixed_side = 0

cur_side : U8
cur_side = 1

next_side : U8
next_side = 2

# `list` with `v` at `i`; past the end it is left out. `list.set(i, v) ?? list` would keep a
# second reference to the list, so that every write copied the whole list.
poke : List(a), U64, a -> List(a)
poke = |list, i, v|
	if i < list.len() {
		list.set(i, v) ?? []
	} else {
		list
	}

# The handle that a window binds under this parity.
id_at : { side : U8, bit : U64, a : U64, b : U64, offset : U64, size : U64 }, U64 -> U64
id_at = |w, parity| {
	flipped = parity.bitwise_and(w.bit) != 0
	if w.side == cur_side {
		if (flipped) w.b else w.a
	} else if w.side == next_side {
		if (flipped) w.a else w.b
	} else {
		w.a
	}
}

event_bytes : Rg.EventSpec -> U64
event_bytes = |ev| 256 + ev.cap.to_u64() * ev.stride.to_u64()

up256 : U64 -> U64
up256 = |n| (n + 255) // 256 * 256

check_spec : Rg.Spec -> Try({}, Rg.Problem)
check_spec = |spec| {
	if spec.capacity == 0 {
		return Err(Capacity)
	}
	if spec.streams.len() > 64 {
		return Err(TooManyStreams)
	}
	var $i = 0
	for s in spec.streams {
		if s.stride == 0 or s.stride % 4 != 0 {
			return Err(Stride($i))
		}
		$i = $i + 1
	}
	var $e = 0
	for ev in spec.events {
		if ev.stride == 0 or ev.stride % 4 != 0 {
			return Err(EventStride($e))
		}
		if ev.cap == 0 {
			return Err(EventCap($e))
		}
		$e = $e + 1
	}
	if spec.tag > 0xFFFF {
		return Err(Tag)
	}
	if Late.new({ latency: spec.latency, max_steps: spec.max_steps, stall_frames: spec.stall_frames }).is_err() {
		return Err(Latency)
	}
	var $r = 0
	for read in spec.reads {
		check_read(spec, read, $r)?
		$r = $r + 1
	}
	Ok({})
}

check_read : Rg.Spec, Rg.Read, U32 -> Try({}, Rg.Problem)
check_read = |spec, read, r|
	match read {
		Events(e) => if (e.to_u64() < spec.events.len()) Ok({}) else Err(ReadEvents(r))
		Records({ role, first, count }) => {
			stream =
				match role {
					Cur(i) => Ok((i, Bool.True))
					Fixed(i) => Ok((i, Bool.False))
					Next(_) => Err(ReadNext(r))
					_ => Err(ReadRole(r))
				}?
			(i, doubled) = stream
			match spec.streams.get(i.to_u64()) {
				Ok(s) =>
					if s.doubled != doubled {
						Err(ReadRole(r))
					} else if count == 0 or first.to_u64() + count.to_u64() > spec.capacity.to_u64() {
						Err(ReadRange(r))
					} else {
						Ok({})
					}
				Err(_) => Err(ReadRole(r))
			}
		}
	}

# The reads of a spec at their sections (spec checked). `a` and `b`: the stream index or the
# event index, placed on buffers by `place`.
sections_of : Rg.Spec -> List({ events : Bool, side : U8, bit : U64, a : U64, b : U64, src : U64, bytes : U64, at : U64, cap : U64, stride : U64 })
sections_of = |spec| {
	var $out = List.with_capacity(spec.reads.len())
	var $end = 0
	for read in spec.reads {
		at = up256($end)
		item =
			match read {
				Events(e) => {
					ev = spec.events.get(e.to_u64()) ?? { stride: 4, cap: 1, form: PerSlot }
					{ events: Bool.True, side: fixed_side, bit: 0, a: e.to_u64(), b: e.to_u64(), src: 0, bytes: event_bytes(ev), at, cap: ev.cap.to_u64(), stride: ev.stride.to_u64() }
				}
				Records({ role, first, count }) => {
					(i, side) =
						match role {
							Cur(n) => (n, cur_side)
							Fixed(n) => (n, fixed_side)
							Next(n) => (n, cur_side)
							_ => (0, fixed_side)
						}
					stride = (spec.streams.get(i.to_u64()) ?? { stride: 4, doubled: Bool.False }).stride.to_u64()
					{ events: Bool.False, side, bit: (1.U64).shl_wrap(i.to_u8_wrap()), a: i.to_u64(), b: i.to_u64(), src: first.to_u64() * stride, bytes: count.to_u64() * stride, at, cap: 0, stride }
				}
			}
		$out = $out.append(item)
		$end = at + item.bytes
	}
	$out
}

# A section with buffer indexes in place of the stream or event index.
place : { events : Bool, side : U8, bit : U64, a : U64, b : U64, src : U64, bytes : U64, at : U64, cap : U64, stride : U64 }, List({ a : U64, b : U64, stride : U64, doubled : Bool }), List({ buf : U64, stride : U64, cap : U64 }) -> { events : Bool, side : U8, bit : U64, a : U64, b : U64, src : U64, bytes : U64, at : U64, cap : U64, stride : U64 }
place = |s, streams, events|
	if s.events {
		buf = (events.get(s.a) ?? { buf: 0, stride: 0, cap: 0 }).buf
		{ ..s, a: buf, b: buf }
	} else {
		pair = streams.get(s.a) ?? { a: 0, b: 0, stride: 0, doubled: Bool.False }
		{ ..s, a: pair.a, b: pair.b }
	}

# The window of a role: a buffer key for the usage rule, the side, the stream, and the bytes.
window_of : Rg.Spec, Rg.Role -> Try({ key : U64, side : U8, stream : U64, buf : U64, offset : U64, size : U64 }, [NoStream, NotDoubled, Doubled, NoParams, NoEvents, Range])
window_of = |spec, role| {
	cap = spec.capacity.to_u64()
	stream = |i| spec.streams.get(i.to_u64()) ?? { stride: 0, doubled: Bool.False }
	known = |i| i.to_u64() < spec.streams.len()
	# The buffer index of stream i, of the params buffer and of event e (as `layout` orders them).
	stream_buf = |i| spec.streams.take_first(i.to_u64()).fold(0, |n, s| n + (if (s.doubled) 2 else 1))
	params_buf = stream_buf(spec.streams.len().to_u32_wrap())
	event_buf = |e| params_buf + (if (spec.params_windows > 0) 1 else 0) + e.to_u64()
	match role {
		Cur(i) | Next(i) =>
			if !known(i) {
				Err(NoStream)
			} else if !stream(i).doubled {
				Err(NotDoubled)
			} else {
				side = match role {
					Next(_) => next_side
					_ => cur_side
				}
				Ok({ key: 4 * i.to_u64() + (if (side == next_side) 1 else 0), side, stream: i.to_u64(), buf: stream_buf(i), offset: 0, size: cap * stream(i).stride.to_u64() })
			}
		Fixed(i) =>
			if !known(i) {
				Err(NoStream)
			} else if stream(i).doubled {
				Err(Doubled)
			} else {
				Ok({ key: 4 * i.to_u64(), side: fixed_side, stream: i.to_u64(), buf: stream_buf(i), offset: 0, size: cap * stream(i).stride.to_u64() })
			}
		Range({ stream: i, first, count }) =>
			if !known(i) {
				Err(NoStream)
			} else if count == 0 or first.to_u64() + count.to_u64() > cap {
				Err(Range)
			} else {
				s = stream(i)
				Ok({ key: 4 * i.to_u64(), side: if (s.doubled) cur_side else fixed_side, stream: i.to_u64(), buf: stream_buf(i), offset: first.to_u64() * s.stride.to_u64(), size: count.to_u64() * s.stride.to_u64() })
			}
		Params(w) =>
			if w >= spec.params_windows {
				Err(NoParams)
			} else {
				Ok({ key: 0x100_0000_0000, side: fixed_side, stream: 64, buf: params_buf, offset: 256 * w.to_u64(), size: 256 })
			}
		Count(e) | Items(e) =>
			match spec.events.get(e.to_u64()) {
				Ok(ev) => {
					(offset, size) = match role {
						Count(_) => (0, 4)
						_ => (256, ev.cap.to_u64() * ev.stride.to_u64())
					}
					Ok({ key: 0x200_0000_0000 + e.to_u64(), side: fixed_side, stream: 64, buf: event_buf(e), offset, size })
				}
				Err(_) => Err(NoEvents)
			}
	}
}

groups_of : Rg.Spec, Rg.Items, U32 -> { x : U32, y : U32, z : U32 }
groups_of = |spec, items, workgroup| {
	wg = if (workgroup == 0) 1 else workgroup
	match items {
		Slots => { x: (spec.capacity + wg - 1) // wg, y: 1, z: 1 }
		Count(n) => { x: ((n.to_u64() + wg.to_u64() - 1) // wg.to_u64()).to_u32_wrap(), y: 1, z: 1 }
		Grid(g) => { x: ((g.x.to_u64() + wg.to_u64() - 1) // wg.to_u64()).to_u32_wrap(), y: g.y, z: g.z }
	}
}

check_pass : Rg.Spec, Rg.Graph, Rg.Limits, Rg.Pass, U32 -> Try({}, Rg.Problem)
check_pass = |spec, graph, limits, pass, p| {
	kernel = graph.kernels.get(pass.kernel.to_u64()) ?? return Err(NoKernel(p))
	bindings = kernel.gpu.bindings
	if pass.binds.len() > limits.storage_buffers.to_u64() {
		return Err(TooManyBindings(p))
	}
	if pass.binds.len() != bindings.len() {
		return Err(Bindings(p))
	}
	g = groups_of(spec, pass.items, kernel.gpu.workgroup)
	if g.x > limits.workgroups or g.y > limits.workgroups or g.z > limits.workgroups {
		return Err(TooManyGroups(p))
	}
	var $seen = List.with_capacity(pass.binds.len())
	var $j = 0
	for role in pass.binds {
		w =
			match window_of(spec, role) {
				Ok(x) => x
				Err(why) => return Err(Role(p, $j, why))
			}
		binding = bindings.get($j.to_u64()) ?? { slot: 0, access: Surface, stride: 0 }
		writes =
			match binding.access {
				Surface => return Err(Access(p, $j))
				Read => Bool.False
				ReadWrite => Bool.True
			}
		if w.side == next_side and !writes {
			return Err(Access(p, $j))
		}
		if w.offset % limits.storage_offset.to_u64() != 0 or w.size > limits.storage_binding or (binding.stride != 0 and w.size % binding.stride.to_u64() != 0) {
			return Err(Window(p, $j))
		}
		for (key, other) in $seen {
			if key == w.key and other != writes {
				return Err(UsageScope(p))
			}
		}
		$seen = $seen.append((w.key, writes))
		$j = $j + 1
	}
	Ok({})
}

# ------------------------------------------------------------ tests: the words of a walk

# A pen that keeps the words of `core.Encoder` records (buffers are their handles).
Rec :: { words : List(U32) }.{
	w : Rec, List(U32) -> Rec
	w = |r, ws| { words: r.words.concat(ws) }

	dispatch_groups : Rec, U32, { x : U32, y : U32, z : U32 }, U32 -> Rec
	dispatch_groups = |r, p, g, n| r.w([0x0205 + 65536 * (6 + 5 * n), p, g.x, g.y, g.z, n])

	bind_at : Rec, U64, U64, U64 -> Rec
	bind_at = |r, id, offset, size| r.w([id.to_u32_wrap(), offset.to_u32_wrap(), offset.shr_zf_wrap(32).to_u32_wrap(), size.to_u32_wrap(), size.shr_zf_wrap(32).to_u32_wrap()])

	copy_buffer : Rec, U64, U64, U64, U64, U64 -> Rec
	copy_buffer = |r, s, so, t, to, n| r.w([0x0009_0206, s.to_u32_wrap(), so.to_u32_wrap(), 0, t.to_u32_wrap(), to.to_u32_wrap(), 0, n.to_u32_wrap(), 0])

	clear_buffer : Rec, U64, U64, U64 -> Rec
	clear_buffer = |r, b, o, n| r.w([0x0006_0207, b.to_u32_wrap(), o.to_u32_wrap(), 0, n.to_u32_wrap(), 0])

	read_buffer : Rec, U64, U64, U32, { tag : U32, stamp : U64 } -> Rec
	read_buffer = |r, b, o, n, read| r.w([0x0008_0208, b.to_u32_wrap(), o.to_u32_wrap(), 0, n, read.tag, read.stamp.to_u32_wrap(), 0])

	write_header : Rec, U64, U64, U32 -> Rec
	write_header = |r, b, o, n| r.w([0x0201 + 65536 * (5 + (n + 3) // 4), b.to_u32_wrap(), o.to_u32_wrap(), 0, n])
}

rec : Rec
rec = { words: [] }

kernel_of : List([Read, ReadWrite, Surface]) -> Rg.Kernel
kernel_of = |access| {
	gpu: { contract: 1, source: "", entry: "main", workgroup: 64, bindings: access.map_with_index(|a, i| { slot: i.to_u32_wrap(), access: a, stride: 4 }) },
	twin: |_, windows| windows,
}

spec0 : Rg.Spec
spec0 = {
	capacity: 128,
	streams: [{ stride: 8, doubled: Bool.True }, { stride: 4, doubled: Bool.False }],
	params_windows: 2,
	events: [{ stride: 8, cap: 4, form: PerSlot }],
	reads: [Records({ role: Cur(0), first: 32, count: 2 }), Events(0)],
	latency: Fixed(1),
	max_steps: 4,
	stall_frames: 30,
	tag: 5,
}

# Buffers 0 and 1: stream 0; 2: stream 1; 3: params; 4: events; 5: answers. Handle = 10 + index.
store_of : Rg.Spec -> Rg.Store(U64)
store_of = |spec| {
	sizes = Rg.layout(spec) ?? []
	Rg.from_buffers(spec, sizes.map_with_index(|_, i| { buf: 10 + i, id: 10 + i })) ?? crash "store_of"
}

graph_of : List(Rg.Pass) -> Rg.Graph
graph_of = |passes| { kernels: [kernel_of([Read, ReadWrite]), kernel_of([Read, ReadWrite, ReadWrite]), kernel_of([Read, Read])], passes }

pass_of : U32, List(Rg.Role) -> Rg.Pass
pass_of = |kernel, binds| { kernel, binds, items: Slots, repeat: 1 }

refusal : Rg.Spec, List(Rg.Pass) -> Rg.Problem
refusal = |spec, passes|
	match Rg.check(spec, graph_of(passes), Rg.default_limits) {
		Ok(_) => Capacity
		Err(p) => p
	}

ok : Rg.Spec, List(Rg.Pass) -> Bool
ok = |spec, passes| Rg.check(spec, graph_of(passes), Rg.default_limits).is_ok()

walk : Rg.Store(U64), List(Rg.Pass) -> (Rg.Store(U64), List(U32))
walk = |store, passes| {
	compiled = Rg.compile(store, graph_of(passes), Rg.default_limits, [100, 101, 102]) ?? crash "walk"
	(s, r) = store.step(compiled, rec)
	(s, r.words)
}

# Sizes: 2 x 128 x 8, 128 x 4, 2 x 256, 256 + 4 x 8, and the answers: 16 bytes, then the
# events at 256.
expect Rg.layout(spec0) == Ok([1024, 1024, 512, 512, 288, 544])

expect Rg.answer_size(spec0) == 544

expect Rg.answer_size({ ..spec0, reads: [] }) == 0 and Rg.layout({ ..spec0, reads: [], params_windows: 0, events: [] }) == Ok([1024, 1024, 512])

# A step: clear the event count, the pass with the C13 windows, copy each read, one read.
expect {
	(_, words) = walk(store_of(spec0), [pass_of(1, [Cur(0), Next(0), Count(0)]), pass_of(0, [Params(1), Items(0)])])
	words
		== [
			0x0006_0207,
			14,
			0,
			0,
			4,
			0,
			0x0015_0205,
			101,
			2,
			1,
			1,
			3,
			10,
			0,
			0,
			1024,
			0,
			11,
			0,
			0,
			1024,
			0,
			14,
			0,
			0,
			4,
			0,
			0x0010_0205,
			100,
			2,
			1,
			1,
			2,
			13,
			256,
			0,
			256,
			0,
			14,
			256,
			0,
			32,
			0,
			0x0009_0206,
			11,
			256,
			0,
			15,
			0,
			0,
			16,
			0,
			0x0009_0206,
			14,
			0,
			0,
			15,
			256,
			0,
			288,
			0,
			0x0008_0208,
			15,
			0,
			0,
			544,
			5,
			1,
			0,
		]
}

# The parity flips after each run of a pass that writes Next, and the reads take Cur.
expect {
	(s, words) = walk(store_of({ ..spec0, reads: [Records({ role: Cur(0), first: 0, count: 1 })], events: [] }), [{ kernel: 0, binds: [Cur(0), Next(0)], items: Count(1), repeat: 3 }])
	ids = words.keep_if(|x| x == 10 or x == 11)
	ids == [10, 11, 11, 10, 10, 11, 11] and s.parity == 1 and (s.current(0) ?? { buf: 0, id: 0 }).id == 11
}

# A pass that only reads a doubled stream does not flip it.
expect {
	(s, _) = walk(store_of(spec0), [pass_of(2, [Cur(0), Fixed(1)])])
	s.parity == 0
}

# Two steps: stamps 1 and 2, and the parity goes on from the last step.
expect {
	store = store_of({ ..spec0, events: [], reads: [Records({ role: Cur(0), first: 0, count: 1 })] })
	(s1, w1) = walk(store, [pass_of(0, [Cur(0), Next(0)])])
	(s2, w2) = walk(s1, [pass_of(0, [Cur(0), Next(0)])])
	w1.take_last(3) == [5, 1, 0] and w2.take_last(3) == [5, 2, 0] and w2.contains(11) and s2.parity == 0 and s2.next_step() == 3
}

# Workgroups: slots, a count and a grid, rounded up to workgroups of 64.
expect groups_of(spec0, Slots, 64) == { x: 2, y: 1, z: 1 } and groups_of(spec0, Count(65), 64) == { x: 2, y: 1, z: 1 } and groups_of(spec0, Grid({ x: 65, y: 3, z: 2 }), 64) == { x: 2, y: 3, z: 2 }

# A range window of a doubled stream is in its Cur buffer.
expect {
	(_, words) = walk(store_of(spec0), [pass_of(2, [Range({ stream: 0, first: 64, count: 32 }), Fixed(1)])])
	words.drop_first(12).take_first(5) == [10, 512, 0, 256, 0]
}

# A store with no reads: no read, and the gate never holds.
expect {
	(s, words) = walk(store_of({ ..spec0, reads: [] }), [pass_of(0, [Cur(0), Next(0)])])
	(_, g) = s.gate()
	!words.contains(0x0008_0208) and g == Ready({ view: 0, from: 1, to: 0 }) and s.can_run()
}

# The checks of a graph, each from a small graph.
expect ok(spec0, [pass_of(0, [Cur(0), Next(0)]), pass_of(1, [Fixed(1), Count(0), Items(0)])])

expect refusal(spec0, [pass_of(3, [])]) == NoKernel(0)

expect refusal(spec0, [pass_of(0, [Cur(0)])]) == Bindings(0)

expect refusal(spec0, [pass_of(0, [Cur(0), Next(0)]), pass_of(0, [Fixed(1), Fixed(1), Fixed(1), Fixed(1), Fixed(1), Fixed(1), Fixed(1), Fixed(1), Fixed(1)])]) == TooManyBindings(1)

expect refusal(spec0, [{ kernel: 0, binds: [Cur(0), Next(0)], items: Count(64 * 65536), repeat: 1 }]) == TooManyGroups(0)

expect ok(spec0, [{ kernel: 0, binds: [Cur(0), Next(0)], items: Count(64 * 65535), repeat: 1 }])

expect refusal(spec0, [pass_of(0, [Cur(2), Next(0)])]) == Role(0, 0, NoStream)

expect refusal(spec0, [pass_of(0, [Cur(1), Next(0)])]) == Role(0, 0, NotDoubled)

expect refusal(spec0, [pass_of(0, [Fixed(1), Next(1)])]) == Role(0, 1, NotDoubled)

expect refusal(spec0, [pass_of(0, [Fixed(0), Next(0)])]) == Role(0, 0, Doubled)

expect refusal(spec0, [pass_of(0, [Params(2), Next(0)])]) == Role(0, 0, NoParams)

expect refusal(spec0, [pass_of(0, [Count(1), Next(0)])]) == Role(0, 0, NoEvents)

expect refusal(spec0, [pass_of(0, [Range({ stream: 1, first: 100, count: 29 }), Next(0)])]) == Role(0, 0, Range)

expect refusal(spec0, [pass_of(0, [Range({ stream: 1, first: 0, count: 0 }), Next(0)])]) == Role(0, 0, Range)

expect ok(spec0, [pass_of(0, [Range({ stream: 1, first: 64, count: 64 }), Next(0)])])

# Next needs ReadWrite; no Surface binding.
expect refusal(spec0, [pass_of(0, [Next(0), Cur(0)])]) == Access(0, 0)

expect Rg.check(spec0, { kernels: [kernel_of([Surface, ReadWrite])], passes: [pass_of(0, [Fixed(1), Next(0)])] }, Rg.default_limits) == Err(Access(0, 0))

# R6: one buffer read and written in one pass is refused; two written windows are not.
expect refusal(spec0, [pass_of(0, [Fixed(1), Fixed(1)])]) == UsageScope(0)

expect refusal(spec0, [pass_of(0, [Cur(0), Range({ stream: 0, first: 32, count: 32 })])]) == UsageScope(0)

expect ok(spec0, [pass_of(1, [Fixed(1), Count(0), Items(0)])])

expect ok(spec0, [pass_of(1, [Cur(0), Next(0), Next(0)])])

expect refusal(spec0, [pass_of(1, [Count(0), Items(0), Fixed(1)])]) == UsageScope(0)

# R5: a window at an offset that is not a multiple of 256; a size that is not a multiple of
# the stride; a window above the binding limit.
expect refusal(spec0, [pass_of(0, [Range({ stream: 0, first: 1, count: 8 }), Next(0)])]) == Window(0, 0)

expect Rg.check(spec0, { kernels: [{ ..kernel_of([Read, ReadWrite]), gpu: { contract: 1, source: "", entry: "main", workgroup: 64, bindings: [{ slot: 0, access: Read, stride: 12 }, { slot: 1, access: ReadWrite, stride: 4 }] } }], passes: [pass_of(0, [Fixed(1), Next(0)])] }, Rg.default_limits) == Err(Window(0, 0))

expect Rg.check(spec0, graph_of([pass_of(0, [Fixed(1), Next(0)])]), { ..Rg.default_limits, storage_binding: 512 }) == Err(Window(0, 1))

expect Rg.check(spec0, graph_of([pass_of(0, [Fixed(1), Next(0)])]), { ..Rg.default_limits, storage_binding: 1024 }).is_ok()

expect Rg.check(spec0, { kernels: [{ ..kernel_of([Read, ReadWrite]), gpu: { contract: 1, source: "", entry: "main", workgroup: 0, bindings: [] } }], passes: [] }, Rg.default_limits) == Err(Workgroup(0))

expect Rg.check(spec0, { kernels: [{ ..kernel_of([Read, ReadWrite]), gpu: { contract: 1, source: "", entry: "main", workgroup: 512, bindings: [] } }], passes: [] }, Rg.default_limits) == Err(Workgroup(0))

expect Rg.check(spec0, graph_of([]), { ..Rg.default_limits, buffer: 1023 }) == Err(BufferTooLarge(0))

expect Rg.check(spec0, graph_of([]), { ..Rg.default_limits, buffer: 1024 }).is_ok()

# The answers of max_steps steps must fit the readback limits.
expect Rg.check(spec0, graph_of([]), { ..Rg.default_limits, readback_bytes: 544 * 4 }).is_ok()

expect Rg.check(spec0, graph_of([]), { ..Rg.default_limits, readback_bytes: 544 * 4 - 1 }) == Err(ReadbackTooLarge)

expect Rg.check(spec0, graph_of([]), { ..Rg.default_limits, readback_records: 3 }) == Err(ReadbackTooLarge)

expect Rg.check({ ..spec0, reads: [] }, graph_of([]), { ..Rg.default_limits, readback_bytes: 0 }).is_ok()

# The checks of a spec.
expect Rg.layout({ ..spec0, capacity: 0 }) == Err(Capacity)

expect Rg.layout({ ..spec0, streams: [{ stride: 6, doubled: Bool.False }] }) == Err(Stride(0))

expect Rg.layout({ ..spec0, streams: List.repeat({ stride: 4, doubled: Bool.False }, 65) }) == Err(TooManyStreams)

expect Rg.layout({ ..spec0, events: [{ stride: 8, cap: 4, form: PerSlot }, { stride: 0, cap: 4, form: PerSlot }] }) == Err(EventStride(1))

expect Rg.layout({ ..spec0, events: [{ stride: 8, cap: 0, form: Append }] }) == Err(EventCap(0))

expect Rg.layout({ ..spec0, tag: 65536 }) == Err(Tag)

expect Rg.layout({ ..spec0, latency: Fixed(0) }) == Err(Latency)

expect Rg.layout({ ..spec0, reads: [Records({ role: Next(0), first: 0, count: 1 })] }) == Err(ReadNext(0))

expect Rg.layout({ ..spec0, reads: [Events(0), Records({ role: Params(0), first: 0, count: 1 })] }) == Err(ReadRole(1))

expect Rg.layout({ ..spec0, reads: [Records({ role: Fixed(0), first: 0, count: 1 })] }) == Err(ReadRole(0))

expect Rg.layout({ ..spec0, reads: [Records({ role: Cur(1), first: 0, count: 1 })] }) == Err(ReadRole(0))

expect Rg.layout({ ..spec0, reads: [Records({ role: Fixed(1), first: 120, count: 9 })] }) == Err(ReadRange(0))

expect Rg.layout({ ..spec0, reads: [Records({ role: Fixed(1), first: 120, count: 8 })] }).is_ok()

expect Rg.layout({ ..spec0, reads: [Events(1)] }) == Err(ReadEvents(0))

expect Rg.from_buffers(spec0, [{ buf: 1, id: 1 }]).is_err()

expect Rg.compile(store_of(spec0), graph_of([]), Rg.default_limits, [1, 2]).is_err()

# Slots: the lowest free one, a new generation after a remove; a stale handle changes nothing.
expect {
	s0 = store_of({ ..spec0, capacity: 3, reads: [Events(0)] })
	(s1, a) = s0.spawn()
	(s2, b) = s1.spawn()
	(s3, c) = s2.spawn()
	(s4, d) = s3.spawn()
	s5 = s4.remove({ slot: 1, gen: 1 }).remove({ slot: 1, gen: 1 })
	(s6, e) = s5.spawn()
	s7 = s6.remove({ slot: 1, gen: 1 })
	a == Ok({ slot: 0, gen: 1 }) and b == Ok({ slot: 1, gen: 1 }) and c == Ok({ slot: 2, gen: 1 }) and d == Err(Full) and e == Ok({ slot: 1, gen: 2 }) and s5.alive_count() == 2 and s7.alive_count() == 3 and s7.is_live({ slot: 1, gen: 2 }) and !s7.is_live({ slot: 1, gen: 1 })
}

expect {
	s0 = store_of({ ..spec0, capacity: 4, reads: [Events(0)] })
	(s1, _) = s0.spawn()
	(s2, _) = s1.spawn()
	(s3, _) = s2.spawn()
	(s4, _) = s3.remove({ slot: 2, gen: 1 }).remove({ slot: 0, gen: 1 }).spawn()
	(_, next) = s4.spawn()
	next == Ok({ slot: 2, gen: 2 })
}

# put, put_range and params: WriteBuffer headers in the Cur buffer of the stream.
expect store_of(spec0).put(rec, 0, 3).words == [0x0007_0201, 10, 24, 0, 8]

expect store_of(spec0).put_range(rec, 1, 4, 3).words == [0x0008_0201, 12, 16, 0, 12]

expect {
	(s, _) = walk(store_of(spec0), [pass_of(0, [Cur(0), Next(0)])])
	s.put(rec, 0, 0).words == [0x0007_0201, 11, 0, 0, 8]
}

expect store_of(spec0).put(rec, 2, 0).words == [] and store_of(spec0).put(rec, 0, 128).words == [] and store_of(spec0).put_range(rec, 1, 120, 9).words == []

expect store_of(spec0).put_range(rec, 1, 120, 8).words == [0x000D_0201, 12, 480, 0, 32]

expect store_of(spec0).params(rec, 1, 300).words == [0x0045_0201, 13, 256, 0, 256] and store_of(spec0).params(rec, 2, 4).words == []

# The order of an event stream (plan C15).
expect Rg.order_of({ stride: 8, cap: 4, form: PerSlot }, 100) == Device and Rg.order_of({ stride: 8, cap: 4, form: Append }, 100) == Loose and Rg.order_of({ stride: 8, cap: 100, form: AppendSorted }, 100) == Device and Rg.order_of({ stride: 8, cap: 99, form: AppendSorted }, 100) == Loose
