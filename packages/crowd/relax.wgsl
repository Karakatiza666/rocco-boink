// One relaxation of the distance field: each open cell takes the least of its own distance and
// the distance of each open neighbour plus the cost of the step (5 straight, 7 diagonal, times
// the cost of the cell). Integers only, so every GPU gives the same words as the Roc twin.
// A diagonal step needs both cells beside it open. With `restart`, old distances are not read.
struct Params {
  width : u32,
  height : u32,
  sets : u32,
  restart : u32,
};

const UNREACHED : u32 = 0xffffffffu;
const WALL : u32 = 255u;

@group(0) @binding(0) var<storage, read> params : Params;
// Per cell: the cost in bits 0 to 7 (255: wall), the goal sets in bits 8 to 11.
@group(0) @binding(1) var<storage, read> cells : array<u32>;
@group(0) @binding(2) var<storage, read> input : array<u32>;
@group(0) @binding(3) var<storage, read_write> output : array<u32>;
@group(0) @binding(4) var<storage, read_write> changed : array<u32>;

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
  let word = cells[i];
  let wall = (word & 255u) == WALL;
  let cost = max(word & 255u, 1u);
  let x = i32(i % params.width);
  let y = i32(i / params.width);
  var flag = params.restart;
  for (var k = 0u; k < params.sets; k++) {
    let j = i * params.sets + k;
    let old = input[j];
    var best = UNREACHED;
    if (!wall) {
      if ((word & (256u << k)) != 0u) {
        best = 0u;
      } else if (params.restart == 0u) {
        best = old;
        for (var d = 0u; d < 8u; d++) {
          let o = offset(d);
          if (can_step(x, y, o)) {
            let n = u32((y + o.y) * i32(params.width) + x + o.x);
            let v = input[n * params.sets + k];
            if (v != UNREACHED) {
              best = min(best, v + select(5u, 7u, d >= 4u) * cost);
            }
          }
        }
      }
    }
    output[j] = best;
    if (best != old) {
      flag = 1u;
    }
  }
  changed[i] = flag;
}
