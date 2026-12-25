// Moves each live particle by its speed (at most max_speed), then pushes it out of the
// colliders (spheres and axis aligned boxes, which may move) and keeps it inside the walls.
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

// kind 0: a sphere of radius ex. Else a box of half sizes (ex, ey, ez).
struct Collider { kind : u32, x : f32, y : f32, z : f32, ex : f32, ey : f32, ez : f32, vx : f32, vy : f32, vz : f32 };

@group(0) @binding(2) var<storage, read> colliders : array<Collider>;
@group(0) @binding(3) var<storage, read_write> output : array<Particle>;

// The speed along a unit normal (s) after a bounce off a surface that moves at u along it.
fn bounced(v : f32, u : f32) -> f32 {
  return min(v - u, 0.0) * (1.0 + params.bounce);
}

fn meet(p0 : Particle, c : Collider) -> Particle {
  var p = p0;
  let dx = p.x - c.x;
  let dy = p.y - c.y;
  let dz = p.z - c.z;
  if (c.kind == 0u) {
    let reach = c.ex + params.radius;
    let d2 = dx * dx + dy * dy + dz * dz;
    if (d2 < reach * reach) {
      let d = sqrt(d2);
      var nx = 0.0;
      var ny = 1.0;
      var nz = 0.0;
      if (d > 0.0) {
        nx = dx / d;
        ny = dy / d;
        nz = dz / d;
      }
      p.x = c.x + nx * reach;
      p.y = c.y + ny * reach;
      p.z = c.z + nz * reach;
      let into = min((p.vx - c.vx) * nx + (p.vy - c.vy) * ny + (p.vz - c.vz) * nz, 0.0) * (1.0 + params.bounce);
      p.vx = p.vx - into * nx;
      p.vy = p.vy - into * ny;
      p.vz = p.vz - into * nz;
    }
    return p;
  }
  let ox = c.ex + params.radius - abs(dx);
  let oy = c.ey + params.radius - abs(dy);
  let oz = c.ez + params.radius - abs(dz);
  if (ox <= 0.0 || oy <= 0.0 || oz <= 0.0) {
    return p;
  }
  // Out through the nearest face. A flat fluid never leaves through a z face.
  if (ox <= oy && (ox <= oz || params.flat_z != 0u)) {
    let s = select(-1.0, 1.0, dx >= 0.0);
    p.x = c.x + s * (c.ex + params.radius);
    p.vx = p.vx - s * bounced(s * p.vx, s * c.vx);
  } else if (oy <= oz || params.flat_z != 0u) {
    let s = select(-1.0, 1.0, dy >= 0.0);
    p.y = c.y + s * (c.ey + params.radius);
    p.vy = p.vy - s * bounced(s * p.vy, s * c.vy);
  } else {
    let s = select(-1.0, 1.0, dz >= 0.0);
    p.z = c.z + s * (c.ez + params.radius);
    p.vz = p.vz - s * bounced(s * p.vz, s * c.vz);
  }
  return p;
}

// A position and speed kept between radius and size - radius.
fn wall(x : f32, v : f32, size : f32) -> vec2<f32> {
  if (x < params.radius) {
    return vec2<f32>(params.radius, abs(v) * params.bounce);
  }
  if (x > size - params.radius) {
    return vec2<f32>(size - params.radius, -abs(v) * params.bounce);
  }
  return vec2<f32>(x, v);
}

@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) gid : vec3<u32>) {
  let i = gid.x;
  if (i >= arrayLength(&input)) {
    return;
  }
  var p = input[i];
  if (p.rho > 0.0) {
    if (params.flat_z != 0u) {
      p.vz = 0.0;
    }
    p.vx = p.vx * params.damp;
    p.vy = p.vy * params.damp;
    p.vz = p.vz * params.damp;
    let s2 = p.vx * p.vx + p.vy * p.vy + p.vz * p.vz;
    if (s2 > params.max_speed * params.max_speed) {
      let k = params.max_speed / sqrt(s2);
      p.vx = p.vx * k;
      p.vy = p.vy * k;
      p.vz = p.vz * k;
    }
    p.x = p.x + p.vx * params.dt;
    p.y = p.y + p.vy * params.dt;
    p.z = p.z + p.vz * params.dt;
    for (var c = 0u; c < params.colliders; c++) {
      p = meet(p, colliders[c]);
    }
    let x = wall(p.x, p.vx, params.width);
    let y = wall(p.y, p.vy, params.height);
    p.x = x.x;
    p.vx = x.y;
    p.y = y.x;
    p.vy = y.y;
    if (params.flat_z == 0u) {
      let z = wall(p.z, p.vz, params.depth);
      p.z = z.x;
      p.vz = z.y;
    }
  }
  output[i] = p;
}
