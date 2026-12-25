// The density of each live particle (poly6 over itself and the live particles of the 27 cells
// around it) and its pressure, k (rho - rho0), not below 0.
struct Params {
  dt : f32,
  gx : f32,
  gy : f32,
  gz : f32,
  width : f32,
  height : f32,
  depth : f32,
  bounce : f32,
  radius : f32,
  h : f32,
  mass : f32,
  rho0 : f32,
  stiffness : f32,
  viscosity : f32,
  poly6 : f32,
  spiky : f32,
  cell : f32,
  cols : u32,
  rows : u32,
  deps : u32,
  colliders : u32,
  max_speed : f32,
  flat_z : u32,
  damp : f32,
};

struct Particle { x : f32, y : f32, z : f32, vx : f32, vy : f32, vz : f32, rho : f32, p : f32 };

@group(0) @binding(0) var<storage, read> params : Params;
@group(0) @binding(1) var<storage, read> input : array<Particle>;
@group(0) @binding(2) var<storage, read> starts : array<u32>;
@group(0) @binding(3) var<storage, read> sorted : array<u32>;
@group(0) @binding(4) var<storage, read_write> output : array<Particle>;

// Particles of one cell beyond this count are not seen as neighbours.
const PER_CELL : u32 = 64u;

fn index_of(v : f32, count : u32) -> u32 {
  return u32(clamp(v / params.cell, 0.0, f32(count - 1u)));
}

@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) gid : vec3<u32>) {
  let i = gid.x;
  if (i >= arrayLength(&input)) {
    return;
  }
  var p = input[i];
  if (p.rho > 0.0) {
    let cx = index_of(p.x, params.cols);
    let cy = index_of(p.y, params.rows);
    let cz = index_of(p.z, params.deps);
    let h2 = params.h * params.h;
    var sum = h2 * h2 * h2;
    for (var z = max(cz, 1u) - 1u; z <= min(cz + 1u, params.deps - 1u); z++) {
      for (var y = max(cy, 1u) - 1u; y <= min(cy + 1u, params.rows - 1u); y++) {
        for (var x = max(cx, 1u) - 1u; x <= min(cx + 1u, params.cols - 1u); x++) {
          let c = (z * params.rows + y) * params.cols + x;
          let first = starts[c];
          let end = min(starts[c + 1u], first + PER_CELL);
          for (var k = first; k < end; k++) {
            let j = sorted[k];
            if (j != i) {
              let dx = p.x - input[j].x;
              let dy = p.y - input[j].y;
              let dz = p.z - input[j].z;
              let d2 = dx * dx + dy * dy + dz * dz;
              if (d2 < h2) {
                let q = h2 - d2;
                sum = sum + q * q * q;
              }
            }
          }
        }
      }
    }
    p.rho = params.mass * params.poly6 * sum;
    p.p = max(params.stiffness * (p.rho - params.rho0), 0.0);
  }
  output[i] = p;
}
