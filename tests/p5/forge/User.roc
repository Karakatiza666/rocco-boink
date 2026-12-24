import draw.Pen

## Takes the command list of a pen with a forged key: a record is not a `Key`.
User :: [].{
	steal : Pen -> List(U8)
	steal = |pen| pen.commands({})
}
