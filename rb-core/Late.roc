## The latency rules for answers that come later: physics results from a Worker or the GPU, and
## `rb-gpu` readbacks. `Late` holds no bytes and does no IO. It keeps which step has an answer,
## and says for gameplay step m which answer to read, or that the step holds.
##
## Use, for each turn of the frame loop:
## 1. `turn(Vsync)` or `turn(Arrival)`.
## 2. `arrive(step, status)` for each answer that came. `Keep(slot)`: copy its bytes to the
##    caller's area `slot` (`capacity` areas, allocated once).
## 3. For each owed step m: `gate(m)`. On `Hold`, stop: m and the later steps do not run in this
##    turn. Else run m, then `ask(m)` when the answer for m is asked.
##
## Steps count from 1. Step 0 is the state before the first answer.
##
## A `Late` holds no list: what it knows of each asked step is one bit in each of three masks.
## A list here was copied at each write when a caller's code still had a reference to the old
## queue, which the compiler does in ordinary loops.
##
## With several queues, call `can_run(m)` on each before the first `gate(m)`, so that no queue
## gives out events of a step that another queue holds.
Late :: {
	latency : Late.Latency,
	stall_frames : U32,
	cap : U64,
	top : U64,
	known : U128,
	here : U128,
	lost : U128,
	asked : U64,
	done : U64,
	view : U64,
	waiting : U64,
	stalled : U32,
	held_now : Bool,
	arrival_turn : Bool,
	holds : U64,
	lates : U64,
}.{

	## `Fixed(k)`: step m reads the answer of step m - k, on every host.
	## `WhenReady({ max })`: step m reads the newest answer that arrived, at most `max` steps old.
	Latency : [Fixed(U32), WhenReady({ max : U32 })]

	## `view`: the step of the newest answer to read (0: the start state).
	## `from` to `to`: the steps whose events this step folds, in order (empty when from > to);
	## skip a step for which `arrived` is False.
	## `Lost`: the answer of `step` does not come; the gameplay step runs.
	Gate : [
		Ready({ view : U64, from : U64, to : U64 }),
		Lost({ step : U64, view : U64, from : U64, to : U64 }),
		Hold,
	]

	## The status of a readback record that carries its bytes; every other status is a loss.
	status_done : U32
	status_done = 200

	default_stall_frames : U32
	default_stall_frames = 30

	## One queue for one answer stream. `max_steps` is that of `Frame.Clock`. `k` and `max`
	## must be 1 or more, and `k` (or `max`) + 2 + `max_steps` at most 127. A stall of more than `stall_frames` vsync turns gives `Lost`.
	new : { latency : Late.Latency, max_steps : U32, stall_frames : U32 } -> Try(Late, [InvalidLatency])
	new = |{ latency, max_steps, stall_frames }| {
		lag = lag_of(latency)
		base = lag.to_u64() + 2 + max_steps.to_u64()
		if lag == 0 or base > max_slots {
			Err(InvalidLatency)
		} else {
			cap =
				match latency {
					Fixed(_) => base
					WhenReady(_) => {
						ring = (8 * max_steps.to_u64()).min(max_slots)
						if (ring > base) ring else base
					}
				}
			Ok({
				latency,
				stall_frames,
				cap,
				top: 0,
				known: 0,
				here: 0,
				lost: 0,
				asked: 0,
				done: 0,
				view: 0,
				waiting: 0,
				stalled: 0,
				held_now: False,
				arrival_turn: False,
				holds: 0,
				lates: 0,
			})
		}
	}

	## The number of byte areas the caller needs.
	capacity : Late -> U64
	capacity = |late| late.cap

	## Start a turn. Only vsync turns count the frames of a stall.
	turn : Late, [Vsync, Arrival] -> Late
	turn = |late, kind| {
		arrival_turn = kind == Arrival
		stalled = if (!arrival_turn and late.waiting != 0) late.stalled + 1 else late.stalled
		{ ..late, stalled, held_now: False, arrival_turn }
	}

	## The answer of `step` is asked (at its seal). Steps go up. `Full`: its area still holds an
	## answer that no gate gave out.
	ask : Late, U64 -> Try(Late, [Full, Stale])
	ask = |late, step|
		if step <= late.asked {
			Err(Stale)
		} else {
			# Bit i of a mask is step `top - i`, so the masks move up to the new step.
			shift = step - late.top
			# The older steps of the same area: `cap`, 2 `cap`, ... steps before.
			var $older = 0.U128
			var $unread = False
			var $i = late.cap
			while $i < window {
				bit = bit_at($i)
				$older = $older.bitwise_or(bit)
				if step > late.done + $i and any_of(shl(late.known, shift), bit) {
					$unread = True
				}
				$i = $i + late.cap
			}
			if $unread {
				Err(Full)
			} else {
				keep = $older.bitwise_xor(all_bits)
				known = shl(late.known, shift).bitwise_and(keep).bitwise_or(1)
				here = shl(late.here, shift).bitwise_and(keep)
				lost = shl(late.lost, shift).bitwise_and(keep)
				Ok({ ..late, top: step, known, here, lost, asked: step })
			}
		}

	## A record for `step` came, with its status. `Keep(slot)`: copy the bytes to area `slot`.
	## `Drop`: a loss, or a record that no gate waits for.
	arrive : Late, U64, U32 -> (Late, [Keep(U64), Drop])
	arrive = |late, step, status| {
		bit = late.bit_of(step)
		if step > late.done and late.pending(bit) {
			if status == status_done {
				({ ..late, here: late.here.bitwise_or(bit) }, Keep(step % late.cap))
			} else {
				({ ..late, lost: late.lost.bitwise_or(bit) }, Drop)
			}
		} else {
			(late, Drop)
		}
	}

	## True when the bytes of `step` are in its area.
	arrived : Late, U64 -> Bool
	arrived = |late, step| any_of(late.here, late.bit_of(step))

	## The area of `step`.
	slot_of : Late, U64 -> U64
	slot_of = |late, step| step % late.cap

	## True when `gate(m)` does not hold. Changes nothing.
	can_run : Late, U64 -> Bool
	can_run = |late, m| late.settled_upto() >= late.need_of(m) or late.stalled > late.stall_frames

	## The gate of gameplay step `m`. It never waits.
	gate : Late, U64 -> (Late, Late.Gate)
	gate = |late, m| {
		fixed =
			match late.latency {
				Fixed(_) => True
				WhenReady(_) => False
			}
		late.pass(late.need_of(m), fixed)
	}

	# The gate of a step that cannot run without the answer of `need`. `exact`: it reads that
	# answer (or a newer one that a gate gave out), not the newest.
	pass : Late, U64, Bool -> (Late, Late.Gate)
	pass = |before, need, exact| {
		# The stall ran out: the answers that the step waits for are lost. An answer that
		# came in this turn is already in its area, so it is not lost.
		late = if (before.settled_upto() < need and before.stalled > before.stall_frames) before.give_up(need) else before
		settled = late.settled_upto()
		if settled < need {
			holds = if (late.arrival_turn) late.holds else late.holds + 1
			({ ..late, waiting: need, held_now: True, holds }, Hold)
		} else {
			to = if (!exact) settled else if (need > late.done) need else late.done
			from = late.done + 1
			var $view = late.view
			var $s = from
			while $s <= to {
				if late.arrived($s) {
					$view = $s
				}
				$s = $s + 1
			}
			missing = if (exact) need > 0 and !late.arrived(need) else need > $view
			result = if (missing) Lost({ step: need, view: $view, from, to }) else Ready({ view: $view, from, to })
			lates = if (late.arrival_turn) late.lates + 1 else late.lates
			({ ..late, done: to, view: $view, waiting: 0, stalled: 0, lates }, result)
		}
	}

	## True when `gate_view(v)` does not hold.
	can_run_view : Late, U64 -> Bool
	can_run_view = |late, v| late.settled_upto() >= v or late.stalled > late.stall_frames

	## `gate` of a replay: the step reads the answer of step `v`, as the recorded run did, and
	## folds the events up to it. It holds until that answer is there.
	gate_view : Late, U64 -> (Late, Late.Gate)
	gate_view = |late, v| late.pass(v, True)

	## A step held in this turn: the frame asks for an arrival turn (`on_arrival`).
	held : Late -> Bool
	held = |late| late.held_now

	## Holds of vsync turns.
	hold_count : Late -> U64
	hold_count = |late| late.holds

	## Steps that ran in an arrival turn.
	late_count : Late -> U64
	late_count = |late| late.lates

	# Every pending answer of a step at or below `need` is lost.
	give_up : Late, U64 -> Late
	give_up = |late, need| {
		# The bits of the steps up to `need`: from `top - need` up.
		upto = if (need >= late.top) all_bits else shl(all_bits, late.top - need)
		open = late.known.bitwise_and(late.here.bitwise_or(late.lost).bitwise_xor(all_bits))
		# A step that was never asked has no bit: it is lost too.
		{ ..late, lost: late.lost.bitwise_or(open.bitwise_and(upto)), asked: late.asked.max(need) }
	}

	# The bit of `step` in the masks, or 0 when they do not reach it.
	bit_of : Late, U64 -> U128
	bit_of = |late, step| if (step > late.top) 0 else bit_at(late.top - step)

	# True when the step of `bit` was asked and has no answer and no loss.
	pending : Late, U128 -> Bool
	pending = |late, bit| any_of(late.known, bit) and !any_of(late.here.bitwise_or(late.lost), bit)

	# The step whose answer step m cannot run without (0: none).
	need_of : Late, U64 -> U64
	need_of = |late, m| {
		lag = lag_of(late.latency).to_u64()
		if (m > lag) m - lag else 0
	}

	# The highest step with no pending answer at or below it. A step that was never asked
	# (below `asked`) counts as settled: its answer never comes.
	settled_upto : Late -> U64
	settled_upto = |late| {
		var $s = late.done
		var $open = True
		while $open and $s < late.asked {
			next = $s + 1
			if late.pending(late.bit_of(next)) {
				$open = False
			} else {
				$s = next
			}
		}
		$s
	}
}

