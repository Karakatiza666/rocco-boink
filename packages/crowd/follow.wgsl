// The velocity that each agent wants: the flow field of its goal set, blended from the four
// cell centres around it, at the speed limit. Zero in a cell with no direction (a goal, or a
// cell that no goal reaches), so the agent stops there. The push of `steer` starts at zero.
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
@group(0) @binding(2) var<storage, read> directions : array<vec2<f32>>;
@group(0) @binding(3) var<storage, read_write> want : array<vec4<f32>>;

fn index_of(v : f32, size : f32, count : u32) -> u32 {
  return u32(clamp(v / size, 0.0, f32(count - 1u)));
}

fn flow(x : u32, y : u32, goal : u32) -> vec2<f32> {
  return directions[(y * params.width + x) * params.sets + goal];
}

@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) gid : vec3<u32>) {
  let i = gid.x;
  if (i >= params.n) {
    return;
  }
  let a = agents[i];
  var out = vec2<f32>(0.0, 0.0);
  if (a.goal < params.sets) {
    let own = flow(index_of(a.x, params.cell, params.width), index_of(a.y, params.cell, params.height), a.goal);
    if (own.x != 0.0 || own.y != 0.0) {
      let gx = clamp(a.x / params.cell - 0.5, 0.0, f32(params.width - 1u));
      let gy = clamp(a.y / params.cell - 0.5, 0.0, f32(params.height - 1u));
      let x0 = u32(gx);
      let y0 = u32(gy);
      let x1 = min(x0 + 1u, params.width - 1u);
      let y1 = min(y0 + 1u, params.height - 1u);
      let fx = gx - f32(x0);
      let fy = gy - f32(y0);
      let sum = (flow(x0, y0, a.goal) * (1.0 - fx) + flow(x1, y0, a.goal) * fx) * (1.0 - fy)
        + (flow(x0, y1, a.goal) * (1.0 - fx) + flow(x1, y1, a.goal) * fx) * fy;
      let len = sqrt(sum.x * sum.x + sum.y * sum.y);
      var way = own;
      if (len >= 0.5) {
        way = sum / len;
      }
      out = way * params.speed;
    }
  }
  want[i] = vec4<f32>(out, 0.0, 0.0);
}
