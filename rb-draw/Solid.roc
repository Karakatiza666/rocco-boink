import Key
import Pen
import rb.Store
import math.Camera
import math.Mat4
import math.Math
import math.Std140
import math.Vec3
import "solid.wgsl" as wgsl : Str

## Lit meshes in 3D. A batch draws the entities of one store, one mesh instance each (the
## entity's `look` method), at the 3D pose between the last two fixed steps (`pose3`). A frame
## is `begin` (one `WriteBuffer` of the camera block), one `batch` per store (one `WriteBuffer`
## into the shared instance buffer), then `finish` (one render pass with the depth texture and
## one indexed instanced draw for each mesh of each batch):
##
## ```roc
## solid.begin(camera, { width, height }, Solid.sun).batch(w.props, alpha, 64).batch(w.walls, alpha, 16).finish()
## ```
##
## The built-in meshes are in one vertex buffer and one index buffer (`meshes`, made once in a
## load task). An instance is 48 bytes in a vertex buffer of step `PerInstance`, so a buffer
## that a GPU kernel writes in the same layout can be drawn with `from_buffer`. The pipeline
## reads no storage buffer, so it also runs where the vertex stage has none.
##
## | Host | Status |
## | --- | --- |
## | web, Blitz | render pipelines, depth textures, instanced indexed draws |
## | native hosts on wgpu-native (DVUI, Android, macOS) | no render path yet: `Render.pipeline!` answers `Unsupported` |
Solid :: { pen : Pen, scene : Solid.Scene, ready : Bool, first : U32, mute : Bool, draws : List(U32), block : List(U32), ranges : List(U32) }.{

	## The built-in meshes. Each is centred on the origin, in units of its `Look` sizes.
	##
	## | Mesh | Size 1 is | `sx`, `sy`, `sz` |
	## | --- | --- | --- |
	## | `Cube` | a cube from -1 to 1 | half extents |
	## | `Sphere` | a sphere of radius 1 (16 slices, 12 stacks) | radii |
	## | `Capsule` | a capsule along y | `sx` the radius, `sy` the half length of the segment |
	## | `Plane` | a square from -1 to 1 in x and z, the face up (+y) | half sizes; `sy` has no effect |
	## | `Cylinder` | a cylinder along y, radius 1, from -1 to 1 | radii and half height |
	Mesh : [Cube, Sphere, Capsule, Plane, Cylinder]

	## The look of an entity: its mesh, its colour (r + g * 2^8 + b * 2^16 + a * 2^24) and its
	## sizes.
	Look : { mesh : Solid.Mesh, colour : U32, sx : F32, sy : F32, sz : F32 }

	## One directional light and an ambient term: `toward` points to the light (any length but
	## 0), `colour` is its colour (0 to 1 each), `ambient` is added to the light on every face.
	Light : { toward : Vec3.Vec3, colour : Vec3.Vec3, ambient : F32 }

	## The GPU objects, by their handle ids: the target surface or texture, its `Depth32`
	## texture of the same size, the pipeline (`Solid.shape`), its bind group 0 (the camera
	## buffer), the camera buffer (`camera_bytes`, `Uniform`), the instance buffer
	## (`instance_bytes` of the batch limits, `Vertex`), and the buffers of `meshes` (`Vertex`
	## and `Index`).
	Scene : { target : U64, depth : U64, pipeline : U64, group : U64, camera : U64, instances : U64, vertices : U64, indices : U64, clear : { r : F32, g : F32, b : F32, a : F32 } }

	## The index range of a mesh in the index buffer of `meshes`.
	Span : { first : U32, count : U32 }

	## The WGSL module, entries `vertex` and `fragment`.
	source : Str
	source = wgsl

	## The bytes of the camera buffer: the view-projection matrix, the direction toward the
	## light, the light colour and the ambient term.
	camera_bytes : U64
	camera_bytes = 96

	## The bytes of one instance.
	instance_size : U32
	instance_size = 48

	## The bytes of the vertex buffer of `meshes` for one vertex: the position and the normal.
	vertex_size : U32
	vertex_size = 24

	## The bytes of the instance buffer for batches of these limits.
	instance_bytes : List(U32) -> U64
	instance_bytes = |limits| 48 * limits.fold(0, |n, l| n + l.to_u64())

	## A white light from above and in front, and some ambient light.
	sun : Solid.Light
	sun = { toward: { x: 0.3, y: 1.0, z: 0.5 }, colour: { x: 0.8, y: 0.8, z: 0.8 }, ambient: 0.25 }

	## The render pipeline for a target of `format` (`Screen` for a surface): depth test `Less`
	## with depth writes, back faces culled (the front faces turn counterclockwise).
	shape : [Screen, Rgba8, Rgba16Float] -> {
		contract : U32,
		source : Str,
		vertex : Str,
		fragment : Str,
		buffers : List({ stride : U32, step : [PerVertex, PerInstance], attributes : List({ location : U32, format : [F32, F32x2, F32x3, F32x4, U32, U8x4Norm], offset : U32 }) }),
		groups : List(List({ binding : U32, stages : [VertexStage, FragmentStage, BothStages], kind : [Uniform({ size : U32, dynamic : Bool }), Storage({ stride : U32 }), Texture2d, Sampler] })),
		topology : [Triangles, TriangleStrip, Lines, Points],
		cull : [None, Back, Front],
		depth : [NoDepth, Depth({ compare : [Less, LessEqual, Greater, Always], write : Bool })],
		color_targets : List({ format : [Screen, Rgba8, Rgba16Float], blend : [Replace, Alpha, Add] }),
	}
	shape = |format| {
		contract: 1,
		source: wgsl,
		vertex: "vertex",
		fragment: "fragment",
		buffers: [
			{ stride: 24, step: PerVertex, attributes: [{ location: 0, format: F32x3, offset: 0 }, { location: 1, format: F32x3, offset: 12 }] },
			{
				stride: 48,
				step: PerInstance,
				attributes: [
					{ location: 2, format: F32x3, offset: 0 },
					{ location: 3, format: U8x4Norm, offset: 12 },
					{ location: 4, format: F32x4, offset: 16 },
					{ location: 5, format: F32x3, offset: 32 },
					{ location: 6, format: U32, offset: 44 },
				],
			},
		],
		groups: [[{ binding: 0, stages: BothStages, kind: Uniform({ size: 96, dynamic: False }) }]],
		topology: Triangles,
		cull: Back,
		depth: Depth({ compare: Less, write: True }),
		color_targets: [{ format, blend: Replace }],
	}

	## The built-in meshes: the vertex bytes (`vertex_size` each) and the `Index16` index bytes,
	## in the order of `Solid.Mesh`. Make them once in a load task and upload them.
	meshes : {} -> { vertices : List(U8), indices : List(U8) }
	meshes = |{}| {
		var $v = List.with_capacity(24 * 600)
		var $i = List.with_capacity(2 * 2500)
		var $m = 0.U32
		while $m < 5 {
			(v2, i2) = mesh_into($v, $i, $m)
			$v = v2
			$i = i2
			$m = $m + 1
		}
		# A whole number of words.
		if $i.len() % 4 != 0 {
			{ vertices: $v, indices: $i.append(0).append(0) }
		} else {
			{ vertices: $v, indices: $i }
		}
	}

	## The index range of each mesh in the index buffer of `meshes`.
	range : Solid.Mesh -> Solid.Span
	range = |mesh| {
		m = mesh_index(mesh)
		var $first = 0.U32
		var $k = 0.U32
		while $k < m {
			$first = $first + index_count($k)
			$k = $k + 1
		}
		{ first: $first, count: index_count(m) }
	}

	## A solid with no GPU objects yet, with room for `capacity` bytes of commands. Call it at
	## run time (`init!`), not in a top-level constant.
	new : U64 -> Solid
	new = |capacity| {
		ranges = [Cube, Sphere, Capsule, Plane, Cylinder].fold(
			List.with_capacity(10),
			|l, mesh| {
				r = Solid.range(mesh)
				l.append(r.first).append(r.count)
			},
		)
		{
			pen: Pen.new(Key.make({}), capacity),
			scene: { target: 0, depth: 0, pipeline: 0, group: 0, camera: 0, instances: 0, vertices: 0, indices: 0, clear: { r: 0, g: 0, b: 0, a: 1 } },
			ready: False,
			first: 0,
			mute: False,
			draws: List.with_capacity(64),
			block: List.with_capacity(24),
			ranges,
		}
	}

	## The GPU objects are made: the next frame draws.
	ready : Solid, Solid.Scene -> Solid
	ready = |solid, scene| {
		{ pen, scene: _, ready: _, first, mute, draws, block, ranges } = solid
		{ pen, scene, ready: True, first, mute, draws, block, ranges }
	}

	## A new target and its new depth texture, after a resize. Both have the new size.
	retarget : Solid, U64, U64 -> Solid
	retarget = |solid, target, depth| {
		{ pen, scene, ready: on, first, mute, draws, block, ranges } = solid
		{ pen, scene: { ..scene, target, depth }, ready: on, first, mute, draws, block, ranges }
	}

	## Whether `ready` was called.
	is_ready : Solid -> Bool
	is_ready = |solid| solid.ready

	## Start the frame's commands: the camera block of `camera` for a target of `width` by
	## `height` pixels, and the light.
	begin : Solid, Camera.Camera, { width : U32, height : U32 }, Solid.Light -> Solid
	begin = |solid, camera, size, light| {
		{ pen, scene, ready: on, first: _, mute: _, draws, block, ranges } = solid
		key = Key.make({})
		fresh = pen.reset(key)
		if on {
			aspect = size.width.max(1).to_f32() / size.height.max(1).to_f32()
			words = camera_block(block.clear(), Camera.view_proj(camera, aspect), light)
			var $p = fresh.open_write(key, scene.camera, 0)
			var $i = 0.U64
			while $i < words.len() {
				$p = $p.put(key, words.get($i) ?? 0)
				$i = $i + 1
			}
			{ pen: $p.close_write(key), scene, ready: on, first: 0, mute: False, draws: draws.clear(), block: words, ranges }
		} else {
			{ pen: fresh, scene, ready: on, first: 0, mute: False, draws: draws.clear(), block, ranges }
		}
	}

	## One batch: each entity of `store` is one instance of its look (`e.look`) at its 3D pose
	## between the last two fixed steps (`alpha`), at most `limit` instances, after the batches
	## before it in the instance buffer. The instances of one mesh are next to each other, so
	## the batch has one draw for each mesh in it. Its draws are part of the pass that `finish`
	## writes.
	batch : Solid, Store(e), F32, U32 -> Solid where [e.pose3 : e -> Store.Pose3, e.look : e -> Solid.Look]
	batch = |solid, store, alpha, limit| {
		{ pen, scene, ready: on, first, mute, draws, block, ranges } = solid
		if on and !mute {
			key = Key.make({})
			opened = pen.open_write(key, scene.instances, 48 * first.to_u64())
			# The first mesh of the store, and the set of the others.
			lead = store.fold_poses3(alpha, { pen: opened, n: 0, mesh: no_mesh, rest: 0 }, |acc, item, at| put_lead(acc, key, limit, item.look(), at))
			var $acc = lead
			var $draws = add_draw(draws, scene.instances, lead.mesh, first, lead.n)
			var $m = 0.U32
			while $m < 5 {
				if $acc.rest.bitwise_and(mesh_bit($m)) != 0 {
					before = $acc.n
					target = $m
					$acc = store.fold_poses3(alpha, $acc, |acc, item, at| put_mesh(acc, key, limit, target, item.look(), at))
					$draws = add_draw($draws, scene.instances, target, first + before, $acc.n - before)
				}
				$m = $m + 1
			}
			{ pen: $acc.pen.close_write(key), scene, ready: on, first: first + limit, mute, draws: $draws, block, ranges }
		} else {
			{ pen, scene, ready: on, first, mute, draws, block, ranges }
		}
	}

	## A draw of `count` instances of `mesh` from vertex buffer `buffer`, from instance `first`:
	## a buffer in the 48-byte layout of the instance buffer, for instance one that a GPU kernel
	## writes. The buffer needs the `Vertex` usage. Its draw is part of the pass that `finish`
	## writes.
	from_buffer : Solid, { buffer : U64, mesh : Solid.Mesh, first : U32, count : U32 } -> Solid
	from_buffer = |solid, d| {
		{ pen, scene, ready: on, first, mute, draws, block, ranges } = solid
		{ pen, scene, ready: on, first, mute, draws: add_draw(draws, d.buffer, mesh_index(d.mesh), d.first, d.count), block, ranges }
	}

	## End the frame's commands: one render pass that clears the target and the depth texture
	## (to 1) and makes each draw of the frame.
	finish : Solid -> Solid
	finish = |solid| {
		{ pen, scene, ready: on, first, mute, draws, block, ranges } = solid
		if on and !mute {
			key = Key.make({})
			c = scene.clear
			head = pen
				.put(key, 0x0101 + 65536 * 9)
				.put(key, scene.target.to_u32_wrap())
				.put(key, 0)
				.put(key, c.r.to_bits())
				.put(key, c.g.to_bits())
				.put(key, c.b.to_bits())
				.put(key, c.a.to_bits())
				.put(key, scene.depth.to_u32_wrap())
				.put(key, 0x3F80_0000)
				.put(key, 0x0103 + 65536 * 2)
				.put(key, scene.pipeline.to_u32_wrap())
				.put(key, 0x0104 + 65536 * 4)
				.put(key, 0)
				.put(key, scene.group.to_u32_wrap())
				.put(key, 0)
				.put(key, 0x0105 + 65536 * 5)
				.put(key, 0)
				.put(key, scene.vertices.to_u32_wrap())
				.put(key, 0)
				.put(key, 0)
				.put(key, 0x0106 + 65536 * 5)
				.put(key, scene.indices.to_u32_wrap())
				.put(key, 16)
				.put(key, 0)
				.put(key, 0)
			var $p = head
			var $bound = 0.U32
			var $i = 0.U64
			while $i + 3 < draws.len() {
				buffer = draws.get($i) ?? 0
				mesh = draws.get($i + 1) ?? 0
				from = draws.get($i + 2) ?? 0
				n = draws.get($i + 3) ?? 0
				if buffer != $bound {
					$p = $p.put(key, 0x0105 + 65536 * 5).put(key, 1).put(key, buffer).put(key, 0).put(key, 0)
					$bound = buffer
				}
				$p = $p
					.put(key, 0x0108 + 65536 * 6)
					.put(key, ranges.get(2 * mesh.to_u64() + 1) ?? 0)
					.put(key, n)
					.put(key, ranges.get(2 * mesh.to_u64()) ?? 0)
					.put(key, 0)
					.put(key, from)
				$i = $i + 4
			}
			{ pen: $p.put(key, 0x0102 + 65536), scene, ready: on, first, mute, draws, block, ranges }
		} else {
			{ pen, scene, ready: on, first, mute, draws, block, ranges }
		}
	}

	## With `True`, draw nothing until the next `begin`: `batch` and `finish` do nothing, so the
	## list of an arrival turn holds no render pass. Posts still go in.
	quiet : Solid, Bool -> Solid
	quiet = |solid, on_turn| {
		{ pen, scene, ready: on, first, mute: _, draws, block, ranges } = solid
		{ pen, scene, ready: on, first, mute: on_turn, draws, block, ranges }
	}

	## A `Post` record for a service in the frame's commands (`Pen.post`), so a `Sim` can seal
	## into the solid: `sim.seal(solid)`. Call it after `begin`.
	post : Solid, U32, U64, List(U8) -> Solid
	post = |solid, port, stamp, data| {
		{ pen, scene, ready: on, first, mute, draws, block, ranges } = solid
		{ pen: pen.post(port, stamp, data), scene, ready: on, first, mute, draws, block, ranges }
	}

	## The command list of the last frame, for `Frame.Out.commands`: the pen's own list, so the
	## next frame writes into the same memory. Empty until `ready`, except for posts.
	commands : Solid -> List(U8)
	commands = |solid| {
		list = solid.pen.commands(Key.make({}))
		if (solid.ready or list.len() > 4) list else []
	}
}

