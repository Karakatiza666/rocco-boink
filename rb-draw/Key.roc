## The engine token. This module is not exposed by the package, so code outside rb-draw cannot
## make a `Key` or name its type, and cannot call the engine methods of `Pen`.
Key :: {}.{
	make : {} -> Key
	make = |{}| {}
}