# The steps that the masks reach.
window : U64
window = 128

# The most areas of a queue: one less than `window`, so that `ask` sees the step that used the
# area before (`cap` steps before).
max_slots : U64
max_slots = 127

all_bits : U128
all_bits = U128.highest

# `bits` moved up by `n`; past the masks nothing is left.
shl : U128, U64 -> U128
shl = |bits, n| if (n < window) bits.shl_wrap(n.to_u8_wrap()) else 0

bit_at : U64 -> U128
bit_at = |i| shl(1, i)

any_of : U128, U128 -> Bool
any_of = |mask, bit| mask.bitwise_and(bit) != 0

lag_of : Late.Latency -> U32
lag_of = |latency|
	match latency {
		Fixed(k) => k
		WhenReady({ max }) => max
	}

# Tests: a frame loop with a synthetic source.

## `delay`: an answer arrives that many vsync frames after its ask (0: in the next arrival turn).
## `never` steps get no answer; `refused` steps get status 12 at the normal delay.
Source : { delay : U64, never : List(U64), refused : List(U64) }

## `owed` steps per frame; `arrivals`: the host runs arrival turns after a turn that held.
Loop : { per_frame : U64, frames : U64, arrivals : Bool }

## What one gameplay step got, and in which frame.
Seen : { m : U64, frame : U64, arrival : Bool, gate : Late.Gate }

