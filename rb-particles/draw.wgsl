// Draws a population straight from its particle stream: one quad of 6 vertices for each
// slot, with no vertex buffer. A dead slot gives a quad of no size. The view uniform and the
// atlas are those of the sprite pipeline of rb-draw. The last quarter of a life fades out.
struct View {
  size : vec2<f32>,
  cells : f32,
  pad : f32,
};

struct Particle { x : f32, y : f32, vx : f32, vy : f32, age : f32, ttl : f32, look : u32, pad : u32 };

struct Out {
  @builtin(position) position : vec4<f32>,
  @location(0) uv : vec2<f32>,
  @location(1) fade : f32,
};

@group(0) @binding(0) var<uniform> view : View;
@group(0) @binding(1) var<storage, read> particles : array<Particle>;
@group(0) @binding(2) var atlas : texture_2d<f32>;
@group(0) @binding(3) var atlas_sampler : sampler;

@vertex
fn vertex(@builtin(vertex_index) v : u32, @builtin(instance_index) i : u32) -> Out {
  let p = particles[i];
  let corner = vec2<f32>(select(0.0, 1.0, v == 1u || v == 4u || v == 5u), select(0.0, 1.0, v == 2u || v == 3u || v == 5u));
  var size = 0.0;
  var fade = 0.0;
  if (p.age < p.ttl) {
    size = f32(p.look >> 8u);
    fade = min(1.0, 4.0 * (p.ttl - p.age) / p.ttl);
  }
  let at = vec2<f32>(p.x, p.y) + (corner - vec2<f32>(0.5, 0.5)) * size;
  let clip = vec2<f32>(at.x / view.size.x * 2.0 - 1.0, 1.0 - at.y / view.size.y * 2.0);
  var out : Out;
  out.position = vec4<f32>(clip, 0.0, 1.0);
  out.uv = vec2<f32>((f32(p.look & 255u) + corner.x) / view.cells, corner.y);
  out.fade = fade;
  return out;
}

@fragment
fn fragment(in : Out) -> @location(0) vec4<f32> {
  let c = textureSample(atlas, atlas_sampler, in.uv);
  return vec4<f32>(c.rgb, c.a * in.fade);
}
