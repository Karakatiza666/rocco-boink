import phys.Phys

## The pure choice of a backend. Its inputs are what the game needs, the caps of each backend
## that loaded, which loads succeeded and the host kind. It makes no load and no call.
Choose :: [].{

	## What the world needs: its config and the bodies it spawns.
	Need : { config : Phys.Config, bodies : List(Phys.Spec) }

	## The host kind. A Worker post reaches the frame on Web, Linux and Windows. On MacOs, Ios
	## and Android the posts are skipped, so a Worker world holds and reads `Lost`.
	Host : [Web, Linux, Windows, MacOs, Ios, Android]

	## Which loads succeeded. `gpu`: `GpuBack.new!` gave a world (its caps). `port`: the Worker
	## service opened (its caps; any error is `Unavailable`). `main`: the inline world, always.
	Loads : { gpu : Try(Phys.Caps, [Unavailable]), port : Try(Phys.Caps, [Unavailable]), main : Phys.Caps }

	## The backend to run: the GPU, the Worker port or the inline CPU world.
	Pick : [OnGpu, OnWorker, OnMain]

	## Whether a Worker post reaches the frame on this host.
	posts : Host -> Bool
	posts = |host| host == Web or host == Linux or host == Windows

	## The reasons why `caps` cannot run the need; empty when it can.
	reasons : Need, Phys.Caps -> List(Str)
	reasons = |need, caps| {
		var $out =
			match Phys.admit(need.config, caps) {
				Ok(_) => []
				Err(Refused(r)) => r
			}
		for body in need.bodies {
			match Phys.admit_body(body, caps) {
				Ok(_) => {}
				Err(Unsupported(what)) => {
					$out = $out.append("body: ${what}")
				}
			}
		}
		$out
	}

	## A world of at most this capacity goes to the Worker port also where the GPU fits. Measured
	## on the web host with an AMD RDNA3 GPU (2D balls in a pile, `Fixed(1)`, 60 Hz, a loaded
	## machine), in steps of 1000 that miss their frame: with 1000 bodies 8 in the Worker and none
	## on the GPU, so the Worker, which is exact, comes first; with 2000 bodies 109 in the Worker
	## and none on the GPU.
	worker_bodies : U32
	worker_bodies = 1024

	## The GPU runs a world with no state hash; `GpuBack.plan` refuses the others.
	gpu_fits : Need, Phys.Caps -> Bool
	gpu_fits = |need, caps| need.config.hash_every == 0 and Choose.reasons(need, caps).is_empty()

	## The Worker runs a world that the CPU caps admit, on a host where its posts reach the frame.
	worker_fits : Need, Host, Loads -> Bool
	worker_fits = |need, host, loads|
		Choose.posts(host) and
			match loads.port {
				Ok(caps) => Choose.reasons(need, caps).is_empty()
				Err(_) => False
			}

	## The Worker where it is open and fits a world of at most `worker_bodies`. Else the GPU
	## where it loaded and fits, else the Worker where it is open and fits, else the inline world.
	## `Refused` with the reasons of the inline world when it does not fit either.
	pick : Need, Host, Loads -> Try(Pick, [Refused(List(Str))])
	pick = |need, host, loads| {
		gpu_ok =
			match loads.gpu {
				Ok(caps) => Choose.gpu_fits(need, caps)
				Err(_) => False
			}
		worker = Choose.worker_fits(need, host, loads)
		small = need.config.capacity <= Choose.worker_bodies
		main = Choose.reasons(need, loads.main)
		if gpu_ok and !(worker and small) {
			Ok(OnGpu)
		} else if worker {
			Ok(OnWorker)
		} else if main.is_empty() {
			Ok(OnMain)
		} else {
			Err(Refused(main))
		}
	}
}

# Tests.

cpu_caps : Phys.Caps
cpu_caps = { name: "cpu", version: 1, determinism: Exact, dims3: True, shapes: [Sphere, Box, Capsule, Hull, Mesh], character: True, bullet: True, history: 64, min_latency: 1, capacity: 4096, restore: True, readback_bytes: 0 }

gpu_caps : Phys.Caps
gpu_caps = { ..cpu_caps, name: "gpu", determinism: Device, dims3: False, shapes: [Sphere, Box], character: False, bullet: False, history: 0, capacity: 200000, readback_bytes: 4194304 }

flat : Phys.Config
flat = { ..Phys.config(64), dims: D2 }

