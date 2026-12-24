// The sprite pipeline of rb-draw: one quad for each instance, drawn with 6 vertices and no
// vertex buffer. An instance is 16 bytes: x and y in surface pixels, the angle in radians, and
// the look (the atlas cell in bits 0 to 7, the size in pixels in bits 8 to 31).
struct View {
  size : vec2<f32>,
  cells : f32,
  pad : f32,
};

struct Sprite {
  x : f32,
  y : f32,
  angle : f32,
  look : u32,
};

struct Out {
  @builtin(position) position : vec4<f32>,
  @location(0) uv : vec2<f32>,
};

@group(0) @binding(0) var<uniform> view : View;
@group(0) @binding(1) var<storage, read> sprites : array<Sprite>;
@group(0) @binding(2) var atlas : texture_2d<f32>;
@group(0) @binding(3) var atlas_sampler : sampler;

@vertex
fn vertex(@builtin(vertex_index) v : u32, @builtin(instance_index) i : u32) -> Out {
  let s = sprites[i];
  // Two triangles: corners 0 1 2 and 2 1 3 of the unit square.
  let corner = vec2<f32>(select(0.0, 1.0, v == 1u || v == 4u || v == 5u), select(0.0, 1.0, v == 2u || v == 3u || v == 5u));
  let size = f32(s.look >> 8u);
  let local = (corner - vec2<f32>(0.5, 0.5)) * size;
  let c = cos(s.angle);
  let n = sin(s.angle);
  let turned = vec2<f32>(c * local.x - n * local.y, n * local.x + c * local.y);
  let at = vec2<f32>(s.x, s.y) + turned;
  let clip = vec2<f32>(at.x / view.size.x * 2.0 - 1.0, 1.0 - at.y / view.size.y * 2.0);
  var out : Out;
  out.position = vec4<f32>(clip, 0.0, 1.0);
  out.uv = vec2<f32>((f32(s.look & 255u) + corner.x) / view.cells, corner.y);
  return out;
}

@fragment
fn fragment(in : Out) -> @location(0) vec4<f32> {
  return textureSample(atlas, atlas_sampler, in.uv);
}
