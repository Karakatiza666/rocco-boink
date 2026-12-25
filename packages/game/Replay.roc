## The replay note of a `WhenReady` world: for each gameplay step, how many steps old the view
## was (1 to 3, 2 bits a step). A replay reads the same views: it holds until each arrives.
## A `Fixed` world needs no note. The list has its room from the start, so a note allocates
## only past `steps`.
Replay :: { words : List(U64), len : U64 }.{

	## An empty note with room for `steps` steps.
	new : U64 -> Replay
	new = |steps| { words: List.with_capacity((steps + 31) // 32), len: 0 }

	## The steps noted so far.
	len : Replay -> U64
	len = |r| r.len

	## Note that step `len + 1` read the view of step `view`. A lost step, or a view more than
	## 3 steps old, is noted as 0: a replay then does not force it.
	push : Replay, U64, Bool -> Replay
	push = |r, view, lost| {
		{ words, len: noted_steps } = r
		step = noted_steps + 1
		lag = if (lost or view >= step or step - view > 3) 0 else step - view
		shift = ((noted_steps % 32) * 2).to_u8_wrap()
		bits = lag.shl_wrap(shift)
		if noted_steps % 32 == 0 {
			{ words: words.append(bits), len: step }
		} else {
			i = noted_steps // 32
			old = words.get(i) ?? 0
			{ words: words.set(i, old.bitwise_or(bits)) ?? [], len: step }
		}
	}

	## The view that step `step` (from 1) read. `Free`: not noted.
	view_at : Replay, U64 -> [At(U64), Free]
	view_at = |r, step|
		if step == 0 or step > r.len {
			Free
		} else {
			i = step - 1
			lag = (r.words.get(i // 32) ?? 0).shr_zf_wrap(((i % 32) * 2).to_u8_wrap()).bitwise_and(3)
			if (lag == 0) Free else At(step - lag)
		}
}

# Tests.

noted : List(U64) -> Replay
noted = |lags| lags.fold(Replay.new(8), |r, lag| r.push(r.len() + 1 - lag, False))

expect noted([1, 2, 2, 1]).len() == 4

expect {
	r = noted([1, 2, 2, 1, 3])
	r.view_at(1) == At(0) and r.view_at(2) == At(0) and r.view_at(3) == At(1) and r.view_at(4) == At(3) and r.view_at(5) == At(2)
}

expect noted([1]).view_at(0) == Free and noted([1]).view_at(2) == Free

# Lost, too old, and a view at or past the step are not forced.
expect Replay.new(4).push(0, True).view_at(1) == Free

expect Replay.new(4).push(1, False).view_at(1) == Free

expect noted([1, 1, 1, 1]).push(0, False).view_at(5) == Free

# Past 32 steps the note goes into the next word.
expect {
	var $r = Replay.new(64)
	var $i = 0.U64
	while $i < 70 {
		$r = $r.push($i - (if ($i > 0 and $i % 2 == 0) 1 else 0), False)
		$i = $i + 1
	}
	$r.view_at(32) == At(31) and $r.view_at(33) == At(31) and $r.view_at(70) == At(69) and $r.view_at(69) == At(67)
}
