// One weighted Jacobi turn of the pressure: the Poisson equation of the divergence, with no
// flow through the walls (a wall neighbour is left out). Plain Jacobi (weight 1) never damps a
// checkerboard error on this grid; the weight 0.8 does.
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
@group(0) @binding(1) var<storage, read> pressure : array<f32>;
@group(0) @binding(2) var<storage, read> divergence : array<f32>;
@group(0) @binding(3) var<storage, read_write> next : array<f32>;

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
  var sum = 0.0;
  var n = 0.0;
  if (i > 0u) {
    sum = sum + pressure[c - 1u];
    n = n + 1.0;
  }
  if (i + 1u < w) {
    sum = sum + pressure[c + 1u];
    n = n + 1.0;
  }
  if (j > 0u) {
    sum = sum + pressure[c - w];
    n = n + 1.0;
  }
  if (j + 1u < h) {
    sum = sum + pressure[c + w];
    n = n + 1.0;
  }
  var p = 0.0;
  if (n > 0.0) {
    p = pressure[c] + 0.8 * ((sum - divergence[c]) / n - pressure[c]);
  }
  next[c] = p;
}
