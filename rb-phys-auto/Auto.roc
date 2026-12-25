import phys.Phys
import phys.Sim
import phys.Wire
import cpu.Inline
import gpu.GpuBack
import port.Port
import Choose
import Src

## The backend that `Sim` runs, chosen at run time by `Choose`: the GPU world (`GpuBack`), the
## Worker port (`Port`) or the inline CPU world (`Inline`). Each arm has the three methods of a
## backend, so `Sim(Auto(b, p))` is a drop-in for each of them. Build it with `choose`.
##
## The GPU world needs its own `Options.tag` (the tag of its readbacks): two GPU worlds with one
## tag take each other's results. The app gives each one a tag of its own.
Auto(b, p) :: { on : [OnGpu, OnWorker, OnMain], gpu : Try(GpuBack(b, p), [Unused]), port : Try(Port, [Unused]), main : Inline }.{

	## The backend that `Choose` picks, built from the worlds that loaded. `gpu` and `port` are
	## the results of the load tasks (`GpuBack.new!`, `Worker.open!` with `Port.new`); a failed
	## load is an `Err`. `main` is the inline world. `Err` when no backend fits the need.
	choose : Choose.Need, Choose.Host, Try(GpuBack(b, p), e), Try(Port, f), Inline -> Try(Auto(b, p), [Refused(List(Str))])
	choose = |need, host, gpu, port, main| {
		loads = {
			gpu: match gpu {
				Ok(g) => Ok(GpuBack.caps(g))
				Err(_) => Err(Unavailable)
			},
			port: match port {
				Ok(w) => Ok(Port.caps(w))
				Err(_) => Err(Unavailable)
			},
			main: Inline.caps(main),
		}
		match Choose.pick(need, host, loads)? {
			OnGpu =>
				match gpu {
					Ok(g) => Ok({ on: OnGpu, gpu: Ok(g), port: Err(Unused), main })
					Err(_) => Err(Refused(["gpu: no world was loaded"]))
				}
			OnWorker =>
				match port {
					Ok(w) => Ok({ on: OnWorker, gpu: Err(Unused), port: Ok(w), main })
					Err(_) => Err(Refused(["port: no service was opened"]))
				}
			OnMain => Ok({ on: OnMain, gpu: Err(Unused), port: Err(Unused), main })
		}
	}

	## The caps of the arm that runs the world.
	caps : Auto(b, p) -> Phys.Caps
	caps = |a|
		match (a.on, a.gpu, a.port) {
			(OnGpu, Ok(g), _) => GpuBack.caps(g)
			(OnWorker, _, Ok(w)) => Port.caps(w)
			_ => Inline.caps(a.main)
		}

	## Hand the batch of `step` to the arm (see the backends for the pen methods they use).
	## The arms are fields of a record, not the payloads of a tag union: a match that took the
	## inline world out of a tag copied its lists in each step (PHINP2).
	send : Auto(b, p), e, U64, List(U8) -> (Auto(b, p), e)
		where [
			e.write_header : e, b, U64, U32 -> e,
			e.u32 : e, U32 -> e,
			e.f32 : e, F32 -> e,
			e.dispatch_groups : e, p, { x : U32, y : U32, z : U32 }, U32 -> e,
			e.bind_at : e, U64, U64, U64 -> e,
			e.copy_buffer : e, b, U64, b, U64, U64 -> e,
			e.clear_buffer : e, b, U64, U64 -> e,
			e.read_buffer : e, b, U64, U32, { tag : U32, stamp : U64 } -> e,
			e.post : e, U32, U64, List(U8) -> e,
		]
	send = |a, pen, step, batch| {
		{ on, gpu, port, main } = a
		match on {
			OnMain => {
				(main2, pen2) = Inline.send(main, pen, step, batch)
				({ on, gpu, port, main: main2 }, pen2)
			}
			OnGpu =>
				match gpu {
					Ok(g) => {
						(g2, pen2) = GpuBack.send(g, pen, step, batch)
						({ on, gpu: Ok(g2), port, main }, pen2)
					}
					Err(_) => ({ on, gpu, port, main }, pen)
				}
			OnWorker =>
				match port {
					Ok(w) => {
						(w2, pen2) = Port.send(w, pen, step, batch)
						({ on, gpu, port: Ok(w2), main }, pen2)
					}
					Err(_) => ({ on, gpu, port, main }, pen)
				}
		}
	}

	## Fold the results that arrived for this world. `f` gets each one with the `Src` of its bytes.
	take : Auto(b, p), m, a, (a, Wire.Arrival, Src(m) -> a) -> (Auto(b, p), a)
		where [
			m.fold : m, a, (a, { tag : U32, stamp : U64, frame : U64, status : U32, at : U64, len : U32 } -> a) -> a,
			m.u32_at : m, U64 -> U32,
		]
	take = |a, mail, acc, f| {
		{ on, gpu, port, main } = a
		match on {
			OnMain => {
				(main2, acc2) = Inline.take(main, mail, acc, |s, arrival, bytes| f(s, arrival, Src.bytes(bytes)))
				({ on, gpu, port, main: main2 }, acc2)
			}
			OnGpu =>
				match gpu {
					Ok(g) => {
						(g2, acc2) = GpuBack.take(g, mail, acc, |s, arrival, m| f(s, arrival, Src.mail(m)))
						({ on, gpu: Ok(g2), port, main }, acc2)
					}
					Err(_) => ({ on, gpu, port, main }, acc)
				}
			OnWorker =>
				match port {
					Ok(w) => {
						(w2, acc2) = Port.take(w, mail, acc, |s, arrival, m| f(s, arrival, Src.mail(m)))
						({ on, gpu, port: Ok(w2), main }, acc2)
					}
					Err(_) => ({ on, gpu, port, main }, acc)
				}
		}
	}
}

