import auto.Auto
import auto.Choose
import cpu.Inline
import gpu.GpuBack
import math.Vec3
import phys.Phys
import phys.Sim
import phys.Wire
import port.Port
import port.Service
import rbgpu.Cpu
import rbgpu.Words
import Compare
import Scenes

## A fake host that runs one scene on one backend. A turn of the loop delivers the answers that
## are due, then runs at most one gameplay step, then the backend works on what the step sealed.
## The answer of step n arrives `delay` turns later: 0 is in the same turn (`Inline`).
Rig :: [].{

	## `WhenReady` and the other latencies come from the config. `delays` are used in turn, one
	## per step. `lost`: the steps whose answer arrives as lost. `never`: the answers of these
	## steps do not arrive.
	Plan : { config : Phys.Config, scene : Scenes.Scene, delays : List(U64), lost : List(U64), never : List(U64), steps : U64 }

	## A run: what gameplay saw at each step, and the gates that were not `Ready`.
	Run : { log : List(Compare.Seen), turns : U64, holds : U64, lates : U64, lost : List({ step : U64, view : U64 }), faults : U64 }

	## The scene as it is, with the answer in the next turn.
	plan : Scenes.Scene -> Rig.Plan
	plan = |scene| { config: Scenes.config(scene), scene, delays: [1], lost: [], never: [], steps: Scenes.steps(scene) }

	## A 2D scene played in a `D3` world: the same bodies, which can now move in z and turn.
	plan3 : Scenes.Scene -> Rig.Plan
	plan3 = |scene| {
		p = Rig.plan(scene)
		{ ..p, config: { ..p.config, dims: D3 } }
	}

	## The CPU world on the main thread.
	inline : Rig.Plan -> Rig.Run
	inline = |p| {
		sim = Sim.start(p.config, Inline.new(Scenes.meshes(p.scene))) ?? crash "refused"
		drive(
			{ ..p, delays: [0] },
			sim,
			{},
			|s, _| s.take({}),
			|s, w, _| {
				(s2, _) = s.seal({})
				(s2, w, [{}], 0)
			},
			|m| m,
		)
	}

	## The CPU world in a fake Worker service.
	port : Rig.Plan -> Rig.Run
	port = |p| {
		sim = Sim.start(p.config, Port.new(port_id)) ?? crash "refused"
		state = Service.start(Service.start_bytes(Scenes.meshes(p.scene))) ?? crash "no start"
		drive(
			p,
			sim,
			state,
			|s, m| s.take(m),
			|s, world, _| {
				(s2, pen) = s.seal(Posts.new({}))
				(world2, mail) = serve(world, pen.list)
				(s2, world2, mail, 0)
			},
			|m| Mail.lose(m),
		)
	}

	## The GPU world on the CPU executor.
	gpu : Rig.Plan -> Rig.Run
	gpu = |p| Rig.gpu_with(p, Rig.options_of(p.config))

	## The GPU world on the CPU executor, with these options.
	gpu_with : Rig.Plan, GpuBack.Options -> Rig.Run
	gpu_with = |p, opts| {
		made = GpuBack.cpu(p.config, opts) ?? crash "cpu"
		sim = Sim.start(p.config, made.back) ?? crash "refused"
		drive(
			p,
			sim,
			made.cpu,
			|s, m| s.take(m),
			|s, cpu, _| {
				(s2, cpu2) = s.seal(cpu)
				(cpu3, arrivals) = cpu2.end_frame()
				(s2, cpu3, [Mail.read(arrivals)], cpu3.faults().len())
			},
			|m| Mail.lose(m),
		)
	}

	## The same scene on the arm of `Auto` that `Choose` picks for this host and these loads.
	auto : Rig.Plan, [Gpu, Worker, Main] -> Rig.Run
	auto = |p, arm| {
		# The GPU value is built only for its arm.
		made = GpuBack.cpu(if (arm == Gpu) p.config else spare, Rig.options_of(if (arm == Gpu) p.config else spare)) ?? crash "cpu"
		backend = chosen(p, arm, made.back)
		sim = Sim.start(p.config, backend) ?? crash "refused"
		state = Service.start(Service.start_bytes(Scenes.meshes(p.scene))) ?? crash "no start"
		drive(
			{ ..p, delays: if (arm == Main) [0] else p.delays },
			sim,
			{ pen: Pen.new(made.cpu), state },
			|s, m| s.take(m),
			|s, w, _| {
				{ pen, state: world } = w
				(s2, pen2) = s.seal(pen)
				(cpu, arrivals) = pen2.cpu.end_frame()
				(world2, posted) = serve(world, pen2.posts)
				faults = cpu.faults().len()
				read = if (arm == Gpu) [Mail.read(arrivals)] else []
				sent = if (arm == Main) [Mail.none] else posted.concat(read)
				(s2, { pen: Pen.new(cpu), state: world2 }, sent, faults)
			},
			|m| Mail.lose(m),
		)
	}

	## The options of the GPU world of the suite: 2 m cells in a 16 by 16 grid, 8 iterations.
	options : GpuBack.Options
	options = { ..GpuBack.options, cell: 2.0, grid: { w: 16, h: 16 }, iterations: 8 }

	## The options for a config: those of `options`, and in a `D3` world a grid 16 cells deep
	## with z = 0 at its middle.
	options_of : Phys.Config -> GpuBack.Options
	options_of = |config| if (config.dims == D3) { ..Rig.options, depth: 16, origin_z: -16.0 } else Rig.options
}