Run : { late : Late, next : U64, owed : U64, flight : List((U64, U64)), log : List(Seen) }

src : U64 -> Source
src = |delay| { delay, never: [], refused: [] }

queue : Late.Latency, U32 -> Late
queue = |latency, stall_frames| Late.new({ latency, max_steps: 4, stall_frames }) ?? crash "latency"

## Give the answers that are due at `frame` (`all`: an arrival turn gives the delay 0 ones).
deliver : Run, Source, U64, Bool -> Run
deliver = |run, source, frame, arrival| {
	var $late = run.late
	var $left = []
	for (step, due) in run.flight {
		if due < frame or (due == frame and (!arrival or source.delay == 0)) {
			status = if (source.refused.contains(step)) 12 else Late.status_done
			(l, _) = $late.arrive(step, status)
			$late = l
		} else {
			$left = $left.append((step, due))
		}
	}
	{ ..run, late: $late, flight: $left }
}

## Run the owed steps until one holds.
steps_of : Run, Source, U64, Bool -> Run
steps_of = |run, source, frame, arrival| {
	var $r = run
	var $open = True
	while $open and $r.owed > 0 {
		(l1, g) = $r.late.gate($r.next)
		if g == Hold {
			$r = { ..$r, late: l1 }
			$open = False
		} else {
			m = $r.next
			l2 = l1.ask(m) ?? crash "ask"
			flight = if (source.never.contains(m)) $r.flight else $r.flight.append((m, frame + source.delay))
			$r = { late: l2, next: m + 1, owed: $r.owed - 1, flight, log: $r.log.append({ m, frame, arrival, gate: g }) }
		}
	}
	$r
}

