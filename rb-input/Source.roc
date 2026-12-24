## Bindings as plain data. A game makes its contexts once (`init!`) and keeps them in its model;
## a rebinding writes them, a frame only reads them.
##
## ```roc
## gameplay = { name: "gameplay", priority: 0, on: True, bindings: [Source.bind(Fire, Key(Space), Pressed)] }
## ```
Source :: [].{

	## The physical key by its W3C `code` name: the same union as `Controls.Key` of core.
	Key : [
		KeyA,
		KeyB,
		KeyC,
		KeyD,
		KeyE,
		KeyF,
		KeyG,
		KeyH,
		KeyI,
		KeyJ,
		KeyK,
		KeyL,
		KeyM,
		KeyN,
		KeyO,
		KeyP,
		KeyQ,
		KeyR,
		KeyS,
		KeyT,
		KeyU,
		KeyV,
		KeyW,
		KeyX,
		KeyY,
		KeyZ,
		Digit0,
		Digit1,
		Digit2,
		Digit3,
		Digit4,
		Digit5,
		Digit6,
		Digit7,
		Digit8,
		Digit9,
		Numpad0,
		Numpad1,
		Numpad2,
		Numpad3,
		Numpad4,
		Numpad5,
		Numpad6,
		Numpad7,
		Numpad8,
		Numpad9,
		F1,
		F2,
		F3,
		F4,
		F5,
		F6,
		F7,
		F8,
		F9,
		F10,
		F11,
		F12,
		Space,
		Enter,
		Escape,
		Tab,
		Backspace,
		ArrowUp,
		ArrowDown,
		ArrowLeft,
		ArrowRight,
		ShiftLeft,
		ShiftRight,
		ControlLeft,
		ControlRight,
		AltLeft,
		AltRight,
		MetaLeft,
		MetaRight,
		Minus,
		Equal,
		BracketLeft,
		BracketRight,
		Backslash,
		Semicolon,
		Quote,
		Backquote,
		Comma,
		Period,
		Slash,
		CapsLock,
		Insert,
		Delete,
		Home,
		End,
		PageUp,
		PageDown,
		NumpadAdd,
		NumpadSubtract,
		NumpadMultiply,
		NumpadDivide,
		NumpadDecimal,
		NumpadEnter,
	]

	## The same union as `Controls.Button` of core.
	Button : [Primary, Secondary, Middle]

	## `MouseDelta`: the motion of the mouse in the frame, a 2D value. `Unbound`: never fires
	## (what a removed binding keeps, so that the saved text remembers the removal).
	Source : [Key(Source.Key), Button(Source.Button), MouseDelta, Unbound]

	## Applied to the value (x, y) of a binding, in the order of the list. A key or button gives
	## (1, 0). `DeadZone(r)`: radial, a length up to `r` gives 0 and the rest is stretched from 0.
	## `Negate`: both signs change. `Swizzle`: x and y change places. `Scale(k)`: times `k`.
	## `Curve(e)`: each of x and y to the power `e`, the sign kept.
	Mod : [DeadZone(F32), Negate, Swizzle, Scale(F32), Curve(F32)]

	## When a binding gives its value. `Down`: while the source is held, and for one step after a
	## tap between two frames. `Pressed`: in the step of the press only. `Released`: in the step of
	## the release only. `Hold(ns)`: while the action's sources are held for `ns` or longer.
	## `Tap(ns)`: in the step of a release that came within `ns` of the press. `Chord(i)`: as
	## `Down`, but only while the action with index `i` is down; a chord binding takes no source
	## away from a lower context. Triggers other than `Chord` do not apply to `MouseDelta`.
	Trigger : [Down, Pressed, Released, Hold(U64), Tap(U64), Chord(U64)]

	Binding(a) : { action : a, source : Source.Source, mods : List(Source.Mod), trigger : Source.Trigger }

	## A set of bindings that is on or off. A context with a higher `priority` takes its sources
	## away from the lower ones while it is on; of two with the same priority, the first in the
	## list is the higher. Turn a context on or off with `on`, never by a new list each step.
	## A key held while a context comes on makes its `Down` actions pressed; give an action that
	## needs a new press the trigger `Pressed`.
	Context(a) : { name : Str, priority : U32, on : Bool, bindings : List(Source.Binding(a)) }

	## A binding with no modifiers.
	bind : a, Source.Source, Source.Trigger -> Source.Binding(a)
	bind = |action, source, trigger| { action, source, mods: [], trigger }

	## Every key, with its W3C `code` name.
	keys : List((Str, Source.Key))
	keys = [
		("KeyA", KeyA),
		("KeyB", KeyB),
		("KeyC", KeyC),
		("KeyD", KeyD),
		("KeyE", KeyE),
		("KeyF", KeyF),
		("KeyG", KeyG),
		("KeyH", KeyH),
		("KeyI", KeyI),
		("KeyJ", KeyJ),
		("KeyK", KeyK),
		("KeyL", KeyL),
		("KeyM", KeyM),
		("KeyN", KeyN),
		("KeyO", KeyO),
		("KeyP", KeyP),
		("KeyQ", KeyQ),
		("KeyR", KeyR),
		("KeyS", KeyS),
		("KeyT", KeyT),
		("KeyU", KeyU),
		("KeyV", KeyV),
		("KeyW", KeyW),
		("KeyX", KeyX),
		("KeyY", KeyY),
		("KeyZ", KeyZ),
		("Digit0", Digit0),
		("Digit1", Digit1),
		("Digit2", Digit2),
		("Digit3", Digit3),
		("Digit4", Digit4),
		("Digit5", Digit5),
		("Digit6", Digit6),
		("Digit7", Digit7),
		("Digit8", Digit8),
		("Digit9", Digit9),
		("Numpad0", Numpad0),
		("Numpad1", Numpad1),
		("Numpad2", Numpad2),
		("Numpad3", Numpad3),
		("Numpad4", Numpad4),
		("Numpad5", Numpad5),
		("Numpad6", Numpad6),
		("Numpad7", Numpad7),
		("Numpad8", Numpad8),
		("Numpad9", Numpad9),
		("F1", F1),
		("F2", F2),
		("F3", F3),
		("F4", F4),
		("F5", F5),
		("F6", F6),
		("F7", F7),
		("F8", F8),
		("F9", F9),
		("F10", F10),
		("F11", F11),
		("F12", F12),
		("Space", Space),
		("Enter", Enter),
		("Escape", Escape),
		("Tab", Tab),
		("Backspace", Backspace),
		("ArrowUp", ArrowUp),
		("ArrowDown", ArrowDown),
		("ArrowLeft", ArrowLeft),
		("ArrowRight", ArrowRight),
		("ShiftLeft", ShiftLeft),
		("ShiftRight", ShiftRight),
		("ControlLeft", ControlLeft),
		("ControlRight", ControlRight),
		("AltLeft", AltLeft),
		("AltRight", AltRight),
		("MetaLeft", MetaLeft),
		("MetaRight", MetaRight),
		("Minus", Minus),
		("Equal", Equal),
		("BracketLeft", BracketLeft),
		("BracketRight", BracketRight),
		("Backslash", Backslash),
		("Semicolon", Semicolon),
		("Quote", Quote),
		("Backquote", Backquote),
		("Comma", Comma),
		("Period", Period),
		("Slash", Slash),
		("CapsLock", CapsLock),
		("Insert", Insert),
		("Delete", Delete),
		("Home", Home),
		("End", End),
		("PageUp", PageUp),
		("PageDown", PageDown),
		("NumpadAdd", NumpadAdd),
		("NumpadSubtract", NumpadSubtract),
		("NumpadMultiply", NumpadMultiply),
		("NumpadDivide", NumpadDivide),
		("NumpadDecimal", NumpadDecimal),
		("NumpadEnter", NumpadEnter),
	]

	buttons : List((Str, Source.Button))
	buttons = [("Primary", Primary), ("Secondary", Secondary), ("Middle", Middle)]

	## The stable name of a source, as the saved text holds it.
	name : Source.Source -> Str
	name = |source|
		match source {
			Key(k) => find_name(Source.keys, k)
			Button(b) => "Button${find_name(Source.buttons, b)}"
			MouseDelta => "MouseDelta"
			Unbound => "Unbound"
		}

	## The source of a saved name.
	parse : Str -> Try(Source.Source, [NotFound])
	parse = |text|
		if text == "MouseDelta" {
			Ok(MouseDelta)
		} else if text == "Unbound" {
			Ok(Unbound)
		} else {
			var $found = Err(NotFound)
			for (n, k) in Source.keys {
				if n == text {
					$found = Ok(Key(k))
				}
			}
			for (n, b) in Source.buttons {
				if "Button${n}" == text {
					$found = Ok(Button(b))
				}
			}
			$found
		}

	## The text a rebinding form shows: the US name of the key (`KeyQ` shows `Q`).
	label : Source.Source -> Str
	label = |source|
		match source {
			Key(_) => Source.name(source).drop_prefix("Key").drop_prefix("Digit")
			Button(Primary) => "Left click"
			Button(Secondary) => "Right click"
			Button(Middle) => "Middle click"
			MouseDelta => "Mouse"
			Unbound => "-"
		}
}

find_name : List((Str, k)), k -> Str where [k.is_eq : k, k -> Bool]
find_name = |names, key| {
	var $found = ""
	for (n, k) in names {
		if k == key {
			$found = n
		}
	}
	$found
}

# ------------------------------------------------------------ tests

# Every key has its own name, and the name reads back.
expect Source.keys.len() == 99

expect Source.keys.fold(True, |all, (n, k)| all and Source.name(Key(k)) == n and Source.parse(n) == Ok(Key(k)))

expect [Button(Primary), Button(Secondary), Button(Middle), MouseDelta, Unbound].fold(True, |all, s| all and Source.parse(Source.name(s)) == Ok(s))

expect Source.parse("KeyAA") == Err(NotFound)

expect Source.label(Key(KeyQ)) == "Q" and Source.label(Key(Digit4)) == "4" and Source.label(Key(ArrowUp)) == "ArrowUp" and Source.label(Button(Secondary)) == "Right click"