# ------------------------------------------------------------ frame

# A mesh index that no mesh has: the lead mesh of a batch before its first entity.
no_mesh : U32
no_mesh = 5

mesh_index : Solid.Mesh -> U32
mesh_index = |mesh|
	match mesh {
		Cube => 0
		Sphere => 1
		Capsule => 2
		Plane => 3
		Cylinder => 4
	}

mesh_bit : U32 -> U32
mesh_bit = |m| (1.U32).shl_wrap(m.to_u8_wrap())

# The camera block in std140: the view-projection matrix, the unit direction toward the light,
# the light colour and the ambient term.
camera_block : List(U32), Mat4.Mat4, Solid.Light -> List(U32)
camera_block = |words, view_proj, light|
	Std140.vec3(Std140.vec3(Std140.mat4(words, view_proj), Vec3.normalize(light.toward), 0), light.colour, light.ambient)

Fill : { pen : Pen, n : U32, mesh : U32, rest : U32 }

# The first pass of a batch: the instances of the mesh of the first entity, and the set of the
# other meshes.
put_lead : Fill, Key, U32, Solid.Look, Store.Pose3 -> Fill
put_lead = |acc, key, limit, look, at| {
	m = mesh_index(look.mesh)
	lead = if (acc.mesh == no_mesh) m else acc.mesh
	if m != lead {
		{ pen: acc.pen, n: acc.n, mesh: lead, rest: acc.rest.bitwise_or(mesh_bit(m)) }
	} else if acc.n < limit {
		{ pen: instance(acc.pen, key, look, at), n: acc.n + 1, mesh: lead, rest: acc.rest }
	} else {
		{ pen: acc.pen, n: acc.n, mesh: lead, rest: acc.rest }
	}
}

