// One Jacobi turn of XPBD over the 12 distance constraints of each vertex: stretch (4
// neighbours), shear (4 diagonals) and bend (4 at distance 2). Both ends of a constraint compute
// it with the lower vertex first, so their two copies of its lambda stay equal. The turn of one
// constraint is scaled by `omega` over the larger constraint count of its two ends.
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

struct Lambdas { v : array<f32, 12> };

@group(0) @binding(0) var<storage, read> params : Params;
@group(0) @binding(1) var<storage, read> input : array<Vertex>;
@group(0) @binding(2) var<storage, read_write> output : array<Vertex>;
@group(0) @binding(3) var<storage, read> lambda_in : array<Lambdas>;
@group(0) @binding(4) var<storage, read_write> lambda_out : array<Lambdas>;

// The neighbour of slot k. Slot k ^ 1 of the neighbour is the same constraint.
var<private> step_c : array<i32, 12> = array<i32, 12>(-1, 1, 0, 0, -1, 1, 1, -1, -2, 2, 0, 0);
var<private> step_r : array<i32, 12> = array<i32, 12>(0, 0, -1, 1, -1, 1, -1, 1, 0, 0, -2, 2);

fn inside(c : i32, r : i32) -> bool {
  return c >= 0 && r >= 0 && c < i32(params.cols) && r < i32(params.rows);
}

fn degree(c : i32, r : i32) -> u32 {
  var n = 0u;
  for (var k = 0u; k < 12u; k++) {
    if (inside(c + step_c[k], r + step_r[k])) {
      n++;
    }
  }
  return n;
}

fn rest_of(k : u32) -> f32 {
  if (k < 2u) { return params.rest_u; }
  if (k < 4u) { return params.rest_v; }
  if (k < 6u) { return params.rest_d1; }
  if (k < 8u) { return params.rest_d2; }
  if (k < 10u) { return params.rest_bu; }
  return params.rest_bv;
}

fn compliance_of(k : u32) -> f32 {
  if (k < 4u) { return params.stretch; }
  if (k < 8u) { return params.shear; }
  return params.bend;
}

@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) gid : vec3<u32>) {
  let i = gid.x;
  if (i >= arrayLength(&input)) {
    return;
  }
  let p = input[i];
  var lam = lambda_in[i];
  var sx = 0.0;
  var sy = 0.0;
  var sz = 0.0;
  if (p.w > 0.0) {
    let c = i32(i % params.cols);
    let r = i32(i / params.cols);
    let own = degree(c, r);
    for (var k = 0u; k < 12u; k++) {
      let nc = c + step_c[k];
      let nr = r + step_r[k];
      if (inside(nc, nr)) {
        let j = u32(nr) * params.cols + u32(nc);
        let lo = min(i, j);
        let a = input[lo];
        let b = input[max(i, j)];
        let weight = a.w + b.w;
        let dx = b.x - a.x;
        let dy = b.y - a.y;
        let dz = b.z - a.z;
        let len = sqrt(dx * dx + dy * dy + dz * dz);
        if (len > 0.0 && weight > 0.0) {
          let alpha = compliance_of(k);
          let dl = (-(len - rest_of(k)) - alpha * lam.v[k]) / (weight + alpha);
          let s = params.omega / f32(max(own, degree(nc, nr)));
          lam.v[k] = lam.v[k] + s * dl;
          let t = p.w * (s * dl / len);
          if (i == lo) {
            sx = sx - t * dx;
            sy = sy - t * dy;
            sz = sz - t * dz;
          } else {
            sx = sx + t * dx;
            sy = sy + t * dy;
            sz = sz + t * dz;
          }
        }
      }
    }
  }
  output[i] = Vertex(p.x + sx, p.y + sy, p.z + sz, p.w);
  lambda_out[i] = lam;
}