ball : Phys.Spec
ball = { kind: Dynamic, shape: Sphere({ r: 0.5 }), material: 0, layer: 1, mask: 1, report: True, bullet: False, at: Phys.identity }

capsule : Phys.Spec
capsule = { ..ball, shape: Capsule({ r: 0.5, half: 1.0 }) }

character : Phys.Spec
character = { ..ball, kind: Character }

all_up : Choose.Loads
all_up = { gpu: Ok(gpu_caps), port: Ok(cpu_caps), main: cpu_caps }

no_gpu : Choose.Loads
no_gpu = { ..all_up, gpu: Err(Unavailable) }

no_port : Choose.Loads
no_port = { ..all_up, port: Err(Unavailable) }

only_main : Choose.Loads
only_main = { gpu: Err(Unavailable), port: Err(Unavailable), main: cpu_caps }

one : Choose.Need
one = { config: flat, bodies: [ball] }

big : Choose.Need
big = { config: { ..flat, capacity: 2048 }, bodies: [ball] }

expect Choose.pick(one, Web, all_up) == Ok(OnWorker)
expect Choose.pick(big, Web, all_up) == Ok(OnGpu)
expect Choose.pick({ ..big, config: { ..flat, capacity: 1024 } }, Web, all_up) == Ok(OnWorker)
expect Choose.pick({ ..big, config: { ..flat, capacity: 1025 } }, Web, all_up) == Ok(OnGpu)
expect Choose.pick(one, Web, no_gpu) == Ok(OnWorker)
expect Choose.pick(one, Linux, no_gpu) == Ok(OnWorker)
expect Choose.pick(one, Windows, no_gpu) == Ok(OnWorker)
expect Choose.pick(one, Web, no_port) == Ok(OnGpu)
expect Choose.pick(one, Web, only_main) == Ok(OnMain)
expect Choose.pick(one, MacOs, no_gpu) == Ok(OnMain)
expect Choose.pick(one, Ios, no_gpu) == Ok(OnMain)
expect Choose.pick(one, Android, no_gpu) == Ok(OnMain)
expect Choose.pick(one, MacOs, all_up) == Ok(OnGpu)
expect Choose.pick({ config: { ..flat, hash_every: 1 }, bodies: [ball] }, Web, all_up) == Ok(OnWorker)
expect Choose.pick({ config: { ..flat, hash_every: 1 }, bodies: [ball] }, Web, no_port) == Ok(OnMain)
expect Choose.pick({ config: { ..flat, dims: D3 }, bodies: [ball] }, Web, all_up) == Ok(OnWorker)
expect Choose.pick({ config: { ..flat, dims: D3 }, bodies: [ball] }, MacOs, all_up) == Ok(OnMain)
expect Choose.pick({ config: flat, bodies: [capsule] }, Web, all_up) == Ok(OnWorker)
expect Choose.pick({ config: flat, bodies: [character] }, Web, all_up) == Ok(OnWorker)
expect Choose.pick({ config: { ..flat, sync: Lockstep }, bodies: [ball] }, Web, all_up) == Ok(OnWorker)
expect Choose.pick({ config: { ..flat, latency: Fixed(3) }, bodies: [ball] }, Web, all_up) == Err(Refused(["latency: k or max must be 1 or 2"]))
expect Choose.pick({ config: { ..flat, capacity: 5000 }, bodies: [] }, Web, all_up) == Ok(OnGpu)
expect Choose.pick({ config: { ..flat, capacity: 5000 }, bodies: [] }, Web, only_main) == Err(Refused(["capacity: 0 or above the backend's limit"]))
expect Choose.pick({ config: flat, bodies: [capsule] }, Web, only_main) == Ok(OnMain)
expect Choose.reasons(one, gpu_caps) == []
expect Choose.reasons({ config: flat, bodies: [capsule] }, gpu_caps) == ["body: shape"]
expect Choose.reasons({ config: { ..flat, dims: D3 }, bodies: [] }, gpu_caps) == ["dims: the backend is 2D only"]
expect Choose.posts(Web) and Choose.posts(Linux) and Choose.posts(Windows)
expect !Choose.posts(MacOs) and !Choose.posts(Ios) and !Choose.posts(Android)
expect Choose.pick({ config: { ..flat, dims: D3 }, bodies: [ball] }, Web, { gpu: Err(Unavailable), port: Ok(gpu_caps), main: cpu_caps }) == Ok(OnMain)
