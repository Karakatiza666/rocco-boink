// The solid pipeline of rb-draw: lit meshes in 3D, one instanced draw for each mesh of a batch.
// Vertex buffer 0 (per vertex, 24 bytes): the position and the normal of the built-in mesh.
// Vertex buffer 1 (per instance, 48 bytes): the position, the colour (r in the low byte), the
// rotation quaternion, the scale and the kind (0: scale the mesh, 1: capsule).
// `vertex_below` is `vertex` with no mesh for an instance whose `group` is at or above `below`.
// `vertex_list` reads the instances from storage through a list (slot + 1 words), for an
// indirect draw. `vertex_line` and `fragment_line` draw debug lines.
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
  return place(position, normal, at, colour, rotation, scale, kind);
}

@vertex
fn vertex_below(
  @location(0) position : vec3<f32>,
  @location(1) normal : vec3<f32>,
  @location(2) at : vec3<f32>,
  @location(3) colour : vec4<f32>,
  @location(4) rotation : vec4<f32>,
  @location(5) scale : vec3<f32>,
  @location(6) kind : u32,
  @location(7) group : u32,
  @location(8) below : u32,
) -> Out {
  var out = place(position, normal, at, colour, rotation, scale, kind);
  // All corners at one point: no triangle is drawn.
  if (group >= below) {
    out.position = vec4<f32>(0.0, 0.0, 0.0, 0.0);
  }
  return out;
}

// The 48 bytes of one instance, as in the instance buffer (the colour: r in the low byte).
struct Instance {
  at : vec3<f32>,
  colour : u32,
  rotation : vec4<f32>,
  scale : vec3<f32>,
  kind : u32,
};

@group(0) @binding(1) var<storage, read> list : array<u32>;
@group(0) @binding(2) var<storage, read> instances : array<Instance>;

@vertex
fn vertex_list(
  @location(0) position : vec3<f32>,
  @location(1) normal : vec3<f32>,
  @builtin(instance_index) index : u32,
) -> Out {
  let i = instances[list[index] - 1u];
  return place(position, normal, i.at, unpack4x8unorm(i.colour), i.rotation, i.scale, i.kind);
}

fn place(position : vec3<f32>, normal : vec3<f32>, at : vec3<f32>, colour : vec4<f32>, rotation : vec4<f32>, scale : vec3<f32>, kind : u32) -> Out {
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
fn fragment(in : Out, @builtin(front_facing) front : bool) -> @location(0) vec4<f32> {
  var n = normalize(in.normal);
  // A back face (only a mesh stream draws them) is lit from its own side.
  if (!front) {
    n = -n;
  }
  let lit = camera.light.w + camera.light.xyz * max(dot(n, camera.toward.xyz), 0.0);
  return vec4<f32>(in.colour.rgb * lit, in.colour.a);
}

struct Line {
  @builtin(position) position : vec4<f32>,
  @location(0) colour : vec4<f32>,
};

@vertex
fn vertex_line(@location(0) position : vec3<f32>, @location(1) colour : vec4<f32>) -> Line {
  var out : Line;
  out.position = camera.view_proj * vec4<f32>(position, 1.0);
  out.colour = colour;
  return out;
}

@fragment
fn fragment_line(in : Line) -> @location(0) vec4<f32> {
  return in.colour;
}
