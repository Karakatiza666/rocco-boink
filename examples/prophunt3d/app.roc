app [Model, main] {
	core: "../../.tmp/roc-boink/packages/core/main.roc",
	auto: "../../packages/phys-auto/main.roc",
	cloth: "../../packages/cloth/main.roc",
	cpu: "../../packages/phys-cpu/main.roc",
	draw: "../../packages/draw/main.roc",
	game: "../../packages/game/main.roc",
	gpu: "../../packages/phys-gpu/main.roc",
	hunt: "../prophunt/hunt/main.roc",
	html: "../../.tmp/roc-boink/packages/html/main.roc",
	hunt3: "hunt3/main.roc",
	input: "../../packages/input/main.roc",
	math: "../../packages/math/main.roc",
	pf: platform "../../.tmp/roc-boink/platforms/web/main.roc",
	phys: "../../packages/phys/main.roc",
	rb: "../../packages/core/main.roc",
	worker: "../../packages/phys-worker/main.roc",
}

import auto.Auto
import auto.Choose
import cloth.Cloth
import core.App
import core.Ctx
import core.Encoder
import core.Frame
import core.Gpu
import core.GpuDevice
import core.Io
import core.Lens
import core.Render
import core.View
import core.Worker
import cpu.Inline
import draw.Draw
import draw.Solid
import game.Link
import game.Loop
import game.Mirror
import gpu.GpuBack
import html.Html exposing [attr, el, on_click_with, text, text_of]
import hunt.Net
import hunt3.Hunt3
import input.Actions
import input.Mapper
import input.Source
import math.Camera
import math.Math
import phys.Phys
import phys.Sim
import rb.Game
import rb.Store
import worker.Port
import worker.Service

# Prop hunt in 3D: a room of static boxes, props, a hunter with mouse look and a hider bot, drawn
# by draw `Solid`, in three modes: local, lockstep and server. A GPU effects world (debris,
# proxies of the props and of the hunter) and two cloth curtains are cosmetic: no game rule reads
# them (see README.md).

# A body of the gameplay world as a lit mesh.
Thing := { at : Phys.Body, x : F32, y : F32, z : F32, qx : F32, qy : F32, qz : F32, qw : F32, look : Solid.Look }.{
	pose3 : Thing -> Store.Pose3
	pose3 = |t| { x: t.x, y: t.y, z: t.z, qx: t.qx, qy: t.qy, qz: t.qz, qw: t.qw }

	alive : Thing -> Bool
	alive = |_t| True

	body : Thing -> Phys.Body
	body = |t| t.at

	look : Thing -> Solid.Look
	look = |t| t.look

	follow : Thing, Phys.Pose -> Thing
	follow = |t, p| { ..t, x: p.x, y: p.y, z: p.z, qx: p.qx, qy: p.qy, qz: p.qz, qw: p.qw }
}

# The actions. `Walk` and `Look` hold axis values, so their indexes are below 8. `Drag` (the
# secondary button) is the chord of the look without the pointer lock.
Act := [Walk, Look, Drag, Jump, Fire, View].{
	index : Act -> U64
	index = |a|
		match a {
			Walk => 0
			Look => 1
			Drag => 8
			Jump => 9
			Fire => 10
			View => 11
		}
}

# W, A, S, D or the arrows walk; the mouse looks under the pointer lock (or with the secondary
# button held); Space jumps; the primary button or F (held) fires; V toggles the camera.
bindings : List(Source.Context(Act))
bindings = [
	{
		name: "hunter",
		priority: 0,
		on: True,
		bindings: [
			Source.bind(Walk, Key(KeyD), Down),
			{ action: Walk, source: Key(KeyA), mods: [Negate], trigger: Down },
			{ action: Walk, source: Key(KeyW), mods: [Swizzle], trigger: Down },
			{ action: Walk, source: Key(KeyS), mods: [Swizzle, Negate], trigger: Down },
			Source.bind(Walk, Key(ArrowRight), Down),
			{ action: Walk, source: Key(ArrowLeft), mods: [Negate], trigger: Down },
			{ action: Walk, source: Key(ArrowUp), mods: [Swizzle], trigger: Down },
			{ action: Walk, source: Key(ArrowDown), mods: [Swizzle, Negate], trigger: Down },
			Source.bind(Drag, Button(Secondary), Down),
			Source.bind(Look, MouseDelta, Chord(8)),
			Source.bind(Jump, Key(Space), Pressed),
			Source.bind(Fire, Button(Primary), Down),
			Source.bind(Fire, Key(KeyF), Down),
			Source.bind(View, Key(KeyV), Pressed),
		],
	},
	# On while the pointer lock holds the mouse (`frame_step` turns it on and off).
	{ name: "locked", priority: 1, on: False, bindings: [Source.bind(Look, MouseDelta, Down)] },
]

Mode : [Menu, Local, Lockstep, Server]

Fx : Auto(GpuDevice.Buffer, Encoder.Pipeline)

# The worlds, the mirrors and the frame's command list; `serving`: the server world runs in this
# step; `debris`: the next debris slot of a burst.
Worlds : {
	ports : { a : U32, b : U32, open : U64 },
	armed : Bool,
	a : Sim(Port),
	b : Sim(Port),
	fx : Sim(Fx),
	mirror : Mirror,
	filled : Bool,
	serving : Bool,
	debris : U64,
	list : Encoder,
}

# A loopback message: a pad of a step, or the server's view step and hider pose.
Msg : { step : U64, pad : Hunt3.Pad, seen : U64, at : Phys.Pose, found : U64 }

# A snapshot of the server on its way to the client.
Parcel : { on : Bool, at : U64, step : U64, hash : U64, bytes : List(U8) }

# What the client read in a view: its hunter, the hider and the state hash.
Seen : { step : U64, hunter : Phys.Pose, hider : Phys.Pose, hash : U64 }

# The match: the mode, the scores of world a and world b, the look of the hunter, the camera and
# the loopback.
Match : {
	mode : Mode,
	score_a : Hunt3.Score,
	score_b : Hunt3.Score,
	yaw : F32,
	pitch : F32,
	view : [First, Third],
	frame : U64,
	book_a : List(Hunt3.Entry),
	book_b : List(Hunt3.Entry),
	seen_b : List(U64),
	to_a : Net(Msg),
	to_b : Net(Msg),
	parcel : Parcel,
	remote : { step : U64, pose : Phys.Pose },
	predicted : List(Seen),
	last_pad : Hunt3.Pad,
}

Stats : {
	compared : U64,
	different : U64,
	net_holds : U64,
	lost : U64,
	contacts : U64,
	looks : U64,
	sparks : U64,
	snapshots : U64,
	corrections : U64,
	err_mm : U64,
	hider_err_mm : U64,
	late_inputs : U64,
	bursts : U64,
	mirrors : U64,
	fx_gpu : U64,
	fx_steps : U64,
}

# The two curtains on the GPU. `placed`: their first positions are written. One variant for both
# states of the load: with a second variant of the same payload the compiler keeps the lists of
# the cloth shared, and each step allocates.
Sheet : Cloth(GpuDevice.Buffer, Encoder.Pipeline)

Hung : { left : Sheet, right : Sheet, pipeline : U64, indices : U64, count : U32, placed : Bool }

Drape : [Loading, On(Hung)]

# `near`: the bodies a curtain mirrors, refilled in place for each curtain.
W : {
	phys : Worlds,
	game : Match,
	stats : Stats,
	things : Store(Thing),
	me : Store(Thing),
	marks : Store(Thing),
	room : Store(Thing),
	bits : Store(Thing),
	drape : Drape,
	near : List((Phys.Body, Phys.Shape)),
}

bit_lens : Game.Lens(W, Store(Thing))
bit_lens = { get: |w| w.bits, over: |w, f| { ..w, bits: f(w.bits) } }

things : Game.Lens(W, Store(Thing))
things = { get: |w| w.things, over: |w, f| { ..w, things: f(w.things) } }

