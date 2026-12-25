import rbgpu.Rg

## When a `Field` needs no more steps. A change of goals or costs makes it `touch`ed; the next
## step restarts the field. A step whose answer (the count of changed cells) is 0, and that is
## not before the restart, settles it: the caller then does not step the store until the next
## `touch`. The direction stream keeps its last words.
Settle := { dirty : Bool, since : U64, done : Bool }.{

	## A new field: not settled, and the first step restarts it.
	new : Settle
	new = { dirty: Bool.True, since: 0, done: Bool.False }

	## Call after a change of the cells (goals or costs).
	touch : Settle -> Settle
	touch = |s| { ..s, dirty: Bool.True, done: Bool.False }

	## True when the field needs no step.
	settled : Settle -> Bool
	settled = |s| s.done

	## Before the step that the store seals as `step` (`store.next_step()`), with the gate open.
	## `restart` is for `Field.params`.
	begin : Settle, U64 -> (Settle, Bool)
	begin = |s, step|
		if s.dirty {
			({ ..s, dirty: Bool.False, since: step }, Bool.True)
		} else {
			(s, Bool.False)
		}

	## Read the answers of steps `from` to `to` (of the gate). `read` is the index of the count
	## in the reads of the spec (`Field.plan` puts it at 0).
	answers : Settle, Rg.Store(b), U64, U64 -> Settle
	answers = |s, store, from, to| {
		var $done = s.done
		var $step = from
		while $step <= to {
			# A step before the last restart answers for other goals or costs.
			if !s.dirty and $step >= s.since {
				match store.at_of($step, 0) {
					Ok(at) => {
						if store.u32_at(at) == 0 {
							$done = Bool.True
						}
					}
					Err(_) => {}
				}
			}
			$step = $step + 1
		}
		{ ..s, done: $done }
	}
}

expect Settle.new.settled() == Bool.False

expect {
	(a, first) = Settle.new.begin(4)
	(b, second) = a.begin(5)
	first and !second and a.since == 4 and b.since == 4
}

expect {
	(a, _) = Settle.new.begin(4)
	done = { ..a, done: Bool.True }
	(t, again) = done.touch().begin(9)
	done.settled() and !done.touch().settled() and again and t.since == 9
}
