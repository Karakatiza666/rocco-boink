## Static triangle meshes for `Mesh(id)` shapes. The points are in the local space of the
## body. A world gets its meshes when it is made (`CpuWorld.new`); a Worker service gets them
## as bytes (`encode`, `decode`) in its start message.
import math.Vec3
import phys.Wire

Mesh :: [].{

	## `triangles`: three indices into `points` for each triangle.
	Source : { id : U32, points : List(Vec3.Vec3), triangles : List(U32) }

	## A triangle with its unit normal (right hand, a to b to c) and its bounds.
	Tri : { a : Vec3.Vec3, b : Vec3.Vec3, c : Vec3.Vec3, n : Vec3.Vec3, lo : Vec3.Vec3, hi : Vec3.Vec3 }

	## The triangles of one mesh and the bounds of all of them.
	Data : { id : U32, tris : List(Mesh.Tri), lo : Vec3.Vec3, hi : Vec3.Vec3 }

	Table : List(Mesh.Data)

	## The table of the sources. A triangle with an index out of range is left out.
	table : List(Mesh.Source) -> Mesh.Table
	table = |sources| sources.map(|s| Mesh.data(s))

	data : Mesh.Source -> Mesh.Data
	data = |s| {
		count = s.triangles.len() // 3
		var $tris = List.with_capacity(count)
		var $lo = { x: F32.infinity, y: F32.infinity, z: F32.infinity }
		var $hi = { x: -F32.infinity, y: -F32.infinity, z: -F32.infinity }
		var $i = 0.U64
		while $i < count {
			base = 3 * $i
			ix = |k| (s.triangles.get(base + k) ?? 0xFFFFFFFF).to_u64()
			match (s.points.get(ix(0)), s.points.get(ix(1)), s.points.get(ix(2))) {
				(Ok(a), Ok(b), Ok(c)) => {
					lo = low(low(a, b), c)
					hi = high(high(a, b), c)
					n = Vec3.normalize(Vec3.cross(Vec3.sub(b, a), Vec3.sub(c, a)))
					$tris = $tris.append({ a, b, c, n, lo, hi })
					$lo = low($lo, lo)
					$hi = high($hi, hi)
				}
				_ => {}
			}
			$i = $i + 1
		}
		{ id: s.id, tris: $tris, lo: $lo, hi: $hi }
	}

	## The mesh with this id.
	find : Mesh.Table, U32 -> Try(Mesh.Data, [Missing])
	find = |t, id| {
		var $i = 0.U64
		while $i < t.len() {
			match t.get($i) {
				Ok(d) =>
					if d.id == id {
						return Ok(d)
					}
				Err(_) => {}
			}
			$i = $i + 1
		}
		Err(Missing)
	}

	## Words: mesh count; per mesh: id, point count, triangle index count, the points (3 F32
	## each), the indices.
	encode : List(Mesh.Source) -> List(U8)
	encode = |sources| {
		var $b = Wire.put([], sources.len().to_u32_wrap())
		for s in sources {
			$b = Wire.put(Wire.put(Wire.put($b, s.id), s.points.len().to_u32_wrap()), s.triangles.len().to_u32_wrap())
			for p in s.points {
				$b = Wire.put_f32(Wire.put_f32(Wire.put_f32($b, p.x), p.y), p.z)
			}
			for i in s.triangles {
				$b = Wire.put($b, i)
			}
		}
		$b
	}

	decode : List(U8) -> Try(List(Mesh.Source), [BadMesh])
	decode = |b| {
		if b.len() < 4 {
			return Err(BadMesh)
		}
		count = Wire.word_at(b, 0).to_u64()
		var $out = []
		var $at = 4.U64
		var $i = 0.U64
		while $i < count {
			if $at + 12 > b.len() {
				return Err(BadMesh)
			}
			id = Wire.word_at(b, $at)
			points = Wire.word_at(b, $at + 4).to_u64()
			indices = Wire.word_at(b, $at + 8).to_u64()
			body = $at + 12
			if body + points * 12 + indices * 4 > b.len() {
				return Err(BadMesh)
			}
			var $ps = List.with_capacity(points)
			var $k = 0.U64
			while $k < points {
				at = body + $k * 12
				$ps = $ps.append({ x: Wire.f32_at(b, at), y: Wire.f32_at(b, at + 4), z: Wire.f32_at(b, at + 8) })
				$k = $k + 1
			}
			var $ts = List.with_capacity(indices)
			$k = 0
			while $k < indices {
				$ts = $ts.append(Wire.word_at(b, body + points * 12 + $k * 4))
				$k = $k + 1
			}
			$out = $out.append({ id, points: $ps, triangles: $ts })
			$at = body + points * 12 + indices * 4
			$i = $i + 1
		}
		Ok($out)
	}
}

low : Vec3.Vec3, Vec3.Vec3 -> Vec3.Vec3
low = |a, b| { x: a.x.min(b.x), y: a.y.min(b.y), z: a.z.min(b.z) }

high : Vec3.Vec3, Vec3.Vec3 -> Vec3.Vec3
high = |a, b| { x: a.x.max(b.x), y: a.y.max(b.y), z: a.z.max(b.z) }

# Tests.

floor : Mesh.Source
floor = {
	id: 7,
	points: [{ x: -10.0, y: 0.0, z: -10.0 }, { x: 10.0, y: 0.0, z: -10.0 }, { x: 10.0, y: 0.0, z: 10.0 }, { x: -10.0, y: 0.0, z: 10.0 }],
	triangles: [0, 2, 1, 0, 3, 2],
}

expect Mesh.decode(Mesh.encode([floor, { ..floor, id: 8 }])) == Ok([floor, { ..floor, id: 8 }])
expect Mesh.decode([1, 0, 0, 0]).is_err() and Mesh.decode([]).is_err()
expect {
	b = Mesh.encode([floor])
	Mesh.decode(b.sublist({ start: 0, len: b.len() - 4 })).is_err()
}

# The normal follows the right hand: these triangles face up.
expect {
	d = Mesh.data(floor)
	d.tris.map(|t| t.n) == [{ x: 0.0, y: 1.0, z: 0.0 }, { x: 0.0, y: 1.0, z: 0.0 }] and d.lo == { x: -10.0, y: 0.0, z: -10.0 } and d.hi == { x: 10.0, y: 0.0, z: 10.0 }
}

# A triangle with an index out of range is left out.
expect Mesh.data({ ..floor, triangles: [0, 1, 9, 0, 3, 2] }).tris.len() == 1

expect Mesh.find(Mesh.table([floor]), 7).is_ok() and Mesh.find(Mesh.table([floor]), 8) == Err(Missing)