# A later pass of a batch: the instances of mesh `target`.
put_mesh : Fill, Key, U32, U32, Solid.Look, Store.Pose3 -> Fill
put_mesh = |acc, key, limit, target, look, at|
	if mesh_index(look.mesh) == target and acc.n < limit {
		{ pen: instance(acc.pen, key, look, at), n: acc.n + 1, mesh: acc.mesh, rest: acc.rest }
	} else {
		acc
	}

# The 12 words of an instance: the position, the colour, the rotation, the sizes, the kind.
instance : Pen, Key, Solid.Look, Store.Pose3 -> Pen
instance = |pen, key, look, at| {
	kind = match look.mesh {
		Capsule => 1
		_ => 0
	}
	pen
		.put(key, at.x.to_bits())
		.put(key, at.y.to_bits())
		.put(key, at.z.to_bits())
		.put(key, look.colour)
		.put(key, at.qx.to_bits())
		.put(key, at.qy.to_bits())
		.put(key, at.qz.to_bits())
		.put(key, at.qw.to_bits())
		.put(key, look.sx.to_bits())
		.put(key, look.sy.to_bits())
		.put(key, look.sz.to_bits())
		.put(key, kind)
}

# A draw of the frame: buffer, mesh, first instance, count. A draw of no instances is kept out.
add_draw : List(U32), U64, U32, U32, U32 -> List(U32)
add_draw = |draws, buffer, mesh, first, count|
	if count == 0 or mesh >= no_mesh {
		draws
	} else {
		draws.append(buffer.to_u32_wrap()).append(mesh).append(first).append(count)
	}

