# Mutants of the package examples/prophunt/hunt: each edit must make an expect of it fail (or crash it).
# Run by tests/mutants.py, which reads PACKAGE and MUTANTS. An entry is (name, file, old, new);
# old must occur exactly once in the file.
PACKAGE = "examples/prophunt/hunt"

MUTANTS = [
    # Hunt.roc
    ("fire ignores the cooldown", "Hunt.roc", "can_fire = |sc, pad| pad.fire and sc.cool == 0", "can_fire = |sc, pad| pad.fire"),
    ("the cooldown does not count down", "Hunt.roc", "else if (sc.cool > 0) sc.cool - 1 else 0", "else sc.cool"),
    ("a shot is not counted", "Hunt.roc", "shots = if (fired) sc.shots + 1 else sc.shots", "shots = sc.shots"),
    ("a wrong shot costs nothing", "Hunt.roc", "hp = if (sc.hunter_hp > 1) sc.hunter_hp - 1 else Hunt.hunter_hp", "hp = sc.hunter_hp"),
    ("no new round at hp 0", "Hunt.roc", "rounds = if (sc.hunter_hp > 1) sc.rounds else sc.rounds + 1", "rounds = sc.rounds"),
    ("a found shot makes no burst", "Hunt.roc", "found: sc.found + 1, burst: True,", "found: sc.found + 1, burst: False,"),
    ("a hit on the room is wrong", "Hunt.roc", "} else if h.body.slot() >= roles.first_prop {", "} else if h.body.slot() >= 0 {"),
    ("a hit on the hider is wrong", "Hunt.roc", "if h.body == roles.hider {", "if h.body != roles.hider {"),
    ("the shot sees the hunter", "Hunt.roc", "shot_mask = 5", "shot_mask = 7"),
    ("the ray goes the wrong way", "Hunt.roc", "Ray({ dx: pad.face / len,", "Ray({ dx: 0.0 - pad.face / len,"),
    ("a found hider stays", "Hunt.roc", "Found(_) => Place(Hunt.respawn(found))", "Found(_) => Kick({ ix: 0.0, iy: 0.0, iz: 0.0 })"),
    ("a lock does not stop the hider", "Hunt.roc", "\t\t\tif d.lock {", "\t\t\tif Bool.False {"),
    ("the hider moves the other way", "Hunt.roc", "dvx = (d.move * 3.5 - v.vx)", "dvx = (0.0 - d.move * 3.5 - v.vx)"),
    ("the hider hops in the air", "Hunt.roc", "hop = if (d.jump and v.vy < 0.3 and v.vy > -0.3) 6.0 else 0.0", "hop = if (d.jump) 6.0 else 0.0"),
    ("respawn out of the room", "Hunt.roc", "x: (n * 7 % 19).to_f32() - 9.0", "x: (n * 7 % 23).to_f32() - 9.0"),
    ("the bot never locks", "Hunt.roc", "lock: near and phase % 2 == 0 }", "lock: False }"),
    ("the bot walks away", "Hunt.roc", "move: if (dx > 0.5) 1 else if (dx < -0.5) -1 else 0", "move: if (dx > 0.5) -1 else if (dx < -0.5) 1 else 0"),
    ("the hunter does not walk", "Hunt.roc", "Move({ dx: h.move * 4.5,", "Move({ dx: 0.0,"),
    ("roles swapped", "Hunt.roc", "(add_from(s, 0), { hunter: Phys.Body.make(4, 0), hider: Phys.Body.make(3, 0),", "(add_from(s, 0), { hunter: Phys.Body.make(3, 0), hider: Phys.Body.make(4, 0),"),
    ("the client does not place the hider", "Hunt.roc", ".drive(roles.hider, Place(there))", ".drive(roles.hider, Kick({ ix: 0.0, iy: 0.0, iz: 0.0 }))"),
    ("a pad of an old step is kept", "Hunt.roc", "e = if (old.step == step) old else {", "e = if (Bool.True) old else {"),
    ("an entry needs one pad only", "Hunt.roc", "(e, e.got_hunter and e.got_hider)", "(e, e.got_hunter or e.got_hider)"),
    ("an old entry is read as this step", "Hunt.roc", "if (e.step == step) (e, e.got_hunter", "if (Bool.True) (e, e.got_hunter"),
    ("the snapshot step is the count", "Hunt.roc", "snapshot_step = |bytes| Wire.u64_at(bytes, 4)", "snapshot_step = |bytes| Wire.u64_at(bytes, 12)"),
    ("distance without y", "Hunt.roc", "Math.sqrt(dx * dx + dy * dy)", "Math.sqrt(dx * dx)"),
    # Net.roc
    ("a message comes early", "Net.roc", "if count > 0 and item.at <= now {", "if count > 0 {"),
    ("a full ring keeps the message", "Net.roc", "if count >= cap {", "if count > cap {"),
    ("a drop is not counted", "Net.roc", "{ items, head, count, dropped: dropped + 1, sent: sent + 1 }", "{ items, head, count, dropped, sent: sent + 1 }"),
    ("the ring does not wrap", "Net.roc", "head: (head + 1) % items.len()", "head: head + 1"),
    ("a send overwrites the head", "Net.roc", "items.set((head + count) % cap, { at, msg })", "items.set(head % cap, { at, msg })"),
]
