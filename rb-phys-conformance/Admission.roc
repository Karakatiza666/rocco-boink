import auto.Auto
import cpu.Inline
import gpu.GpuBack
import phys.Phys
import phys.Sim
import port.Port
import Rig

## The admission expects (design 4.5 and 3.5): each reason of `Sim.start` and of `add`, per
## backend, with the caps of the real backends. Two reasons need caps that no backend of 0.0.9
## has; a stub backend gives them.
Admission :: [].{}

# A backend of caps only, for `Sim.start`.
Stub :: { able : Phys.Caps }.{
	new : Phys.Caps -> Stub
	new = |what| { able: what }

	caps : Stub -> Phys.Caps
	caps = |s| s.able
}

cpu_world : Phys.Config
cpu_world = Phys.config(8)

flat : Phys.Config
flat = { ..Phys.config(8), dims: D2 }

why : Phys.Config, b -> List(Str) where [b.caps : b -> Phys.Caps]
why = |config, backend|
	match Sim.start(config, backend) {
		Ok(_) => []
		Err(Refused(reasons)) => reasons
	}

# `Inline` and `Port` give the same answer for each config.
cpu_why : Phys.Config -> List(Str)
cpu_why = |config| {
	here = why(config, Inline.new([]))
	if (here == why(config, Port.new(0))) here else ["the two differ"]
}

gpu_back = |config|
	match GpuBack.cpu(config, Rig.options_of(config)) {
		Ok(made) => made.back
		Err(_) => crash "refused plan"
	}

gpu_why : Phys.Config -> List(Str)
gpu_why = |config| why(config, gpu_back(flat))

# The base worlds are accepted, also at `Fixed(1)` on the GPU.
expect cpu_why(cpu_world) == [] and cpu_why(flat) == [] and gpu_why(flat) == []

# Latency: 1 or 2, on every backend. All three can do 1.
k_reason : Str
k_reason = "latency: k or max must be 1 or 2"

expect cpu_why({ ..flat, latency: Fixed(3) }) == [k_reason] and gpu_why({ ..flat, latency: Fixed(3) }) == [k_reason]
expect cpu_why({ ..flat, latency: WhenReady({ max: 3 }) }) == [k_reason] and gpu_why({ ..flat, latency: WhenReady({ max: 3 }) }) == [k_reason]
expect cpu_why({ ..flat, latency: Fixed(0) }) == [k_reason, "latency: below the backend's minimum"]
expect gpu_why({ ..flat, latency: Fixed(0) }) == [k_reason, "latency: below the backend's minimum"]
expect [Fixed(1), Fixed(2), WhenReady({ max: 1 }), WhenReady({ max: 2 })].all(|latency| cpu_why({ ..flat, latency }) == [] and gpu_why({ ..flat, latency }) == [])

expect cpu_why({ ..flat, max_steps: 0 }) == ["max_steps: must be 1 or more"] and gpu_why({ ..flat, max_steps: 0 }) == ["max_steps: must be 1 or more"]

# Capacity: 4,096 on the CPU; the GPU world has the size that it was built with.
size_reason : Str
size_reason = "capacity: 0 or above the backend's limit"

expect cpu_why({ ..flat, capacity: 0 }) == [size_reason] and cpu_why({ ..flat, capacity: 4097 }) == [size_reason] and cpu_why({ ..flat, capacity: 4096 }) == []
expect gpu_why({ ..flat, capacity: 0 }) == [size_reason] and gpu_why({ ..flat, capacity: 9 }) == [size_reason] and gpu_why({ ..flat, capacity: 8 }) == []

expect gpu_why(cpu_world) == ["dims: the backend is 2D only"]
# A GPU world built for D3 accepts a D3 world.
expect why(cpu_world, gpu_back(cpu_world)) == []
expect cpu_why({ ..flat, history: 65 }) == ["history: above the backend's limit"] and cpu_why({ ..flat, history: 64 }) == []
expect gpu_why({ ..flat, history: 1 }) == ["history: above the backend's limit"]

# Lockstep.
exact_reason : Str
exact_reason = "lockstep: a gameplay world needs an Exact backend"

ready_reason : Str
ready_reason = "lockstep: WhenReady is not deterministic"

expect cpu_why({ ..flat, sync: Lockstep }) == [] and gpu_why({ ..flat, sync: Lockstep }) == [exact_reason]
expect gpu_why({ ..flat, sync: Lockstep, class: Cosmetic }) == []
expect cpu_why({ ..flat, sync: Lockstep, latency: WhenReady({ max: 2 }) }) == [ready_reason]
expect gpu_why({ ..flat, sync: Lockstep, latency: WhenReady({ max: 2 }) }) == [exact_reason, ready_reason]

# Predict and Authority.
expect cpu_why({ ..flat, sync: Predict }) == [] and gpu_why({ ..flat, sync: Predict }) == ["predict: the backend cannot restore a snapshot"]
expect cpu_why({ ..flat, sync: Authority }) == [] and gpu_why({ ..flat, sync: Authority }) == []
expect gpu_why({ ..flat, sync: Authority, events: Append({ sorted: False, cap: 64 }) }) == ["authority: a Loose world cannot replay"]

# The two reasons that no backend of 0.0.9 can give.
slow : Phys.Caps
slow = { ..Inline.caps(Inline.new([])), min_latency: 2 }

narrow : Phys.Caps
narrow = { ..Inline.caps(Inline.new([])), readback_bytes: 16 }

