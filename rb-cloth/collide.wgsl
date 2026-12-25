// Pushes each free vertex out of the colliders, in their order, and then above the ground
// plane. `thickness` is the distance that a vertex keeps.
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

// kind 0: a sphere (centre c, radius r). 1: a capsule (axis from c to e, radius r). 2: a box
// (centre c, half sizes e, rotation q).
struct Collider {
  kind : u32,
  cx : f32,
  cy : f32,
  cz : f32,
  ex : f32,
  ey : f32,
  ez : f32,
  r : f32,
  qx : f32,
  qy : f32,
  qz : f32,
  qw : f32,
};

@group(0) @binding(0) var<storage, read> params : Params;
@group(0) @binding(1) var<storage, read> input : array<Vertex>;
@group(0) @binding(2) var<storage, read> colliders : array<Collider>;
@group(0) @binding(3) var<storage, read_write> output : array<Vertex>;

// v turned by the unit quaternion (q, w).
fn turn(v : vec3<f32>, q : vec3<f32>, w : f32) -> vec3<f32> {
  let tx = 2.0 * (q.y * v.z - q.z * v.y);
  let ty = 2.0 * (q.z * v.x - q.x * v.z);
  let tz = 2.0 * (q.x * v.y - q.y * v.x);
  return vec3<f32>(
    v.x + w * tx + (q.y * tz - q.z * ty),
    v.y + w * ty + (q.z * tx - q.x * tz),
    v.z + w * tz + (q.x * ty - q.y * tx),
  );
}

// p pushed to the distance reach from the centre at c; straight up from the centre itself.
fn from_point(p : vec3<f32>, c : vec3<f32>, reach : f32) -> vec3<f32> {
  let dx = p.x - c.x;
  let dy = p.y - c.y;
  let dz = p.z - c.z;
  let d2 = dx * dx + dy * dy + dz * dz;
  if (d2 >= reach * reach) {
    return p;
  }
  let d = sqrt(d2);
  if (d > 0.0) {
    return vec3<f32>(c.x + dx / d * reach, c.y + dy / d * reach, c.z + dz / d * reach);
  }
  return vec3<f32>(c.x, c.y + reach, c.z);
}

// p out of the box of o, through the face that is nearest.
fn from_box(p : vec3<f32>, o : Collider) -> vec3<f32> {
  let q = vec3<f32>(o.qx, o.qy, o.qz);
  var v = turn(vec3<f32>(p.x - o.cx, p.y - o.cy, p.z - o.cz), vec3<f32>(-o.qx, -o.qy, -o.qz), o.qw);
  let ex = o.ex + params.thickness;
  let ey = o.ey + params.thickness;
  let ez = o.ez + params.thickness;
  let gx = ex - abs(v.x);
  let gy = ey - abs(v.y);
  let gz = ez - abs(v.z);
  if (gx <= 0.0 || gy <= 0.0 || gz <= 0.0) {
    return p;
  }
  if (gx <= gy && gx <= gz) {
    v.x = select(ex, -ex, v.x < 0.0);
  } else if (gy <= gz) {
    v.y = select(ey, -ey, v.y < 0.0);
  } else {
    v.z = select(ez, -ez, v.z < 0.0);
  }
  let back = turn(v, q, o.qw);
  return vec3<f32>(o.cx + back.x, o.cy + back.y, o.cz + back.z);
}

@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) gid : vec3<u32>) {
  let i = gid.x;
  if (i >= arrayLength(&input)) {
    return;
  }
  let v = input[i];
  var p = vec3<f32>(v.x, v.y, v.z);
  if (v.w > 0.0) {
    for (var m = 0u; m < params.colliders; m++) {
      let o = colliders[m];
      if (o.kind == 0u) {
        p = from_point(p, vec3<f32>(o.cx, o.cy, o.cz), o.r + params.thickness);
      } else if (o.kind == 1u) {
        let abx = o.ex - o.cx;
        let aby = o.ey - o.cy;
        let abz = o.ez - o.cz;
        let long = abx * abx + aby * aby + abz * abz;
        var t = 0.0;
        if (long > 0.0) {
          t = clamp(((p.x - o.cx) * abx + (p.y - o.cy) * aby + (p.z - o.cz) * abz) / long, 0.0, 1.0);
        }
        p = from_point(p, vec3<f32>(o.cx + abx * t, o.cy + aby * t, o.cz + abz * t), o.r + params.thickness);
      } else {
        p = from_box(p, o);
      }
    }
    if (params.has_ground != 0u && p.y < params.ground + params.thickness) {
      p.y = params.ground + params.thickness;
    }
  }
  output[i] = Vertex(p.x, p.y, p.z, v.w);
}
