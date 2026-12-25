// One Jacobi turn of the viscosity: (1 + a n) x = b + a (sum of the n neighbour faces), with
// a = viscosity * dt. A wall face is a neighbour of value 0 along the axis of the component;
// across it there is no friction, so the neighbour past a wall is left out.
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

@group(0) @binding(0) var<storage, read> params : Params;
@group(0) @binding(1) var<storage, read> rhs : array<vec2<f32>>;
@group(0) @binding(2) var<storage, read> vel : array<vec2<f32>>;
@group(0) @binding(3) var<storage, read_write> next : array<vec2<f32>>;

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
  let a = params.diffuse;
  let x = i32(i);
  let y = i32(j);
  var u = 0.0;
  var v = 0.0;
  if (i > 0u) {
    var sum = u_at(x - 1, y) + u_at(x + 1, y);
    var n = 2.0;
    if (j > 0u) {
      sum = sum + u_at(x, y - 1);
      n = n + 1.0;
    }
    if (j + 1u < h) {
      sum = sum + u_at(x, y + 1);
      n = n + 1.0;
    }
    u = (rhs[c].x + a * sum) / (1.0 + a * n);
  }
  if (j > 0u) {
    var sum = v_at(x, y - 1) + v_at(x, y + 1);
    var n = 2.0;
    if (i > 0u) {
      sum = sum + v_at(x - 1, y);
      n = n + 1.0;
    }
    if (i + 1u < w) {
      sum = sum + v_at(x + 1, y);
      n = n + 1.0;
    }
    v = (rhs[c].y + a * sum) / (1.0 + a * n);
  }
  next[c] = vec2<f32>(u, v);
}
