app [Model, main] {
	auto: "../../packages/phys-auto/main.roc",
	core: "../../.tmp/roc-boink/packages/core/main.roc",
	cpu: "../../packages/phys-cpu/main.roc",
	draw: "../../packages/draw/main.roc",
	game: "../../packages/game/main.roc",
	gpu: "../../packages/phys-gpu/main.roc",
	html: "../../.tmp/roc-boink/packages/html/main.roc",
	hunt: "hunt/main.roc",
	input: "../../packages/input/main.roc",
	math: "../../packages/math/main.roc",
	pf: platform "../../.tmp/roc-boink/platforms/web/main.roc",
	phys: "../../packages/phys/main.roc",
	rb: "../../packages/core/main.roc",
	worker: "../../packages/phys-worker/main.roc",
}

import auto.Auto
import auto.Choose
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
import draw.Pen
import draw.Sprites
import game.Link
import game.Loop
import game.Mirror
import gpu.GpuBack
import html.Html exposing [attr, el, on_click_with, text, text_of]
import hunt.Hunt
import hunt.Net
import input.Actions
import input.Mapper
import input.Source
import math.Math
import phys.Phys
import phys.Sim
import rb.Game
import rb.Store
import worker.Port
import worker.Service

# Prop hunt on a 2D side view, in three modes: local, lockstep and server (see README.md).

# Screen pixels of a world unit, and the screen x and y of the world origin.
scale : F32
scale = 30

origin_x : F32
origin_x = 400

origin_y : F32
origin_y = 560

to_screen : Phys.Pose -> Store.Pose
to_screen = |p| { x: origin_x + p.x * scale, y: origin_y - p.y * scale, angle: -2.0 * Math.atan2({ x: p.qw, y: p.qz }) }

# A body of a world as a sprite.
Thing := { at : Phys.Body, x : F32, y : F32, angle : F32, look : Pen.Sprite }.{
	pose : Thing -> Store.Pose
	pose = |t| { x: t.x, y: t.y, angle: t.angle }

	alive : Thing -> Bool
	alive = |_t| True

	body : Thing -> Phys.Body
	body = |t| t.at

	follow : Thing, Phys.Pose -> Thing
	follow = |t, p| {
		s = to_screen(p)
		{ ..t, x: s.x, y: s.y, angle: s.angle }
	}

	draw : Thing, Pen, Store.Pose -> Pen
	draw = |t, pen, at| pen.sprite(t.look, at)
}

# The actions. `Move` and `Aim` hold axis values, so their indexes are below 8.
Act := [Move, Aim, Jump, Fire].{
	index : Act -> U64
	index = |a|
		match a {
			Move => 0
			Aim => 1
			Jump => 8
			Fire => 9
		}
}

# The arrows or A and D walk, up and down aim, Space jumps, F (held) fires.
bindings : List(Source.Context(Act))
bindings = [
	{
		name: "hunter",
		priority: 0,
		on: True,
		bindings: [
			Source.bind(Move, Key(ArrowRight), Down),
			{ action: Move, source: Key(ArrowLeft), mods: [Negate], trigger: Down },
			Source.bind(Move, Key(KeyD), Down),
			{ action: Move, source: Key(KeyA), mods: [Negate], trigger: Down },
			Source.bind(Aim, Key(ArrowUp), Down),
			{ action: Aim, source: Key(ArrowDown), mods: [Negate], trigger: Down },
			Source.bind(Jump, Key(Space), Pressed),
			Source.bind(Fire, Key(KeyF), Down),
		],
	},
]

Mode : [Menu, Local, Lockstep, Server]

Fx : Auto(GpuDevice.Buffer, Encoder.Pipeline)

# The worlds, the mirrors and the frame's command list; `serving`: the server world runs in this step.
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
Msg : { step : U64, pad : Hunt.Pad, seen : U64, x : F32, y : F32, qz : F32, qw : F32, found : U64 }

# A snapshot of the server on its way to the client.
Parcel : { on : Bool, at : U64, step : U64, hash : U64, bytes : List(U8) }

# What the client read in a view: its hunter, the hider and the state hash.
Seen : { step : U64, hx : F32, hy : F32, dx : F32, dy : F32, hash : U64 }

# The match: the mode, the roles, the scores of world a and world b, the loopback.
Match : {
	mode : Mode,
	roles : Hunt.Roles,
	score_a : Hunt.Score,
	score_b : Hunt.Score,
	face : F32,
	frame : U64,
	book_a : List(Hunt.Entry),
	book_b : List(Hunt.Entry),
	seen_b : List(U64),
	to_a : Net(Msg),
	to_b : Net(Msg),
	parcel : Parcel,
	remote : { step : U64, pose : Phys.Pose },
	predicted : List(Seen),
	last_pad : Hunt.Pad,
}

