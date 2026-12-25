// The grid cell of each live particle (rho above 0); a dead one gets 0xffffffff, which is in
// no cell.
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
@group(0) @binding(2) var<storage, read_write> keys : array<u32>;

fn index_of(v : f32, count : u32) -> u32 {
  return u32(clamp(v / params.cell, 0.0, f32(count - 1u)));
}

@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) gid : vec3<u32>) {
  let i = gid.x;
  if (i >= arrayLength(&input)) {
    return;
  }
  let p = input[i];
  var key = 0xffffffffu;
  if (p.rho > 0.0) {
    key = (index_of(p.z, params.deps) * params.rows + index_of(p.y, params.rows)) * params.cols + index_of(p.x, params.cols);
  }
  keys[i] = key;
}