me : Game.Lens(W, Store(Thing))
me = { get: |w| w.me, over: |w, f| { ..w, me: f(w.me) } }

marks : Game.Lens(W, Store(Thing))
marks = { get: |w| w.marks, over: |w, f| { ..w, marks: f(w.marks) } }

# Lockstep: steps of input delay and frames of the loopback (each 50th message is 6 frames later).
input_delay : U64
input_delay = 4

lock_lag : U64 -> U64
lock_lag = |n| if (n % 50 == 49) 8 else 2

# Server: loopback frames each way, the client's lead in steps, and the steps between snapshots.
net_delay : U64
net_delay = 4

lead : U64
lead = 10

snapshot_every : U64
snapshot_every = 15

# The ring sizes of the books and the client's views.
ring : U64
ring = 128

# The effects world: the debris (its first slots), the room, the hunter's proxy, the props' proxies.
debris_count : U64
debris_count = 40

burst_size : U64
burst_size = 8

# The gameplay world: every pose and velocity in each result, 32 views for the shots, the hash
# of every step (for the lockstep compare).
base : Phys.Config
base = { ..Phys.config(64), keep: 32, hash_every: 1, events_cap: 128, asks_cap: 8, out: { poses: All, velocities: True } }

# The configs of world a and world b in each mode.
configs : Mode -> (Phys.Config, Phys.Config)
configs = |mode|
	match mode {
		Lockstep => ({ ..base, sync: Lockstep, latency: Fixed(2) }, { ..base, sync: Lockstep, latency: Fixed(2) })
		Server => ({ ..base, sync: Predict, latency: WhenReady({ max: 2 }), history: 64 }, { ..base, sync: Authority, latency: Fixed(2), history: 64 })
		_ => ({ ..base, latency: Fixed(2) }, { ..base, latency: Fixed(2) })
	}

fx_config : Phys.Config
fx_config = { ..Phys.config(96), class: Cosmetic, latency: Fixed(2), events_cap: 64, asks_cap: 4 }

# Cells of 2 m hold every prop (a body with a bounding radius above 1 m is in no cell); the grid
# covers the room. Debris bounces.
fx_options : GpuBack.Options
fx_options = { ..GpuBack.options, substeps: 4, cell: 2.0, grid: { w: 16, h: 8 }, depth: 16, origin: { x: -16.0, y: -4.0 }, origin_z: -16.0, restitution: 0.6, linear_damping: 0.1, angular_damping: 0.3, tag: 0x4855 }