Stats : {
	compared : U64,
	different : U64,
	net_holds : U64,
	lost : U64,
	contacts : U64,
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

W : { phys : Worlds, game : Match, stats : Stats, things : Store(Thing), bits : Store(Thing) }

things : Game.Lens(W, Store(Thing))
things = { get: |w| w.things, over: |w, f| { ..w, things: f(w.things) } }

bits : Game.Lens(W, Store(Thing))
bits = { get: |w| w.bits, over: |w, f| { ..w, bits: f(w.bits) } }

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

debris_count : U64
debris_count = 40

decor_count : U64
decor_count = 12

burst_size : U64
burst_size = 8

base : Phys.Config
base = { ..Phys.config(32), dims: D2, keep: 32, hash_every: 1, events_cap: 64, asks_cap: 8, out: { poses: All, velocities: True } }

# The configs of world a and world b in each mode.
configs : Mode -> (Phys.Config, Phys.Config)
configs = |mode|
	match mode {
		Lockstep => ({ ..base, sync: Lockstep, latency: Fixed(2) }, { ..base, sync: Lockstep, latency: Fixed(2) })
		Server => ({ ..base, sync: Predict, latency: WhenReady({ max: 2 }), history: 64 }, { ..base, sync: Authority, latency: Fixed(2), history: 64 })
		_ => ({ ..base, latency: Fixed(2) }, { ..base, latency: Fixed(2) })
	}

fx_config : Phys.Config
fx_config = { ..Phys.config(96), dims: D2, class: Cosmetic, latency: Fixed(2), events_cap: 64, asks_cap: 4 }

fx_options : GpuBack.Options
fx_options = { ..GpuBack.options, cell: 1.0, grid: { w: 64, h: 32 }, origin: { x: -32.0, y: -8.0 }, tag: 0x4855 }

debris_spec : Phys.Spec
debris_spec = { kind: Dynamic, shape: Box({ hx: 0.1, hy: 0.1, hz: 0.1 }), material: 0, layer: 2, mask: 3, report: True, bullet: False, at: { ..Phys.identity, x: 0.0, y: -30.0 } }

decor_spec : Phys.Spec
decor_spec = { ..debris_spec, shape: Box({ hx: 0.15, hy: 0.15, hz: 0.15 }), report: False }

wall_spec : F32, F32, F32, F32 -> Phys.Spec
wall_spec = |hx, hy, x, y| { kind: Static, shape: Box({ hx, hy, hz: 1.0 }), material: 0, layer: 1, mask: 3, report: False, bullet: False, at: { ..Phys.identity, x, y } }

# What the effects world spawns: debris, decoration, the room, mirrors (boxes and circles).
fx_need : Choose.Need
fx_need = {
	config: fx_config,
	bodies: [
		debris_spec,
		decor_spec,
		wall_spec(13.0, 1.0, 0.0, -1.0),
		{ ..debris_spec, kind: Kinematic, shape: Box({ hx: 0.5, hy: 0.5, hz: 0.5 }), report: False },
		{ ..debris_spec, kind: Kinematic, shape: Sphere({ r: 0.5 }), report: False },
	],
}

no_gpu : Try(GpuBack(GpuDevice.Buffer, Encoder.Pipeline), [Unavailable])
no_gpu = Err(Unavailable)

# The effects world on the CPU of the main thread, before the GPU world loads or when none does.
cpu_fx : Sim(Fx)
cpu_fx = start_of(fx_config, Auto.choose(fx_need, Web, no_gpu, Err(Unavailable), Inline.new([])) ?? crash "the CPU takes the effects world")

# Proxies of the gameplay bodies past the room, and not the hunter's capsule.
mirror_rule : Mirror.Rule
mirror_rule = { layer: 1, mask: 3, report: False, take: mirror_take }

mirror_take : Phys.Body, Phys.Shape -> Bool
mirror_take = |body, shape|
	body.slot() >= 3 and match shape {
		Capsule(_) => False
		_ => True
	}

# A handle that no body has.
none : Phys.Body
none = Phys.Body.make(0, 0xFFFFFFFF)

empty_msg : Msg
empty_msg = { step: 0, pad: Hunt.idle, seen: 0, x: 0, y: 0, qz: 0, qw: 1, found: 0 }

empty_seen : Seen
empty_seen = { step: 0, hx: 0, hy: 0, dx: 0, dy: 0, hash: 0 }

start_of : Phys.Config, b -> Sim(b) where [b.caps : b -> Phys.Caps]
start_of = |c, backend| Sim.start(c, backend) ?? crash "the world does not take this config"

# The sprites: 0 hunter, 1 hider, 2 crate, 3 barrel, 4 debris, 5 decoration.
look_of : Phys.Spec, U64 -> Pen.Sprite
look_of = |sp, slot| {
	cell = if (slot == 4) 0 else if (slot == 3) 1 else match sp.shape {
		Sphere(_) => 3
		_ => 2
	}
	size =
		match sp.shape {
			Sphere(s) => 2 * s.r
			Box(b) => 2 * b.hx.max(b.hy)
			Capsule(c) => 2 * (c.r + c.half)
			_ => 1
		}
	Pen.sprite_of({ cell, size: (size * scale).to_u32_wrap() })
}

thing_of : U64 -> Thing
thing_of = |slot| {
	sp = Hunt.specs.get(slot) ?? Hunt.hider_spec
	{ at: Phys.Body.make(slot.to_u32_wrap(), 0), x: -100, y: -100, angle: 0, look: look_of(sp, slot) }
}

bit_of : U64 -> Thing
bit_of = |slot| {
	look = if (slot < debris_count) Pen.sprite_of({ cell: 4, size: 6 }) else Pen.sprite_of({ cell: 5, size: 9 })
	{ at: Phys.Body.make(slot.to_u32_wrap(), 0), x: -100, y: -100, angle: 0, look }
}

spawn_things : Store(Thing), U64 -> Store(Thing)
spawn_things = |s, slot|
	if slot < Hunt.specs.len() {
		(s1, _) = s.spawn(thing_of(slot))
		spawn_things(s1, slot + 1)
	} else {
		s
	}

spawn_bits : Store(Thing), U64 -> Store(Thing)
spawn_bits = |s, slot|
	if slot < debris_count + decor_count {
		(s1, _) = s.spawn(bit_of(slot))
		spawn_bits(s1, slot + 1)
	} else {
		s
	}

# The pad of the keyboard hunter. `face` keeps the side of the last walk.
key_pad : Actions(Act), F32 -> Hunt.Pad
key_pad = |input, face| {
	move = input.axis1(Move)
	f = if (move > 0.1) 1 else if (move < -0.1) -1 else face
	{ move, aim: input.axis1(Aim), face: f, jump: input.pressed(Jump), fire: input.down(Fire), lock: False }
}

pad_msg : U64, Hunt.Pad, U64 -> Msg
pad_msg = |step, pad, seen| { ..empty_msg, step, pad, seen }

# The pads of steps 1 to `input_delay` (no one could send them).
prefill : List(Hunt.Entry), U64 -> List(Hunt.Entry)
prefill = |b, step|
	if step <= input_delay {
		prefill(Hunt.put(Hunt.put(b, step, Hunter, Hunt.idle), step, Hider, Hunt.idle), step + 1)
	} else {
		b
	}

# Start the worlds of the mode, when the mode is picked and both ports are open.
arm : W -> W
arm = |w| {
	{ phys, game: g, stats, things: t, bits: bt } = w
	if phys.armed or g.mode == Menu or phys.ports.open < 2 {
		return { phys, game: g, stats, things: t, bits: bt }
	}
	{ ports, armed: _, a: _, b: _, fx, mirror, filled, serving, debris, list } = phys
	(ca, cb) = configs(g.mode)
	(a, roles) = Hunt.arena(start_of(ca, Port.new(ports.a)))
	(b, _) = Hunt.arena(start_of(cb, Port.new(ports.b)))
	game1 = { ..g, roles, book_a: prefill(g.book_a, 1), book_b: prefill(g.book_b, 1) }
	{ phys: { ports, armed: True, a, b, fx, mirror, filled, serving, debris, list }, game: game1, stats, things: t, bits: bt }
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
	{ phys, game: g, stats, things: t, bits: bt } = w
	{ ports, armed, a, b, fx, mirror, filled, serving, debris, list } = phys
	a1 = Link.turn(a, kind, mail.mail)
	b1 = Link.turn(b, kind, mail.mail)
	fx1 = Link.turn(fx, kind, mail.readbacks)
	{ mode, roles, score_a, score_b, face, frame, book_a, book_b, seen_b, to_a, to_b, parcel, remote, predicted, last_pad } = g
	now = frame + 1
	match mode {
		Lockstep => {
			(to_a1, book_a1) = drain_pads(to_a, book_a, now, Hider)
			(to_b1, book_b1) = drain_pads(to_b, book_b, now, Hunter)
			{ phys: { ports, armed, a: a1, b: b1, fx: fx1, mirror, filled, serving, debris, list: list.reset() }, game: { mode, roles, score_a, score_b, face, frame: now, book_a: book_a1, book_b: book_b1, seen_b, to_a: to_a1, to_b: to_b1, parcel, remote, predicted, last_pad }, stats, things: t, bits: bt }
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
			(a2, parcel2, stats1) = receive(a1, parcel1, predicted, roles, stats, now)
			{ phys: { ports, armed, a: a2, b: b2, fx: fx1, mirror, filled, serving, debris, list: list.reset() }, game: { mode, roles, score_a, score_b, face, frame: now, book_a, book_b: book_b1, seen_b: seen_b1, to_a: to_a1, to_b: to_b1, parcel: parcel2, remote: remote1, predicted, last_pad }, stats: stats1, things: t, bits: bt }
		}
		_ => { phys: { ports, armed, a: a1, b: b1, fx: fx1, mirror, filled, serving, debris, list: list.reset() }, game: { mode, roles, score_a, score_b, face, frame: now, book_a, book_b, seen_b, to_a, to_b, parcel, remote, predicted, last_pad }, stats, things: t, bits: bt }
	}
}

drain_pads : Net(Msg), List(Hunt.Entry), U64, [Hunter, Hider] -> (Net(Msg), List(Hunt.Entry))
drain_pads = |net, book, now, role| {
	(net1, msg, got) = net.recv(now, empty_msg)
	if got {
		drain_pads(net1, Hunt.put(book, msg.step, role, msg.pad), now, role)
	} else {
		(net1, book)
	}
}

drain_inputs : Net(Msg), List(Hunt.Entry), List(U64), U64 -> (Net(Msg), List(Hunt.Entry), List(U64))
drain_inputs = |net, book, seen, now| {
	(net1, msg, got) = net.recv(now, empty_msg)
	if got {
		drain_inputs(net1, Hunt.put(book, msg.step, Hunter, msg.pad), poke(seen, msg.step % seen.len(), msg.seen), now)
	} else {
		(net1, book, seen)
	}
}

drain_states : Net(Msg), { step : U64, pose : Phys.Pose }, U64 -> (Net(Msg), { step : U64, pose : Phys.Pose })
drain_states = |net, remote, now| {
	(net1, msg, got) = net.recv(now, empty_msg)
	if got {
		drain_states(net1, { step: msg.seen, pose: { ..Phys.identity, x: msg.x, y: msg.y, qz: msg.qz, qw: msg.qw } }, now)
	} else {
		(net1, remote)
	}
}

# A server snapshot came: the client corrects (`Sim.correct`) and measures the prediction error.
receive : Sim(Port), Parcel, List(Seen), Hunt.Roles, Stats, U64 -> (Sim(Port), Parcel, Stats)
receive = |a, parcel, predicted, roles, stats, now|
	if !parcel.on or parcel.at > now {
		(a, parcel, stats)
	} else {
		n = parcel.step
		mine = predicted.get(n % predicted.len()) ?? empty_seen
		known = mine.step == n
		same = known and parcel.hash != 0 and mine.hash == parcel.hash
		a1 = a.correct(if (same) a.now() else n, parcel.bytes)
		hunter = Hunt.snapshot_pose(parcel.bytes, roles.hunter) ?? Phys.identity
		hider = Hunt.snapshot_pose(parcel.bytes, roles.hider) ?? Phys.identity
		e = if (known) Hunt.distance(hunter, { ..Phys.identity, x: mine.hx, y: mine.hy }) else 0
		d = if (known) Hunt.distance(hider, { ..Phys.identity, x: mine.dx, y: mine.dy }) else 0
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
	{ phys, game: g, stats, things: t, bits: bt } = w
	if !phys.armed {
		return ({ phys, game: g, stats, things: t, bits: bt }, False)
	}
	{ ports, armed, a, b, fx, mirror, filled, serving, debris, list } = phys
	(a1, ga) = Link.ready(a)
	match g.mode {
		Lockstep => {
			(b1, gb) = Link.ready(b)
			(_, ia) = Hunt.entry(g.book_a, a1.now())
			(_, ib) = Hunt.entry(g.book_b, b1.now())
			waits = ga and gb and !(ia and ib)
			({ phys: { ports, armed, a: a1, b: b1, fx, mirror, filled, serving, debris, list }, game: g, stats: { ..stats, net_holds: if (waits) stats.net_holds + 1 else stats.net_holds }, things: t, bits: bt }, ga and gb and ia and ib)
		}
		Server => {
			(b1, gb) = Link.ready(b)
			({ phys: { ports, armed, a: a1, b: b1, fx, mirror, filled, serving, debris, list }, game: g, stats, things: t, bits: bt }, ga and gb)
		}
		_ => ({ phys: { ports, armed, a: a1, b, fx, mirror, filled, serving, debris, list }, game: g, stats, things: t, bits: bt }, ga)
	}
}

# Gate the gameplay worlds: lockstep compares the two view hashes; server mode keeps the client view.
gate : W, List(Phys.Event) -> (W, List(Phys.Event))
gate = |w, events| {
	{ phys, game: g, stats, things: t, bits: bt } = w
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
	{ mode, roles, score_a, score_b, face, frame, book_a, book_b, seen_b, to_a, to_b, parcel, remote, predicted, last_pad } = g
	predicted1 = if (mode == Server) note_view(predicted, a1, roles) else predicted
	({ phys: { ports, armed, a: a1, b: b1, fx, mirror, filled, serving, debris, list }, game: { mode, roles, score_a, score_b, face, frame, book_a, book_b, seen_b, to_a, to_b, parcel, remote, predicted: predicted1, last_pad }, stats: stats1, things: t, bits: bt }, found)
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

note_view : List(Seen), Sim(Port), Hunt.Roles -> List(Seen)
note_view = |predicted, a, roles| {
	v = a.view_step()
	h = a.pose(roles.hunter) ?? Phys.identity
	d = a.pose(roles.hider) ?? Phys.identity
	poke(predicted, v % predicted.len(), { step: v, hx: h.x, hy: h.y, dx: d.x, dy: d.y, hash: a.hash(v) ?? 0 })
}

# Once a step: the pads, shots and drives of the mode, then the entities follow the views.
react : W, Game.Ctx(Actions(Act)) -> W
react = |w, c| {
	{ phys, game: g, stats, things: t, bits: bt } = w
	(phys1, g1, stats1) =
		match g.mode {
			Local => local_step(phys, g, stats, c)
			Lockstep => lock_step(phys, g, stats, c)
			Server => server_step(phys, g, stats, c)
			Menu => (phys, g, stats)
		}
	t1 = Link.follow(t, phys1.a)
	bt1 = Link.follow(bt, phys1.fx)
	{ phys: phys1, game: g1, stats: stats1, things: t1, bits: bt1 }
}

local_step : Worlds, Match, Stats, Game.Ctx(Actions(Act)) -> (Worlds, Match, Stats)
local_step = |p, g, stats, c| {
	{ ports, armed, a, b, fx, mirror, filled, serving, debris, list } = p
	{ mode, roles, score_a, score_b, face, frame, book_a, book_b, seen_b, to_a, to_b, parcel, remote, predicted, last_pad } = g
	pad = key_pad(c.input, face)
	bot = Hunt.bot(a.now(), a, roles)
	(a1, score_a1) = Hunt.play(a, roles, score_a, pad, bot)
	({ ports, armed, a: a1, b, fx, mirror, filled, serving, debris, list }, { mode, roles, score_a: score_a1, score_b, face: pad.face, frame, book_a, book_b, seen_b, to_a, to_b, parcel, remote, predicted, last_pad }, stats)
}

# Lockstep: each peer books its pad for `input_delay` steps later, sends it, and plays its book.
lock_step : Worlds, Match, Stats, Game.Ctx(Actions(Act)) -> (Worlds, Match, Stats)
lock_step = |p, g, stats, c| {
	{ ports, armed, a, b, fx, mirror, filled, serving, debris, list } = p
	{ mode, roles, score_a, score_b, face, frame, book_a, book_b, seen_b, to_a, to_b, parcel, remote, predicted, last_pad } = g
	m = a.now()
	pad = key_pad(c.input, face)
	bot = Hunt.bot(b.now(), b, roles)
	at = m + input_delay
	book_a1 = Hunt.put(book_a, at, Hunter, pad)
	book_b1 = Hunt.put(book_b, b.now() + input_delay, Hider, bot)
	to_b1 = to_b.send(frame + lock_lag(to_b.sends()), pad_msg(at, pad, 0))
	to_a1 = to_a.send(frame + lock_lag(to_a.sends()), pad_msg(b.now() + input_delay, bot, 0))
	(ea, _) = Hunt.entry(book_a1, m)
	(eb, _) = Hunt.entry(book_b1, b.now())
	(a1, score_a1) = Hunt.play(a, roles, score_a, ea.hunter, ea.hider)
	(b1, score_b1) = Hunt.play(b, roles, score_b, eb.hunter, eb.hider)
	({ ports, armed, a: a1, b: b1, fx, mirror, filled, serving, debris, list }, { mode, roles, score_a: score_a1, score_b: score_b1, face: pad.face, frame, book_a: book_a1, book_b: book_b1, seen_b, to_a: to_a1, to_b: to_b1, parcel, remote, predicted, last_pad }, stats)
}

# Server mode: the client (a) predicts and sends its pads; the server (b) validates shots and sends states and snapshots.
server_step : Worlds, Match, Stats, Game.Ctx(Actions(Act)) -> (Worlds, Match, Stats)
server_step = |p, g, stats, c| {
	{ ports, armed, a, b, fx, mirror, filled, serving: _, debris, list } = p
	{ mode, roles, score_a, score_b, face, frame, book_a, book_b, seen_b, to_a, to_b, parcel, remote, predicted, last_pad } = g
	m = a.now()
	pad = key_pad(c.input, face)
	(a1, score_a1) = Hunt.predict(a, roles, score_a, pad, remote.pose)
	to_b1 = to_b.send(frame + net_delay, pad_msg(m, pad, remote.step))
	serving = m > lead
	n = b.now()
	(e, _) = Hunt.entry(book_b, n)
	got = e.step == n and e.got_hunter
	pad_s = if (got) e.hunter else { ..last_pad, jump: False }
	seen = seen_b.get(n % seen_b.len()) ?? 0
	newest = b.view_step()
	at = if (seen > 0 and seen <= newest and seen + 30 >= newest) seen else newest
	(b1, score_b1, to_a1) = if (serving) serve(b, at, roles, score_b, pad_s, frame, to_a) else (b, score_b, to_a)
	late = if (serving and !got) stats.late_inputs + 1 else stats.late_inputs
	({ ports, armed, a: a1, b: b1, fx, mirror, filled, serving, debris, list }, { mode, roles, score_a: score_a1, score_b: score_b1, face: pad.face, frame, book_a, book_b, seen_b, to_a: to_a1, to_b: to_b1, parcel, remote, predicted, last_pad: pad_s }, { ..stats, late_inputs: late })
}

serve : Sim(Port), U64, Hunt.Roles, Hunt.Score, Hunt.Pad, U64, Net(Msg) -> (Sim(Port), Hunt.Score, Net(Msg))
serve = |b, at, roles, score, pad, frame, net| {
	n = b.now()
	d = b.pose(roles.hider) ?? Hunt.hider_spec.at
	state = { ..empty_msg, step: n, seen: b.view_step(), x: d.x, y: d.y, qz: d.qz, qw: d.qw, found: score.found }
	bot = Hunt.bot(n, b, roles)
	(b1, score1) = Hunt.play_at(b, at, roles, score, pad, bot)
	(b2, _) = if (n % snapshot_every == 0) b1.snapshot() else (b1, 0)
	(b2, score1, net.send(frame + net_delay, state))
}

# Mirrors, the gameplay seals, then the effects world: its room once, debris after a hit, its step.
seal : W, Draw, Mail, List(Phys.Event) -> (W, Draw, List(Phys.Event))
seal = |w, pen, mail, events| {
	{ phys, game: g, stats, things: t, bits: bt } = w
	{ ports, armed, a, b, fx, mirror, filled, serving, debris, list } = phys
	fx1 = if (filled) fx else fill(fx)
	(mirror1, fx2) = mirror.update(a, fx1, mirror_rule)
	hit = g.score_a.burst
	fx3 = burst(fx2, g.score_a, debris, 0)
	(a1, list1) = Link.seal(a, list, mail.mail)
	(b1, list2) = if (g.mode == Lockstep or serving) Link.seal(b, list1, mail.mail) else (b, list1)
	(fx4, list3, found) = Link.fx(fx3, list2, mail.readbacks, events)
	debris1 = if (hit) (debris + burst_size) % debris_count else debris
	stats1 = { ..stats, bursts: if (hit) stats.bursts + 1 else stats.bursts, mirrors: mirror1.count(), fx_gpu: if (fx4.caps().determinism == Device) 1 else 0, fx_steps: fx4.now() }
	({ phys: { ports, armed, a: a1, b: b1, fx: fx4, mirror: mirror1, filled: True, serving, debris: debris1, list: list3 }, game: g, stats: stats1, things: t, bits: bt }, pen, found)
}

# The effects world's bodies: debris first (they report, so they take the low slots), decoration, room.
fill : Sim(Fx) -> Sim(Fx)
fill = |s| {
	s1 = add_n(s, debris_spec, debris_count, 0)
	s2 = add_decor(s1, 0)
	(s3, _) = s2.add(wall_spec(13.0, 1.0, 0.0, -1.0))
	(s4, _) = s3.add(wall_spec(1.0, 9.0, -13.0, 8.0))
	(s5, _) = s4.add(wall_spec(1.0, 9.0, 13.0, 8.0))
	s5
}

add_n : Sim(Fx), Phys.Spec, U64, U64 -> Sim(Fx)
add_n = |s, sp, n, i|
	if i < n {
		(s1, _) = s.add({ ..sp, at: { ..Phys.identity, x: i.to_f32() * 0.3 - 6.0, y: -30.0 } })
		add_n(s1, sp, n, i + 1)
	} else {
		s
	}

add_decor : Sim(Fx), U64 -> Sim(Fx)
add_decor = |s, i|
	if i < decor_count {
		(s1, _) = s.add({ ..decor_spec, at: { ..Phys.identity, x: i.to_f32() * 1.9 - 10.5, y: 0.15 + (i % 3).to_f32() * 0.3 } })
		add_decor(s1, i + 1)
	} else {
		s
	}

# A burst of debris at the hit of this step. With no hit it drives `none`, which does nothing.
burst : Sim(Fx), Hunt.Score, U64, U64 -> Sim(Fx)
burst = |s, score, next, k|
	if k < burst_size {
		body = if (score.burst) Phys.Body.make(((next + k) % debris_count).to_u32_wrap(), 0) else none
		x = score.hit_x + 0.1 * k.to_f32() - 0.35
		y = score.hit_y + 0.15
		s1 = s.drive(body, Place({ ..Phys.identity, x, y })).drive(body, Kick({ ix: (k.to_f32() - 3.5) * 0.03, iy: 0.25, iz: 0.0 }))
		burst(s1, score, next, k + 1)
	} else {
		s
	}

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

spec : Game.Spec(W, Actions(Act))
spec = {
	step_ns: 16666667,
	max_steps: 4,
	stores: [Game.store("things", things), Game.store("bits", bits)],
	systems: [],
	huds: [
		Game.hud("mode", |w| mode_code(w.game.mode)),
		Game.hud("steps", |w| w.phys.a.now()),
		Game.hud("found", |w| w.game.score_a.found),
		Game.hud("wrong", |w| w.game.score_a.wrong),
		Game.hud("shots", |w| w.game.score_a.shots),
		Game.hud("hp", |w| w.game.score_a.hunter_hp),
		Game.hud("serverfound", |w| w.game.score_b.found),
		Game.hud("servershots", |w| w.game.score_b.shots),
		Game.hud("compared", hud_of(|s| s.compared)),
		Game.hud("different", hud_of(|s| s.different)),
		Game.hud("netholds", hud_of(|s| s.net_holds)),
		Game.hud("lost", hud_of(|s| s.lost)),
		Game.hud("holds", |w| hold_total(w.phys)),
		Game.hud("contacts", hud_of(|s| s.contacts)),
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
	],
	react,
	merge: Actions.merge,
}

# The game part of the model: the loop, and the input beside it.
Play : { loop : Loop.State(W, Actions(Act)), mapper : Mapper(Act), contexts : List(Source.Context(Act)) }

Model : { play : Play, note : Str }

frame_spec : Frame.Spec
frame_spec = { surface: "board", at: "play", labels: Game.labels(spec).map(|l| "loop.game.${l}"), ui_every_ns: 250000000 }

phys_worker : Worker.Service
phys_worker = Worker.service(Service.name, Service.start, Service.step)

main = App.{ init!, view, game: Frame.loop(frame_spec, Lens.new(|m| m.play, |m, f| { ..m, play: f(m.play) }), frame_step, out), services: [phys_worker] }

limits : List(U32)
limits = [16, 64]

init! : Str, Ctx(Model) => Model
init! = |_flags, ctx| {
	ctx.run!(|io| run!(io))
	ctx.run!(open!)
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
			roles: { hunter: Phys.Body.make(4, 0), hider: Phys.Body.make(3, 0), first_prop: 5 },
			score_a: Hunt.start_score,
			score_b: Hunt.start_score,
			face: 1,
			frame: 0,
			book_a: Hunt.book(ring),
			book_b: Hunt.book(ring),
			seen_b: List.repeat(0, ring),
			to_a: Net.new(64, empty_msg),
			to_b: Net.new(64, empty_msg),
			parcel: { on: False, at: 0, step: 0, hash: 0, bytes: List.with_capacity(4096) },
			remote: { step: 0, pose: Hunt.hider_spec.at },
			predicted: List.repeat(empty_seen, ring),
			last_pad: Hunt.idle,
		},
		stats: { compared: 0, different: 0, net_holds: 0, lost: 0, contacts: 0, sparks: 0, snapshots: 0, corrections: 0, err_mm: 0, hider_err_mm: 0, late_inputs: 0, bursts: 0, mirrors: 0, fx_gpu: 0, fx_steps: 0 },
		things: spawn_things(Store.with_capacity(Hunt.specs.len()), 3),
		bits: spawn_bits(Store.with_capacity(debris_count + decor_count), 0),
	}
	{
		play: { loop: Loop.start(spec, user, Draw.new(65536 + Draw.instance_bytes(limits))), mapper: Mapper.new({}), contexts: bindings },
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
	{ loop, mapper, contexts } = play
	{ game, draw, contacts, effects, held } = loop
	{ user, engine } = game
	{ play: { loop: { game: { user: f(user), engine }, draw, contacts, effects, held }, mapper, contexts }, note }
}

with_draw : Model, (Draw -> Draw) -> Model
with_draw = |m, f| {
	{ play, note } = m
	{ loop, mapper, contexts } = play
	{ game, draw, contacts, effects, held } = loop
	{ play: { loop: { game, draw: f(draw), contacts, effects, held }, mapper, contexts }, note }
}

# One frame: input, fixed steps, sprites; the list is the GPU records and posts, then the draw.
frame_step : Play, Frame.Input -> Play
frame_step = |play, i| {
	{ loop, mapper, contexts } = play
	input = Mapper.eval(mapper, contexts, i.controls, i.now_ns)
	s = Loop.advance(spec, physics, loop, { now_ns: i.now_ns, turn: i.turn, mail: { mail: i.mail, readbacks: i.readbacks }, first: input.first, later: input.later, size: { width: 800, height: 600 } })
	{ game, draw, contacts, effects, held } = s
	alpha = Game.alpha(game)
	d = draw.batch(game.user.things, alpha, 16).batch(game.user.bits, alpha, 64).finish()
	{ user, engine } = game
	{ phys, game: g, stats, things: t, bits: bt } = user
	{ ports, armed, a, b, fx, mirror, filled, serving, debris, list } = phys
	list1 = list.padded(d.commands().drop_first(4))
	user1 = { phys: { ports, armed, a, b, fx, mirror, filled, serving, debris, list: list1 }, game: g, stats, things: t, bits: bt }
	{ loop: { game: { user: user1, engine }, draw: d, contacts, effects, held }, mapper: input.mapper, contexts }
}

out : Play -> Frame.Out
out = |play| {
	commands: play.loop.game.user.phys.list.bytes(),
	changed: Game.changed(play.loop.game),
	run: Continue,
	on_arrival: play.loop.held,
}

# A square with a dark edge, for `atlas`.
square : U32, F32, F32 -> U32
square = |rgb, u, v| if (u < 0.1 or u > 0.9 or v < 0.1 or v > 0.9) rgb.shr_zf_wrap(1).bitwise_and(0x7F7F7F).bitwise_or(0xFF00_0000) else rgb.bitwise_or(0xFF00_0000)

atlas_color : U32, F32, F32 -> U32
atlas_color = |cell, u, v|
	match cell {
		0 => Sprites.disc(0x003838E8, u, v)
		1 => square(0x00306A9E, u, v)
		2 => square(0x002B5A8B, u, v)
		3 => Sprites.disc(0x00A08860, u, v)
		4 => square(0x0040D0F0, u, v)
		_ => square(0x0050B050, u, v)
	}

# The GPU objects, then the effects world on the device (`Auto` falls back to the CPU), then resizes.
scene! : Io(Model) => Try({}, GpuDevice.Error)
scene! = |io| {
	device = GpuDevice.open!(io)?
	render = Render.on(device)
	var $surface = device.target!("board")?
	atlas = Sprites.atlas(6, 16, atlas_color)
	texture = device.texture!({ width: atlas.width, height: atlas.height, format: Rgba8, usage: [Sampled], owner: App }, atlas.bytes)?
	sampler = device.sampler!({ filter: Linear, wrap: Clamp })?
	view_buffer = device.buffer!({ size: Sprites.view_bytes, usage: [Uniform], owner: App })?
	instances = device.buffer!({ size: Draw.instance_bytes(limits), usage: [Storage], owner: App })?
	pipeline = render.pipeline!(Sprites.shape(Screen))?
	group = render.bind_group!(pipeline, 0, [Buf(view_buffer, 0, 0), Buf(instances, 0, 0), Tex(texture), Samp(sampler)])?
	ready_scene = { target: $surface.id, pipeline: pipeline.id, group: group.id, view: view_buffer.id, instances: instances.id, cells: 6, clear: { r: 0.05, g: 0.06, b: 0.1, a: 1 } }
	io.write!(|m| with_draw(m, |d| d.ready(ready_scene)))
	back = GpuBack.new!(Gpu.on(device), fx_config, fx_options, |buf| buf.id)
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
	while True {
		$surface = device.resized!($surface)?
		target = $surface.id
		io.write!(|m| with_draw(m, |d| d.retarget(target)))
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
			el("canvas", [attr("data-gpu", "board"), attr("tabindex", "0"), attr("style", "width: 800px; height: 600px; display: block")], []),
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
					number("serverfound", |m| "serverfound ${m.play.loop.game.user.game.score_b.found.to_str()} "),
					number("servershots", |m| "servershots ${m.play.loop.game.user.game.score_b.shots.to_str()} "),
					number("compared", |m| "compared ${m.play.loop.game.user.stats.compared.to_str()} "),
					number("different", |m| "different ${m.play.loop.game.user.stats.different.to_str()} "),
					number("netholds", |m| "netholds ${m.play.loop.game.user.stats.net_holds.to_str()} "),
					number("lost", |m| "lost ${m.play.loop.game.user.stats.lost.to_str()} "),
					number("holds", |m| "holds ${hold_total(m.play.loop.game.user.phys).to_str()} "),
					number("contacts", |m| "contacts ${m.play.loop.game.user.stats.contacts.to_str()} "),
					number("sparks", |m| "sparks ${m.play.loop.game.user.stats.sparks.to_str()} "),
					number("bursts", |m| "bursts ${m.play.loop.game.user.stats.bursts.to_str()} "),
					number("snapshots", |m| "snapshots ${m.play.loop.game.user.stats.snapshots.to_str()} "),
					number("corrections", |m| "corrections ${m.play.loop.game.user.stats.corrections.to_str()} "),
					number("errmm", |m| "errmm ${m.play.loop.game.user.stats.err_mm.to_str()} "),
					number("hidererrmm", |m| "hidererrmm ${m.play.loop.game.user.stats.hider_err_mm.to_str()} "),
					number("lateinputs", |m| "lateinputs ${m.play.loop.game.user.stats.late_inputs.to_str()} "),
					number("mirrors", |m| "mirrors ${m.play.loop.game.user.stats.mirrors.to_str()} "),
					number("fxgpu", |m| "fxgpu ${m.play.loop.game.user.stats.fx_gpu.to_str()} "),
					number("fxsteps", |m| "fxsteps ${m.play.loop.game.user.stats.fx_steps.to_str()}"),
				],
			),
			el("p", [attr("id", "note")], [Html.scope("note", text_of(|m| m.note))]),
		],
	)
