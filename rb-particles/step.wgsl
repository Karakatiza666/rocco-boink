// One step of a particle population: gravity, drag, the mirrors (moving circles), the walls.
// A particle is dead when its age is at least its time to live; a dead one is copied as it is.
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

struct Mirror { x : f32, y : f32, r : f32, vx : f32, vy : f32 };

@group(0) @binding(0) var<storage, read> params : Params;
@group(0) @binding(1) var<storage, read> input : array<Particle>;
@group(0) @binding(2) var<storage, read> mirrors : array<Mirror>;
@group(0) @binding(3) var<storage, read_write> output : array<Particle>;

@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) gid : vec3<u32>) {
  let i = gid.x;
  if (i >= arrayLength(&input)) {
    return;
  }
  var p = input[i];
  if (p.age < p.ttl) {
    p.vx = (p.vx + params.gx * params.dt) * params.damp;
    p.vy = (p.vy + params.gy * params.dt) * params.damp;
    p.x = p.x + p.vx * params.dt;
    p.y = p.y + p.vy * params.dt;
    for (var m = 0u; m < params.mirrors; m++) {
      let c = mirrors[m];
      let dx = p.x - c.x;
      let dy = p.y - c.y;
      let reach = c.r + params.radius;
      let d2 = dx * dx + dy * dy;
      if (d2 < reach * reach) {
        let d = sqrt(d2);
        var nx = 0.0;
        var ny = -1.0;
        if (d > 0.0) {
          nx = dx / d;
          ny = dy / d;
        }
        p.x = c.x + nx * reach;
        p.y = c.y + ny * reach;
        let into = (p.vx - c.vx) * nx + (p.vy - c.vy) * ny;
        if (into < 0.0) {
          p.vx = p.vx - (1.0 + params.bounce) * into * nx;
          p.vy = p.vy - (1.0 + params.bounce) * into * ny;
        }
      }
    }
    if (params.width > 0.0 && params.height > 0.0) {
      if (p.x < params.radius) {
        p.x = params.radius;
        p.vx = abs(p.vx) * params.bounce;
      }
      if (p.x > params.width - params.radius) {
        p.x = params.width - params.radius;
        p.vx = -abs(p.vx) * params.bounce;
      }
      if (p.y < params.radius) {
        p.y = params.radius;
        p.vy = abs(p.vy) * params.bounce;
      }
      if (p.y > params.height - params.radius) {
        p.y = params.height - params.radius;
        p.vy = -abs(p.vy) * params.bounce;
      }
    }
    p.age = p.age + params.dt;
  }
  output[i] = p;
}