port_id : U32
port_id = 7

spare : Phys.Config
spare = { ..Phys.config(4), dims: D2 }

chosen : Rig.Plan, [Gpu, Worker, Main], GpuBack(Cpu.Buf, U32) -> Auto(Cpu.Buf, U32)
chosen = |p, arm, made| {
	need = { config: p.config, bodies: [] }
	gpu_load = if (arm == Gpu) Ok(made) else Err(Unavailable)
	port_load = if (arm == Worker) Ok(Port.new(port_id)) else Err(Unavailable)
	Auto.choose(need, Web, gpu_load, port_load, Inline.new(Scenes.meshes(p.scene))) ?? crash "refused"
}

# The posts of a frame.
Posts :: { list : List({ port : U32, stamp : U64, bytes : List(U8) }) }.{
	new : {} -> Posts
	new = |{}| { list: [] }

	post : Posts, U32, U64, List(U8) -> Posts
	post = |p, to, stamp, bytes| { list: p.list.append({ port: to, stamp, bytes }) }
}

# The pen of an `Auto` world: the GPU methods go to the CPU executor, `post` is kept.
Pen :: { cpu : Cpu, posts : List({ port : U32, stamp : U64, bytes : List(U8) }) }.{
	new : Cpu -> Pen
	new = |cpu| { cpu, posts: [] }

	on_cpu : Pen, (Cpu -> Cpu) -> Pen
	on_cpu = |p, f| {
		{ cpu, posts } = p
		{ cpu: f(cpu), posts }
	}

	write_header : Pen, Cpu.Buf, U64, U32 -> Pen
	write_header = |p, buf, offset, count| p.on_cpu(|c| c.write_header(buf, offset, count))

	u32 : Pen, U32 -> Pen
	u32 = |p, w| p.on_cpu(|c| c.u32(w))

	f32 : Pen, F32 -> Pen
	f32 = |p, x| p.on_cpu(|c| c.f32(x))

	dispatch_groups : Pen, U32, { x : U32, y : U32, z : U32 }, U32 -> Pen
	dispatch_groups = |p, pipe, groups, n| p.on_cpu(|c| c.dispatch_groups(pipe, groups, n))

	bind_at : Pen, U64, U64, U64 -> Pen
	bind_at = |p, id, offset, size| p.on_cpu(|c| c.bind_at(id, offset, size))

	copy_buffer : Pen, Cpu.Buf, U64, Cpu.Buf, U64, U64 -> Pen
	copy_buffer = |p, from, from_at, to, to_at, size| p.on_cpu(|c| c.copy_buffer(from, from_at, to, to_at, size))

	clear_buffer : Pen, Cpu.Buf, U64, U64 -> Pen
	clear_buffer = |p, buf, offset, size| p.on_cpu(|c| c.clear_buffer(buf, offset, size))

	read_buffer : Pen, Cpu.Buf, U64, U32, { tag : U32, stamp : U64 } -> Pen
	read_buffer = |p, buf, offset, size, id| p.on_cpu(|c| c.read_buffer(buf, offset, size, id))

	post : Pen, U32, U64, List(U8) -> Pen
	post = |p, to, stamp, bytes| {
		{ cpu, posts } = p
		{ cpu, posts: posts.append({ port: to, stamp, bytes }) }
	}
}

