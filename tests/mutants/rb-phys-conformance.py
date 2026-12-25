# Mutants of the package rb-phys-conformance: each edit must make an expect of it fail (or crash it).
# Run by tests/mutants.py, which reads PACKAGE and MUTANTS. An entry is (name, file, old, new);
# old must occur exactly once in the file.
PACKAGE = "rb-phys-conformance"

MUTANTS = [
    # The comparisons of the suite.
    ("bits ignore the hash", "Compare.roc", "[step.view, step.hash,", "[step.view,"),
    ("bits ignore the view", "Compare.roc", "[step.view, step.hash,", "[step.hash,"),
    ("bits ignore the turn of a body", "Compare.roc", "p.qx, p.qy, p.qz, p.qw,", "p.qw,"),
    ("bits ignore the angular velocity", "Compare.roc", "v.vz, v.wx, v.wy, v.wz]", "v.vz]"),
    ("bits ignore an impulse", "Compare.roc", "handle_word(p.b)), [p.impulse])", "handle_word(p.b)), [])"),
    ("bits ignore the point of an answer", "Compare.roc", "handle_word(h.body)), [h.x, h.y, h.z, h.nx, h.ny, h.nz])", "handle_word(h.body)), [])"),
    ("bits ignore the events", "Compare.roc", "for e in step.events {\n\t\t\t$w = event_words($w, e)", "for e in step.events {\n\t\t\t$w = $w"),
    ("a longer run is equal", "Compare.roc", "while $i < a.len() or $i < b.len() {", "while $i < a.len() and $i < b.len() {"),
    ("a NaN is near", "Compare.roc", "if (size > m or size.is_nan()) size else m", "if (size > m) size else m"),
    ("the gap forgets the depth", "Compare.roc", "[p.x - q.x, p.y - q.y, p.z - q.z]", "[p.x - q.x, p.y - q.y]"),
    ("the gap forgets the speed in depth", "Compare.roc", "a.vel.vy - b.vel.vy, a.vel.vz - b.vel.vz]", "a.vel.vy - b.vel.vy]"),
    ("another body hit has the shape", "Compare.roc", "shape: shape and h.body == o.body }", "shape }"),
    ("another answer has the shape", "Compare.roc", "shape: $g.shape and same }", "shape: $g.shape }"),
    ("another view has the shape", "Compare.roc", "start.shape and x.view == y.view and", "start.shape and"),
    ("another id has the shape", "Compare.roc", "shape: shape and a.id == b.id,", "shape,"),
    ("a wider tolerance", "Compare.roc", "free_pos: 0.001,", "free_pos: 0.002,"),
    ("a wider speed tolerance", "Compare.roc", "free_vel: 0.01,", "free_vel: 0.02,"),
    ("a wider contact tolerance", "Compare.roc", "contact_pos: 0.05,", "contact_pos: 0.06,"),
    ("events may move two steps", "Compare.roc", "event_steps: 1 }", "event_steps: 2 }"),
    ("free ignores the answers", "Compare.roc", "g.vel <= t.free_vel and g.ask <= t.ask", "g.vel <= t.free_vel"),
    ("contact counts speeds at every step", "Compare.roc", "last.vel <= t.rest_vel", "g.vel <= t.rest_vel"),
    ("events of other kinds are the same", "Compare.roc", "$same and e.kind == f.kind and", "$same and"),
    ("fewer events are the same", "Compare.roc", "var $same = x.len() == y.len()", "var $same = Bool.True"),
    # The 3D comparisons.
    ("the gap forgets a turn", "Compare.roc", "turn: largest(turn, [p.qx - sign * q.qx, p.qy - sign * q.qy,", "turn: largest(turn, [p.qx - sign * q.qx,"),
    ("q and -q are two turns", "Compare.roc", "< 0.0) -1.0 else 1.0", "< 0.0) 1.0 else 1.0"),
    ("the gap forgets the spin in depth", "Compare.roc", "a.vel.wy - b.vel.wy, a.vel.wz - b.vel.wz]", "a.vel.wy - b.vel.wy]"),
    ("a wider turn tolerance", "Compare.roc", "turn: 0.03,", "turn: 0.04,"),
    ("a wider spin tolerance", "Compare.roc", "rest_spin: 0.05,", "rest_spin: 0.06,"),
    ("rigid ignores the turns", "Compare.roc", "g.turn <= t.turn and last.spin", "last.spin"),
    ("rigid counts spins at every step", "Compare.roc", "last.spin <= t.rest_spin", "g.spin <= t.rest_spin"),
    ("rigid ignores the contact bounds", "Compare.roc", "Compare.contact(a, b) and g.turn", "g.turn"),
    # The 3D scenes.
    ("the stack is not stacked", "Scenes.roc", "cube3(0.02, 3.5, 0.0, 0.5)", "cube3(2.02, 3.5, 0.0, 0.5)"),
    ("the steep slope holds", "Scenes.roc", "on(4.0, -0.64278761, 0.76604444, 0.34202014, 0.93969262)", "on(4.0, -20.0, 0.76604444, 0.34202014, 0.93969262)"),
    ("the placed box keeps its height", "Scenes.roc", "Place(at(3.0, 1.5, 2.0))", "Place(at(3.0, 0.5, 2.0))"),
    ("the kinematic box stays", "Scenes.roc", "step.min(40).to_f32() / 60.0", "step.min(1).to_f32() / 60.0"),
    ("the carried cube is off the slab", "Scenes.roc", "cube3(0.0, 0.5, 0.0, 0.5)])", "cube3(5.0, 0.5, 0.0, 0.5)])"),
    ("the ray misses the box", "Scenes.roc", "from(0.0, 0.4, -3.0, 0.0, 0.0, 1.0),", "from(0.0, 1.4, -3.0, 0.0, 0.0, 1.0),"),

    # The fake host.
    ("a lost answer arrives", "Rig.roc", "Posted(a) => Posted({ ..a, status: 11 })", "Posted(a) => Posted(a)"),
    ("a lost readback arrives", "Rig.roc", "Words.set(a.bytes(), 28, 9)", "a.bytes()"),
    ("an answer that never comes, comes", "Rig.roc", "if !p.never.contains(step) {", "if Bool.True {"),
    ("a delay is one turn short", "Rig.roc", "due: $turn + delay,", "due: $turn + delay - 1,"),
    # The forwarding of `Auto`, which only this suite runs.
    ("Auto posts another step", "../rb-phys-auto/Auto.roc", "(w2, pen2) = Port.send(w, pen, step, batch)", "(w2, pen2) = Port.send(w, pen, step + 1, batch)"),
    ("Auto runs the GPU step with another stamp", "../rb-phys-auto/Auto.roc", "(g2, pen2) = GpuBack.send(g, pen, step, batch)", "(g2, pen2) = GpuBack.send(g, pen, step + 1, batch)"),
    ("Auto drops the Worker answers", "../rb-phys-auto/Auto.roc", "Port.take(w, mail, acc, |s, arrival, m| f(s, arrival, Src.mail(m)))", "Port.take(w, mail, acc, |s, _, _| s)"),
    ("Auto drops the GPU answers", "../rb-phys-auto/Auto.roc", "GpuBack.take(g, mail, acc, |s, arrival, m| f(s, arrival, Src.mail(m)))", "GpuBack.take(g, mail, acc, |s, _, _| s)"),
    ("Auto drops the inline answers", "../rb-phys-auto/Auto.roc", "Inline.take(main, mail, acc, |s, arrival, bytes| f(s, arrival, Src.bytes(bytes)))", "Inline.take(main, mail, acc, |s, _, _| s)"),
    ("Auto keeps the inline world of the last step", "../rb-phys-auto/Auto.roc", "({ on, gpu, port, main: main2 }, pen2)", "({ on, gpu, port, main }, pen2)"),
    ("Auto keeps the GPU world of the last step", "../rb-phys-auto/Auto.roc", "({ on, gpu: Ok(g2), port, main }, pen2)", "({ on, gpu, port, main }, pen2)"),
]
