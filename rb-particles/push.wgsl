// Pushes each live particle off the ones that overlap it, found in the 3 by 3 cells around
// it (the first 32 of a cell). Each of a pair takes half of the overlap.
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

const PER_CELL : u32 = 32u;

@group(0) @binding(0) var<storage, read> params : Params;
@group(0) @binding(1) var<storage, read> input : array<Particle>;
@group(0) @binding(2) var<storage, read> starts : array<u32>;
@group(0) @binding(3) var<storage, read> sorted : array<u32>;
@group(0) @binding(4) var<storage, read_write> output : array<Particle>;

@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) gid : vec3<u32>) {
  let i = gid.x;
  if (i >= arrayLength(&input)) {
    return;
  }
  var p = input[i];
  if (p.age < p.ttl) {
    let cx = u32(clamp(p.x / params.cell, 0.0, f32(params.cols - 1u)));
    let cy = u32(clamp(p.y / params.cell, 0.0, f32(params.rows - 1u)));
    let near = 2.0 * params.radius;
    var px = 0.0;
    var py = 0.0;
    for (var y = max(cy, 1u) - 1u; y <= min(cy + 1u, params.rows - 1u); y++) {
      for (var x = max(cx, 1u) - 1u; x <= min(cx + 1u, params.cols - 1u); x++) {
        let c = y * params.cols + x;
        let first = starts[c];
        let end = min(starts[c + 1u], first + PER_CELL);
        for (var k = first; k < end; k++) {
          let j = sorted[k];
          if (j != i) {
            let dx = p.x - input[j].x;
            let dy = p.y - input[j].y;
            let d2 = dx * dx + dy * dy;
            if (d2 < near * near) {
              let d = sqrt(d2);
              var nx = 1.0;
              var ny = 0.0;
              if (i < j) {
                nx = -1.0;
              }
              if (d > 0.0) {
                nx = dx / d;
                ny = dy / d;
              }
              px = px + nx * (near - d) * 0.5;
              py = py + ny * (near - d) * 0.5;
            }
          }
        }
      }
    }
    p.x = p.x + px;
    p.y = p.y + py;
    p.vx = p.vx + px * params.kick;
    p.vy = p.vy + py * params.kick;
  }
  output[i] = p;
}
