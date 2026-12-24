import "sprite.wgsl" as wgsl : Str

## The sprite pipeline of rb-draw: hand-written WGSL (`sprite.wgsl`), the shape of its render
## pipeline, and a generated atlas. Bind group 0: the view uniform (binding 0), the instances
## (1, a read-only storage buffer of 16-byte items), the atlas texture (2) and its sampler (3).
## The shape is the record of roc-boink's `Render.Shape`; rb-draw does not import roc-boink.
Sprites :: [].{

	## The WGSL module, entries `vertex` and `fragment`.
	source : Str
	source = wgsl

	## The render pipeline for a target of `format` (`Screen` for a surface).
	shape : [Screen, Rgba8, Rgba16Float] -> {
		contract : U32,
		source : Str,
		vertex : Str,
		fragment : Str,
		buffers : List({ stride : U32, step : [PerVertex, PerInstance], attributes : List({ location : U32, format : [F32, F32x2, F32x3, F32x4, U32, U8x4Norm], offset : U32 }) }),
		groups : List(List({ binding : U32, stages : [VertexStage, FragmentStage, BothStages], kind : [Uniform({ size : U32, dynamic : Bool }), Storage({ stride : U32 }), Texture2d, Sampler] })),
		topology : [Triangles, TriangleStrip, Lines, Points],
		cull : [None, Back, Front],
		depth : [NoDepth, Depth({ compare : [Less, LessEqual, Greater, Always], write : Bool })],
		color_targets : List({ format : [Screen, Rgba8, Rgba16Float], blend : [Replace, Alpha, Add] }),
	}
	shape = |format| {
		contract: 1,
		source: wgsl,
		vertex: "vertex",
		fragment: "fragment",
		buffers: [],
		groups: [
			[
				{ binding: 0, stages: VertexStage, kind: Uniform({ size: 16, dynamic: False }) },
				{ binding: 1, stages: VertexStage, kind: Storage({ stride: 16 }) },
				{ binding: 2, stages: FragmentStage, kind: Texture2d },
				{ binding: 3, stages: FragmentStage, kind: Sampler },
			],
		],
		topology: Triangles,
		cull: None,
		depth: NoDepth,
		color_targets: [{ format, blend: Alpha }],
	}

	## The bytes of the view uniform buffer.
	view_bytes : U64
	view_bytes = 16

	## An RGBA atlas of `cells` square cells of `px` pixels, in one row: `color(cell, u, v)` gives
	## the color at (u, v) of a cell (0 to 1 each), packed as r + g * 2^8 + b * 2^16 + a * 2^24.
	## Make it in a load task: it is made once and uploaded.
	atlas : U32, U32, (U32, F32, F32 -> U32) -> { width : U32, height : U32, bytes : List(U8) }
	atlas = |cells, px, color| {
		width = cells * px
		var $bytes = List.with_capacity(4 * width.to_u64() * px.to_u64())
		var $y = 0.U32
		while $y < px {
			var $x = 0.U32
			while $x < width {
				cell = $x // px
				u = ((($x % px).to_f32()) + 0.5) / px.to_f32()
				v = ($y.to_f32() + 0.5) / px.to_f32()
				c = color(cell, u, v)
				$bytes = $bytes.append(c.to_u8_wrap()).append(c.shr_zf_wrap(8).to_u8_wrap()).append(c.shr_zf_wrap(16).to_u8_wrap()).append(c.shr_zf_wrap(24).to_u8_wrap())
				$x = $x + 1
			}
			$y = $y + 1
		}
		{ width, height: px, bytes: $bytes }
	}

	## A disc of `rgb` (r + g * 2^8 + b * 2^16) with a soft edge, for `atlas`.
	disc : U32, F32, F32 -> U32
	disc = |rgb, u, v| {
		dx = u - 0.5
		dy = v - 0.5
		r = dx * dx + dy * dy
		if (r < 0.2025) rgb.bitwise_or(0xFF00_0000) else if (r < 0.25) rgb.bitwise_or(0x8000_0000) else 0
	}
}

# ------------------------------------------------------------ tests

expect Sprites.source.contains("fn vertex(") and Sprites.source.contains("fn fragment(")

expect {
	s = Sprites.shape(Rgba8)
	s.vertex == "vertex" and s.color_targets == [{ format: Rgba8, blend: Alpha }] and s.groups.map(|g| g.len()) == [4]
}

# Two cells of 2 by 2 pixels in one row: cell 0 at u, v below 0.5 is 1, else 2; cell 1 is 3.
expect {
	a = Sprites.atlas(2, 2, |cell, u, v| if (cell == 1) 3 else if (u < 0.5 and v < 0.5) 1 else 2)
	a.width == 4 and a.height == 2 and a.bytes == [1, 0, 0, 0, 2, 0, 0, 0, 3, 0, 0, 0, 3, 0, 0, 0, 2, 0, 0, 0, 2, 0, 0, 0, 3, 0, 0, 0, 3, 0, 0, 0]
}

# A disc: opaque in the middle, half at the edge, clear in the corner.
expect Sprites.disc(0x00112233, 0.5, 0.5) == 0xFF112233 and Sprites.disc(0x00112233, 0.5, 0.03) == 0x80112233 and Sprites.disc(0x00112233, 0.02, 0.02) == 0
