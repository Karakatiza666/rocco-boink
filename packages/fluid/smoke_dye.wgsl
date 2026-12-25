// Semi-Lagrangian advection of the dye at the cell centres, its fade and the dye of the
// splats. The velocity at a centre is the mean of the faces.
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
@group(0) @binding(3) var<storage, read> dye : array<vec4<f32>>;
@group(0) @binding(4) var<storage, read_write> next : array<vec4<f32>>;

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
  let x = f32(i) + 0.5;
  let y = f32(j) + 0.5;
  let a = i32(i);
  let b = i32(j);
  let u = 0.5 * (u_at(a, b) + u_at(a + 1, b));
  let v = 0.5 * (v_at(a, b) + v_at(a, b + 1));
  let gx = clamp(x - params.dt * u - 0.5, 0.0, f32(w - 1u));
  let gy = clamp(y - params.dt * v - 0.5, 0.0, f32(h - 1u));
  let i0 = min(u32(gx), w - 1u);
  let j0 = min(u32(gy), h - 1u);
  let i1 = min(i0 + 1u, w - 1u);
  let j1 = min(j0 + 1u, h - 1u);
  let fx = gx - f32(i0);
  let fy = gy - f32(j0);
  let top = dye[j0 * w + i0] + (dye[j0 * w + i1] - dye[j0 * w + i0]) * fx;
  let bottom = dye[j1 * w + i0] + (dye[j1 * w + i1] - dye[j1 * w + i0]) * fx;
  var colour = params.fade * (top + (bottom - top) * fy);
  for (var s = 0u; s < params.splats; s++) {
    let f = falloff(splats[s], x, y);
    colour = colour + vec4<f32>(f * splats[s].r, f * splats[s].g, f * splats[s].b, 0.0);
  }
  next[c] = colour;
}
