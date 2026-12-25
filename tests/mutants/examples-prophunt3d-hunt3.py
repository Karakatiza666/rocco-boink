# Mutants of the package examples/prophunt3d/hunt3: each edit must make an expect of it fail (or crash it).
# Run by tests/mutants.py, which reads PACKAGE and MUTANTS. An entry is (name, file, old, new);
# old must occur exactly once in the file.
PACKAGE = "examples/prophunt3d/hunt3"

MUTANTS = [
    # Hunt3.roc
    ("fire ignores the cooldown", "Hunt3.roc", "can_fire = |sc, pad| pad.fire and sc.cool == 0", "can_fire = |sc, pad| pad.fire"),
    ("the cooldown does not count down", "Hunt3.roc", "else if (sc.cool > 0) sc.cool - 1 else 0", "else sc.cool"),
    ("a shot is not counted", "Hunt3.roc", "shots = if (fired) sc.shots + 1 else sc.shots", "shots = sc.shots"),
    ("a wrong shot costs nothing", "Hunt3.roc", "hp = if (sc.hunter_hp > 1) sc.hunter_hp - 1 else Hunt3.hunter_hp", "hp = sc.hunter_hp"),
    ("no new round at hp 0", "Hunt3.roc", "rounds = if (sc.hunter_hp > 1) sc.rounds else sc.rounds + 1", "rounds = sc.rounds"),
    ("a found shot makes no burst", "Hunt3.roc", "found: sc.found + 1, burst: True, hit_found: True,", "found: sc.found + 1, burst: False, hit_found: True,"),
    ("a found shot is not marked found", "Hunt3.roc", "burst: True, hit_found: True, hit: at }", "burst: True, hit_found: False, hit: at }"),
    ("a hit on the room is wrong", "Hunt3.roc", "} else if h.body.slot() >= rs.first_prop {", "} else if h.body.slot() >= 0 {"),
    ("a hit on the hider is wrong", "Hunt3.roc", "if h.body == rs.hider {", "if h.body != rs.hider {"),
    ("the shot loses its z", "Hunt3.roc", "Found({ x: h.x, y: h.y, z: h.z })", "Found({ x: h.x, y: h.y, z: 0 })"),
    ("the shot sees the hunter", "Hunt3.roc", "shot_mask = 5", "shot_mask = 7"),
    ("the shot ignores the pitch", "Hunt3.roc", "dir = Camera.forward(pad.yaw, pad.pitch)", "dir = Camera.forward(pad.yaw, 0)"),
    ("the shot starts at the centre, not the eye", "Hunt3.roc", "\t\tat = Hunt3.eye(from)\n", "\t\tat = { x: from.x, y: from.y, z: from.z }\n"),
    ("the eye is at the centre", "Hunt3.roc", "eye = |p| { x: p.x, y: p.y + Hunt3.eye_height, z: p.z }", "eye = |p| { x: p.x, y: p.y, z: p.z }"),
    ("a motion to the right raises the yaw", "Hunt3.roc", "y = yaw - dx * Hunt3.sensitivity", "y = yaw + dx * Hunt3.sensitivity"),
    ("a motion down raises the pitch", "Hunt3.roc", "(pitch - dy * Hunt3.sensitivity)", "(pitch + dy * Hunt3.sensitivity)"),
    ("the pitch has no limit", "Hunt3.roc", ".max(-Hunt3.max_pitch).min(Hunt3.max_pitch))", ")"),
    ("the yaw does not wrap", "Hunt3.roc", "wrapped = if (y > pi) y - 2 * pi else if (y < -pi) y + 2 * pi else y", "wrapped = y"),
    ("the third person camera is in front", "Hunt3.roc", "back = Vec3.scale(Camera.forward(yaw, pitch), -3.5)", "back = Vec3.scale(Camera.forward(yaw, pitch), 3.5)"),
    ("a found hider stays", "Hunt3.roc", "Found(_) => Place(Hunt3.respawn(found))", "Found(_) => Kick({ ix: 0.0, iy: 0.0, iz: 0.0 })"),
    ("a lock does not stop the hider", "Hunt3.roc", "\t\t\tif d.lock {", "\t\t\tif Bool.False {"),
    ("the hider moves the other way", "Hunt3.roc", "dvz = (want * f.z - v.vz)", "dvz = (0.0 - want * f.z - v.vz)"),
    ("the hider hops in the air", "Hunt3.roc", "hop = if (d.jump and v.vy < 0.3 and v.vy > -0.3) 5.0 else 0.0", "hop = if (d.jump) 5.0 else 0.0"),
    ("respawn out of the room", "Hunt3.roc", "z: (n * 11 % 17).to_f32() - 8.0 }", "z: (n * 11 % 29).to_f32() - 8.0 }"),
    ("the bot never locks", "Hunt3.roc", "lock: near and phase % 2 == 0 }", "lock: False }"),
    ("the bot walks away", "Hunt3.roc", "yaw: Math.atan2({ x: dz, y: dx })", "yaw: Math.atan2({ x: 0.0 - dz, y: 0.0 - dx })"),
    ("the bot stands at its target in odd periods with a walk", "Hunt3.roc", "fwd: if (near) 0 else 1,", "fwd: 1,"),
    ("the hunter walks sideways the wrong way", "Hunt3.roc", "vx = h.fwd * f.x + h.side * r.x", "vx = h.fwd * f.x - h.side * r.x"),
    ("the walk is faster on a diagonal", "Hunt3.roc", "k = if (len > 1) Hunt3.walk_speed / len else Hunt3.walk_speed", "k = Hunt3.walk_speed"),
    ("the hunter does not jump", "Hunt3.roc", "dz: vz * k, jump: h.jump })", "dz: vz * k, jump: Bool.False })"),
    ("roles swapped", "Hunt3.roc", "roles = { hunter: Phys.Body.make(12, 0), hider: Phys.Body.make(11, 0),", "roles = { hunter: Phys.Body.make(11, 0), hider: Phys.Body.make(12, 0),"),
    ("the client does not place the hider", "Hunt3.roc", ".drive(rs.hider, Place(there))", ".drive(rs.hider, Kick({ ix: 0.0, iy: 0.0, iz: 0.0 }))"),
    ("one prop too few", "Hunt3.roc", "prop_count = 36", "prop_count = 35"),
    ("every prop is a box", "Hunt3.roc", "\t\t1 => prop(Sphere({ r: s }), x, base + s, z)", "\t\t1 => prop(Box({ hx: s, hy: s, hz: s }), x, base + s, z)"),
    ("props on tables are put in the table", "Hunt3.roc", "base = if (on_table) 1.0 else 0.0", "base = 0.0"),
    ("a prop in the probe lane", "Hunt3.roc", "x = -10.0 + 4.0 * col.to_f32()", "x = -8.0 + 4.0 * col.to_f32()"),
]
