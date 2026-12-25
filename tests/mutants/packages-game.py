# Mutants of the package packages/game: each edit must make an expect of it fail (or crash it).
# Run by tests/mutants.py, which reads PACKAGE and MUTANTS. An entry is (name, file, old, new);
# old must occur exactly once in the file.
PACKAGE = "packages/game"

MUTANTS = [
    # Loop.roc
    ("no turn of the worlds", "Loop.roc", "(physics.turn)(user, turn, mail)", "user"),
    ("contacts skip the first", "Loop.roc", "ctx, found, 0)\n\t(w3, { physics, mail, draw, contacts", "ctx, found, 1)\n\t(w3, { physics, mail, draw, contacts"),
    ("no react_contacts", "Loop.roc", "react_all(w2, physics.react_contacts, ctx, found, 0)", "w2"),
    ("no react_fx", "Loop.roc", "react_all(w2, physics.react_fx, ctx, found, 0)", "w2"),
    ("the contacts buffer is not cleared", "Loop.roc", "contacts.clear()", "contacts"),
    ("the effects buffer is not cleared", "Loop.roc", "effects.clear()", "effects"),
    ("ready is ignored", "Loop.roc", "(w2, x, go)", "(w2, x, Bool.True)"),
    ("held is never asked", "Loop.roc", "held = (physics.held)(next.user)", "held = Bool.False"),
    ("an arrival turn draws", "Loop.roc", "drawn.quiet(turn != Vsync)", "drawn.quiet(Bool.False)"),
    ("no arrival turn is asked", "Loop.roc", "on_arrival: state.held,", "on_arrival: Bool.False,"),
    # Link.roc
    ("turn takes nothing", "Link.roc", "|sim, kind, mail| sim.turn(kind).take(mail)", "|sim, kind, _mail| sim.turn(kind)"),
    ("a world that cannot run is not gated", "Link.roc", "(held, _) = sim.gate()\n\t\t\t(held, False)", "(sim, False)"),
    ("gate gathers no events", "Link.roc", "(gated, gathered(gated, events), lost(got))\n\t}\n\n\t## `gate` with", "(gated, events, lost(got))\n\t}\n\n\t## `gate` with"),
    ("a lost result is not told", "Link.roc", "Lost(_) => True", "Lost(_) => False"),
    ("the note has the wrong view", "Link.roc", "note.push(gated.view_step(), dropped)", "note.push(0, dropped)"),
    ("a replay ignores the note in ready", "Link.roc", "match note.view_at(sim.now()) {\n\t\t\tFree => Link.ready(sim)", "match Free {\n\t\t\tFree => Link.ready(sim)"),
    ("a replay gates the newest view", "Link.roc", "At(v) => sim.gate_view(v)", "At(_) => sim.gate()"),
    ("seal does not take again", "Link.roc", "(sealed.take(mail), out)", "(sealed, out)"),
    ("a held cosmetic world seals", "Link.roc", "if got == Hold {", "if Bool.False {"),
    ("follow moves nothing", "Link.roc", "Ok(pose) => item.follow(pose)", "Ok(_) => item"),
    # Mirror.roc
    ("a proxy is not placed", "Mirror.roc", "guest: guest.drive(old.guest, Place(pose))", "guest"),
    ("a proxy is not seen", "Mirror.roc", "{ ..old, seen: now }", "old"),
    ("no sweep", "Mirror.roc", "if l.on and l.seen != now {", "if Bool.False {"),
    ("a swept proxy stays in the guest", "Mirror.roc", "guest: guest.remove(l.guest)", "guest"),
    ("a reused slot keeps the old proxy", "Mirror.roc", "if old.on and old.gen == body.gen() {", "if old.on {"),
    ("the old proxy of a slot is not removed", "Mirror.roc", "cleared = if (old.on) guest.remove(old.guest) else guest", "cleared = guest"),
    ("take is ignored", "Mirror.roc", "if (rule.take)(body, shape) {", "if Bool.True {"),
    ("a proxy of a full world counts", "Mirror.roc", "Err(_) => { links: links.set(i, empty) ?? [], guest: added, count: had, now }", "Err(_) => { links: links.set(i, empty) ?? [], guest: added, count: had + 1, now }"),
    ("proxy of an old generation", "Mirror.roc", "if (l.on and l.gen == home.gen()) Ok(l.guest)", "if (l.on) Ok(l.guest)"),
    ("circles keep the old ones", "Mirror.roc", "fx.clear_mirrors(),\n", "fx,\n"),
    ("circles skip none", "Mirror.roc", "Err(Skip) => acc\n", "Err(Skip) => acc.mirror(home, body, 0)\n"),
    ("any body is a proxy", "Mirror.roc", "found or (l.on and l.guest == body)", "found or l.on"),
    # Replay.roc
    ("a lost step is forced", "Replay.roc", "if (lost or view >= step", "if (view >= step"),
    ("lags of 3 are dropped", "Replay.roc", "step - view > 3", "step - view > 2"),
    ("one bit a step", "Replay.roc", "((noted_steps % 32) * 2)", "(noted_steps % 32)"),
    ("the note reads lag 0 as a view", "Replay.roc", "if (lag == 0) Free else At(step - lag)", "At(step - lag)"),
    ("update_as keeps the home shape", "Mirror.roc", "shape: proxy_of(shape), material: 0,", "shape, material: 0,"),
]
