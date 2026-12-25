## The records that every backend and the main side share, and what a world may ask of a
## backend. The world is 3D; a 2D game sets `dims: D2`, which locks z.
import core.Late
import Layout

Phys :: [].{

	## A body handle. The main thread gives the slot from a deterministic free list, so a
	## handle is known at `add`, with no round trip to the backend.
	Body :: { slot : U32, gen : U32 }.{
		slot : Phys.Body -> U32
		slot = |b| b.slot
		gen : Phys.Body -> U32
		gen = |b| b.gen

		is_eq : Phys.Body, Phys.Body -> Bool
		is_eq = |a, b| a.slot == b.slot and a.gen == b.gen

		## For `Sim` and the wire decoder only: game code gets handles from `add`.
		make : U32, U32 -> Phys.Body
		make = |s, g| { slot: s, gen: g }
	}

	## `Character`: a capsule that `Move` drives, with move-and-slide inside the step.
	Kind : [Static, Kinematic, Dynamic, Character]

	## `Box`: half sizes. `Capsule`: radius and half length of the axis, which is the local y.
	## `Hull` and `Mesh`: ids of loaded geometry.
	##
	## Mass is the volume of the 3D shape (density 1) on every backend. In a `D2` world a `Sphere`
	## (a circle) of radius r weighs as a sphere of radius r, and a `Box` as a box of depth 1
	## (mass 4 hx hy), whatever its `hz`.
	Shape : [Sphere({ r : F32 }), Box({ hx : F32, hy : F32, hz : F32 }), Capsule({ r : F32, half : F32 }), Hull(U32), Mesh(U32)]

	ShapeTag : [Sphere, Box, Capsule, Hull, Mesh]

	Pose : { x : F32, y : F32, z : F32, qx : F32, qy : F32, qz : F32, qw : F32 }

	## Linear and angular velocity.
	Velocity : { vx : F32, vy : F32, vz : F32, wx : F32, wy : F32, wz : F32 }

	## `report`: give contact events for this body. `bullet`: continuous collision.
	Spec : { kind : Phys.Kind, shape : Phys.Shape, material : U32, layer : U32, mask : U32, report : Bool, bullet : Bool, at : Phys.Pose }

	## What gameplay puts on a body for one step. `Place` sets the pose. It also stops a dynamic
	## body (linear and angular velocity 0); a `Push` or `Kick` of the same step still acts. A
	## kinematic body moves to the pose in that step, with the velocity of that move.
	Drive : [Push({ fx : F32, fy : F32, fz : F32 }), Kick({ ix : F32, iy : F32, iz : F32 }), Aim({ vx : F32, vy : F32, vz : F32, max_force : F32 }), Move({ dx : F32, dy : F32, dz : F32, jump : Bool }), Place(Phys.Pose)]

	## A query. It hits a body when `mask` and the body's layer share a bit. `at`: `Now` is the
	## step it is asked in; `Past(n)` asks against the pose history of step n.
	Ask : { what : [Ray({ dx : F32, dy : F32, dz : F32, len : F32 }), Overlap({ r : F32 })], from : Phys.Pose, mask : U32, at : [Now, Past(U64)] }

	Answer : [Miss, Hit({ body : Phys.Body, x : F32, y : F32, z : F32, nx : F32, ny : F32, nz : F32 })]

	Event : [Begin({ a : Phys.Body, b : Phys.Body }), End({ a : Phys.Body, b : Phys.Body }), Hit({ a : Phys.Body, b : Phys.Body, impulse : F32 })]

	## When gameplay step m sees the result of physics step n (`Late`).
	Latency : Late.Latency

	## `Local`: one machine. `Lockstep`: every peer runs the same world from the same inputs.
	## `Authority`: the server's world. `Predict`: a client world that the server corrects.
	Sync : [Local, Lockstep, Authority, Predict]

	## `Exact`: the same bits on every host. `Device`: the same bits on one adapter and driver.
	## `Loose`: not repeatable.
	Determinism : [Exact, Device, Loose]

	## A `Cosmetic` world never changes gameplay state.
	Class : [Gameplay, Cosmetic]

	## How a GPU world makes events: one per slot and step, or an append buffer of `cap` items.
	Events : [PerSlot, Append({ sorted : Bool, cap : U32 })]

	## What a result holds: every body, the bodies with `report`, or none.
	Out : { poses : [All, Reporting, NoPoses], velocities : Bool }

	## `max_steps`: that of `Frame.Clock`. `history`: steps the backend keeps for `Past` and
	## `correct`. `keep`: views the main side keeps for `ray_at`. `events_cap`, `asks_cap`: the
	## most events and asks of one step. `hash_every`: hash each n-th step (0: never).
	Config : {
		capacity : U32,
		dims : [D2, D3],
		step_ns : U64,
		gravity : { x : F32, y : F32, z : F32 },
		latency : Phys.Latency,
		max_steps : U32,
		stall_frames : U32,
		sync : Phys.Sync,
		class : Phys.Class,
		history : U32,
		keep : U32,
		hash_every : U32,
		events : Phys.Events,
		events_cap : U32,
		asks_cap : U32,
		out : Phys.Out,
	}

	## What a backend promises. `version` counts changes of its results, for lockstep peers and
	## snapshots. `readback_bytes`: the most bytes it can read back in one frame (0: no limit).
	Caps : {
		name : Str,
		version : U32,
		determinism : Phys.Determinism,
		dims3 : Bool,
		shapes : List(Phys.ShapeTag),
		character : Bool,
		bullet : Bool,
		history : U32,
		min_latency : U32,
		capacity : U32,
		restore : Bool,
		readback_bytes : U64,
	}

	## A local 3D gameplay world at `Fixed(1)`, 60 steps a second, every pose in the result.
	config : U32 -> Phys.Config
	config = |capacity| {
		capacity,
		dims: D3,
		step_ns: 16666667,
		gravity: { x: 0.0, y: -9.81, z: 0.0 },
		latency: Fixed(1),
		max_steps: 4,
		stall_frames: Late.default_stall_frames,
		sync: Local,
		class: Gameplay,
		history: 0,
		keep: 0,
		hash_every: 0,
		events: PerSlot,
		events_cap: 256,
		asks_cap: 64,
		out: { poses: All, velocities: False },
	}

	identity : Phys.Pose
	identity = { x: 0.0, y: 0.0, z: 0.0, qx: 0.0, qy: 0.0, qz: 0.0, qw: 1.0 }

	shape_tag : Phys.Shape -> Phys.ShapeTag
	shape_tag = |s|
		match s {
			Sphere(_) => Sphere
			Box(_) => Box
			Capsule(_) => Capsule
			Hull(_) => Hull
			Mesh(_) => Mesh
		}

	## The pose records that one result can hold.
	pose_capacity : Phys.Config -> U64
	pose_capacity = |c|
		match c.out.poses {
			NoPoses => 0
			_ => c.capacity.to_u64()
		}

	## The size of one result at capacity, at fixed offsets.
	result_bytes : Phys.Config -> U64
	result_bytes = |c| {
		l = Layout.fixed({ poses: Phys.pose_capacity(c), events: c.events_cap.to_u64(), answers: c.asks_cap.to_u64(), velocities: c.out.velocities })
		l.bytes
	}

	## The determinism of this world on this backend: an append buffer for events can lower it.
	determinism : Phys.Config, Phys.Caps -> Phys.Determinism
	determinism = |c, caps|
		if caps.determinism == Exact {
			Exact
		} else {
			match c.events {
				PerSlot => caps.determinism
				# A sorted append buffer as large as the world cannot overflow; else the kept
				# items depend on the order of the GPU threads.
				Append(a) => if (a.sorted and a.cap >= c.capacity) caps.determinism else Loose
			}
		}

	## The reasons why a backend cannot run a world.
	admit : Phys.Config, Phys.Caps -> Try({}, [Refused(List(Str))])
	admit = |c, caps| {
		(k, when_ready) =
			match c.latency {
				Fixed(n) => (n, False)
				WhenReady(w) => (w.max, True)
			}
		det = Phys.determinism(c, caps)
		reasons = [
			(k < 1 or k > 2, "latency: k or max must be 1 or 2"),
			(k < caps.min_latency, "latency: below the backend's minimum"),
			(c.max_steps == 0, "max_steps: must be 1 or more"),
			(c.capacity == 0 or c.capacity > caps.capacity, "capacity: 0 or above the backend's limit"),
			(c.dims == D3 and !caps.dims3, "dims: the backend is 2D only"),
			(c.history > caps.history, "history: above the backend's limit"),
			(c.sync == Lockstep and c.class == Gameplay and det != Exact, "lockstep: a gameplay world needs an Exact backend"),
			(c.sync == Lockstep and when_ready, "lockstep: WhenReady is not deterministic"),
			(c.sync == Predict and !caps.restore, "predict: the backend cannot restore a snapshot"),
			(c.sync == Authority and det == Loose, "authority: a Loose world cannot replay"),
			(caps.readback_bytes > 0 and Phys.result_bytes(c) * c.max_steps.to_u64() > caps.readback_bytes, "readback: the results of one frame are above the backend's limit"),
		]
		var $out = []
		for (bad, reason) in reasons {
			if bad {
				$out = $out.append(reason)
			}
		}
		if ($out.is_empty()) Ok({}) else Err(Refused($out))
	}

	## Refuse a body that the backend cannot hold.
	admit_body : Phys.Spec, Phys.Caps -> Try({}, [Unsupported(Str)])
	admit_body = |s, caps|
		if !caps.shapes.contains(Phys.shape_tag(s.shape)) {
			Err(Unsupported("shape"))
		} else if s.kind == Character and !caps.character {
			Err(Unsupported("character body"))
		} else if s.bullet and !caps.bullet {
			Err(Unsupported("continuous collision"))
		} else {
			Ok({})
		}
}