play : Late, Source, Loop -> Run
play = |late, source, loop| {
	var $r = { late, next: 1, owed: 0, flight: [], log: [] }
	var $f = 1
	while $f <= loop.frames {
		$r = { ..$r, late: $r.late.turn(Vsync), owed: $r.owed + loop.per_frame }
		$r = deliver($r, source, $f, False)
		$r = steps_of($r, source, $f, False)
		var $more = loop.arrivals
		while $more and $r.late.held() {
			before = $r.next
			$r = { ..$r, late: $r.late.turn(Arrival) }
			$r = deliver($r, source, $f, True)
			$r = steps_of($r, source, $f, True)
			$more = $r.next > before
		}
		$f = $f + 1
	}
	$r
}

views : Run -> List(U64)
views = |run|
	run.log.map(
		|s|
			match s.gate {
				Ready(r) => r.view
				Lost(r) => r.view
				Hold => 0
			},
	)

frames_of : Run -> List(U64)
frames_of = |run| run.log.map(|s| s.frame)

lost_of : Run -> List((U64, U64, U64))
lost_of = |run|
	run.log.fold(
		[],
		|acc, s|
			match s.gate {
				Lost(r) => acc.append((s.m, r.step, s.frame))
				_ => acc
			},
	)

## Every step whose events the gameplay steps fold, in the order they fold them.
events_of : Run -> List(U64)
events_of = |run|
	run.log.fold(
		[],
		|acc, s| {
			(from, to) =
				match s.gate {
					Ready(r) => (r.from, r.to)
					Lost(r) => (r.from, r.to)
					Hold => (1, 0)
				}
			var $acc = acc
			var $n = from
			while $n <= to {
				$acc = $acc.append($n)
				$n = $n + 1
			}
			$acc
		},
	)

one : U64 -> Loop
one = |frames| { per_frame: 1, frames, arrivals: False }

# Fixed(0) and WhenReady(max 0) are refused; k of 3 is allowed here.
expect Late.new({ latency: Fixed(0), max_steps: 4, stall_frames: 30 }).is_err()
expect Late.new({ latency: WhenReady({ max: 0 }), max_steps: 4, stall_frames: 30 }).is_err()
expect Late.new({ latency: Fixed(3), max_steps: 4, stall_frames: 30 }).is_ok()

# Area counts: k + 2 + max_steps, and 8 * max_steps.
expect queue(Fixed(2), 30).capacity() == 8
expect queue(WhenReady({ max: 2 }), 30).capacity() == 32

# Fixed(1): step m reads m - 1.
expect {
	r = play(queue(Fixed(1), 30), src(1), one(5))
	views(r) == [0, 1, 2, 3, 4] and frames_of(r) == [1, 2, 3, 4, 5] and events_of(r) == [1, 2, 3, 4] and r.late.hold_count() == 0
}

# Fixed(2): step m reads m - 2, never a newer one.
expect {
	r = play(queue(Fixed(2), 30), src(1), one(5))
	views(r) == [0, 0, 1, 2, 3] and r.late.hold_count() == 0
}

# Fixed(1) with a late answer stalls; the views do not change.
expect {
	r = play(queue(Fixed(1), 30), src(3), one(10))
	views(r) == [0, 1, 2, 3] and frames_of(r) == [1, 4, 7, 10] and lost_of(r) == []
}

