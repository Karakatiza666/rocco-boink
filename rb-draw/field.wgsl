// The field pipeline of rb-draw: a buffer of cells as an image that fills the target. One
// triangle of 3 vertices with no vertex buffer; the fragment stage reads the four cells around
// its point. A cell is 4 floats: red, green, blue and an unused one. Row 0 is at the top.
struct View {
  cols : u32,
  rows : u32,
  gain : f32,
  pad : f32,
  back : vec4<f32>,
};

struct Out {
  @builtin(position) position : vec4<f32>,
  @location(0) uv : vec2<f32>,
};

@group(0) @binding(0) var<uniform> view : View;
@group(0) @binding(1) var<storage, read> cells : array<vec4<f32>>;

@vertex
fn vertex(@builtin(vertex_index) v : u32) -> Out {
  let uv = vec2<f32>(f32((v << 1u) & 2u), f32(v & 2u));
  var out : Out;
  out.position = vec4<f32>(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, 0.0, 1.0);
  out.uv = uv;
  return out;
}

@fragment
fn fragment(in : Out) -> @location(0) vec4<f32> {
  let w = view.cols;
  let h = view.rows;
  let g = clamp(in.uv * vec2<f32>(f32(w), f32(h)) - vec2<f32>(0.5, 0.5), vec2<f32>(0.0, 0.0), vec2<f32>(f32(w - 1u), f32(h - 1u)));
  let i = vec2<u32>(g);
  let k = min(i + vec2<u32>(1u, 1u), vec2<u32>(w - 1u, h - 1u));
  let f = g - vec2<f32>(i);
  let top = mix(cells[i.y * w + i.x], cells[i.y * w + k.x], f.x);
  let bottom = mix(cells[k.y * w + i.x], cells[k.y * w + k.x], f.x);
  let c = mix(top, bottom, f.y);
  return vec4<f32>(view.back.rgb + c.rgb * view.gain, 1.0);
}
