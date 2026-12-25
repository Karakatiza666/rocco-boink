// Start of a substep: each free vertex moves with its velocity and gravity, and the position
// that it had goes to `motion`, where `velocity.wgsl` left its velocity. The lambdas of its 12
// constraints are zeroed.
struct Params {
  h : f32,
  gx : f32,
  gy : f32,
  gz : f32,
  wx : f32,
  wy : f32,
  wz : f32,
  damp : f32,
  drag : f32,
  omega : f32,
  stretch : f32,
  shear : f32,
  bend : f32,
  rest_u : f32,
  rest_v : f32,
  rest_d1 : f32,
  rest_d2 : f32,
  rest_bu : f32,
  rest_bv : f32,
  ground : f32,
  has_ground : u32,
  thickness : f32,
  cols : u32,
  rows : u32,
  colliders : u32,
  inv_h : f32,
};

// A vertex: its position and its inverse mass (0: pinned).
struct Vertex { x : f32, y : f32, z : f32, w : f32 };

struct Motion { x : f32, y : f32, z : f32, pad : f32 };

struct Lambdas { v : array<f32, 12> };

@group(0) @binding(0) var<storage, read> params : Params;
@group(0) @binding(1) var<storage, read> input : array<Vertex>;
@group(0) @binding(2) var<storage, read_write> motion : array<Motion>;
@group(0) @binding(3) var<storage, read_write> output : array<Vertex>;
@group(0) @binding(4) var<storage, read_write> lambdas : array<Lambdas>;

@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) gid : vec3<u32>) {
  let i = gid.x;
  if (i >= arrayLength(&input)) {
    return;
  }
  var p = input[i];
  let v = motion[i];
  motion[i] = Motion(p.x, p.y, p.z, 0.0);
  if (p.w > 0.0) {
    let h = params.h;
    p.x = p.x + v.x * h + params.gx * h * h;
    p.y = p.y + v.y * h + params.gy * h * h;
    p.z = p.z + v.z * h + params.gz * h * h;
  }
  output[i] = p;
  for (var k = 0u; k < 12u; k++) {
    lambdas[i].v[k] = 0.0;
  }
}
