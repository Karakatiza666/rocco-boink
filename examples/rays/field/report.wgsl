// What examples/rays reads back: record 0 is the count of rays that hit a box; record 1 + k is
// the hit of ray k * side + (k * 37) % side, one ray of each row of the fan. One invocation does
// it all.
struct Params { n : u32, step : u32, side : u32, pad : u32 }
struct Hit { slot : u32, t : f32 }

@group(0) @binding(0) var<storage, read> params : Params;
@group(0) @binding(1) var<storage, read> hits : array<Hit>;
@group(0) @binding(2) var<storage, read_write> report : array<Hit>;

@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) gid : vec3<u32>) {
	if (gid.x != 0u) {
		return;
	}
	let side = params.side;
	var found = 0u;
	for (var i = 0u; i < side * side; i++) {
		if (hits[i].slot != 0xFFFFFFFFu) {
			found++;
		}
	}
	report[0] = Hit(found, 0.0);
	for (var k = 0u; k < side; k++) {
		report[1u + k] = hits[k * side + (k * 37u) % side];
	}
}
