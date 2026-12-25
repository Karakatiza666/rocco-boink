// The neighbour grid cell of each agent in use; a dead one (a goal set that the field does not
// have) gets 0xffffffff, which is in no cell.
struct Params {
  dt : f32,
  speed : f32,
  radius : f32,
  near : f32,
  cell : f32,
  width : u32,
  height : u32,
  sets : u32,
  cols : u32,
  rows : u32,
  n : u32,
  response : f32,
  separation : f32,
  alignment : f32,
  cohesion : f32,
};

struct Agent { x : f32, y : f32, vx : f32, vy : f32, goal : u32, look : u32 };

@group(0) @binding(0) var<storage, read> params : Params;
@group(0) @binding(1) var<storage, read> agents : array<Agent>;
@group(0) @binding(2) var<storage, read_write> keys : array<u32>;

fn index_of(v : f32, size : f32, count : u32) -> u32 {
  return u32(clamp(v / size, 0.0, f32(count - 1u)));
}

@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) gid : vec3<u32>) {
  let i = gid.x;
  if (i >= params.n) {
    return;
  }
  let a = agents[i];
  var key = 0xffffffffu;
  if (a.goal < params.sets) {
    key = index_of(a.y, params.near, params.rows) * params.cols + index_of(a.x, params.near, params.cols);
  }
  keys[i] = key;
}
