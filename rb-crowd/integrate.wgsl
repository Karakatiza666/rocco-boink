// Moves each agent by its velocity and push, at most 0.9 radius, keeps it inside the field, and
// keeps its circle out of the wall cells. A velocity into a neighbour that pushes, or into a wall, is
// lost; the rest slides.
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

const WALL : u32 = 255u;

@group(0) @binding(0) var<storage, read> params : Params;
@group(0) @binding(1) var<storage, read> input : array<Agent>;
@group(0) @binding(2) var<storage, read> want : array<vec4<f32>>;
@group(0) @binding(3) var<storage, read> cells : array<u32>;
@group(0) @binding(4) var<storage, read_write> output : array<Agent>;

fn index_of(v : f32, size : f32, count : u32) -> u32 {
  return u32(clamp(v / size, 0.0, f32(count - 1u)));
}

fn wall(x : i32, y : i32) -> bool {
  if (x < 0 || y < 0 || x >= i32(params.width) || y >= i32(params.height)) {
    return false;
  }
  return (cells[u32(y) * params.width + u32(x)] & 255u) == WALL;
}

fn open(x : i32, y : i32) -> bool {
  return x >= 0 && y >= 0 && x < i32(params.width) && y < i32(params.height) && !wall(x, y);
}

fn offset(d : u32) -> vec2<i32> {
  switch d {
    case 0u: { return vec2<i32>(1, 0); }
    case 1u: { return vec2<i32>(-1, 0); }
    case 2u: { return vec2<i32>(0, 1); }
    case 3u: { return vec2<i32>(0, -1); }
    case 4u: { return vec2<i32>(1, 1); }
    case 5u: { return vec2<i32>(-1, 1); }
    case 6u: { return vec2<i32>(1, -1); }
    default: { return vec2<i32>(-1, -1); }
  }
}

// An agent whose centre is in a wall goes out by the nearest side that has an open cell.
fn eject(p : vec2<f32>) -> vec2<f32> {
  let x = i32(index_of(p.x, params.cell, params.width));
  let y = i32(index_of(p.y, params.cell, params.height));
  if (!wall(x, y)) {
    return p;
  }
  let low = vec2<f32>(f32(x), f32(y)) * params.cell;
  let high = vec2<f32>(f32(x + 1), f32(y + 1)) * params.cell;
  var best = 3.4e38;
  var out = p;
  if (open(x - 1, y) && p.x - low.x < best) {
    best = p.x - low.x;
    out = vec2<f32>(low.x - params.radius, p.y);
  }
  if (open(x + 1, y) && high.x - p.x < best) {
    best = high.x - p.x;
    out = vec2<f32>(high.x + params.radius, p.y);
  }
  if (open(x, y - 1) && p.y - low.y < best) {
    best = p.y - low.y;
    out = vec2<f32>(p.x, low.y - params.radius);
  }
  if (open(x, y + 1) && high.y - p.y < best) {
    best = high.y - p.y;
    out = vec2<f32>(p.x, high.y + params.radius);
  }
  return out;
}

@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) gid : vec3<u32>) {
  let i = gid.x;
  if (i >= params.n) {
    return;
  }
  var a = input[i];
  if (a.goal < params.sets) {
    var v = want[i].xy;
    let push = want[i].zw;
    let pushed = sqrt(push.x * push.x + push.y * push.y);
    if (pushed > 0.0) {
      let away = push / pushed;
      let into = v.x * away.x + v.y * away.y;
      if (into < 0.0) {
        v = v - away * into;
      }
    }
    var step = v * params.dt + push;
    let len = sqrt(step.x * step.x + step.y * step.y);
    let most = 0.9 * params.radius;
    if (len > most) {
      step = step * (most / len);
    }
    let size = vec2<f32>(f32(params.width), f32(params.height)) * params.cell;
    let r = vec2<f32>(params.radius, params.radius);
    var p = eject(clamp(vec2<f32>(a.x, a.y) + step, r, size - r));
    let cx = i32(index_of(p.x, params.cell, params.width));
    let cy = i32(index_of(p.y, params.cell, params.height));
    for (var d = 0u; d < 8u; d++) {
      let o = offset(d);
      let wx = cx + o.x;
      let wy = cy + o.y;
      if (wall(wx, wy)) {
        let low = vec2<f32>(f32(wx), f32(wy)) * params.cell;
        let high = vec2<f32>(f32(wx + 1), f32(wy + 1)) * params.cell;
        let near = clamp(p, low, high);
        let dx = p.x - near.x;
        let dy = p.y - near.y;
        let d2 = dx * dx + dy * dy;
        if (d2 < params.radius * params.radius && d2 > 0.0) {
          let far = sqrt(d2);
          let n = vec2<f32>(dx / far, dy / far);
          p = near + n * params.radius;
          let into = v.x * n.x + v.y * n.y;
          if (into < 0.0) {
            v = v - n * into;
          }
        }
      }
    }
    a.x = p.x;
    a.y = p.y;
    a.vx = v.x;
    a.vy = v.y;
  }
  output[i] = a;
}