# ------------------------------------------------------------ meshes

# Slices around y of the round meshes, and stacks from pole to pole of the sphere.
slices : U32
slices = 16

stacks : U32
stacks = 12

# A point of the profile of a round mesh: the radius and the height, and the normal in the
# plane of the profile (`nr` outward, `ny` up).
Ring : { r : F32, y : F32, nr : F32, ny : F32 }

# The profile of the round meshes from the top down.
profile : U32 -> List(Ring)
profile = |m|
	if m == 1 {
		arcs(0, stacks, 0)
	} else if m == 2 {
		# Two hemispheres of 6 stacks, at y 1 and -1; the two rings at the equator make the
		# side of the segment.
		half = stacks // 2
		arcs(0, half, 1).concat(arcs(half, stacks, -1))
	} else if m == 4 {
		[
			{ r: 0, y: 1, nr: 0, ny: 1 },
			{ r: 1, y: 1, nr: 0, ny: 1 },
			{ r: 1, y: 1, nr: 1, ny: 0 },
			{ r: 1, y: -1, nr: 1, ny: 0 },
			{ r: 1, y: -1, nr: 0, ny: -1 },
			{ r: 0, y: -1, nr: 0, ny: -1 },
		]
	} else {
		[]
	}

# Rings `from` to `to` (both in) of `arc`.
arcs : U32, U32, F32 -> List(Ring)
arcs = |from, to, dy| {
	var $out = List.with_capacity((to - from + 1).to_u64())
	var $i = from
	while $i <= to {
		$out = $out.append(arc($i, dy))
		$i = $i + 1
	}
	$out
}