# Each stall counts from 0: three stalls of 2 frames stay below a limit of 3.
expect {
	r = play(queue(Fixed(1), 3), src(3), one(10))
	lost_of(r) == [] and frames_of(r) == [1, 4, 7, 10]
}

# Fixed(2) with a late answer stalls too.
expect {
	r = play(queue(Fixed(2), 30), src(3), one(8))
	views(r) == [0, 0, 1, 2, 3, 4] and frames_of(r) == [1, 2, 4, 5, 7, 8]
}

# An answer that never comes gives Lost after stall_frames: held in frames 3 to 6, Lost in 7.
expect {
	r = play(queue(Fixed(1), 3), { delay: 1, never: [2], refused: [] }, one(8))
	lost_of(r) == [(3, 2, 7)] and frames_of(r) == [1, 2, 7, 8] and views(r) == [0, 1, 1, 3]
}

# The default stall_frames is 30: the stall starts in frame 2 and ends with Lost in frame 33.
expect {
	source = { delay: 1, never: [1], refused: [] }
	a = play(queue(Fixed(1), Late.default_stall_frames), source, one(32))
	b = play(queue(Fixed(1), Late.default_stall_frames), source, one(33))
	lost_of(a) == [] and a.late.hold_count() == 31 and lost_of(b) == [(2, 1, 33)]
}

# An answer that comes in the turn where the stall runs out is still read.
expect {
	r = play(queue(Fixed(1), 3), src(5), one(6))
	lost_of(r) == [] and frames_of(r) == [1, 6]
}

# A stall that ran out loses the pending answers only, not a newer one that arrived.
expect {
	late = queue(WhenReady({ max: 1 }), 0)
	l1 = late.ask(1) ?? crash "ask"
	l2 = l1.ask(2) ?? crash "ask"
	(a, _) = l2.arrive(2, 200)
	(b, g1) = a.gate(3)
	(_, g2) = b.turn(Vsync).gate(3)
	g1 == Hold and g2 == Ready({ view: 2, from: 1, to: 2 })
}

# A refused answer (status 12) gives Lost at step n + k, with no stall.
expect {
	r = play(queue(Fixed(1), 30), { delay: 1, never: [], refused: [2] }, one(5))
	lost_of(r) == [(3, 2, 3)] and views(r) == [0, 1, 1, 3, 4] and r.late.hold_count() == 0
}

# Fixed(2): a refused answer is Lost at step n + 2.
expect {
	r = play(queue(Fixed(2), 30), { delay: 1, never: [], refused: [2] }, one(5))
	lost_of(r) == [(4, 2, 4)] and views(r) == [0, 0, 1, 1, 3]
}

# WhenReady gives the newest answer and folds the events of skipped steps once, in order.
expect {
	late = queue(WhenReady({ max: 3 }), 30)
	l1 = late.ask(1) ?? crash "ask"
	l2 = l1.ask(2) ?? crash "ask"
	l3 = l2.ask(3) ?? crash "ask"
	(a1, _) = l3.arrive(1, 200)
	(a2, _) = a1.arrive(2, 200)
	(a3, _) = a2.arrive(3, 200)
	(l4, g) = a3.gate(4)
	(_, again) = (l4.ask(4) ?? crash "ask").gate(5)
	g == Ready({ view: 3, from: 1, to: 3 }) and again == Ready({ view: 3, from: 4, to: 3 })
}

# WhenReady through the loop: a delay of 2 frames with max 2 never holds.
expect {
	r = play(queue(WhenReady({ max: 2 }), 30), src(2), one(6))
	views(r) == [0, 0, 1, 2, 3, 4] and events_of(r) == [1, 2, 3, 4] and r.late.hold_count() == 0
}

# WhenReady holds when the newest answer is more than max steps old.
expect {
	r = play(queue(WhenReady({ max: 1 }), 30), src(3), one(7))
	views(r) == [0, 1, 2] and frames_of(r) == [1, 4, 7]
}

# WhenReady: answers out of order are held back until the older one is there.
expect {
	late = queue(WhenReady({ max: 2 }), 30)
	l1 = late.ask(1) ?? crash "ask"
	l2 = l1.ask(2) ?? crash "ask"
	(a1, _) = l2.arrive(2, 200)
	(b, g1) = a1.gate(3)
	(c, _) = b.arrive(1, 200)
	(_, g2) = c.gate(3)
	g1 == Hold and g2 == Ready({ view: 2, from: 1, to: 2 })
}