expect why(flat, Stub.new(slow)) == ["latency: below the backend's minimum"]
expect why(flat, Stub.new(narrow)) == ["readback: the results of one frame are above the backend's limit"]

# `add`: what each backend refuses. A refused body writes nothing.
ball : Phys.Spec
ball = { kind: Dynamic, shape: Sphere({ r: 0.5 }), material: 0, layer: 1, mask: 1, report: Bool.False, bullet: Bool.False, at: Phys.identity }

added : b, Phys.Spec -> Str where [b.caps : b -> Phys.Caps]
added = |backend, spec|
	match Sim.start(flat, backend) {
		Ok(sim) =>
			match sim.add(spec).1 {
				Ok(_) => "ok"
				Err(Unsupported(reason)) => reason
				Err(Full) => "full"
			}
		Err(_) => "no world"
	}

# Sphere, box, capsule, mesh, hull, character, bullet.
specs : List(Phys.Spec)
specs = [
	ball,
	{ ..ball, shape: Box({ hx: 1.0, hy: 1.0, hz: 1.0 }) },
	{ ..ball, shape: Capsule({ r: 0.5, half: 0.5 }) },
	{ ..ball, shape: Mesh(1) },
	{ ..ball, shape: Hull(1) },
	{ ..ball, kind: Character, shape: Box({ hx: 1.0, hy: 1.0, hz: 1.0 }) },
	{ ..ball, bullet: Bool.True },
]

cpu_adds : List(Str)
cpu_adds = ["ok", "ok", "ok", "ok", "shape", "ok", "ok"]

gpu_adds : List(Str)
gpu_adds = ["ok", "ok", "shape", "shape", "shape", "character body", "continuous collision"]

expect specs.map(|s| added(Inline.new([]), s)) == cpu_adds and specs.map(|s| added(Port.new(0), s)) == cpu_adds
expect specs.map(|s| added(gpu_back(flat), s)) == gpu_adds

# A full world, and a full list of asks, on every backend; `Past` needs history.
full : b -> Bool where [b.caps : b -> Phys.Caps]
full = |backend|
	match Sim.start({ ..flat, capacity: 1, asks_cap: 1 }, backend) {
		Ok(sim) => {
			(s1, first) = sim.add(ball)
			(s2, second) = s1.add(ball)
			query = { what: Overlap({ r: 1.0 }), from: Phys.identity, mask: 1, at: Now }
			(s3, one) = s2.ask(query)
			(s4, two) = s3.ask(query)
			(_, old) = s4.ask({ ..query, at: Past(1) })
			first.is_ok() and second == Err(Full) and one == Ok(0) and two == Err(Full) and old == Err(Unsupported("past: the step is not in the history of the world"))
		}
		Err(_) => Bool.False
	}

expect full(Inline.new([])) and full(Port.new(0)) and full(gpu_back(flat))

# What the GPU world refuses before it is built.
refused_plan : Phys.Config, GpuBack.Options -> List(Str)
refused_plan = |config, options|
	match GpuBack.cpu(config, options) {
		Ok(_) => []
		Err(Refused(reasons)) => reasons
		Err(_) => ["graph"]
	}

expect refused_plan(cpu_world, { ..Rig.options, depth: 2 }) == ["depth: at least 3 cells"]
expect refused_plan({ ..flat, capacity: 0 }, Rig.options) == ["capacity: must be 1 or more"]
expect refused_plan(flat, { ..Rig.options, grid: { w: 2, h: 3 } }) == ["grid: at least 3 by 3 cells"]
expect refused_plan(flat, { ..Rig.options, grid: { w: 65536, h: 65536 } }).contains("grid: too many cells")
expect refused_plan(flat, { ..Rig.options, cell: 0.0 }) == ["cell: must be above 0"]
expect refused_plan(flat, { ..Rig.options, iterations: 0 }) == ["iterations: must be 1 or more"]
expect refused_plan(flat, { ..Rig.options, tag: 65536 }) == ["tag: must be below 65536"]
expect refused_plan({ ..flat, hash_every: 1 }, Rig.options) == ["hash_every: the GPU world gives no state hash"]

# `Auto` refuses with the caps of the arm that runs it.
on_arm = |arm| {
	need = { config: flat, bodies: [] }
	gpu_load = if (arm == Gpu) Ok(gpu_back(flat)) else Err(Unavailable)
	port_load = if (arm == Worker) Ok(Port.new(0)) else Err(Unavailable)
	match Auto.choose(need, Web, gpu_load, port_load, Inline.new([])) {
		Ok(backend) => backend
		Err(_) => crash "refused"
	}
}

arm_why : [Gpu, Worker, Main], Phys.Config -> List(Str)
arm_why = |arm, config| why(config, on_arm(arm))

expect {
	odd = [
		flat,
		cpu_world,
		{ ..flat, latency: Fixed(3) },
		{ ..flat, history: 1 },
		{ ..flat, sync: Lockstep },
		{ ..flat, sync: Predict },
		{ ..flat, capacity: 9 },
	]
	odd.all(|c| arm_why(Gpu, c) == gpu_why(c) and arm_why(Worker, c) == cpu_why(c) and arm_why(Main, c) == cpu_why(c))
}
expect specs.map(|s| added(on_arm(Gpu), s)) == gpu_adds and specs.map(|s| added(on_arm(Worker), s)) == cpu_adds and specs.map(|s| added(on_arm(Main), s)) == cpu_adds
