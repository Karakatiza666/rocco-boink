## The neutral snapshot of a world, for joins, saves, resyncs and `correct`. Any backend can
## restore the public part. The private block (warm-start caches, contact persistence) is
## only for a backend of the same name and version; the next steps are then bit-equal.
##
## Words: magic "PHS1", step (2), body count; per body: slot, gen, kind, shape tag, 3 sizes,
## material, layer, mask, flags, pose (7), velocity (6), asleep; then the joint count (0);
## then 0, or 1 and the private block: name length, name, version, byte count, bytes.
import Phys
import Wire

Snapshot :: [].{

	## "PHS1".
	magic : U32
	magic = 0x31534850

	body_words : U64
	body_words = 25

	Body : { slot : U32, gen : U32, kind : Phys.Kind, shape : Phys.Shape, material : U32, layer : U32, mask : U32, report : Bool, bullet : Bool, pose : Phys.Pose, velocity : Phys.Velocity, asleep : Bool }

	Private : [NoPrivate, Private({ backend : Str, version : U32, bytes : List(U8) })]

	## `bodies`: in slot order.
	World : { step : U64, bodies : List(Snapshot.Body), private : Snapshot.Private }

	encode : Snapshot.World -> List(U8)
	encode = |world| {
		var $b = Wire.put(Wire.put_u64(Wire.put([], Snapshot.magic), world.step), world.bodies.len().to_u32_wrap())
		for body in world.bodies {
			$b = Snapshot.put_body($b, body)
		}
		$b = Wire.put($b, 0)
		match world.private {
			NoPrivate => Wire.put($b, 0)
			Private(p) => {
				name = p.backend.to_utf8()
				b1 = Wire.put_bytes(Wire.put(Wire.put($b, 1), name.len().to_u32_wrap()), name)
				Wire.put_bytes(Wire.put(Wire.put(b1, p.version), p.bytes.len().to_u32_wrap()), p.bytes)
			}
		}
	}

	put_body : List(U8), Snapshot.Body -> List(U8)
	put_body = |b, s| {
		kind = match s.kind {
			Static => 0
			Kinematic => 1
			Dynamic => 2
			Character => 3
		}
		flags = U32.bitwise_or(if (s.report) 1 else 0, if (s.bullet) 2 else 0)
		b1 = Wire.put_shape(Wire.put(Wire.put(Wire.put(b, s.slot), s.gen), kind), s.shape)
		b2 = Wire.put_pose(Wire.put(Wire.put(Wire.put(Wire.put(b1, s.material), s.layer), s.mask), flags), s.pose)
		v = s.velocity
		b3 = Wire.put_f32(Wire.put_f32(Wire.put_f32(Wire.put_f32(Wire.put_f32(Wire.put_f32(b2, v.vx), v.vy), v.vz), v.wx), v.wy), v.wz)
		Wire.put(b3, if (s.asleep) 1 else 0)
	}

	decode : List(U8) -> Try(Snapshot.World, [BadSnapshot])
	decode = |b| {
		if b.len() < 24 or Wire.word_at(b, 0) != Snapshot.magic {
			return Err(BadSnapshot)
		}
		count = Wire.word_at(b, 12).to_u64()
		if 16 + count * Snapshot.body_words * 4 + 8 > b.len() {
			return Err(BadSnapshot)
		}
		var $bodies = List.with_capacity(count)
		var $i = 0.U64
		while $i < count {
			body = Snapshot.body_at(b, 16 + $i * Snapshot.body_words * 4)?
			$bodies = $bodies.append(body)
			$i = $i + 1
		}
		at = 16 + count * Snapshot.body_words * 4
		private = Snapshot.private_at(b, at + 4)?
		if (Wire.word_at(b, at) != 0) Err(BadSnapshot) else Ok({ step: Wire.u64_at(b, 4), bodies: $bodies, private })
	}

	body_at : List(U8), U64 -> Try(Snapshot.Body, [BadSnapshot])
	body_at = |b, at| {
		w = |k| Wire.word_at(b, at + 4 * k)
		f = |k| Wire.f32_at(b, at + 4 * k)
		kind = match w(2) {
			0 => Static
			1 => Kinematic
			2 => Dynamic
			3 => Character
			_ => {
				return Err(BadSnapshot)
			}
		}
		shape = Wire.shape_at(b, at + 12).map_err(|_| BadSnapshot)?
		Ok({
			slot: w(0),
			gen: w(1),
			kind,
			shape,
			material: w(7),
			layer: w(8),
			mask: w(9),
			report: w(10).bitwise_and(1) != 0,
			bullet: w(10).bitwise_and(2) != 0,
			pose: Wire.read_pose(b, at + 44),
			velocity: { vx: f(18), vy: f(19), vz: f(20), wx: f(21), wy: f(22), wz: f(23) },
			asleep: w(24) != 0,
		})
	}

	private_at : List(U8), U64 -> Try(Snapshot.Private, [BadSnapshot])
	private_at = |b, at| {
		if Wire.word_at(b, at) == 0 {
			return Ok(NoPrivate)
		}
		name_len = Wire.word_at(b, at + 4).to_u64()
		version_at = at + 8 + Wire.words_of(name_len) * 4
		if version_at + 8 > b.len() {
			return Err(BadSnapshot)
		}
		len = Wire.word_at(b, version_at + 4).to_u64()
		if version_at + 8 + len > b.len() {
			return Err(BadSnapshot)
		}
		match Str.from_utf8(b.sublist({ start: at + 8, len: name_len })) {
			Ok(backend) => Ok(Private({ backend, version: Wire.word_at(b, version_at), bytes: b.sublist({ start: version_at + 8, len }) }))
			Err(_) => Err(BadSnapshot)
		}
	}

	## The private bytes, for a backend of the same name and version.
	private_for : Snapshot.World, Str, U32 -> Try(List(U8), [Other])
	private_for = |world, backend, version|
		match world.private {
			Private(p) => if (p.backend == backend and p.version == version) Ok(p.bytes) else Err(Other)
			NoPrivate => Err(Other)
		}
}