# WhenReady: a lost answer does not block, and the events before it still come.
expect {
	late = queue(WhenReady({ max: 1 }), 30)
	l1 = late.ask(1) ?? crash "ask"
	l2 = l1.ask(2) ?? crash "ask"
	(a1, _) = l2.arrive(1, 200)
	(a2, _) = a1.arrive(2, 11)
	(_, g) = a2.gate(3)
	g == Lost({ step: 2, view: 1, from: 1, to: 2 })
}

# WhenReady: an answer that never comes gives Lost after stall_frames.
expect {
	r = play(queue(WhenReady({ max: 1 }), 3), { delay: 1, never: [1], refused: [] }, one(6))
	lost_of(r) == [(2, 1, 6)]
}

# 3 steps per frame, Fixed(1), no arrival turns: the later steps stall (L4).
expect {
	r = play(queue(Fixed(1), 30), src(1), { per_frame: 3, frames: 3, arrivals: False })
	frames_of(r) == [1, 2, 3] and views(r) == [0, 1, 2] and r.late.hold_count() == 3
}

# 3 steps per frame, WhenReady(max 2): none stall while the answer is at most 2 steps old.
expect {
	r = play(queue(WhenReady({ max: 2 }), 30), src(0), { per_frame: 2, frames: 3, arrivals: False })
	frames_of(r) == [1, 1, 2, 2, 3, 3] and r.late.hold_count() == 0
}

# GL1: 1 step per frame, Fixed(1), arrival turns: no hold.
expect {
	r = play(queue(Fixed(1), 30), src(0), { per_frame: 1, frames: 4, arrivals: True })
	r.log.len() == 4 and r.late.hold_count() == 0 and r.late.late_count() == 0
}

# GL1: 2 steps per frame: the second holds, then runs in the first arrival turn.
expect {
	r = play(queue(Fixed(1), 30), src(0), { per_frame: 2, frames: 2, arrivals: True })
	r.log.map(|s| s.arrival) == [False, True, False, True] and views(r) == [0, 1, 2, 3] and r.late.hold_count() == 2 and r.late.late_count() == 2
}

# GL1: 3 steps per frame: all run by the second arrival turn, so no hold lasts to a vsync.
expect {
	r = play(queue(Fixed(1), 30), src(0), { per_frame: 3, frames: 3, arrivals: True })
	frames_of(r) == [1, 1, 1, 2, 2, 2, 3, 3, 3] and views(r) == [0, 1, 2, 3, 4, 5, 6, 7, 8] and r.owed == 0 and r.late.late_count() == 6
}

# held is True after a hold, False again in the next turn.
expect {
	late = queue(Fixed(1), 30)
	l1 = late.ask(1) ?? crash "ask"
	(a, _) = l1.gate(2)
	was = a.held()
	was and !a.turn(Arrival).held()
}

# A hold in an arrival turn is not a hold of the game.
expect {
	late = queue(Fixed(1), 30)
	l1 = late.ask(1) ?? crash "ask"
	(a, _) = l1.gate(2)
	(b, _) = a.turn(Arrival).gate(2)
	b.held() and b.hold_count() == 1
}

# Arrival turns do not count frames of a stall.
expect {
	late = queue(Fixed(1), 1)
	l1 = late.ask(1) ?? crash "ask"
	(a, g1) = l1.gate(2)
	(b, g2) = a.turn(Arrival).turn(Arrival).turn(Arrival).gate(2)
	(c, g3) = b.turn(Vsync).gate(2)
	(_, g4) = c.turn(Vsync).gate(2)
	g1 == Hold and g2 == Hold and g3 == Hold and g4 == Lost({ step: 1, view: 0, from: 1, to: 1 })
}

# can_run changes nothing and agrees with the gate.
expect {
	late = queue(Fixed(1), 30)
	l1 = late.ask(1) ?? crash "ask"
	(a, _) = l1.arrive(1, 200)
	!l1.can_run(2) and a.can_run(2) and l1.can_run(1) and a.hold_count() == 0
}

