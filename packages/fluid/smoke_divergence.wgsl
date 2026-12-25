// The flow out of each cell: the difference of its faces.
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
@group(0) @binding(1) var<storage, read> vel : array<vec2<f32>>;
@group(0) @binding(2) var<storage, read_write> divergence : array<f32>;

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
  let x = i32(i);
  let y = i32(j);
  divergence[c] = u_at(x + 1, y) - u_at(x, y) + v_at(x, y + 1) - v_at(x, y);
}