# Ring `i` of a sphere of radius 1 from the top pole, its centre moved up by `dy`.
arc : U32, F32 -> Ring
arc = |i, dy| {
	theta = 3.14159265 * i.to_f32() / stacks.to_f32()
	s = if (i == 0 or i == stacks) 0 else Math.sin(theta)
	c = Math.cos(theta)
	{ r: s, y: c + dy, nr: s, ny: c }
}

# The triangles between ring `k` and ring `k + 1` of a profile, for each slice: 2, or 1 where
# a ring is a point (a pole), or 0 where the two rings are at the same place (a sharp edge).
tris_between : Ring, Ring -> U32
tris_between = |a, b|
	if a.r == b.r and a.y == b.y {
		0
	} else if a.r == 0 or b.r == 0 {
		1
	} else {
		2
	}

index_count : U32 -> U32
index_count = |m|
	if m == 0 {
		36
	} else if m == 3 {
		6
	} else {
		rings = profile(m)
		var $n = 0.U32
		var $k = 0.U64
		while $k + 1 < rings.len() {
			$n = $n + 3 * slices * tris_between(rings.get($k) ?? zero_ring, rings.get($k + 1) ?? zero_ring)
			$k = $k + 1
		}
		$n
	}

zero_ring : Ring
zero_ring = { r: 0, y: 0, nr: 0, ny: 0 }

# Append mesh `m`: its vertices, and its indices moved by the vertices before it.
mesh_into : List(U8), List(U8), U32 -> (List(U8), List(U8))
mesh_into = |v, i, m|
	if m == 0 {
		cube_faces.fold((v, i), |(vv, ii), (n, u, w)| quad(vv, ii, n, u, w))
	} else if m == 3 {
		quad(v, i, { x: 0, y: 0, z: 0 }, { x: 0, y: 0, z: 1 }, { x: 1, y: 0, z: 0 })
	} else {
		lathe(v, i, profile(m))
	}

# The faces of the cube: the centre (also the normal) and two axes `u`, `w` with u x w = n.
cube_faces : List((Vec3.Vec3, Vec3.Vec3, Vec3.Vec3))
cube_faces = [
	({ x: 1, y: 0, z: 0 }, { x: 0, y: 1, z: 0 }, { x: 0, y: 0, z: 1 }),
	({ x: -1, y: 0, z: 0 }, { x: 0, y: 0, z: 1 }, { x: 0, y: 1, z: 0 }),
	({ x: 0, y: 1, z: 0 }, { x: 0, y: 0, z: 1 }, { x: 1, y: 0, z: 0 }),
	({ x: 0, y: -1, z: 0 }, { x: 1, y: 0, z: 0 }, { x: 0, y: 0, z: 1 }),
	({ x: 0, y: 0, z: 1 }, { x: 1, y: 0, z: 0 }, { x: 0, y: 1, z: 0 }),
	({ x: 0, y: 0, z: -1 }, { x: 0, y: 1, z: 0 }, { x: 1, y: 0, z: 0 }),
]