# arrive: Keep gives the area; a second record, a lost status and a given-out step give Drop.
expect {
	late = queue(Fixed(1), 30)
	l1 = late.ask(1) ?? crash "ask"
	(a, k1) = l1.arrive(1, 200)
	(b, k2) = a.arrive(1, 200)
	(c, _) = b.gate(2)
	l2 = c.ask(2) ?? crash "ask"
	(_, k3) = l2.arrive(1, 200)
	(d, k4) = l2.arrive(2, 9)
	(_, k5) = d.arrive(2, 200)
	k1 == Keep(late.slot_of(1)) and k2 == Drop and k3 == Drop and k4 == Drop and k5 == Drop
}

# A step that was never asked, below a later one, is lost with no stall.
expect {
	late = queue(Fixed(1), 30)
	l1 = late.ask(2) ?? crash "ask"
	(_, g) = l1.gate(2)
	g == Lost({ step: 1, view: 0, from: 1, to: 1 })
}

# A step that nobody asks gives Lost after stall_frames.
expect {
	late = queue(Fixed(1), 0)
	(a, g1) = late.gate(2)
	(_, g2) = a.turn(Vsync).gate(2)
	g1 == Hold and g2 == Lost({ step: 1, view: 0, from: 1, to: 1 })
}

# ask: steps go up, and an area with an answer that no gate gave out is Full.
expect {
	late = queue(Fixed(1), 30)
	var $l = late
	var $n = 1
	while $n <= late.capacity() {
		$l = $l.ask($n) ?? crash "ask"
		$n = $n + 1
	}
	full = match $l.ask($n) {
		Err(Full) => True
		_ => False
	}
	stale = match $l.ask(1) {
		Err(Stale) => True
		_ => False
	}
	full and stale
}

# A replay reads the recorded view, not the newest answer, and holds until it is there.
expect {
	late = Late.new({ latency: WhenReady({ max: 2 }), max_steps: 4, stall_frames: 4 }) ?? crash "latency"
	a = late.ask(1) ?? crash "full"
	b = a.ask(2) ?? crash "full"
	(early, held) = b.gate_view(1)
	(c, _) = early.arrive(1, 200)
	(d, _) = c.arrive(2, 200)
	(e, got) = d.gate_view(1)
	(_, next) = e.gate_view(2)
	held == Hold and early.held() and !b.can_run_view(1) and d.can_run_view(2)
		and got == Ready({ view: 1, from: 1, to: 1 }) and next == Ready({ view: 2, from: 2, to: 2 })
}

# Capacities up to 127 slots; a `WhenReady` ring is clamped to that.
expect Late.new({ latency: Fixed(1), max_steps: 125, stall_frames: 30 }).is_err()
expect {
	a = Late.new({ latency: Fixed(1), max_steps: 124, stall_frames: 30 }) ?? crash "latency"
	b = Late.new({ latency: WhenReady({ max: 1 }), max_steps: 20, stall_frames: 30 }) ?? crash "latency"
	a.capacity() == 127 and b.capacity() == 127
}

# The masks reach the last of 127 areas: the area of step 1 is Full until a gate gave it out.
expect {
	var $l = Late.new({ latency: Fixed(1), max_steps: 124, stall_frames: 30 }) ?? crash "latency"
	var $n = 1
	while $n <= 127 {
		$l = $l.ask($n) ?? crash "full"
		$n = $n + 1
	}
	(a, k) = $l.arrive(1, 200)
	(b, _) = a.gate(2)
	c = b.ask(128) ?? crash "full"
	k == Keep(1) and a.ask(128).is_err() and b.arrived(1) and !c.arrived(1)
}

# A step far above the last one: the older answers are out of reach and do not come.
expect {
	late = queue(Fixed(1), 30)
	l1 = late.ask(1) ?? crash "ask"
	l2 = l1.ask(1000) ?? crash "ask"
	(_, k) = l2.arrive(1, 200)
	(a, _) = l2.arrive(1000, 200)
	k == Drop and a.arrived(1000) and !a.arrived(1) and !a.arrived(1001) and a.can_run(1001)
}