# Tests.

crate : Snapshot.Body
crate = {
	slot: 4,
	gen: 2,
	kind: Dynamic,
	shape: Box({ hx: 1.0, hy: 2.0, hz: 3.0 }),
	material: 7,
	layer: 8,
	mask: 9,
	report: True,
	bullet: False,
	pose: { x: 1.0, y: 2.0, z: 3.0, qx: 0.0, qy: 1.0, qz: 0.0, qw: 0.0 },
	velocity: { vx: 1.0, vy: 2.0, vz: 3.0, wx: 4.0, wy: 5.0, wz: 6.0 },
	asleep: True,
}

scene : Snapshot.World
scene = {
	step: 0x100000005,
	bodies: [
		crate,
		{ ..crate, slot: 5, kind: Static, report: False, bullet: True, asleep: False },
		{ ..crate, slot: 6, kind: Kinematic },
		{ ..crate, slot: 7, kind: Character, shape: Capsule({ r: 0.5, half: 1.0 }) },
	],
	private: Private({ backend: "rb-phys-cpu", version: 3, bytes: [1, 2, 3, 4, 5] }),
}

expect Snapshot.decode(Snapshot.encode(scene)) == Ok(scene)
expect Snapshot.decode(Snapshot.encode({ ..scene, private: NoPrivate })) == Ok({ ..scene, private: NoPrivate })
expect Snapshot.decode(Snapshot.encode({ step: 1, bodies: [], private: NoPrivate })) == Ok({ step: 1, bodies: [], private: NoPrivate })
expect Snapshot.encode({ step: 1, bodies: [crate], private: NoPrivate }).len() == 16 + 100 + 8

# A short, cut or foreign snapshot is refused.
expect Snapshot.decode([]).is_err()
expect Snapshot.decode(Wire.patch(Snapshot.encode(scene), 0, 1)).is_err()
expect Snapshot.decode(Wire.patch(Snapshot.encode(scene), 12, 1000)).is_err()
expect {
	b = Snapshot.encode(scene)
	Snapshot.decode(b.sublist({ start: 0, len: b.len() - 8 })).is_err()
}
expect Snapshot.decode(Wire.patch(Snapshot.encode(scene), 16 + 8, 4)).is_err()

# The private block is for the same backend name and version only.
expect Snapshot.private_for(scene, "rb-phys-cpu", 3) == Ok([1, 2, 3, 4, 5])
expect Snapshot.private_for(scene, "rb-phys-cpu", 4) == Err(Other)
expect Snapshot.private_for(scene, "rb-phys-gpu", 3) == Err(Other)

# A count far past the bytes is refused before anything is allocated for it.
expect Snapshot.decode(Wire.patch(Snapshot.encode(scene), 12, 0xFFFFFFFF)).is_err()
