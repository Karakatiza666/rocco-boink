// The unit vector from each cell to the neighbour that is next on a shortest path: the least of
// distance plus step cost, among neighbours nearer than the cell. Zero at a goal, at a wall and
// at a cell that no goal reaches. No float arithmetic but a sign times a constant.
struct Params {
  width : u32,
  height : u32,
  sets : u32,
  restart : u32,
};

const UNREACHED : u32 = 0xffffffffu;
const WALL : u32 = 255u;

@group(0) @binding(0) var<storage, read> params : Params;
@group(0) @binding(1) var<storage, read> cells : array<u32>;
@group(0) @binding(2) var<storage, read> dist : array<u32>;
@group(0) @binding(3) var<storage, read_write> directions : array<vec2<f32>>;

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

fn open(x : i32, y : i32) -> bool {
  if (x < 0 || y < 0 || x >= i32(params.width) || y >= i32(params.height)) {
    return false;
  }
  return (cells[u32(y) * params.width + u32(x)] & 255u) != WALL;
}

fn can_step(x : i32, y : i32, o : vec2<i32>) -> bool {
  return open(x + o.x, y + o.y) && open(x + o.x, y) && open(x, y + o.y);
}

@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) gid : vec3<u32>) {
  let i = gid.x;
  if (i >= params.width * params.height) {
    return;
  }
  let cost = max(cells[i] & 255u, 1u);
  let x = i32(i % params.width);
  let y = i32(i / params.width);
  for (var k = 0u; k < params.sets; k++) {
    let own = dist[i * params.sets + k];
    var best = UNREACHED;
    var to = vec2<f32>(0.0, 0.0);
    if (own != UNREACHED) {
      for (var d = 0u; d < 8u; d++) {
        let o = offset(d);
        if (can_step(x, y, o)) {
          let n = u32((y + o.y) * i32(params.width) + x + o.x);
          let v = dist[n * params.sets + k];
          if (v < own) {
            let through = v + select(5u, 7u, d >= 4u) * cost;
            if (through < best) {
              best = through;
              to = vec2<f32>(o) * select(1.0, 0.70710677, d >= 4u);
            }
          }
        }
      }
    }
    directions[i * params.sets + k] = to;
  }
}