# Tests.

cpu : Phys.Caps
cpu = {
	name: "cpu",
	version: 1,
	determinism: Exact,
	dims3: True,
	shapes: [Sphere, Box, Capsule, Hull, Mesh],
	character: True,
	bullet: True,
	history: 64,
	min_latency: 1,
	capacity: 4096,
	restore: True,
	readback_bytes: 0,
}

gpu : Phys.Caps
gpu = { ..cpu, name: "gpu", determinism: Device, dims3: False, shapes: [Sphere, Box], character: False, bullet: False, history: 0, capacity: 200000, readback_bytes: 4194304 }

base : Phys.Config
base = Phys.config(1000)

flat : Phys.Config
flat = { ..base, dims: D2 }

ok : Phys.Config, Phys.Caps -> Bool
ok = |c, caps| Phys.admit(c, caps).is_ok()

why : Phys.Config, Phys.Caps -> List(Str)
why = |c, caps|
	match Phys.admit(c, caps) {
		Ok(_) => []
		Err(Refused(r)) => r
	}

expect ok(base, cpu) and ok(flat, gpu)

expect why({ ..base, latency: Fixed(0) }, { ..cpu, min_latency: 0 }) == ["latency: k or max must be 1 or 2"]
expect why({ ..base, latency: Fixed(3) }, cpu) == ["latency: k or max must be 1 or 2"]
expect why({ ..base, latency: WhenReady({ max: 3 }) }, cpu) == ["latency: k or max must be 1 or 2"]
expect ok({ ..base, latency: Fixed(2) }, cpu)

