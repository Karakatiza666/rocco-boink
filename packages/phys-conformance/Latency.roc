import phys.Phys
import Compare
import Rig
import Scenes

## The latency expects (design 4.1, 4.2 and 4.4) on the fake host: `Fixed(1)`, `Fixed(2)` and
## `WhenReady` through `Port` and `GpuBack`, the holds that each gives, and `Lost`.
Latency :: [].{}

steps : U64
steps = 40

# The scene of a floor, a circle and a box: it has events in two steps.
vary : Phys.Latency, List(U64) -> Rig.Plan
vary = |latency, delays| {
	p = Rig.plan(Rest)
	{ ..p, config: { ..p.config, latency, stall_frames: 3 }, delays, steps }
}

reference : Phys.Latency -> List(Compare.Seen)
reference = |latency| Rig.inline(vary(latency, [0])).log

# The run has the bits of `want` and held `holds` times.
gives : Rig.Run, List(Compare.Seen), U64 -> Bool
gives = |run, want, holds| run.log.len() == steps and Compare.bits(want, run.log) and run.holds == holds and run.lost == [] and run.faults == 0

views : Rig.Run -> List(U64)
views = |run| run.log.map(|s| s.view)

# Step m (from 1) reads m - k; before the first result, step 0.
behind : U64 -> List(U64)
behind = |k| List.repeat(0, steps).map_with_index(|_, i| if (i < k) 0 else i + 1 - k)

# Inline: `Fixed(k)` reads m - k with no hold; `WhenReady` reads m - 1.
expect views(Rig.inline(vary(Fixed(1), [0]))) == behind(1) and views(Rig.inline(vary(Fixed(2), [0]))) == behind(2)
expect Compare.bits(reference(Fixed(1)), reference(WhenReady({ max: 1 }))) and Compare.bits(reference(Fixed(1)), reference(WhenReady({ max: 2 })))
expect Rig.inline(vary(WhenReady({ max: 2 }), [0])).holds == 0

# `Fixed(1)` holds nothing with an answer in the next turn, and each step once per turn more.
expect gives(Rig.port(vary(Fixed(1), [1])), reference(Fixed(1)), 0)
expect gives(Rig.port(vary(Fixed(1), [2])), reference(Fixed(1)), steps - 1)
expect gives(Rig.port(vary(Fixed(1), [3])), reference(Fixed(1)), 2 * (steps - 1))

# `Fixed(2)` holds nothing up to two turns; three turns hold every other step.
expect gives(Rig.port(vary(Fixed(2), [1])), reference(Fixed(2)), 0)
expect gives(Rig.port(vary(Fixed(2), [2])), reference(Fixed(2)), 0)
expect gives(Rig.port(vary(Fixed(2), [3])), reference(Fixed(2)), (steps - 2) // 2)
expect gives(Rig.port(vary(Fixed(2), [4])), reference(Fixed(2)), steps - 2)

# `WhenReady` through `Port`: the newest result at most `max` steps old.
expect gives(Rig.port(vary(WhenReady({ max: 1 }), [1])), reference(Fixed(1)), 0)
expect gives(Rig.port(vary(WhenReady({ max: 1 }), [2])), reference(Fixed(1)), steps - 1)
expect gives(Rig.port(vary(WhenReady({ max: 2 }), [1])), reference(Fixed(1)), 0)
expect gives(Rig.port(vary(WhenReady({ max: 2 }), [2])), reference(Fixed(2)), 0)
expect gives(Rig.port(vary(WhenReady({ max: 2 }), [3])), reference(Fixed(2)), (steps - 2) // 2)

# The pairs and kinds of the events of a run.
kinds : List(Compare.Seen) -> List((U64, U64, U64))
kinds = |log| Compare.events(log).map(|e| (e.kind, e.a, e.b))

in_window : Rig.Run, U64 -> Bool
in_window = |run, max| {
	views(run).map_with_index(|view, i| view <= i and view + max >= i).all(|ok| ok)
}

# With answers after one and two turns in turn: no hold, the view in its window, and every
# event once.
expect {
	run = Rig.port(vary(WhenReady({ max: 2 }), [1, 2]))
	run.holds == 0 and in_window(run, 2) and views(run) != behind(1) and views(run) != behind(2) and kinds(run.log) == kinds(reference(Fixed(1))) and kinds(run.log).len() == 2
}
expect {
	run = Rig.port(vary(WhenReady({ max: 2 }), [1, 3]))
	run.log.len() == steps and run.holds > 0 and run.lost == [] and in_window(run, 2) and kinds(run.log) == kinds(reference(Fixed(1)))
}

# The GPU world obeys the same rules, and its results do not change with the delay.
on_gpu : Phys.Latency, U64 -> Rig.Run
on_gpu = |latency, delay| Rig.gpu(vary(latency, [delay]))

expect gives(on_gpu(Fixed(1), 2), on_gpu(Fixed(1), 1).log, steps - 1)
expect gives(on_gpu(Fixed(2), 3), on_gpu(Fixed(2), 1).log, (steps - 2) // 2)
expect gives(on_gpu(WhenReady({ max: 2 }), 2), on_gpu(Fixed(2), 1).log, 0)
expect views(on_gpu(Fixed(1), 1)) == behind(1) and views(on_gpu(Fixed(2), 1)) == behind(2)

# A lost answer of step 5: `Lost` once, at the step that reads it, on the older view.
lost_at : Rig.Run, List({ step : U64, view : U64 }) -> Bool
lost_at = |run, want| run.log.len() == steps and run.holds == 0 and run.lost == want

expect lost_at(Rig.port({ ..vary(Fixed(1), [1]), lost: [5] }), [{ step: 5, view: 4 }])
expect lost_at(Rig.port({ ..vary(Fixed(2), [1]), lost: [5] }), [{ step: 5, view: 4 }])
expect lost_at(Rig.gpu({ ..vary(Fixed(1), [1]), lost: [5] }), [{ step: 5, view: 4 }])
expect lost_at(Rig.auto({ ..vary(Fixed(1), [1]), lost: [5] }, Worker), [{ step: 5, view: 4 }])
expect lost_at(Rig.auto({ ..vary(Fixed(1), [1]), lost: [5] }, Gpu), [{ step: 5, view: 4 }])
# `WhenReady` passes over one lost answer; two in a row are more than its window.
expect lost_at(Rig.port({ ..vary(WhenReady({ max: 2 }), [1]), lost: [5] }), [])
expect lost_at(Rig.port({ ..vary(WhenReady({ max: 2 }), [1]), lost: [5, 6] }), [{ step: 5, view: 4 }])

# An answer that never comes: `stall_frames` + 1 holds, then `Lost` once, and the game goes on.
stalled : Rig.Run -> Bool
stalled = |run| run.log.len() == steps and run.holds == 4 and run.lost == [{ step: 5, view: 4 }]

expect stalled(Rig.port({ ..vary(Fixed(1), [1]), never: [5] }))
expect stalled(Rig.gpu({ ..vary(Fixed(1), [1]), never: [5] }))
expect Rig.port({ ..vary(Fixed(2), [1]), never: [5] }).lost == [{ step: 5, view: 4 }]