# One answer in flight, as the mail of its frame: a Worker answer or the readbacks of a GPU.
Mail :: [Posted({ port : U32, stamp : U64, status : U32, data : List(U8) }), Read(Cpu.Arrivals), Empty].{
	none : Mail
	none = Empty

	read : Cpu.Arrivals -> Mail
	read = |a| Read(a)

	posted : U32, U64, List(U8) -> Mail
	posted = |to, stamp, bytes|
		# Bytes before the answer, so a wrong offset reads them.
		Posted({ port: to, stamp, status: 200, data: List.repeat(0xEE, 32).concat(bytes) })

	lose : Mail -> Mail
	lose = |m|
		match m {
			Posted(a) => Posted({ ..a, status: 11 })
			Read(a) => Read(Cpu.Arrivals.from_bytes(Words.set(a.bytes(), 28, 9)))
			Empty => Empty
		}

	fold : Mail, s, (s, { tag : U32, stamp : U64, frame : U64, status : U32, at : U64, len : U32 } -> s) -> s
	fold = |m, init, f|
		match m {
			Posted(a) => f(init, { tag: a.port, stamp: a.stamp, frame: 1, status: a.status, at: 32, len: (a.data.len() - 32).to_u32_wrap() })
			Read(a) => a.fold(init, f)
			Empty => init
		}

	u32_at : Mail, U64 -> U32
	u32_at = |m, offset|
		match m {
			Posted(a) => Wire.word_at(a.data, offset)
			Read(a) => a.u32_at(offset)
			Empty => 0
		}
}

# The service loop on the posted batches.
serve : Service, List({ port : U32, stamp : U64, bytes : List(U8) }) -> (Service, List(Mail))
serve = |state, posts| {
	var $state = state
	var $mail = []
	for p in posts {
		(next, answer) = $state.step(p.bytes)
		$state = next
		$mail = $mail.append(Mail.posted(p.port, p.stamp, answer))
	}
	($state, $mail)
}

# Turns until the steps of the plan ran, at most 8 turns a step.
drive : Rig.Plan, Sim(b), w, (Sim(b), m -> Sim(b)), (Sim(b), w, U64 -> (Sim(b), w, List(m), U64)), (m -> m) -> Rig.Run
drive = |p, sim, world, take, seal, lose| {
	var $s = sim
	var $w = world
	var $flight = []
	var $log = List.with_capacity(p.steps)
	var $lost = []
	var $faults = 0.U64
	var $turn = 0.U64
	while $log.len() < p.steps and $turn < 8 * p.steps {
		$turn = $turn + 1
		due = $flight.keep_if(|x| x.due <= $turn)
		$flight = $flight.keep_if(|x| x.due > $turn)
		$s = $s.turn(Vsync)
		for x in due {
			$s = take($s, x.mail)
		}
		(gated, gate) = $s.gate()
		$s = gated
		step = $s.now()
		if gate != Hold {
			match gate {
				Lost(l) => {
					$lost = $lost.append(l)
				}
				_ => {}
			}
			$log = $log.append(Compare.seen($s))
			(sealed, w2, sent, faults) = seal(Scenes.play($s, p.scene), $w, step)
			$s = sealed
			$w = w2
			$faults = $faults + faults
			delay = p.delays.get((step - 1) % p.delays.len()) ?? 1
			if !p.never.contains(step) {
				for mail in sent {
					out = if (p.lost.contains(step)) lose(mail) else mail
					if delay == 0 {
						$s = take($s, out)
					} else {
						$flight = $flight.append({ due: $turn + delay, mail: out })
					}
				}
			}
		}
	}
	{ log: $log, turns: $turn, holds: $s.hold_count(), lates: $s.late_count(), lost: $lost, faults: $faults }
}
