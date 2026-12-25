## tests/encoder: the golden check of the draw encoder (`Pen`, reached through `Draw`) against
## the command list of core (`Encoder`): the same records, the same words. Run by CI in the
## `packages` job: roc test tests/encoder/main.roc.
package
	[Golden]
	{
		core: "../../.tmp/roc-boink/packages/core/main.roc",
		draw: "../../packages/draw/main.roc",
		rb: "../../packages/core/main.roc",
		roc: "nightly-2026-12-16-0107675",
	}
