// End of a substep: the velocity of a free vertex from the position that `predict.wgsl` left
// in `motion`, damped, then dragged toward the wind along the normal of the vertex (the
// normals of the step before). A pinned vertex has no velocity.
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

@group(0) @binding(0) var<storage, read> params : Params;
@group(0) @binding(1) var<storage, read> input : array<Vertex>;
@group(0) @binding(2) var<storage, read_write> motion : array<Motion>;
@group(0) @binding(3) var<storage, read> normals : array<Motion>;

@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) gid : vec3<u32>) {
  let i = gid.x;
  if (i >= arrayLength(&input)) {
    return;
  }
  let p = input[i];
  let old = motion[i];
  var vx = 0.0;
  var vy = 0.0;
  var vz = 0.0;
  if (p.w > 0.0) {
    vx = (p.x - old.x) * params.inv_h * params.damp;
    vy = (p.y - old.y) * params.inv_h * params.damp;
    vz = (p.z - old.z) * params.inv_h * params.damp;
    let n = normals[i];
    let into = ((params.wx - vx) * n.x + (params.wy - vy) * n.y + (params.wz - vz) * n.z) * params.drag;
    vx = vx + n.x * into;
    vy = vy + n.y * into;
    vz = vz + n.z * into;
  }
  motion[i] = Motion(vx, vy, vz, 0.0);
}
