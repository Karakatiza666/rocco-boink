import draw.Pen
import draw.Key

## Takes the command list of a pen with a key of its own: rb-draw does not expose `Key`.
User :: [].{
	steal : Pen -> List(U8)
	steal = |pen| pen.commands(Key.make({}))
}
