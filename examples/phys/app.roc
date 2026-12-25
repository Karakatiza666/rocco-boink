app [Model, main] {
	core: "../../.tmp/roc-boink/packages/core/main.roc",
	cpu: "../../packages/phys-cpu/main.roc",
	pf: platform "../../.tmp/roc-boink/platforms/web/main.roc",
	phys: "../../packages/phys/main.roc",
	worker: "../../packages/phys-worker/main.roc",
}

import core.App
import core.Ctx
import core.Encoder
import core.Frame
import core.Io
import core.Lens
import core.View
import core.Worker
import cpu.Inline
import phys.Phys
import phys.Sim
import worker.Port
import worker.Service

# Balls that fall on a slab, in a physics world in a Worker (`Port`). The same script also runs
# in a world on the main thread (`Inline`), and each step compares what the two read: the hash
# of the world and the pose of the first ball. README.md of this folder.

Game : {
	ready : Bool,
	sim : Sim(Port),
	reference : Sim(Inline),
	pen : Encoder,
	steps : U64,
	different : U64,
	held : Bool,
	send : Bool,
	changed : U64,
	line : Str,
}

Model : { game : Game }

last_step : U64
last_step = 240

config : Phys.Config
config = { ..Phys.config(32), hash_every: 1 }

physics : Worker.Service
physics = Worker.service(Service.name, Service.start, Service.step)

main = App.{ init!, view, game: game_loop, services: [physics] }

init! : Str, Ctx(Model) => Model
init! = |_args, ctx| {
	ctx.run!(open!)
	{
		game: {
			ready: Bool.False,
			sim: Sim.start(config, Port.new(0)) ?? crash "the Worker world does not take this config",
			reference: Sim.start(config, Inline.new([])) ?? crash "the inline world does not take this config",
			pen: Encoder.new({}),
			steps: 0,
			different: 0,
			held: Bool.False,
			send: Bool.False,
			changed: 0,
			line: "opening",
		},
	}
}

# The load task: open the service, then start the world on its port.
open! : Io(Model) => Try({}, [Canceled])
open! = |io| {
	match Worker.open!(io, physics, Service.start_bytes([])) {
		Ok(port) =>
			match Sim.start(config, Port.new(Worker.port_id(port))) {
				Ok(sim) => io.write!(|m| { game: { ..m.game, sim, ready: Bool.True } })
				Err(_) => io.write!(|m| { game: { ..m.game, line: "refused" } })
			}
		Err(e) => io.write!(|m| { game: { ..m.game, line: Worker.message(e) } })
	}
	Ok({})
}

# The script of the game, by step: a slab, then a ball every 20 steps and a kick.
play : Sim(b) -> Sim(b)
play = |s| {
	n = s.now()
	if n == 1 {
		(s1, _) = s.add({ kind: Static, shape: Box({ hx: 10.0, hy: 1.0, hz: 10.0 }), material: 0, layer: 1, mask: 1, report: False, bullet: False, at: { ..Phys.identity, y: -1.0 } })
		ball(s1, 0.0)
	} else if n % 20 == 0 and n <= 160 {
		ball(s, (n % 60).to_f32() / 100.0)
	} else if n == 90 {
		s.drive(Phys.Body.make(1, 0), Kick({ ix: 2.0, iy: 5.0, iz: 0.0 }))
	} else {
		s
	}
}

ball : Sim(b), F32 -> Sim(b)
ball = |s, x| {
	(s1, _) = s.add({ kind: Dynamic, shape: Sphere({ r: 0.5 }), material: 0, layer: 1, mask: 1, report: True, bullet: False, at: { ..Phys.identity, x, y: 4.0 } })
	s1
}

# What the game reads of a step, as words: the view, its hash and the first ball.
read : Sim(b) -> List(U64)
read = |s| {
	p = s.pose(Phys.Body.make(1, 0)) ?? Phys.identity
	[s.view_step(), s.hash(s.view_step()) ?? 0, p.x.to_bits().to_u64(), p.y.to_bits().to_u64(), p.z.to_bits().to_u64()]
}

# One turn: at most one gameplay step. A step that waits for the Worker holds, and both worlds
# run it in a later turn.
turn : Game, Frame.Input -> Game
turn = |g, input| {
	{ ready, sim, reference, pen, steps, different, held: _, send: _, changed: _, line } = g
	if !ready or steps >= last_step {
		{ ready, sim, reference, pen, steps, different, held: Bool.False, send: Bool.False, changed: 0, line }
	} else {
		turned = sim.turn(input.turn).take(input.mail)
		if !turned.can_run() {
			(waiting, _) = turned.gate()
			{ ready, sim: waiting, reference, pen, steps, different, held: Bool.True, send: Bool.False, changed: 0, line }
		} else {
			(s1, _) = turned.gate()
			(r1, _) = reference.turn(input.turn).take({}).gate()
			seen = read(s1)
			wrong = if (seen == read(r1)) different else different + 1
			(s2, pen2) = play(s1).seal(pen.reset())
			(r2, _) = play(r1).seal({})
			done = steps + 1
			height = (s2.pose(Phys.Body.make(1, 0)) ?? Phys.identity).y
			text = "${if (done == last_step) "done" else "running"}: steps ${done.to_str()}, different ${wrong.to_str()}, holds ${s2.hold_count().to_str()}, ball at ${height.to_str()}"
			show = done % 30 == 0
			{
				ready,
				sim: s2,
				reference: r2.take({}),
				pen: pen2,
				steps: done,
				different: wrong,
				held: Bool.False,
				send: Bool.True,
				changed: if (show) 0x8000_0000_0000_0000 else 0,
				line: if (show) text else line,
			}
		}
	}
}

# The post of a step goes out with its frame. A turn with no new step sends nothing.
out : Game -> Frame.Out
out = |g| {
	commands: if (g.send) g.pen.bytes() else [],
	changed: g.changed,
	run: Continue,
	on_arrival: g.held,
}

game_loop : Frame.Loop(Model)
game_loop = Frame.loop(
	{ surface: "", at: "game", labels: [], ui_every_ns: 0 },
	Lens.new(|m| m.game, |m, f| { game: f(m.game) }),
	turn,
	out,
)

view : View(Model)
view =
	View.el(
		"column",
		[],
		[View.el("label", [Static("id", "line")], [View.text_of(|m| m.game.line)])],
	)
