// Semi-Lagrangian advection of the velocity, the velocity of the splats and the damping. It
// writes the new velocity and the same as the right side of the diffusion.
struct Params {
  dt : f32,
  width : u32,
  height : u32,
  splats : u32,
  diffuse : f32,
  damp : f32,
  fade : f32,
  pad : f32,
};

// x, y and radius in cells; (vx, vy) is added to the velocity and (r, g, b) to the dye, both
// times a falloff that is 1 at (x, y) and 0 at the radius.
struct Splat { x : f32, y : f32, radius : f32, vx : f32, vy : f32, r : f32, g : f32, b : f32 };

fn falloff(s : Splat, x : f32, y : f32) -> f32 {
  let dx = x - s.x;
  let dy = y - s.y;
  let d2 = dx * dx + dy * dy;
  let r2 = s.radius * s.radius;
  if (d2 < r2) {
    let q = 1.0 - d2 / r2;
    return q * q;
  }
  return 0.0;
}

@group(0) @binding(0) var<storage, read> params : Params;
@group(0) @binding(1) var<storage, read> splats : array<Splat>;
@group(0) @binding(2) var<storage, read> vel : array<vec2<f32>>;
@group(0) @binding(3) var<storage, read_write> moved : array<vec2<f32>>;
@group(0) @binding(4) var<storage, read_write> rhs : array<vec2<f32>>;

// The x velocity of the face at (i, j + 0.5) and the y velocity of the face at (i + 0.5, j).
// The faces on the four walls are 0.
fn u_at(i : i32, j : i32) -> f32 {
  let w = i32(params.width);
  if (i <= 0 || i >= w) {
    return 0.0;
  }
  return vel[j * w + i].x;
}

fn v_at(i : i32, j : i32) -> f32 {
  let w = i32(params.width);
  if (j <= 0 || j >= i32(params.height)) {
    return 0.0;
  }
  return vel[j * w + i].y;
}

fn lerp(a : f32, b : f32, t : f32) -> f32 {
  return a + (b - a) * t;
}

// Bilinear between the x faces.
fn sample_u(x : f32, y : f32) -> f32 {
  let w = i32(params.width);
  let h = i32(params.height);
  let gx = clamp(x, 0.0, f32(w));
  let gy = clamp(y - 0.5, 0.0, f32(h - 1));
  let i = min(i32(gx), w - 1);
  let j = min(i32(gy), h - 1);
  let k = min(j + 1, h - 1);
  let fx = gx - f32(i);
  return lerp(lerp(u_at(i, j), u_at(i + 1, j), fx), lerp(u_at(i, k), u_at(i + 1, k), fx), gy - f32(j));
}

// Bilinear between the y faces.
fn sample_v(x : f32, y : f32) -> f32 {
  let w = i32(params.width);
  let h = i32(params.height);
  let gx = clamp(x - 0.5, 0.0, f32(w - 1));
  let gy = clamp(y, 0.0, f32(h));
  let i = min(i32(gx), w - 1);
  let k = min(i + 1, w - 1);
  let j = min(i32(gy), h - 1);
  let fx = gx - f32(i);
  return lerp(lerp(v_at(i, j), v_at(k, j), fx), lerp(v_at(i, j + 1), v_at(k, j + 1), fx), gy - f32(j));
}

@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) gid : vec3<u32>) {
  let w = params.width;
  let h = params.height;
  let c = gid.x;
  if (c >= w * h) {
    return;
  }
  let i = c % w;
  let j = c / w;
  var u = 0.0;
  var v = 0.0;
  if (i > 0u) {
    let x = f32(i);
    let y = f32(j) + 0.5;
    u = params.damp * sample_u(x - params.dt * vel[c].x, y - params.dt * sample_v(x, y));
    for (var s = 0u; s < params.splats; s++) {
      u = u + falloff(splats[s], x, y) * splats[s].vx;
    }
  }
  if (j > 0u) {
    let x = f32(i) + 0.5;
    let y = f32(j);
    v = params.damp * sample_v(x - params.dt * sample_u(x, y), y - params.dt * vel[c].y);
    for (var s = 0u; s < params.splats; s++) {
      v = v + falloff(splats[s], x, y) * splats[s].vy;
    }
  }
  moved[c] = vec2<f32>(u, v);
  rhs[c] = vec2<f32>(u, v);
}
