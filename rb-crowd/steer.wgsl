// The new velocity of each agent: toward the wanted one, away from and along with the agents
// within `near` in the 3 by 3 cells around it (the first 32 of a cell), at most the speed
// limit. The push takes half of each overlap of two bodies.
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

const PER_CELL : u32 = 32u;

@group(0) @binding(0) var<storage, read> params : Params;
@group(0) @binding(1) var<storage, read> agents : array<Agent>;
@group(0) @binding(2) var<storage, read> starts : array<u32>;
@group(0) @binding(3) var<storage, read> sorted : array<u32>;
@group(0) @binding(4) var<storage, read_write> want : array<vec4<f32>>;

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
  if (a.goal >= params.sets) {
    return;
  }
  let cx = index_of(a.x, params.near, params.cols);
  let cy = index_of(a.y, params.near, params.rows);
  let body = 2.0 * params.radius;
  var apart = vec2<f32>(0.0, 0.0);
  var push = vec2<f32>(0.0, 0.0);
  var velocity = vec2<f32>(0.0, 0.0);
  var centre = vec2<f32>(0.0, 0.0);
  var count = 0u;
  for (var y = max(cy, 1u) - 1u; y <= min(cy + 1u, params.rows - 1u); y++) {
    for (var x = max(cx, 1u) - 1u; x <= min(cx + 1u, params.cols - 1u); x++) {
      let c = y * params.cols + x;
      let first = starts[c];
      let end = min(starts[c + 1u], first + PER_CELL);
      for (var k = first; k < end; k++) {
        let j = sorted[k];
        if (j != i) {
          let b = agents[j];
          let dx = a.x - b.x;
          let dy = a.y - b.y;
          let d2 = dx * dx + dy * dy;
          if (d2 < params.near * params.near) {
            let d = sqrt(d2);
            var n = vec2<f32>(1.0, 0.0);
            if (i < j) {
              n.x = -1.0;
            }
            if (d > 0.0) {
              n = vec2<f32>(dx / d, dy / d);
            }
            apart = apart + n * (1.0 - d / params.near);
            velocity = velocity + vec2<f32>(b.vx, b.vy);
            centre = centre + vec2<f32>(b.x, b.y);
            count = count + 1u;
            if (d < body) {
              push = push + n * ((body - d) * 0.5);
            }
          }
        }
      }
    }
  }
  let own = vec2<f32>(a.vx, a.vy);
  var force = (want[i].xy - own) * params.response + apart * params.separation;
  if (count > 0u) {
    force = force + (velocity / f32(count) - own) * params.alignment
      + (centre / f32(count) - vec2<f32>(a.x, a.y)) * params.cohesion;
  }
  var v = own + force * params.dt;
  let len = sqrt(v.x * v.x + v.y * v.y);
  if (len > params.speed) {
    v = v * (params.speed / len);
  }
  want[i] = vec4<f32>(v, push);
}
