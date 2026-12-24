import draw.Pen
import rb.Store

## What a draw function may do: append a sprite. This one must check.
User :: [].{
	draw : Pen, Store.Pose -> Pen
	draw = |pen, at| pen.sprite(Pen.sprite_of({ cell: 0, size: 4 }), at)
}