# Debris: small cubes, every third one a ball.
debris_spec : U64 -> Phys.Spec
debris_spec = |i| {
	shape = if (i % 3 == 0) Sphere({ r: 0.08 }) else Box({ hx: 0.07, hy: 0.07, hz: 0.07 })
	{ kind: Dynamic, shape, material: 0, layer: 2, mask: 3, report: True, bullet: False, at: { ..Phys.identity, x: (i % 8).to_f32() * 2.2 - 7.7, y: 0.1, z: (i // 8).to_f32() * 2.2 - 5.0 } }
}

# The proxy of the hunter: a GPU world has no capsules, so a box.
hunter_box : Phys.Spec
hunter_box = { kind: Kinematic, shape: Box({ hx: 0.35, hy: 0.85, hz: 0.35 }), material: 0, layer: 1, mask: 3, report: False, bullet: False, at: { ..Phys.identity, x: 0.0, y: 0.9, z: -8.0 } }

# The handle of the hunter's proxy: after the debris and the room.
hunter_proxy : Phys.Body
hunter_proxy = Phys.Body.make((debris_count + Hunt3.room).to_u32_wrap(), 0)

# What the effects world spawns: debris, the room, proxies.
fx_need : Choose.Need
fx_need = { config: fx_config, bodies: [debris_spec(0), debris_spec(1), hunter_box] }

no_gpu : Try(GpuBack(GpuDevice.Buffer, Encoder.Pipeline), [Unavailable])
no_gpu = Err(Unavailable)

# The effects world on the CPU of the main thread, before the GPU world loads or when none does.
cpu_fx : Sim(Fx)
cpu_fx = start_of(fx_config, Auto.choose(fx_need, Web, no_gpu, Err(Unavailable), Inline.new([])) ?? crash "the CPU takes the effects world")

# Proxies of the props and the hider, not of the room (static in the effects world) or of the
# hunter (`hunter_box`).
mirror_rule : Mirror.Rule
mirror_rule = { layer: 1, mask: 3, report: False, take: mirror_take }

mirror_take : Phys.Body, Phys.Shape -> Bool
mirror_take = |body, _| body.slot().to_u64() >= Hunt3.room and body != Hunt3.roles.hunter

# A capsule as a box.
proxy_shape : Phys.Shape -> Phys.Shape
proxy_shape = |shape|
	match shape {
		Capsule(c) => Box({ hx: c.r, hy: c.half + c.r, hz: c.r })
		_ => shape
	}

# The curtains: each 24 by 24 vertices, 0.1 apart, the top at y = 2.5, held at every fourth top
# vertex and at the last one. From the hunter's start one hangs to the left (+x), past the
# divider, and one to the right. The columns run toward -x, so the normals face the start
# (the lit side).
curtain : F32, F32 -> Cloth.Config
curtain = |x, z| { ..Cloth.config(24, 24), origin: { x: x + 1.15, y: 2.5, z }, right: { x: -0.1, y: 0, z: 0 }, pins: [0, 4, 8, 12, 16, 20, 23], substeps: 8, ground: Ground(0) }

left_at : { x : F32, z : F32 }
left_at = { x: 6.0, z: 3.0 }

right_at : { x : F32, z : F32 }
right_at = { x: -6.0, z: -3.0 }

curtain_colour : U32
curtain_colour = 0xFF30_30A0

empty_msg : Msg
empty_msg = { step: 0, pad: Hunt3.idle, seen: 0, at: Phys.identity, found: 0 }

empty_seen : Seen
empty_seen = { step: 0, hunter: Phys.identity, hider: Phys.identity, hash: 0 }

start_of : Phys.Config, b -> Sim(b) where [b.caps : b -> Phys.Caps]
start_of = |c, backend| Sim.start(c, backend) ?? crash "the world does not take this config"

# A handle that no body has: the hit marker follows no body.
none : Phys.Body
none = Phys.Body.make(0, 0xFFFFFFFF)

# Colours: r + g * 2^8 + b * 2^16 + a * 2^24.
colour_of : U64, Phys.Spec -> U32
colour_of = |slot, sp|
	if slot == 0 {
		0xFF50_6070
	} else if slot < 5 {
		0xFFA0_9080
	} else if slot == 5 {
		0xFF00_FF00
	} else if slot == 6 {
		0xFFFF_00FF
	} else if slot < 9 {
		0xFF30_5070
	} else if slot < Hunt3.room {
		0xFF70_7070
	} else if slot == Hunt3.room + 1 {
		0xFFE8_3838
	} else {
		match sp.shape {
			Sphere(_) => 0xFF60_88A0
			Capsule(_) => 0xFF30_60C0
			_ => 0xFF2B_5A8B
		}
	}

look_of : U64, Phys.Spec -> Solid.Look
look_of = |slot, sp| {
	colour = colour_of(slot, sp)
	match sp.shape {
		Sphere(s) => { mesh: Sphere, colour, sx: s.r, sy: s.r, sz: s.r }
		Capsule(c) => { mesh: Capsule, colour, sx: c.r, sy: c.half, sz: c.r }
		Box(b) => { mesh: Cube, colour, sx: b.hx, sy: b.hy, sz: b.hz }
		_ => { mesh: Cube, colour, sx: 0.5, sy: 0.5, sz: 0.5 }
	}
}

thing_of : U64 -> Thing
thing_of = |slot| {
	sp = Hunt3.specs.get(slot) ?? Hunt3.hider_spec
	p = sp.at
	{ at: Phys.Body.make(slot.to_u32_wrap(), 0), x: p.x, y: p.y, z: p.z, qx: p.qx, qy: p.qy, qz: p.qz, qw: p.qw, look: look_of(slot, sp) }
}

marker : Thing
marker = { at: none, x: 0, y: -50, z: 0, qx: 0, qy: 0, qz: 0, qw: 1, look: { mesh: Sphere, colour: 0xFF20_20FF, sx: 0.12, sy: 0.12, sz: 0.12 } }

# The entities of slots `from` up to `to`, except `skip`.
spawn_range : Store(Thing), U64, U64, U64 -> Store(Thing)
spawn_range = |s, slot, to, skip|
	if slot >= to {
		s
	} else if slot == skip {
		spawn_range(s, slot + 1, to, skip)
	} else {
		(s1, _) = s.spawn3(thing_of(slot))
		spawn_range(s1, slot + 1, to, skip)
	}

# A debris piece as a drawn entity; it follows its body of the effects world.
bit_of : U64 -> Thing
bit_of = |slot| {
	sp = debris_spec(slot)
	look = look_of(Hunt3.room + 2, sp)
	{ at: Phys.Body.make(slot.to_u32_wrap(), 0), x: 0, y: -50, z: 0, qx: 0, qy: 0, qz: 0, qw: 1, look: { ..look, colour: 0xFF20_B0F0 } }
}

spawn_bits : Store(Thing), U64 -> Store(Thing)
spawn_bits = |s, slot|
	if slot < debris_count {
		(s1, _) = s.spawn3(bit_of(slot))
		spawn_bits(s1, slot + 1)
	} else {
		s
	}

# The pad of the hunter: the walk keys along the look, the look after this step's mouse motion.
key_pad : Actions(Act), F32, F32 -> Hunt3.Pad
key_pad = |input, yaw0, pitch0| {
	walk = input.axis2(Walk)
	turn = input.axis2(Look)
	(yaw, pitch) = Hunt3.look(yaw0, pitch0, turn.x, turn.y)
	{ fwd: walk.y, side: walk.x, yaw, pitch, jump: input.pressed(Jump), fire: input.down(Fire), lock: False }
}

# Start the worlds of the mode, when the mode is picked and both ports are open.
arm : W -> W
arm = |w| {
	{ phys, game: g, stats, things: t, me: m, marks: k, room, bits, drape, near } = w
	if phys.armed or g.mode == Menu or phys.ports.open < 2 {
		return { phys, game: g, stats, things: t, me: m, marks: k, room, bits, drape, near }
	}
	{ ports, armed: _, a: _, b: _, fx, mirror, filled, serving, debris, list } = phys
	(ca, cb) = configs(g.mode)
	(a, _) = Hunt3.arena(start_of(ca, Port.new(ports.a)))
	(b, _) = Hunt3.arena(start_of(cb, Port.new(ports.b)))
	game1 = { ..g, book_a: prefill(g.book_a, 1), book_b: prefill(g.book_b, 1) }
	{ phys: { ports, armed: True, a, b, fx, mirror, filled, serving, debris, list }, game: game1, stats, things: t, me: m, marks: k, room, bits, drape, near }
}

# The pads of steps 1 to `input_delay` (no one could send them).
prefill : List(Hunt3.Entry), U64 -> List(Hunt3.Entry)
prefill = |b, step|
	if step <= input_delay {
		prefill(Hunt3.put(Hunt3.put(b, step, Hunter, Hunt3.idle), step, Hider, Hunt3.idle), step + 1)
	} else {
		b
	}

set_port : W, [A, B], U32 -> W
set_port = |w, which, id| {
	p = w.phys
	ports = match which {
		A => { ..p.ports, a: id, open: p.ports.open + 1 }
		B => { ..p.ports, b: id, open: p.ports.open + 1 }
	}
	{ ..w, phys: { ..p, ports } }
}

set_mode : W, Mode -> W
set_mode = |w, mode| if (w.game.mode == Menu) arm({ ..w, game: { ..w.game, mode } }) else w

# The effects world that the load task chose.
install_fx : W, Fx -> W
install_fx = |w, chosen| {
	p = w.phys
	{ ..w, phys: { ..p, fx: start_of(fx_config, chosen), mirror: Mirror.new(64), filled: False, debris: 0 } }
}

# ---- the frame order (Loop.Physics)

Mail : { mail : Frame.Arrivals, readbacks : Frame.Arrivals }

physics : Loop.Physics(W, Actions(Act), Mail)
physics = {
	turn: turned,
	ready,
	gate,
	seal,
	react_contacts: |w, _, event|
		match event {
			Begin(_) => { ..w, stats: { ..w.stats, contacts: w.stats.contacts + 1 } }
			_ => w
		},
	react_fx: |w, _, event|
		match event {
			Begin(_) => { ..w, stats: { ..w.stats, sparks: w.stats.sparks + 1 } }
			_ => w
		},
	held: |w| w.phys.a.held() or w.phys.b.held(),
}

# Start a turn: take the results, then what the loopback brings in this frame.
turned : W, [Vsync, Arrival(U32)], Mail -> W
turned = |w, kind, mail| {
	{ phys, game: g, stats, things: t, me: m, marks: k, room, bits, drape, near } = w
	{ ports, armed, a, b, fx, mirror, filled, serving, debris, list } = phys
	a1 = Link.turn(a, kind, mail.mail)
	b1 = Link.turn(b, kind, mail.mail)
	fx1 = Link.turn(fx, kind, mail.readbacks)
	{ mode, score_a, score_b, yaw, pitch, view: shown, frame, book_a, book_b, seen_b, to_a, to_b, parcel, remote, predicted, last_pad } = g
	now = frame + 1
	match mode {
		Lockstep => {
			(to_a1, book_a1) = drain_pads(to_a, book_a, now, Hider)
			(to_b1, book_b1) = drain_pads(to_b, book_b, now, Hunter)
			{ phys: { ports, armed, a: a1, b: b1, fx: fx1, mirror, filled, serving, debris, list: list.reset() }, game: { mode, score_a, score_b, yaw, pitch, view: shown, frame: now, book_a: book_a1, book_b: book_b1, seen_b, to_a: to_a1, to_b: to_b1, parcel, remote, predicted, last_pad }, stats, things: t, me: m, marks: k, room, bits, drape, near }
		}
		Server => {
			(to_b1, book_b1, seen_b1) = drain_inputs(to_b, book_b, seen_b, now)
			(to_a1, remote1) = drain_states(to_a, remote, now)
			(b2, stored) = b1.take_snapshot()
			parcel1 =
				match stored {
					Snapshot(s) => { on: True, at: now + net_delay, step: s.step, hash: b2.hash(s.step) ?? 0, bytes: s.bytes }
					NoSnapshot => parcel
				}
			(a2, parcel2, stats1) = receive(a1, parcel1, predicted, stats, now)
			{ phys: { ports, armed, a: a2, b: b2, fx: fx1, mirror, filled, serving, debris, list: list.reset() }, game: { mode, score_a, score_b, yaw, pitch, view: shown, frame: now, book_a, book_b: book_b1, seen_b: seen_b1, to_a: to_a1, to_b: to_b1, parcel: parcel2, remote: remote1, predicted, last_pad }, stats: stats1, things: t, me: m, marks: k, room, bits, drape, near }
		}
		_ => { phys: { ports, armed, a: a1, b: b1, fx: fx1, mirror, filled, serving, debris, list: list.reset() }, game: { mode, score_a, score_b, yaw, pitch, view: shown, frame: now, book_a, book_b, seen_b, to_a, to_b, parcel, remote, predicted, last_pad }, stats, things: t, me: m, marks: k, room, bits, drape, near }
	}
}

drain_pads : Net(Msg), List(Hunt3.Entry), U64, [Hunter, Hider] -> (Net(Msg), List(Hunt3.Entry))
drain_pads = |net, book, now, role| {
	(net1, msg, got) = net.recv(now, empty_msg)
	if got {
		drain_pads(net1, Hunt3.put(book, msg.step, role, msg.pad), now, role)
	} else {
		(net1, book)
	}
}

drain_inputs : Net(Msg), List(Hunt3.Entry), List(U64), U64 -> (Net(Msg), List(Hunt3.Entry), List(U64))
drain_inputs = |net, book, seen, now| {
	(net1, msg, got) = net.recv(now, empty_msg)
	if got {
		drain_inputs(net1, Hunt3.put(book, msg.step, Hunter, msg.pad), poke(seen, msg.step % seen.len(), msg.seen), now)
	} else {
		(net1, book, seen)
	}
}

drain_states : Net(Msg), { step : U64, pose : Phys.Pose }, U64 -> (Net(Msg), { step : U64, pose : Phys.Pose })
drain_states = |net, remote, now| {
	(net1, msg, got) = net.recv(now, empty_msg)
	if got {
		drain_states(net1, { step: msg.seen, pose: msg.at }, now)
	} else {
		(net1, remote)
	}
}

# A server snapshot came: the client corrects (`Sim.correct`) and measures the prediction error.
receive : Sim(Port), Parcel, List(Seen), Stats, U64 -> (Sim(Port), Parcel, Stats)
receive = |a, parcel, predicted, stats, now|
	if !parcel.on or parcel.at > now {
		(a, parcel, stats)
	} else {
		n = parcel.step
		mine = predicted.get(n % predicted.len()) ?? empty_seen
		known = mine.step == n
		same = known and parcel.hash != 0 and mine.hash == parcel.hash
		a1 = a.correct(if (same) a.now() else n, parcel.bytes)
		hunter = Hunt3.snapshot_pose(parcel.bytes, Hunt3.roles.hunter) ?? Phys.identity
		hider = Hunt3.snapshot_pose(parcel.bytes, Hunt3.roles.hider) ?? Phys.identity
		e = if (known) Hunt3.distance(hunter, mine.hunter) else 0
		d = if (known) Hunt3.distance(hider, mine.hider) else 0
		mm = (e * 1000).to_u64_wrap()
		dm = (d * 1000).to_u64_wrap()
		next = {
			..stats,
			snapshots: stats.snapshots + 1,
			corrections: if (same) stats.corrections else stats.corrections + 1,
			err_mm: stats.err_mm.max(mm),
			hider_err_mm: stats.hider_err_mm.max(dm),
		}
		(a1, { ..parcel, on: False }, next)
	}

# True when every running gameplay world is ready and, in lockstep, both pads of the step came.
ready : W -> (W, Bool)
ready = |w| {
	{ phys, game: g, stats, things: t, me: m, marks: k, room, bits, drape, near } = w
	if !phys.armed {
		return ({ phys, game: g, stats, things: t, me: m, marks: k, room, bits, drape, near }, False)
	}
	{ ports, armed, a, b, fx, mirror, filled, serving, debris, list } = phys
	(a1, ga) = Link.ready(a)
	match g.mode {
		Lockstep => {
			(b1, gb) = Link.ready(b)
			(_, ia) = Hunt3.entry(g.book_a, a1.now())
			(_, ib) = Hunt3.entry(g.book_b, b1.now())
			waits = ga and gb and !(ia and ib)
			({ phys: { ports, armed, a: a1, b: b1, fx, mirror, filled, serving, debris, list }, game: g, stats: { ..stats, net_holds: if (waits) stats.net_holds + 1 else stats.net_holds }, things: t, me: m, marks: k, room, bits, drape, near }, ga and gb and ia and ib)
		}
		Server => {
			(b1, gb) = Link.ready(b)
			({ phys: { ports, armed, a: a1, b: b1, fx, mirror, filled, serving, debris, list }, game: g, stats, things: t, me: m, marks: k, room, bits, drape, near }, ga and gb)
		}
		_ => ({ phys: { ports, armed, a: a1, b, fx, mirror, filled, serving, debris, list }, game: g, stats, things: t, me: m, marks: k, room, bits, drape, near }, ga)
	}
}

# Gate the gameplay worlds: lockstep compares the two view hashes; server mode keeps the client view.
gate : W, List(Phys.Event) -> (W, List(Phys.Event))
gate = |w, events| {
	{ phys, game: g, stats, things: t, me: m, marks: k, room, bits, drape, near } = w
	{ ports, armed, a, b, fx, mirror, filled, serving, debris, list } = phys
	(a1, found, dropped) = Link.gate(a, events)
	(b1, got_b) = if (g.mode == Local) (b, Ready(0)) else b.gate()
	lost_b =
		match got_b {
			Lost(_) => 1
			_ => 0
		}
	lost = stats.lost + lost_b + (if (dropped) 1 else 0)
	va = a1.view_step()
	vb = b1.view_step()
	pair = g.mode == Lockstep and va == vb and va > 0
	differ = pair and (a1.hash(va) ?? 0) != (b1.hash(vb) ?? 1)
	stats1 = { ..stats, lost, compared: if (pair) stats.compared + 1 else stats.compared, different: if (differ) stats.different + 1 else stats.different }
	{ mode, score_a, score_b, yaw, pitch, view: shown, frame, book_a, book_b, seen_b, to_a, to_b, parcel, remote, predicted, last_pad } = g
	predicted1 = if (mode == Server) note_view(predicted, a1) else predicted
	({ phys: { ports, armed, a: a1, b: b1, fx, mirror, filled, serving, debris, list }, game: { mode, score_a, score_b, yaw, pitch, view: shown, frame, book_a, book_b, seen_b, to_a, to_b, parcel, remote, predicted: predicted1, last_pad }, stats: stats1, things: t, me: m, marks: k, room, bits, drape, near }, found)
}

# `list` with `v` at `i`; past the end it is left out. `list.set(i, v) ?? list` would keep a
# second reference to the list, so that every write copied the whole list.
poke : List(a), U64, a -> List(a)
poke = |list, i, v|
	if i < list.len() {
		list.set(i, v) ?? []
	} else {
		list
	}

note_view : List(Seen), Sim(Port) -> List(Seen)
note_view = |predicted, a| {
	v = a.view_step()
	h = a.pose(Hunt3.roles.hunter) ?? Phys.identity
	d = a.pose(Hunt3.roles.hider) ?? Phys.identity
	poke(predicted, v % predicted.len(), { step: v, hunter: h, hider: d, hash: a.hash(v) ?? 0 })
}

# Once a step: the pads and shots of the mode, the camera toggle, then the entities follow the
# views and the marker goes to a hit.
react : W, Game.Ctx(Actions(Act)) -> W
react = |w, c| {
	{ phys, game: g, stats, things: t, me: m, marks: k, room, bits, drape, near } = w
	(phys1, g1, stats1) =
		match g.mode {
			Local => local_step(phys, g, stats, c)
			Lockstep => lock_step(phys, g, stats, c)
			Server => server_step(phys, g, stats, c)
			Menu => (phys, g, stats)
		}
	shown = if (c.input.pressed(View)) toggle(g1.view) else g1.view
	t1 = Link.follow(t, phys1.a)
	m1 = Link.follow(m, phys1.a)
	bits1 = Link.follow(bits, phys1.fx)
	k1 = if (g1.score_a.burst) k.each(g1.score_a, mark) else k
	{ phys: phys1, game: { ..g1, view: shown }, stats: stats1, things: t1, me: m1, marks: k1, room, bits: bits1, drape, near }
}

toggle : [First, Third] -> [First, Third]
toggle = |v|
	match v {
		First => Third
		Third => First
	}

mark : Thing, Hunt3.Score -> Thing
mark = |t, sc| {
	colour = if (sc.hit_found) 0xFF00_E0FF else 0xFF20_20FF
	{ ..t, x: sc.hit.x, y: sc.hit.y, z: sc.hit.z, look: { ..t.look, colour } }
}

local_step : Worlds, Match, Stats, Game.Ctx(Actions(Act)) -> (Worlds, Match, Stats)
local_step = |p, g, stats, c| {
	{ ports, armed, a, b, fx, mirror, filled, serving, debris, list } = p
	{ mode, score_a, score_b, yaw, pitch, view: shown, frame, book_a, book_b, seen_b, to_a, to_b, parcel, remote, predicted, last_pad } = g
	pad = key_pad(c.input, yaw, pitch)
	bot = Hunt3.bot(a.now(), a, Hunt3.roles)
	(a1, score_a1) = Hunt3.play(a, Hunt3.roles, score_a, pad, bot)
	({ ports, armed, a: a1, b, fx, mirror, filled, serving, debris, list }, { mode, score_a: score_a1, score_b, yaw: pad.yaw, pitch: pad.pitch, view: shown, frame, book_a, book_b, seen_b, to_a, to_b, parcel, remote, predicted, last_pad }, looked(stats, pad, yaw, pitch))
}

looked : Stats, Hunt3.Pad, F32, F32 -> Stats
looked = |stats, pad, yaw, pitch| if (pad.yaw != yaw or pad.pitch != pitch) { ..stats, looks: stats.looks + 1 } else stats

pad_msg : U64, Hunt3.Pad, U64 -> Msg
pad_msg = |step, pad, seen| { ..empty_msg, step, pad, seen }

# Lockstep: each peer books its pad for `input_delay` steps later, sends it, and plays its book.
# The camera turns at once; the pad of the look takes effect in the booked step.
lock_step : Worlds, Match, Stats, Game.Ctx(Actions(Act)) -> (Worlds, Match, Stats)
lock_step = |p, g, stats, c| {
	{ ports, armed, a, b, fx, mirror, filled, serving, debris, list } = p
	{ mode, score_a, score_b, yaw, pitch, view: shown, frame, book_a, book_b, seen_b, to_a, to_b, parcel, remote, predicted, last_pad } = g
	m = a.now()
	pad = key_pad(c.input, yaw, pitch)
	bot = Hunt3.bot(b.now(), b, Hunt3.roles)
	at = m + input_delay
	book_a1 = Hunt3.put(book_a, at, Hunter, pad)
	book_b1 = Hunt3.put(book_b, b.now() + input_delay, Hider, bot)
	to_b1 = to_b.send(frame + lock_lag(to_b.sends()), pad_msg(at, pad, 0))
	to_a1 = to_a.send(frame + lock_lag(to_a.sends()), pad_msg(b.now() + input_delay, bot, 0))
	(ea, _) = Hunt3.entry(book_a1, m)
	(eb, _) = Hunt3.entry(book_b1, b.now())
	(a1, score_a1) = Hunt3.play(a, Hunt3.roles, score_a, ea.hunter, ea.hider)
	(b1, score_b1) = Hunt3.play(b, Hunt3.roles, score_b, eb.hunter, eb.hider)
	({ ports, armed, a: a1, b: b1, fx, mirror, filled, serving, debris, list }, { mode, score_a: score_a1, score_b: score_b1, yaw: pad.yaw, pitch: pad.pitch, view: shown, frame, book_a: book_a1, book_b: book_b1, seen_b, to_a: to_a1, to_b: to_b1, parcel, remote, predicted, last_pad }, looked(stats, pad, yaw, pitch))
}

# Server mode: the client (a) predicts and sends its pads; the server (b) validates shots and
# sends states and snapshots.
server_step : Worlds, Match, Stats, Game.Ctx(Actions(Act)) -> (Worlds, Match, Stats)
server_step = |p, g, stats, c| {
	{ ports, armed, a, b, fx, mirror, filled, serving: _, debris, list } = p
	{ mode, score_a, score_b, yaw, pitch, view: shown, frame, book_a, book_b, seen_b, to_a, to_b, parcel, remote, predicted, last_pad } = g
	m = a.now()
	pad = key_pad(c.input, yaw, pitch)
	(a1, score_a1) = Hunt3.predict(a, Hunt3.roles, score_a, pad, remote.pose)
	to_b1 = to_b.send(frame + net_delay, pad_msg(m, pad, remote.step))
	serving = m > lead
	n = b.now()
	(e, _) = Hunt3.entry(book_b, n)
	got = e.step == n and e.got_hunter
	pad_s = if (got) e.hunter else { ..last_pad, jump: False }
	seen = seen_b.get(n % seen_b.len()) ?? 0
	newest = b.view_step()
	at = if (seen > 0 and seen <= newest and seen + 30 >= newest) seen else newest
	(b1, score_b1, to_a1) = if (serving) serve(b, at, score_b, pad_s, frame, to_a) else (b, score_b, to_a)
	late = if (serving and !got) stats.late_inputs + 1 else stats.late_inputs
	stats1 = looked({ ..stats, late_inputs: late }, pad, yaw, pitch)
	({ ports, armed, a: a1, b: b1, fx, mirror, filled, serving, debris, list }, { mode, score_a: score_a1, score_b: score_b1, yaw: pad.yaw, pitch: pad.pitch, view: shown, frame, book_a, book_b, seen_b, to_a: to_a1, to_b: to_b1, parcel, remote, predicted, last_pad: pad_s }, stats1)
}

serve : Sim(Port), U64, Hunt3.Score, Hunt3.Pad, U64, Net(Msg) -> (Sim(Port), Hunt3.Score, Net(Msg))
serve = |b, at, score, pad, frame, net| {
	n = b.now()
	d = b.pose(Hunt3.roles.hider) ?? Hunt3.hider_spec.at
	state = { ..empty_msg, step: n, seen: b.view_step(), at: d, found: score.found }
	bot = Hunt3.bot(n, b, Hunt3.roles)
	(b1, score1) = Hunt3.play_at(b, at, Hunt3.roles, score, pad, bot)
	(b2, _) = if (n % snapshot_every == 0) b1.snapshot() else (b1, 0)
	(b2, score1, net.send(frame + net_delay, state))
}

# The effects world (its bodies once, the proxies of the props and the hunter, debris after a
# hit), the gameplay seals, the curtains, then the effects step.
seal : W, Draw, Mail, List(Phys.Event) -> (W, Draw, List(Phys.Event))
seal = |w, pen, mail, events| {
	{ phys, game: g, stats, things: t, me: m, marks: k, room, bits, drape, near } = w
	{ ports, armed, a, b, fx, mirror, filled, serving, debris, list } = phys
	fx1 = if (filled) fx else fill(fx)
	(mirror1, fx3) = if (fx1.can_run()) proxies(mirror, a, fx1) else (mirror, fx1)
	hit = g.score_a.burst
	fx4 = burst(fx3, g.score_a, Camera.forward(g.yaw, g.pitch), debris, 0)
	(a1, list1) = Link.seal(a, list, mail.mail)
	(b1, list2) = if (g.mode == Lockstep or serving) Link.seal(b, list1, mail.mail) else (b, list1)
	(drape1, list3, near1) = sway(drape, a1, list2, near)
	(fx5, list4, found) = Link.fx(fx4, list3, mail.readbacks, events)
	debris1 = if (hit) (debris + burst_size) % debris_count else debris
	stats1 = { ..stats, bursts: if (hit) stats.bursts + 1 else stats.bursts, mirrors: mirror1.count(), fx_gpu: if (fx5.caps().determinism == Device) 1 else 0, fx_steps: fx5.now() }
	({ phys: { ports, armed, a: a1, b: b1, fx: fx5, mirror: mirror1, filled: True, serving, debris: debris1, list: list4 }, game: g, stats: stats1, things: t, me: m, marks: k, room, bits, drape: drape1, near: near1 }, pen, found)
}

# Bring the proxies up to the gameplay view. Only in a step that the effects world can seal: the
# drives of held steps would pile up in its batch (a slow GPU holds it for many steps), and the
# batch would grow.
proxies : Mirror, Sim(Port), Sim(Fx) -> (Mirror, Sim(Fx))
proxies = |mirror, a, fx| {
	(mirror1, fx1) = mirror.update_as(a, fx, mirror_rule, proxy_shape)
	(mirror1, fx1.drive(hunter_proxy, Place(a.pose(Hunt3.roles.hunter) ?? hunter_box.at)))
}

# The effects world's bodies: debris first (they report, so they take the low slots), the room,
# then the hunter's proxy (`hunter_proxy` is its handle).
fill : Sim(Fx) -> Sim(Fx)
fill = |s| {
	(s1, _) = add_room(add_debris(s, 0), 0).add(hunter_box)
	s1
}

add_debris : Sim(Fx), U64 -> Sim(Fx)
add_debris = |s, i|
	if i < debris_count {
		(s1, _) = s.add(debris_spec(i))
		add_debris(s1, i + 1)
	} else {
		s
	}

add_room : Sim(Fx), U64 -> Sim(Fx)
add_room = |s, i|
	if i < Hunt3.room {
		sp = Hunt3.specs.get(i) ?? Hunt3.hider_spec
		(s1, _) = s.add({ ..sp, layer: 1, mask: 3 })
		add_room(s1, i + 1)
	} else {
		s
	}

# A burst of debris just before the hit of this step, along the look `dir`. With no hit it
# drives `none`, which does nothing.
burst : Sim(Fx), Hunt3.Score, { x : F32, y : F32, z : F32 }, U64, U64 -> Sim(Fx)
burst = |s, score, dir, next, k|
	if k < burst_size {
		body = if (score.burst) Phys.Body.make(((next + k) % debris_count).to_u32_wrap(), 0) else none
		side = (k % 3).to_f32() - 1
		up = (k / 3).to_f32()
		at = { ..Phys.identity, x: score.hit.x - 0.2 * dir.x + 0.12 * side, y: score.hit.y - 0.2 * dir.y + 0.12 * up, z: score.hit.z - 0.2 * dir.z + 0.12 * side }
		kick = Kick({ ix: 0.004 * side - 0.004 * dir.x, iy: 0.008 + 0.002 * up, iz: -0.004 * side - 0.004 * dir.z })
		burst(s.drive(body, Place(at)).drive(body, kick), score, dir, next, k + 1)
	} else {
		s
	}

# The curtains: their first positions once, then one step each. Each mirrors the bodies of the
# gameplay world near it.
sway : Drape, Sim(Port), Encoder, List((Phys.Body, Phys.Shape)) -> (Drape, Encoder, List((Phys.Body, Phys.Shape)))
sway = |drape, world, list, near|
	match drape {
		Loading => (Loading, list, near)
		On({ left, right, pipeline, indices, count, placed }) => {
			# `init` writes into the pen and keeps the cloth.
			first = if (placed) list else left.init(right.init(list))
			wind = wind_at(world.now())
			near1 = gather(near, world, left_at)
			(left1, list1) = left.mirror_all(world, near1).set_wind(wind).step(first, step_dt)
			near2 = gather(near1, world, right_at)
			(right1, list2) = right.mirror_all(world, near2).set_wind(wind).step(list1, step_dt)
			(On({ left: left1, right: right1, pipeline, indices, count, placed: True }), list2, near2)
		}
	}

step_dt : F32
step_dt = 0.016666668

# A light wind with gusts, toward +z and a little sideways.
wind_at : U64 -> { x : F32, y : F32, z : F32 }
wind_at = |tick| {
	t = tick.to_f32() * step_dt
	{ x: 0.6 * Math.sin(0.6 * t), y: 0, z: 1.0 + 1.2 * Math.sin(1.9 * t) }
}

# The most bodies a curtain mirrors (the collider limit of `cloth`).
near_cap : U64
near_cap = 16

# The props, the hider and the hunter near the curtain at `at`, refilled into `near`.
gather : List((Phys.Body, Phys.Shape)), Sim(Port), { x : F32, z : F32 } -> List((Phys.Body, Phys.Shape))
gather = |near, world, at|
	world.fold_bodies(
		near.clear(),
		|acc, body, p|
			if body.slot().to_u64() >= Hunt3.room and (p.x - at.x).abs() < 2.0 and (p.z - at.z).abs() < 1.5 and acc.len() < near_cap {
				match world.shape(body) {
					Ok(shape) => acc.append((body, shape))
					Err(_) => acc
				}
			} else {
				acc
			},
	)

hud_of : (Stats -> U64) -> (W -> U64)
hud_of = |f| |w| f(w.stats)

mode_code : Mode -> U64
mode_code = |mode|
	match mode {
		Menu => 0
		Local => 1
		Lockstep => 2
		Server => 3
	}

# The steps that the gameplay worlds held.
hold_total : Worlds -> U64
hold_total = |p| p.a.hold_count() + p.b.hold_count()

view_code : [First, Third] -> U64
view_code = |v|
	match v {
		First => 1
		Third => 3
	}

spec : Game.Spec(W, Actions(Act))
spec = {
	step_ns: 16666667,
	max_steps: 4,
	stores: [Game.store3("things", things), Game.store3("me", me), Game.store3("marks", marks), Game.store3("bits", bit_lens)],
	systems: [],
	huds: [
		Game.hud("mode", |w| mode_code(w.game.mode)),
		Game.hud("steps", |w| w.phys.a.now()),
		Game.hud("found", |w| w.game.score_a.found),
		Game.hud("wrong", |w| w.game.score_a.wrong),
		Game.hud("shots", |w| w.game.score_a.shots),
		Game.hud("hp", |w| w.game.score_a.hunter_hp),
		Game.hud("rounds", |w| w.game.score_a.rounds),
		Game.hud("view", |w| view_code(w.game.view)),
		Game.hud("serverfound", |w| w.game.score_b.found),
		Game.hud("servershots", |w| w.game.score_b.shots),
		Game.hud("compared", hud_of(|s| s.compared)),
		Game.hud("different", hud_of(|s| s.different)),
		Game.hud("netholds", hud_of(|s| s.net_holds)),
		Game.hud("lost", hud_of(|s| s.lost)),
		Game.hud("holds", |w| hold_total(w.phys)),
		Game.hud("contacts", hud_of(|s| s.contacts)),
		Game.hud("looks", hud_of(|s| s.looks)),
		Game.hud("sparks", hud_of(|s| s.sparks)),
		Game.hud("bursts", hud_of(|s| s.bursts)),
		Game.hud("snapshots", hud_of(|s| s.snapshots)),
		Game.hud("corrections", hud_of(|s| s.corrections)),
		Game.hud("errmm", hud_of(|s| s.err_mm)),
		Game.hud("hidererrmm", hud_of(|s| s.hider_err_mm)),
		Game.hud("lateinputs", hud_of(|s| s.late_inputs)),
		Game.hud("mirrors", hud_of(|s| s.mirrors)),
		Game.hud("fxgpu", hud_of(|s| s.fx_gpu)),
		Game.hud("fxsteps", hud_of(|s| s.fx_steps)),
		Game.hud("curtains", |w| curtains_on(w.drape)),
	],
	react,
	merge: Actions.merge,
}

curtains_on : Drape -> U64
curtains_on = |d|
	match d {
		On(_) => 1
		Loading => 0
	}

# The batch limits of `Solid`: the room, the props and the hider, the hit marker, the debris, the
# hunter; then one record for each curtain.
limits : List(U32)
limits = [16, 40, 1, 40, 1, 1, 1]

# The sun from above and behind the hunter's start, so the faces toward the start are lit.
light : Solid.Light
light = { ..Solid.sun, toward: { x: 0.3, y: 1.0, z: -0.6 } }

# The game part of the model: the loop, the input beside it, the 3D drawing and the target size.
Play : { loop : Loop.State(W, Actions(Act)), mapper : Mapper(Act), contexts : List(Source.Context(Act)), solid : Solid, size : { width : U32, height : U32 } }

Model : { play : Play, note : Str }

frame_spec : Frame.Spec
frame_spec = { surface: "board", at: "play", labels: Game.labels(spec).map(|l| "loop.game.${l}"), ui_every_ns: 250000000 }

phys_worker : Worker.Service
phys_worker = Worker.service(Service.name, Service.start, Service.step)

main = App.{ init!, view, game: Frame.loop(frame_spec, Lens.new(|m| m.play, |m, f| { ..m, play: f(m.play) }), frame_step, out), services: [phys_worker] }

init! : Str, Ctx(Model) => Model
init! = |_flags, ctx| {
	ctx.run!(|io| run!(io))
	ctx.run!(open!)
	hunter = Hunt3.roles.hunter.slot().to_u64()
	(ca, cb) = configs(Local)
	user = {
		phys: {
			ports: { a: 0, b: 0, open: 0 },
			armed: False,
			a: start_of(ca, Port.new(0)),
			b: start_of(cb, Port.new(0)),
			fx: cpu_fx,
			mirror: Mirror.new(64),
			filled: False,
			serving: False,
			debris: 0,
			list: Encoder.new({}),
		},
		game: {
			mode: Menu,
			score_a: Hunt3.start_score,
			score_b: Hunt3.start_score,
			yaw: 0,
			pitch: 0,
			view: First,
			frame: 0,
			book_a: Hunt3.book(ring),
			book_b: Hunt3.book(ring),
			seen_b: List.repeat(0, ring),
			to_a: Net.new(64, empty_msg),
			to_b: Net.new(64, empty_msg),
			parcel: { on: False, at: 0, step: 0, hash: 0, bytes: List.with_capacity(8192) },
			remote: { step: 0, pose: Hunt3.hider_spec.at },
			predicted: List.repeat(empty_seen, ring),
			last_pad: Hunt3.idle,
		},
		stats: { compared: 0, different: 0, net_holds: 0, lost: 0, contacts: 0, looks: 0, sparks: 0, snapshots: 0, corrections: 0, err_mm: 0, hider_err_mm: 0, late_inputs: 0, bursts: 0, mirrors: 0, fx_gpu: 0, fx_steps: 0 },
		things: spawn_range(Store.with_capacity3(40), Hunt3.room, Hunt3.specs.len(), hunter),
		me: spawn_range(Store.with_capacity3(1), hunter, hunter + 1, 0),
		marks: Store.with_capacity3(1).spawn3(marker).0,
		room: spawn_range(Store.with_capacity3(Hunt3.room), 0, Hunt3.room, Hunt3.room),
		bits: spawn_bits(Store.with_capacity3(debris_count), 0),
		drape: Loading,
		near: List.with_capacity(near_cap),
	}
	{
		play: {
			loop: Loop.start(spec, user, Draw.new(256)),
			mapper: Mapper.new({}),
			contexts: bindings,
			solid: Solid.new(65536 + Solid.instance_bytes(limits)),
			size: { width: 800, height: 600 },
		},
		note: "",
	}
}

# The load task of the gameplay worlds: open two services, one for world a and one for world b.
open! : Io(Model) => Try({}, [Canceled])
open! = |io| {
	match Worker.open!(io, phys_worker, Service.start_bytes([])) {
		Ok(port) => io.write!(|m| with_user(m, |w| arm(set_port(w, A, Worker.port_id(port)))))
		Err(e) => io.write!(|m| { ..m, note: Worker.message(e) })
	}
	match Worker.open!(io, phys_worker, Service.start_bytes([])) {
		Ok(port) => io.write!(|m| with_user(m, |w| arm(set_port(w, B, Worker.port_id(port)))))
		Err(e) => io.write!(|m| { ..m, note: Worker.message(e) })
	}
	Ok({})
}

with_user : Model, (W -> W) -> Model
with_user = |m, f| {
	{ play, note } = m
	{ loop, mapper, contexts, solid, size } = play
	{ game, draw, contacts, effects, held } = loop
	{ user, engine } = game
	{ play: { loop: { game: { user: f(user), engine }, draw, contacts, effects, held }, mapper, contexts, solid, size }, note }
}

with_solid : Model, (Solid -> Solid), { width : U32, height : U32 } -> Model
with_solid = |m, f, size| {
	{ play, note } = m
	{ loop, mapper, contexts, solid, size: _ } = play
	{ play: { loop, mapper, contexts, solid: f(solid), size }, note }
}

# The "locked" context is on while the pointer lock holds the mouse. The fallback of `set` names
# no list: one that names `contexts` copies the list at each write (SETFIX).
lock_contexts : List(Source.Context(Act)), Bool -> List(Source.Context(Act))
lock_contexts = |contexts, locked|
	match contexts.get(1) {
		Ok(c) => if (c.on == locked) contexts else contexts.set(1, { ..c, on: locked }) ?? []
		Err(_) => contexts
	}

# The interpolated pose of the hunter, for the camera.
hunter_pose : Store(Thing), F32 -> Phys.Pose
hunter_pose = |s, alpha| s.fold_poses3(alpha, Phys.identity, |_, _, p| p)

# One frame: input, fixed steps, the 3D draw; the list is the posts, then the draw.
frame_step : Play, Frame.Input -> Play
frame_step = |play, i| {
	{ loop, mapper, contexts, solid, size } = play
	contexts1 = lock_contexts(contexts, i.controls.pointer_locked())
	input = Mapper.eval(mapper, contexts1, i.controls, i.now_ns)
	s = Loop.advance(spec, physics, loop, { now_ns: i.now_ns, turn: i.turn, mail: { mail: i.mail, readbacks: i.readbacks }, first: input.first, later: input.later, size })
	{ game, draw, contacts, effects, held } = s
	alpha = Game.alpha(game)
	{ user, engine } = game
	{ phys, game: g, stats, things: t, me: m, marks: k, room, bits: bt, drape, near } = user
	camera = Hunt3.camera(hunter_pose(m, alpha), g.yaw, g.pitch, g.view)
	drawn = solid.begin(camera, size, light).quiet(i.turn != Vsync).batch(room, alpha, 16).batch(t, alpha, 40).batch(k, alpha, 1).batch(bt, alpha, 40)
	third = g.view == Third
	all = if (third) drawn.batch(m, alpha, 1) else drawn
	d = draw_curtains(all, drape).finish()
	{ ports, armed, a, b, fx, mirror, filled, serving, debris, list } = phys
	list1 = list.padded(d.commands().drop_first(4))
	user1 = { phys: { ports, armed, a, b, fx, mirror, filled, serving, debris, list: list1 }, game: g, stats, things: t, me: m, marks: k, room, bits: bt, drape, near }
	{ loop: { game: { user: user1, engine }, draw, contacts, effects, held }, mapper: input.mapper, contexts: contexts1, solid: d, size }
}

# The curtain meshes: the buffers of the last step, with the fixed index buffer. Before the first
# step of the curtains there is nothing to draw.
draw_curtains : Solid, Drape -> Solid
draw_curtains = |solid, drape|
	match drape {
		Loading => solid
		On(h) => if (h.placed) draw_curtain(draw_curtain(solid, h.left, h), h.right, h) else solid
	}

draw_curtain : Solid, Sheet, Hung -> Solid
draw_curtain = |solid, sheet, h|
	match (sheet.positions(), sheet.normals()) {
		(Ok(positions), Ok(normals)) =>
			solid.mesh_stream(
				{
					pipeline: h.pipeline,
					positions: { buffer: positions.id, offset: 0 },
					normals: { buffer: normals.id, offset: 0 },
					indices: { buffer: h.indices, format: Index16 },
					count: h.count,
					colour: curtain_colour,
				},
			)
		_ => solid
	}

out : Play -> Frame.Out
out = |play| {
	commands: play.loop.game.user.phys.list.bytes(),
	changed: Game.changed(play.loop.game),
	run: Continue,
	on_arrival: play.loop.held,
}

# The GPU objects, then a new target and depth texture at each resize. The depth texture of the
# size before is freed at the next resize, so no list of a frame names a freed texture.
scene! : Io(Model) => Try({}, GpuDevice.Error)
scene! = |io| {
	device = GpuDevice.open!(io)?
	render = Render.on(device)
	var $surface = device.target!("board")?
	meshes = Solid.meshes({})
	vertices = device.upload!({ usage: [Vertex], owner: App }, meshes.vertices)?
	indices = device.upload!({ usage: [Index], owner: App }, meshes.indices)?
	camera_buffer = device.buffer!({ size: Solid.camera_bytes, usage: [Uniform], owner: App })?
	instances = device.buffer!({ size: Solid.instance_bytes(limits), usage: [Vertex], owner: App })?
	pipeline = render.pipeline!(Solid.shape(Screen))?
	group = render.bind_group!(pipeline, 0, [Buf(camera_buffer, 0, 0)])?
	var $depth = device.texture!({ width: $surface.width, height: $surface.height, format: Depth32, usage: [Target], owner: App }, [])?
	scene = { target: $surface.id, depth: $depth.id, pipeline: pipeline.id, group: group.id, camera: camera_buffer.id, instances: instances.id, vertices: vertices.id, indices: indices.id, clear: { r: 0.55, g: 0.7, b: 0.9, a: 1 } }
	size = { width: $surface.width, height: $surface.height }
	io.write!(|m| with_solid(m, |sd| sd.ready(scene), size))
	gpu = Gpu.on(device)
	left = Cloth.new!(device, gpu, curtain(left_at.x, left_at.z), |buf| buf.id)
	right = Cloth.new!(device, gpu, curtain(right_at.x, right_at.z), |buf| buf.id)
	config = curtain(left_at.x, left_at.z)
	cloth_indices = device.upload!({ usage: [Index], owner: App }, Cloth.indices(config))?
	mesh_pipeline = render.pipeline!(Solid.mesh_shape(Screen, Cloth.mesh_layout))?
	match (left, right) {
		(Ok(l), Ok(r)) => {
			hung = On({ left: l, right: r, pipeline: mesh_pipeline.id, indices: cloth_indices.id, count: Cloth.index_count(config), placed: False })
			io.write!(|m| with_user(m, |w| { ..w, drape: hung }))
		}
		_ => io.write!(|m| { ..m, note: "curtains refused" })
	}
	back = GpuBack.new!(gpu, fx_config, fx_options, |buf| buf.id)
	note =
		match back {
			Ok(_) => ""
			Err(Refused(why)) => "effects on the CPU: ${Str.join_with(why, "; ")}"
			Err(Failed(e)) => "effects on the CPU: ${GpuDevice.message(e)}"
		}
	match Auto.choose(fx_need, Web, back, Err(Unavailable), Inline.new([])) {
		Ok(chosen) => io.write!(|m| { ..with_user(m, |w| install_fx(w, chosen)), note })
		Err(Refused(why)) => io.write!(|m| { ..m, note: Str.join_with(why, "; ") })
	}
	var $old = 0.U64
	while True {
		$surface = device.resized!($surface)?
		if $old != 0 {
			device.free!($old)
		}
		$old = $depth.id
		$depth = device.texture!({ width: $surface.width, height: $surface.height, format: Depth32, usage: [Target], owner: App }, [])?
		target = $surface.id
		depth = $depth.id
		next = { width: $surface.width, height: $surface.height }
		io.write!(|m| with_solid(m, |sd| sd.retarget(target, depth), next))
	}
}

run! : Io(Model) => Try({}, [Canceled])
run! = |io|
	match scene!(io) {
		Ok({}) => Ok({})
		Err(Canceled) => Err(Canceled)
		Err(e) => {
			io.write!(|m| { ..m, note: "no GPU: ${GpuDevice.message(e)}" })
			Ok({})
		}
	}

number : Str, (Model -> Str) -> View(Model)
number = |label, f| Html.scope("play.loop.game.user.${label}", text_of(f))

pick : Str, Mode -> View(Model)
pick = |id, mode| el("button", [attr("id", id), on_click_with(|m, _| with_user(m, |w| set_mode(w, mode)))], [text(id)])

view : View(Model)
view =
	el(
		"main",
		[],
		[
			el("div", [], [pick("local", Local), pick("lockstep", Lockstep), pick("server", Server)]),
			el(
				"div",
				[attr("style", "position: relative; width: 800px; height: 600px")],
				[
					el("canvas", [attr("data-gpu", "board"), attr("tabindex", "0"), attr("style", "width: 800px; height: 600px; display: block"), Html.on_pointer_down({ capture: False, lock: True, samples: False }, |_, m| m)], []),
					el("div", [attr("id", "crosshair"), attr("style", "position: absolute; left: 50%; top: 50%; transform: translate(-50%, -50%); color: white; font: 20px monospace; pointer-events: none")], [text("+")]),
				],
			),
			el(
				"p",
				[attr("id", "hud")],
				[
					number("mode", |m| "mode ${mode_code(m.play.loop.game.user.game.mode).to_str()} "),
					number("steps", |m| "steps ${m.play.loop.game.user.phys.a.now().to_str()} "),
					number("found", |m| "found ${m.play.loop.game.user.game.score_a.found.to_str()} "),
					number("wrong", |m| "wrong ${m.play.loop.game.user.game.score_a.wrong.to_str()} "),
					number("shots", |m| "shots ${m.play.loop.game.user.game.score_a.shots.to_str()} "),
					number("hp", |m| "hp ${m.play.loop.game.user.game.score_a.hunter_hp.to_str()} "),
					number("rounds", |m| "rounds ${m.play.loop.game.user.game.score_a.rounds.to_str()} "),
					number("view", |m| "view ${view_code(m.play.loop.game.user.game.view).to_str()} "),
					number("lost", |m| "lost ${m.play.loop.game.user.stats.lost.to_str()} "),
					number("serverfound", |m| "serverfound ${m.play.loop.game.user.game.score_b.found.to_str()} "),
					number("servershots", |m| "servershots ${m.play.loop.game.user.game.score_b.shots.to_str()} "),
					number("compared", |m| "compared ${m.play.loop.game.user.stats.compared.to_str()} "),
					number("different", |m| "different ${m.play.loop.game.user.stats.different.to_str()} "),
					number("netholds", |m| "netholds ${m.play.loop.game.user.stats.net_holds.to_str()} "),
					number("holds", |m| "holds ${hold_total(m.play.loop.game.user.phys).to_str()} "),
					number("contacts", |m| "contacts ${m.play.loop.game.user.stats.contacts.to_str()} "),
					number("looks", |m| "looks ${m.play.loop.game.user.stats.looks.to_str()} "),
					number("sparks", |m| "sparks ${m.play.loop.game.user.stats.sparks.to_str()} "),
					number("bursts", |m| "bursts ${m.play.loop.game.user.stats.bursts.to_str()} "),
					number("snapshots", |m| "snapshots ${m.play.loop.game.user.stats.snapshots.to_str()} "),
					number("corrections", |m| "corrections ${m.play.loop.game.user.stats.corrections.to_str()} "),
					number("errmm", |m| "errmm ${m.play.loop.game.user.stats.err_mm.to_str()} "),
					number("hidererrmm", |m| "hidererrmm ${m.play.loop.game.user.stats.hider_err_mm.to_str()} "),
					number("lateinputs", |m| "lateinputs ${m.play.loop.game.user.stats.late_inputs.to_str()} "),
					number("mirrors", |m| "mirrors ${m.play.loop.game.user.stats.mirrors.to_str()} "),
					number("fxgpu", |m| "fxgpu ${m.play.loop.game.user.stats.fx_gpu.to_str()} "),
					number("fxsteps", |m| "fxsteps ${m.play.loop.game.user.stats.fx_steps.to_str()} "),
					number("curtains", |m| "curtains ${curtains_on(m.play.loop.game.user.drape).to_str()}"),
				],
			),
			el("p", [attr("id", "note")], [Html.scope("note", text_of(|m| m.note))]),
		],
	)