# A square at `c` with the axes `u` and `w` (u x w is the normal): 4 vertices, 2 triangles that
# turn counterclockwise seen from the side of the normal. The normal of a square at the origin
# (the plane) is +y.
quad : List(U8), List(U8), Vec3.Vec3, Vec3.Vec3, Vec3.Vec3 -> (List(U8), List(U8))
quad = |v, i, c, u, w| {
	n = Vec3.cross(u, w)
	base = (v.len() // 24).to_u32_wrap()
	corner = |vv, s, t| vertex(vv, Vec3.add(c, Vec3.add(Vec3.scale(u, s), Vec3.scale(w, t))), n)
	v4 = corner(corner(corner(corner(v, -1, -1), 1, -1), 1, 1), -1, 1)
	i6 = [0, 1, 2, 0, 2, 3].fold(i, |l, k| index(l, base + k))
	(v4, i6)
}

# A round mesh: a ring of `slices + 1` vertices (the last at the place of the first) for each
# point of the profile, and the triangles between the rings.
lathe : List(U8), List(U8), List(Ring) -> (List(U8), List(U8))
lathe = |v, i, rings| {
	base = (v.len() // 24).to_u32_wrap()
	row = slices + 1
	var $v = v
	var $k = 0.U64
	while $k < rings.len() {
		ring = rings.get($k) ?? zero_ring
		var $j = 0.U32
		while $j <= slices {
			phi = 6.2831853 * $j.to_f32() / slices.to_f32()
			sp = if ($j == 0 or $j == slices) 0 else Math.sin(phi)
			cp = if ($j == 0 or $j == slices) 1 else Math.cos(phi)
			$v = vertex($v, { x: ring.r * sp, y: ring.y, z: ring.r * cp }, { x: ring.nr * sp, y: ring.ny, z: ring.nr * cp })
			$j = $j + 1
		}
		$k = $k + 1
	}
	var $i = i
	var $q = 0.U64
	while $q + 1 < rings.len() {
		a_ring = rings.get($q) ?? zero_ring
		b_ring = rings.get($q + 1) ?? zero_ring
		tris = tris_between(a_ring, b_ring)
		var $j = 0.U32
		while $j < slices {
			top = base + $q.to_u32_wrap() * row + $j
			a = top
			b = top + row
			c = top + row + 1
			d = top + 1
			if tris == 2 {
				$i = $i |> index(a) |> index(b) |> index(c) |> index(a) |> index(c) |> index(d)
			} else if tris == 1 and a_ring.r == 0 {
				$i = $i |> index(a) |> index(b) |> index(c)
			} else if tris == 1 {
				$i = $i |> index(a) |> index(b) |> index(d)
			}
			$j = $j + 1
		}
		$q = $q + 1
	}
	($v, $i)
}

vertex : List(U8), Vec3.Vec3, Vec3.Vec3 -> List(U8)
vertex = |v, p, n| v |> le(p.x.to_bits()) |> le(p.y.to_bits()) |> le(p.z.to_bits()) |> le(n.x.to_bits()) |> le(n.y.to_bits()) |> le(n.z.to_bits())

index : List(U8), U32 -> List(U8)
index = |l, k| l.append(k.to_u8_wrap()).append(k.shr_zf_wrap(8).to_u8_wrap())

le : List(U8), U32 -> List(U8)
le = |b, w|
	b
		.append(w.to_u8_wrap())
		.append(w.shr_zf_wrap(8).to_u8_wrap())
		.append(w.shr_zf_wrap(16).to_u8_wrap())
		.append(w.shr_zf_wrap(24).to_u8_wrap())

# ------------------------------------------------------------ tests

Prop := { x : F32, mesh : Solid.Mesh }.{
	pose3 : Prop -> Store.Pose3
	pose3 = |p| { x: p.x, y: 2, z: -3, qx: 0, qy: 0, qz: 0, qw: 1 }

	alive : Prop -> Bool
	alive = |_p| True

	look : Prop -> Solid.Look
	look = |p| { mesh: p.mesh, colour: 0xFF00FF00, sx: 1, sy: 0.5, sz: 2 }
}

props : List((F32, Solid.Mesh)) -> Store(Prop)
props = |items| items.fold(Store.with_capacity3(4), |s, (x, mesh)| s.spawn3({ x, mesh }).0)

words_of : List(U8) -> List(U32)
words_of = |b| {
	var $out = []
	var $at = 0.U64
	while $at + 4 <= b.len() {
		$out = $out.append(U32.from_le_bytes(b, $at) ?? 0)
		$at = $at + 4
	}
	$out
}

upto : U64, U64 -> List(U64)
upto = |lo, hi| {
	var $out = []
	var $k = lo
	while $k < hi {
		$out = $out.append($k)
		$k = $k + 1
	}
	$out
}

halves : List(U8) -> List(U32)
halves = |b| {
	var $out = []
	var $at = 0.U64
	while $at + 2 <= b.len() {
		$out = $out.append((b.get($at) ?? 0).to_u32() + 256 * (b.get($at + 1) ?? 0).to_u32())
		$at = $at + 2
	}
	$out
}

test_scene : Solid.Scene
test_scene = { target: 11, depth: 12, pipeline: 13, group: 14, camera: 15, instances: 16, vertices: 17, indices: 18, clear: { r: 0, g: 0, b: 0, a: 1 } }

cam : Camera.Camera
cam = Camera.look_at({ x: 0, y: 2, z: 5 }, { x: 0, y: 0, z: 0 })

# The instance words of a prop at x.
inst : F32, U32 -> List(U32)
inst = |x, kind| [x.to_bits(), 0x4000_0000, 0xC040_0000, 0xFF00FF00, 0, 0, 0, 0x3F80_0000, 0x3F80_0000, 0x3F00_0000, 0x4000_0000, kind]

# The head of the pass: begin with the depth texture, pipeline, group 0, vertex buffer 0, index buffer.
pass_head : List(U32)
pass_head = [0x0009_0101, 11, 0, 0, 0, 0, 0x3F80_0000, 12, 0x3F80_0000, 0x0002_0103, 13, 0x0004_0104, 0, 14, 0, 0x0005_0105, 0, 17, 0, 0, 0x0005_0106, 18, 16, 0, 0]

expect Solid.source.contains("fn vertex(") and Solid.source.contains("fn fragment(")

expect {
	s = Solid.shape(Screen)
	s.depth == Depth({ compare: Less, write: True }) and s.cull == Back and s.buffers.map(|b| b.stride) == [24, 48] and s.groups.map(|g| g.len()) == [1]
}

expect Solid.instance_bytes([10, 6]) == 768

# The meshes: 24 + 221 + 238 + 4 + 102 vertices; each range follows the one before it.
expect {
	m = Solid.meshes({})
	n = [Cube, Sphere, Capsule, Plane, Cylinder].map(Solid.range)
	all = n.fold(0, |t, r| t + r.count)
	m.vertices.len() == 24 * 589 and m.indices.len() == 2 * all.to_u64() and m.indices.len() % 4 == 0
		and n.map(|r| r.count) == [36, 1056, 1152, 6, 192] and n.map(|r| r.first) == [0, 36, 1092, 2244, 2250]
}

# Every triangle turns counterclockwise seen from outside (its normals), and has an area.
expect {
	m = Solid.meshes({})
	f = words_of(m.vertices).map(F32.from_bits)
	at = |k, o| f.get(6 * k.to_u64() + o) ?? 0
	pos = |k| { x: at(k, 0), y: at(k, 1), z: at(k, 2) }
	nor = |k| { x: at(k, 3), y: at(k, 4), z: at(k, 5) }
	ix = halves(m.indices)
	count = [Cube, Sphere, Capsule, Plane, Cylinder].fold(0, |t, mesh| t + Solid.range(mesh).count)
	var $bad = 0.U32
	var $t = 0.U64
	while $t + 2 < count.to_u64() {
		a = ix.get($t) ?? 0
		b = ix.get($t + 1) ?? 0
		c = ix.get($t + 2) ?? 0
		face = Vec3.cross(Vec3.sub(pos(b), pos(a)), Vec3.sub(pos(c), pos(a)))
		out = Vec3.add(nor(a), Vec3.add(nor(b), nor(c)))
		if Vec3.dot(face, out) <= 0.000001 {
			$bad = $bad + 1
		}
		$t = $t + 3
	}
	$bad == 0
}

# Each normal points outward: away from the centre (along it on the plane).
expect {
	f = words_of(Solid.meshes({}).vertices).map(F32.from_bits)
	at = |k, o| f.get(6 * k + o) ?? 0
	out = |k| at(k, 0) * at(k, 3) + at(k, 1) * at(k, 4) + at(k, 2) * at(k, 5)
	upto(0, 483).all(|k| out(k) > 0.1) and upto(483, 487).all(|k| out(k) == 0 and at(k, 4) == 1) and upto(487, 589).all(|k| out(k) > 0.1)
}

# Each index of a mesh is a vertex of that mesh.
expect {
	m = Solid.meshes({})
	ix = halves(m.indices)
	inside = |mesh, lo, hi| {
		r = Solid.range(mesh)
		ix.sublist({ start: r.first.to_u64(), len: r.count.to_u64() }).all(|k| k >= lo and k < hi)
	}
	inside(Cube, 0, 24) and inside(Sphere, 24, 245) and inside(Capsule, 245, 483) and inside(Plane, 483, 487) and inside(Cylinder, 487, 589)
}

# Every vertex of the capsule has |y| of 1 or more (the shader moves the hemispheres by it), and
# every vertex of the sphere is at radius 1 with its normal outward.
expect {
	f = words_of(Solid.meshes({}).vertices).map(F32.from_bits)
	ys = upto(245, 483).map(|k| f.get(6 * k + 1) ?? 0)
	ys.all(|y| y.abs() >= 0.9999)
}

expect {
	f = words_of(Solid.meshes({}).vertices).map(F32.from_bits)
	at = |k, o| f.get(6 * k + o) ?? 0
	upto(24, 245).all(
		|k| {
			r = at(k, 0) * at(k, 0) + at(k, 1) * at(k, 1) + at(k, 2) * at(k, 2)
			d = at(k, 0) * at(k, 3) + at(k, 1) * at(k, 4) + at(k, 2) * at(k, 5)
			(r - 1).abs() < 0.0001 and (d - 1).abs() < 0.0001
		},
	)
}

# The camera block: view-projection, the unit direction toward the light, the light, ambient.
expect {
	light = { toward: { x: 0, y: 2, z: 0 }, colour: { x: 0.5, y: 0.25, z: 1 }, ambient: 0.125 }
	got = camera_block([], Camera.view_proj(cam, 2), light)
	got.len() == 24 and got.drop_first(16) == [0, 0x3F80_0000, 0, 0, 0x3F00_0000, 0x3E80_0000, 0x3F80_0000, 0x3E00_0000]
		and got.take_first(16) == Std140.mat4([], Camera.view_proj(cam, 2))
}

# Before `ready` a frame has no commands.
expect {
	s = Solid.new(1024).begin(cam, { width: 8, height: 4 }, Solid.sun).batch(props([(1, Cube)]), 0, 4).finish()
	s.commands() == [] and !s.is_ready()
}

# A frame: the camera block, one batch of two meshes (the cubes first, then the spheres, each
# in a run), a pass with one draw for each mesh from its first instance.
expect {
	s = Solid.new(1024).ready(test_scene).begin(cam, { width: 8, height: 4 }, Solid.sun).batch(props([(1, Cube), (2, Sphere), (3, Cube)]), 0, 8).finish()
	w = words_of(s.commands())
	block = camera_block([], Camera.view_proj(cam, 2), Solid.sun)
	w.take_first(7 + 24) == [1, 0x0201, 30, 15, 0, 0, 96].concat(block)
		and w.drop_first(31).take_first(6 + 36) == [0x0201, 42, 16, 0, 0, 144].concat(inst(1, 0)).concat(inst(3, 0)).concat(inst(2, 0))
		and w.drop_first(31 + 42) == pass_head.concat([0x0005_0105, 1, 16, 0, 0, 0x0006_0108, 36, 2, 0, 0, 0, 0x0006_0108, 1056, 1, 36, 0, 2]).concat([0x0001_0102])
}

# The second batch starts after the limit of the first; a capsule has kind 1; at most `limit`
# instances; a draw from another buffer binds it, and the next draw binds the instances again.
expect {
	s = Solid.new(1024)
		.ready(test_scene)
		.begin(cam, { width: 8, height: 4 }, Solid.sun)
		.batch(props([(1, Plane)]), 0, 2)
		.from_buffer({ buffer: 40, mesh: Sphere, first: 5, count: 7 })
		.batch(props([(4, Capsule), (5, Capsule), (6, Capsule)]), 0, 2)
		.finish()
	w = words_of(s.commands()).drop_first(31)
	w.take_first(18) == [0x0201, 18, 16, 0, 0, 48].concat(inst(1, 0))
		and w.drop_first(18).take_first(30) == [0x0201, 30, 16, 96, 0, 96].concat(inst(4, 1)).concat(inst(5, 1))
		and w.drop_first(48) == pass_head
			.concat([0x0005_0105, 1, 16, 0, 0, 0x0006_0108, 6, 1, 2244, 0, 0])
			.concat([0x0005_0105, 1, 40, 0, 0, 0x0006_0108, 1056, 7, 36, 0, 5])
			.concat([0x0005_0105, 1, 16, 0, 0, 0x0006_0108, 1152, 2, 1092, 0, 2])
			.concat([0x0001_0102])
}

# The limit holds for the meshes after the first one too.
expect {
	s = Solid.new(1024).ready(test_scene).begin(cam, { width: 8, height: 4 }, Solid.sun).batch(props([(1, Cube), (2, Sphere), (3, Sphere), (4, Sphere)]), 0, 2).finish()
	w = words_of(s.commands()).drop_first(31)
	w.take_first(30) == [0x0201, 30, 16, 0, 0, 96].concat(inst(1, 0)).concat(inst(2, 0))
		and w.drop_first(30) == pass_head.concat([0x0005_0105, 1, 16, 0, 0, 0x0006_0108, 36, 1, 0, 0, 0, 0x0006_0108, 1056, 1, 36, 0, 1, 0x0001_0102])
}

# The poses between the last two steps; an empty store has a write of no bytes and no draw.
expect {
	moved = props([(0, Cube)]).snapshot3().each({}, |p, _| { ..p, x: 4 })
	s = Solid.new(1024).ready(test_scene).begin(cam, { width: 8, height: 4 }, Solid.sun).batch(moved, 0.25, 4).batch(props([]), 0, 4).from_buffer({ buffer: 40, mesh: Cube, first: 0, count: 0 }).finish()
	w = words_of(s.commands()).drop_first(31)
	w.take_first(18) == [0x0201, 18, 16, 0, 0, 48].concat(inst(1, 0))
		and w.drop_first(18).take_first(6) == [0x0201, 6, 16, 192, 0, 0]
		and w.drop_first(24) == pass_head.concat([0x0005_0105, 1, 16, 0, 0, 0x0006_0108, 36, 1, 0, 0, 0, 0x0001_0102])
}

# The next frame starts again from the contract word, at instance 0; a resize gives a new target
# and depth texture.
expect {
	s0 = Solid.new(1024).ready(test_scene).begin(cam, { width: 8, height: 4 }, Solid.sun).batch(props([(1, Cube)]), 0, 3).finish()
	s = s0.retarget(21, 22).begin(cam, { width: 8, height: 4 }, Solid.sun).batch(props([(1, Cube)]), 0, 3).finish()
	w = words_of(s.commands())
	head = [0x0009_0101, 21, 0, 0, 0, 0, 0x3F80_0000, 22, 0x3F80_0000].concat(pass_head.drop_first(9))
	w.drop_first(31).take_first(6) == [0x0201, 18, 16, 0, 0, 48] and w.drop_first(31 + 18) == head.concat([0x0005_0105, 1, 16, 0, 0, 0x0006_0108, 36, 1, 0, 0, 0, 0x0001_0102])
}

# A quiet frame has its camera block and posts, and no batch or pass until the next `begin`.
expect {
	s = Solid.new(1024).ready(test_scene).begin(cam, { width: 8, height: 4 }, Solid.sun).quiet(True).post(3, 5, [9]).batch(props([(1, Cube)]), 0, 3).from_buffer({ buffer: 40, mesh: Cube, first: 0, count: 1 }).finish()
	w = words_of(s.commands())
	w.len() == 31 + 6 and w.drop_first(31) == [0x0006_0601, 3, 5, 0, 1, 9]
}

expect {
	s = Solid.new(256).begin(cam, { width: 8, height: 4 }, Solid.sun).post(3, 5, [9])
	words_of(s.commands()) == [1, 0x0006_0601, 3, 5, 0, 1, 9]
}
