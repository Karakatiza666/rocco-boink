// The grid cell of each live particle; a dead one gets 0xffffffff, which is in no cell.
struct Params {
  dt : f32,
  gx : f32,
  gy : f32,
  damp : f32,
  bounce : f32,
  width : f32,
  height : f32,
  radius : f32,
  mirrors : u32,
  kick : f32,
  cell : f32,
  cols : u32,
  rows : u32,
};

struct Particle { x : f32, y : f32, vx : f32, vy : f32, age : f32, ttl : f32, look : u32, pad : u32 };

@group(0) @binding(0) var<storage, read> params : Params;
@group(0) @binding(1) var<storage, read> input : array<Particle>;
@group(0) @binding(2) var<storage, read_write> keys : array<u32>;

@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) gid : vec3<u32>) {
  let i = gid.x;
  if (i >= arrayLength(&input)) {
    return;
  }
  let p = input[i];
  var key = 0xffffffffu;
  if (p.age < p.ttl) {
    let cx = u32(clamp(p.x / params.cell, 0.0, f32(params.cols - 1u)));
    let cy = u32(clamp(p.y / params.cell, 0.0, f32(params.rows - 1u)));
    key = cy * params.cols + cx;
  }
  keys[i] = key;
}
