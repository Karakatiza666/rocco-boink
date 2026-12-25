// The fan of examples/rays: ray i from the eye at step s to cell i of a side by side grid on the
// ground, as the 8 words of `Lbvh.ray_record` (tmax 1, so a hit is above the ground).
struct Params { n : u32, step : u32, side : u32, pad : u32 }
struct Ray { ox : f32, oy : f32, oz : f32, tmax : f32, ix : f32, iy : f32, iz : f32, free : u32 }

@group(0) @binding(0) var<storage, read> params : Params;
@group(0) @binding(1) var<storage, read_write> rays : array<Ray>;

fn wave(p : u32) -> u32 {
	return select(~p, p, p < 0x80000000u) >> 19u;
}

fn inverse_of(d : f32) -> f32 {
	if (abs(d) < 1.0e-30) {
		return select(1.0e30, -1.0e30, bitcast<u32>(d) >= 0x80000000u);
	}
	return 1.0 / d;
}

@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) gid : vec3<u32>) {
	let i = gid.x;
	if (i >= params.side * params.side) {
		return;
	}
	let ex = f32(wave(params.step * 0x00300000u)) * 0.015625 - 32.0;
	let ez = f32(wave(params.step * 0x00240000u + 0x40000000u)) * 0.015625 - 32.0;
	let cell = 64.0 / f32(params.side);
	let tx = (f32(i % params.side) + 0.5) * cell - 32.0;
	let tz = (f32(i / params.side) + 0.5) * cell - 32.0;
	rays[i] = Ray(ex, 28.0, ez, 1.0, inverse_of(tx - ex), inverse_of(-28.0), inverse_of(tz - ez), 0u);
}