# A GPU world at Fixed(1) or WhenReady(max 1) is accepted.
expect ok({ ..flat, latency: Fixed(1) }, gpu) and ok({ ..flat, latency: WhenReady({ max: 1 }) }, gpu)

# A backend that does declare a minimum of 2 is held to it.
expect why(base, { ..cpu, min_latency: 2 }) == ["latency: below the backend's minimum"]
expect why({ ..base, latency: WhenReady({ max: 1 }) }, { ..cpu, min_latency: 2 }) == ["latency: below the backend's minimum"]

expect why({ ..base, max_steps: 0 }, cpu) == ["max_steps: must be 1 or more"]
expect ok({ ..base, capacity: 4096 }, cpu)
expect why({ ..base, capacity: 4097 }, cpu) == ["capacity: 0 or above the backend's limit"]
expect why({ ..base, capacity: 0 }, cpu) == ["capacity: 0 or above the backend's limit"]
expect why(base, gpu) == ["dims: the backend is 2D only"]
expect ok({ ..base, history: 64 }, cpu)
expect why({ ..base, history: 65 }, cpu) == ["history: above the backend's limit"]

# Lockstep: a gameplay world needs Exact, with no exception for equal GPUs.
expect why({ ..flat, sync: Lockstep }, gpu) == ["lockstep: a gameplay world needs an Exact backend"]
expect ok({ ..flat, sync: Lockstep, class: Cosmetic }, gpu)
expect ok({ ..base, sync: Lockstep }, cpu)
expect why({ ..base, sync: Lockstep, latency: WhenReady({ max: 2 }) }, cpu) == ["lockstep: WhenReady is not deterministic"]
expect why({ ..base, sync: Predict }, { ..cpu, restore: False }) == ["predict: the backend cannot restore a snapshot"]
expect ok({ ..base, sync: Local }, { ..cpu, restore: False })

