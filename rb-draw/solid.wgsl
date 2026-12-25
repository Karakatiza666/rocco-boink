// The solid pipeline of rb-draw: lit meshes in 3D, one instanced draw for each mesh of a batch.
// Vertex buffer 0 (per vertex, 24 bytes): the position and the normal of the built-in mesh.
// Vertex buffer 1 (per instance, 48 bytes): the position, the colour (r in the low byte), the
// rotation quaternion, the scale and the kind (0: scale the mesh, 1: capsule).
// A capsule mesh has radius 1 and its hemispheres centred at y = -1 and y = 1, so every vertex
// has |y| >= 1. With kind 1, `scale.x` is the radius and `scale.y` the half length.
struct Camera {
  view_proj : mat4x4<f32>,
  // The unit direction toward the light; w is not used.
  toward : vec4<f32>,
  // The colour of the light in xyz, the ambient term in w.
  light : vec4<f32>,
};

struct Out {
  @builtin(position) position : vec4<f32>,
  @location(0) normal : vec3<f32>,
  @location(1) colour : vec4<f32>,
};

@group(0) @binding(0) var<uniform> camera : Camera;

// `v` turned by the unit quaternion `q`.
fn turn(q : vec4<f32>, v : vec3<f32>) -> vec3<f32> {
  let t = 2.0 * cross(q.xyz, v);
  return v + q.w * t + cross(q.xyz, t);
}

@vertex
fn vertex(
  @location(0) position : vec3<f32>,
  @location(1) normal : vec3<f32>,
  @location(2) at : vec3<f32>,
  @location(3) colour : vec4<f32>,
  @location(4) rotation : vec4<f32>,
  @location(5) scale : vec3<f32>,
  @location(6) kind : u32,
) -> Out {
  var local = position * scale;
  // The normal by the cofactor of the scale: along normal / scale, with no division by 0.
  var n = normal * vec3<f32>(scale.y * scale.z, scale.x * scale.z, scale.x * scale.y);
  if (kind == 1u) {
    let r = scale.x;
    let y = sign(position.y) * (scale.y + (abs(position.y) - 1.0) * r);
    local = vec3<f32>(position.x * r, y, position.z * r);
    n = normal;
  }
  let world = turn(rotation, local) + at;
  var out : Out;
  out.position = camera.view_proj * vec4<f32>(world, 1.0);
  out.normal = turn(rotation, n);
  out.colour = colour;
  return out;
}

@fragment
fn fragment(in : Out) -> @location(0) vec4<f32> {
  let n = normalize(in.normal);
  let lit = camera.light.w + camera.light.xyz * max(dot(n, camera.toward.xyz), 0.0);
  return vec4<f32>(in.colour.rgb * lit, in.colour.a);
}
