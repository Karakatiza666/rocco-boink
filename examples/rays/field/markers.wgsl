// The markers of examples/rays: a small yellow cube where ray i hits a box, as a 48-byte
// instance. A ray with no hit gets size 0.
struct Params { n : u32, step : u32, side : u32, pad : u32 }
struct Hit { slot : u32, t : f32 }
struct Instance { x : f32, y : f32, z : f32, colour : u32, qx : f32, qy : f32, qz : f32, qw : f32, sx : f32, sy : f32, sz : f32, kind : u32 }

@group(0) @binding(0) var<storage, read> params : Params;
@group(0) @binding(1) var<storage, read> hits : array<Hit>;
@group(0) @binding(2) var<storage, read_write> instances : array<Instance>;

fn wave(p : u32) -> u32 {
	return select(~p, p, p < 0x80000000u) >> 19u;
}

@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) gid : vec3<u32>) {
	let i = gid.x;
	if (i >= params.side * params.side) {
		return;
	}
	let h = hits[i];
	let ex = f32(wave(params.step * 0x00300000u)) * 0.015625 - 32.0;
	let ez = f32(wave(params.step * 0x00240000u + 0x40000000u)) * 0.015625 - 32.0;
	let cell = 64.0 / f32(params.side);
	let tx = (f32(i % params.side) + 0.5) * cell - 32.0;
	let tz = (f32(i / params.side) + 0.5) * cell - 32.0;
	var at = vec3<f32>(0.0, 0.0, 0.0);
	var size = 0.0;
	if (h.slot != 0xFFFFFFFFu) {
		at = vec3<f32>(ex + (tx - ex) * h.t, 28.0 - 28.0 * h.t, ez + (tz - ez) * h.t);
		size = 0.125;
	}
	instances[i] = Instance(at.x, at.y, at.z, 0xFF20E0FFu, 0.0, 0.0, 0.0, 1.0, size, size, size, 0u);
}
