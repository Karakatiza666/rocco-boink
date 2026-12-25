import "field.wgsl" as wgsl : Str

## A buffer of cells as an image: a grid of `cols` by `rows` colours, such as the dye of a
## fluid, that fills the target, smooth between the cells, with row 0 at the top. A cell is 4
## floats (red, green, blue, unused); a pixel is `back` plus the cell times `gain`. Bind group 0:
## the view uniform (binding 0, `Field.view_bytes`) and the cells (1, a read-only storage
## buffer). The shape is the record of roc-boink's `Render.Shape`; rb-draw does not import
## roc-boink.
##
## In a frame: `view` writes the uniform, then `draw` is one render pass with one triangle.
##
## ```roc
## list2 = Field.draw(Field.view(list1, uniform, { cols: 128, rows: 96, gain: 1, back }), { target, pipeline, group })
## ```
Field :: [].{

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
				{ binding: 0, stages: FragmentStage, kind: Uniform({ size: 32, dynamic: False }) },
				{ binding: 1, stages: FragmentStage, kind: Storage({ stride: 16 }) },
			],
		],
		topology: Triangles,
		cull: None,
		depth: NoDepth,
		color_targets: [{ format, blend: Replace }],
	}

	## The bytes of the view uniform buffer.
	view_bytes : U64
	view_bytes = 32

	## A `WriteBuffer` of the view uniform into `buffer`.
	view : e, b, { cols : U32, rows : U32, gain : F32, back : { r : F32, g : F32, b : F32 } } -> e where [e.write_header : e, b, U64, U32 -> e, e.u32 : e, U32 -> e]
	view = |pen, buffer, v|
		pen.write_header(buffer, 0, 32)
			.u32(v.cols)
			.u32(v.rows)
			.u32(v.gain.to_bits())
			.u32(0)
			.u32(v.back.r.to_bits())
			.u32(v.back.g.to_bits())
			.u32(v.back.b.to_bits())
			.u32(0)

	## One render pass over `target` with one triangle: `BeginPass` (clear), the pipeline, the
	## group, the draw, `EndPass`, in the words of `core.Encoder`.
	draw : e, { target : U64, pipeline : U64, group : U64 } -> e where [e.u32 : e, U32 -> e]
	draw = |pen, s|
		pen
			.u32(0x0009_0101)
			.u32(s.target.to_u32_wrap())
			.u32(0)
			.u32(0)
			.u32(0)
			.u32(0)
			.u32(0x3F80_0000)
			.u32(0)
			.u32(0)
			.u32(0x0002_0103)
			.u32(s.pipeline.to_u32_wrap())
			.u32(0x0004_0104)
			.u32(0)
			.u32(s.group.to_u32_wrap())
			.u32(0)
			.u32(0x0005_0107)
			.u32(3)
			.u32(1)
			.u32(0)
			.u32(0)
			.u32(0x0001_0102)
}

# ------------------------------------------------------------ tests

Rec :: { words : List(U32) }.{
	write_header : Rec, U64, U64, U32 -> Rec
	write_header = |r, buffer, offset, count| { words: r.words.append(0x0201).append(buffer.to_u32_wrap()).append(offset.to_u32_wrap()).append(count) }

	u32 : Rec, U32 -> Rec
	u32 = |r, w| { words: r.words.append(w) }
}

rec : Rec
rec = { words: [] }

expect Field.source.contains("fn vertex(") and Field.source.contains("fn fragment(")

expect {
	s = Field.shape(Rgba8)
	s.vertex == "vertex" and s.fragment == "fragment" and s.color_targets == [{ format: Rgba8, blend: Replace }] and s.groups.map(|g| g.len()) == [2] and Field.view_bytes == 32
}

# The uniform: cols, rows, gain, 0, then the back colour.
expect Field.view(rec, 7, { cols: 4, rows: 3, gain: 2, back: { r: 0.5, g: 1, b: 0 } }).words == [0x0201, 7, 0, 32, 4, 3, 0x40000000, 0, 0x3F000000, 0x3F800000, 0, 0]

# A cleared pass with the pipeline, the group and 3 vertices.
expect Field.draw(rec, { target: 11, pipeline: 12, group: 13 }).words == [0x0009_0101, 11, 0, 0, 0, 0, 0x3F800000, 0, 0, 0x0002_0103, 12, 0x0004_0104, 0, 13, 0, 0x0005_0107, 3, 1, 0, 0, 0x0001_0102]
