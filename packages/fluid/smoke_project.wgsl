// Takes the pressure gradient from the velocity, which leaves it with no divergence.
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
@group(0) @binding(2) var<storage, read> pressure : array<f32>;
@group(0) @binding(3) var<storage, read_write> next : array<vec2<f32>>;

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
    u = vel[c].x - (pressure[c] - pressure[c - 1u]);
  }
  if (j > 0u) {
    v = vel[c].y - (pressure[c] - pressure[c - w]);
  }
  next[c] = vec2<f32>(u, v);
}