# Tests.

flat : Phys.Config
flat = { ..Phys.config(64), dims: D2 }

ball : Phys.Spec
ball = { kind: Dynamic, shape: Sphere({ r: 0.5 }), material: 0, layer: 1, mask: 1, report: True, bullet: False, at: Phys.identity }

one : Choose.Need
one = { config: flat, bodies: [ball] }

gpu_back = match GpuBack.cpu(flat, GpuBack.options) {
	Ok(r) => Ok(r.back)
	Err(_) => crash "the CPU executor refused the GPU world"
}

expect Auto.caps(Auto.choose(one, Web, gpu_back, Err(Unavailable), Inline.new([])) ?? crash "refused").determinism == Device
expect Auto.caps(Auto.choose(one, Web, Err(Unavailable), Ok(Port.new(0)), Inline.new([])) ?? crash "refused").determinism == Exact
expect Auto.caps(Auto.choose(one, MacOs, Err(Unavailable), Ok(Port.new(0)), Inline.new([])) ?? crash "refused").determinism == Exact
expect Auto.caps(Auto.choose({ config: { ..flat, hash_every: 1 }, bodies: [ball] }, Web, gpu_back, Ok(Port.new(0)), Inline.new([])) ?? crash "refused").determinism == Exact
expect Auto.choose({ config: { ..flat, latency: Fixed(3) }, bodies: [ball] }, Web, gpu_back, Ok(Port.new(0)), Inline.new([])).is_err()
expect Auto.choose(one, Web, Err(Unavailable), Err(Unavailable), Inline.new([])).is_ok()

# Sim takes the chosen arm as its backend, on each of the three.
expect Sim.start(flat, Auto.choose(one, Web, gpu_back, Err(Unavailable), Inline.new([])) ?? crash "refused").is_ok()
expect Sim.start(flat, Auto.choose(one, Web, Err(Unavailable), Ok(Port.new(0)), Inline.new([])) ?? crash "refused").is_ok()
expect Sim.start(flat, Auto.choose(one, Ios, Err(Unavailable), Ok(Port.new(0)), Inline.new([])) ?? crash "refused").is_ok()