# Append buffers: unsorted is Loose; sorted is Device only when it cannot overflow.
expect Phys.determinism(flat, gpu) == Device
expect Phys.determinism({ ..flat, events: Append({ sorted: False, cap: 5000 }) }, gpu) == Loose
expect Phys.determinism({ ..flat, events: Append({ sorted: True, cap: 1000 }) }, gpu) == Device
expect Phys.determinism({ ..flat, events: Append({ sorted: True, cap: 999 }) }, gpu) == Loose
expect Phys.determinism({ ..base, events: Append({ sorted: False, cap: 1 }) }, cpu) == Exact

# A Loose world is refused for Authority.
expect ok({ ..flat, sync: Authority }, gpu)
expect why({ ..flat, sync: Authority, events: Append({ sorted: False, cap: 5000 }) }, gpu) == ["authority: a Loose world cannot replay"]
expect ok({ ..flat, sync: Local, events: Append({ sorted: False, cap: 5000 }) }, gpu)

# The results of max_steps steps must fit one frame of readbacks.
expect {
	c = { ..flat, capacity: 40000 }
	need = Phys.result_bytes(c) * 4
	ok(c, { ..gpu, readback_bytes: need }) and why(c, { ..gpu, readback_bytes: need - 1 }) == ["readback: the results of one frame are above the backend's limit"]
}
expect ok({ ..flat, capacity: 200000, out: { poses: NoPoses, velocities: False } }, gpu)
expect Phys.pose_capacity({ ..base, out: { poses: Reporting, velocities: False } }) == 1000

prop : Phys.Spec
prop = { kind: Dynamic, shape: Box({ hx: 1.0, hy: 1.0, hz: 1.0 }), material: 0, layer: 1, mask: 1, report: False, bullet: False, at: Phys.identity }

expect Phys.admit_body(prop, gpu) == Ok({})
expect Phys.admit_body({ ..prop, shape: Capsule({ r: 1.0, half: 1.0 }) }, gpu) == Err(Unsupported("shape"))
expect Phys.admit_body({ ..prop, kind: Character }, gpu) == Err(Unsupported("character body"))
expect Phys.admit_body({ ..prop, bullet: True }, gpu) == Err(Unsupported("continuous collision"))
expect Phys.admit_body({ ..prop, kind: Character, bullet: True }, cpu) == Ok({})
