## A fixed scene of this world and the hash of every step, the check that the world gives the
## same bits on every target (tests/determinism). The scene has a mesh floor with hills, a
## grid of spheres, boxes and capsules, walking characters, bullets, a moved platform, drives
## and removals. `seed` turns every float of the scene; a test program passes it at run time.
import math.Math
import math.Quat
import phys.Phys
import phys.Sim
import Inline
import Mesh

Golden :: [].{

	## `side` by `side` by `layers` bodies, run for `steps` steps.
	Size : { side : U32, layers : U32, steps : U64 }

	## The scene of the roc test.
	small : Golden.Size
	small = { side: 3, layers: 3, steps: 90 }

	## About 1000 bodies.
	large : Golden.Size
	large = { side: 10, layers: 10, steps: 300 }

	## The hash of each step, step 1 first. A step with no hash gives 0.
	hashes : Golden.Size, U32 -> List(U64)
	hashes = |size, seed| {
		bodies = size.side * size.side * size.layers
		conf = { ..Phys.config(bodies + 128), hash_every: 1, history: 4, keep: 2 }
		var $s = Sim.start(conf, Inline.new([hills(seed)])) ?? crash "refused"

		# The floor is the mesh. A wall of boxes keeps the pile on it.
		(s1, _) = $s.add({ ..base(seed), kind: Static, shape: Mesh(1) })
		$s = s1
		(s2, _) = $s.add({ ..base(seed), kind: Static, shape: Box({ hx: 0.5, hy: 2.0, hz: 12.0 }), at: at(-1.5, 2.0, 5.0, Quat.identity) })
		$s = s2
		(s3, lift) = $s.add({ ..base(seed), kind: Kinematic, shape: Box({ hx: 1.5, hy: 0.25, hz: 1.5 }), at: at(3.0, 0.8, 3.0, Quat.identity) })
		$s = s3
		slider = lift ?? Phys.Body.make(0, 0)

		var $grid = []
		var $i = 0.U32
		while $i < bodies {
			(s4, got) = $s.add(grid_body(size, seed, $i))
			$s = s4
			$grid = $grid.append(got ?? Phys.Body.make(0, 0))
			$i = $i + 1
		}

		var $chars = []
		var $k = 0.U32
		while $k < 8 {
			x = $k.to_f32() * 1.3 + seed.to_f32()
			(s5, got) = $s.add({ ..base(seed), kind: Character, shape: Capsule({ r: 0.3, half: 0.5 }), at: at(x, 1.6, -1.2, Quat.identity) })
			$s = s5
			$chars = $chars.append(got ?? Phys.Body.make(0, 0))
			$k = $k + 1
		}

		var $out = List.with_capacity(size.steps)
		var $step = 0.U64
		while $step < size.steps {
			(t0, _) = $s.turn(Vsync).take({}).gate()
			t = $step.to_u32_wrap().plus_wrap(seed).to_f32()
			var $t = t0

			# Characters walk in turning directions and jump now and then.
			var $c = 0.U64
			for body in $chars {
				angle = t * 0.03 + $c.to_f32() * 0.8
				jump = ($step + $c * 13) % 70 == 35
				$t = $t.drive(body, Move({ dx: Math.cos(angle) * 2.5, dy: if (jump) 5.0 else 0.0, dz: Math.sin(angle) * 2.5, jump }))
				$c = $c + 1
			}

			# The platform slides to and fro.
			swing = Math.sin(t * 0.05)
			$t = $t.drive(slider, Place(at(3.0 + swing * 1.5, 0.8, 3.0, Quat.from_yaw(swing * 0.4))))

			# A bullet from the side, at a new height each time.
			if $step % 9 == 4 {
				z = (($step // 9) % 8).to_f32() * 0.9 + t * 0.001
				(t1, shot) = $t.add({ ..base(seed), shape: Sphere({ r: 0.12 }), bullet: True, at: at(14.0, 1.0 + z * 0.3, z, Quat.identity) })
				$t = t1
				match shot {
					Ok(b) => {
						$t = $t.drive(b, Kick({ ix: -0.4, iy: 0.01, iz: Math.sin(t) * 0.02 }))
					}
					Err(_) => {}
				}
			}

			# Pushes and aims on a few bodies, and some go away.
			n = $grid.len()
			pick = |k| $grid.get(($step * 7 + k) % n) ?? Phys.Body.make(0, 0)
			if $step % 5 == 0 {
				$t = $t.drive(pick(1), Push({ fx: 20.0 * swing, fy: 60.0, fz: -15.0 }))
				$t = $t.drive(pick(3), Aim({ vx: 1.0, vy: 2.0, vz: swing, max_force: 40.0 }))
				$t = $t.drive(pick(5), Kick({ ix: 0.5, iy: 1.5, iz: -0.5 }))
			}
			if $step % 41 == 40 {
				$t = $t.remove(pick(11))
			}

			(t2, _) = $t.seal({})
			$s = t2.take({})
			$out = $out.append($s.hash($step + 1) ?? 0)
			$step = $step + 1
		}
		$out
	}
}

base : U32 -> Phys.Spec
base = |seed| { kind: Dynamic, shape: Sphere({ r: 0.4 }), material: 0, layer: 1, mask: 1, report: True, bullet: False, at: at(seed.to_f32(), 0.0, 0.0, Quat.identity) }

## The pose at a point with the turn of `q`.
at : F32, F32, F32, Quat.Quat -> Phys.Pose
at = |x, y, z, q| { x, y, z, qx: q.x, qy: q.y, qz: q.z, qw: q.w }

## Body i of the grid: the shapes take turns, each with its own tilt and a small offset.
grid_body : Golden.Size, U32, U32 -> Phys.Spec
grid_body = |size, seed, i| {
	ix = i % size.side
	iz = (i // size.side) % size.side
	iy = i // (size.side * size.side)
	t = i.plus_wrap(seed).to_f32()
	shape =
		if i % 3 == 0 {
			Sphere({ r: 0.4 })
		} else if i % 3 == 1 {
			Box({ hx: 0.35, hy: 0.3, hz: 0.4 })
		} else {
			Capsule({ r: 0.25, half: 0.3 })
		}
	turn = Quat.from_axis_angle({ x: Math.sin(t), y: 1.0, z: Math.cos(t) }, t * 0.37)
	x = ix.to_f32() * 1.0 + Math.sin(t * 1.7) * 0.15
	z = iz.to_f32() * 1.0 + Math.cos(t * 2.3) * 0.15
	y = 2.0 + iy.to_f32() * 1.1
	{ ..base(seed), shape, at: at(x, y, z, turn) }
}

## A floor of 16 by 16 squares of 2 m with low hills, id 1.
hills : U32 -> Mesh.Source
hills = |seed| {
	cells = 16.U32
	row = cells + 1
	var $points = []
	var $i = 0.U32
	while $i < row * row {
		ix = ($i % row).to_f32()
		iz = ($i // row).to_f32()
		y = Math.sin(ix * 0.9 + seed.to_f32()) * Math.cos(iz * 0.7) * 0.35
		$points = $points.append({ x: ix * 2.0 - 11.0, y, z: iz * 2.0 - 11.0 })
		$i = $i + 1
	}
	var $tris = []
	var $k = 0.U32
	while $k < cells * cells {
		a = $k // cells * row + $k % cells
		b = a + 1
		c = a + row + 1
		d = a + row
		$tris = $tris.concat([a, c, b, a, d, c])
		$k = $k + 1
	}
	{ id: 1, points: $points, triangles: $tris }
}

# Every step has a hash, and the bodies move.
expect {
	got = Golden.hashes({ side: 2, layers: 1, steps: 6 }, 0)
	got.len() == 6 and got.all(|h| h != 0) and got.get(0) != got.get(5)
}

# The golden hashes of the small scene, the same words as in tests/determinism/golden.txt (steps
# 30, 60 and 90). A change of the results of the world changes them.
expect {
	got = Golden.hashes(Golden.small, 0)
	[got.get(29), got.get(59), got.get(89)] == [Ok(0x43C3F3882084A816), Ok(0x19C2C9F0629C78B4), Ok(0x921BB011EDFC0755)]
}
