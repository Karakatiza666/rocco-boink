## What a fixed step reads: the state of each action of the game, as scalars (no list, so a
## value costs no allocation). `a` is the game's action union; `a.index : a -> U64` gives each
## action its place, below 64. An action with an index below 8 can also hold a value on two
## axes (a key gives x, `Swizzle` turns it to y).
##
## `down` is a level and is the same in every step of a frame. `pressed`, `released` and mouse
## motion are there in the first step only; `merge` keeps them over a frame that runs no step
## (it is the `merge` of the game spec).
##
## ```roc
## step = |e, c| if (c.input.pressed(Jump)) jump(e) else move(e, c.input.axis2(Move))
## ```
Actions(a) :: { down_bits : U64, pressed_bits : U64, released_bits : U64, axes : Axes }.{

	## The value of an action: the sum of its bindings, and the part of it that is motion.
	Value : { x : F32, y : F32, mx : F32, my : F32 }

	## No action down.
	none : Actions(a)
	none = { down_bits: 0, pressed_bits: 0, released_bits: 0, axes: no_axes }

	## Whether the action is down.
	down : Actions(a), a -> Bool where [a.index : a -> U64]
	down = |s, action| has_bit(s.down_bits, action.index())

	## Whether the action went down since the last frame.
	pressed : Actions(a), a -> Bool where [a.index : a -> U64]
	pressed = |s, action| has_bit(s.pressed_bits, action.index())

	## Whether the action went up since the last frame.
	released : Actions(a), a -> Bool where [a.index : a -> U64]
	released = |s, action| has_bit(s.released_bits, action.index())

	## The x value of an action with an index below 8; 0 for the others.
	axis1 : Actions(a), a -> F32 where [a.index : a -> U64]
	axis1 = |s, action| slot(s.axes, action.index()).x

	## The two axes of an action with an index below 8.
	axis2 : Actions(a), a -> { x : F32, y : F32 } where [a.index : a -> U64]
	axis2 = |s, action| {
		v = slot(s.axes, action.index())
		{ x: v.x, y: v.y }
	}

	## The value by index, with its motion part.
	value_at : Actions(a), U64 -> Actions.Value
	value_at = |s, i| slot(s.axes, i)

	## Set the value of index `i`; an index of 8 or above has none.
	set_value : Actions(a), U64, Actions.Value -> Actions(a)
	set_value = |s, i, v| { ..s, axes: set_slot(s.axes, i, v) }

	## Make from the three masks (bit i is the action of index i); the values start at 0.
	of_masks : { down : U64, pressed : U64, released : U64 } -> Actions(a)
	of_masks = |m| { down_bits: m.down, pressed_bits: m.pressed, released_bits: m.released, axes: no_axes }

	down_mask : Actions(a) -> U64
	down_mask = |s| s.down_bits

	## The view of the later steps of a frame: the levels, no edges and no motion. `held` is the
	## mask of the actions that stay down.
	later : Actions(a), U64 -> Actions(a)
	later = |s, held| { down_bits: held, pressed_bits: 0, released_bits: 0, axes: map_slots(s.axes, |v| { x: v.x - v.mx, y: v.y - v.my, mx: 0, my: 0 }) }

	## Join the view of a frame that ran no step (`kept`) with the next one, so that no press, no
	## release and no motion is lost.
	merge : Actions(a), Actions(a) -> Actions(a)
	merge = |kept, next| {
		var $axes = next.axes
		var $i = 0.U64
		while $i < 8 {
			old = slot(kept.axes, $i)
			new = slot(next.axes, $i)
			# The level of the next frame; a tap of the kept frame shows if the next has none.
			tap = has_bit(kept.pressed_bits, $i) and !has_bit(next.down_bits, $i)
			level_x = if (tap) old.x - old.mx else new.x - new.mx
			level_y = if (tap) old.y - old.my else new.y - new.my
			mx = old.mx + new.mx
			my = old.my + new.my
			$axes = set_slot($axes, $i, { x: level_x + mx, y: level_y + my, mx, my })
			$i = $i + 1
		}
		{
			down_bits: next.down_bits.bitwise_or(kept.pressed_bits),
			pressed_bits: kept.pressed_bits.bitwise_or(next.pressed_bits),
			released_bits: kept.released_bits.bitwise_or(next.released_bits),
			axes: $axes,
		}
	}
}

Axes : { s0 : Actions.Value, s1 : Actions.Value, s2 : Actions.Value, s3 : Actions.Value, s4 : Actions.Value, s5 : Actions.Value, s6 : Actions.Value, s7 : Actions.Value }

zero : Actions.Value
zero = { x: 0, y: 0, mx: 0, my: 0 }

no_axes : Axes
no_axes = { s0: zero, s1: zero, s2: zero, s3: zero, s4: zero, s5: zero, s6: zero, s7: zero }

has_bit : U64, U64 -> Bool
has_bit = |mask, i| i < 64 and mask.shr_zf_wrap(i.to_u8_wrap()).bitwise_and(1) == 1

slot : Axes, U64 -> Actions.Value
slot = |a, i|
	match i {
		0 => a.s0
		1 => a.s1
		2 => a.s2
		3 => a.s3
		4 => a.s4
		5 => a.s5
		6 => a.s6
		7 => a.s7
		_ => zero
	}

set_slot : Axes, U64, Actions.Value -> Axes
set_slot = |a, i, v|
	match i {
		0 => { ..a, s0: v }
		1 => { ..a, s1: v }
		2 => { ..a, s2: v }
		3 => { ..a, s3: v }
		4 => { ..a, s4: v }
		5 => { ..a, s5: v }
		6 => { ..a, s6: v }
		7 => { ..a, s7: v }
		_ => a
	}

map_slots : Axes, (Actions.Value -> Actions.Value) -> Axes
map_slots = |a, f| { s0: f(a.s0), s1: f(a.s1), s2: f(a.s2), s3: f(a.s3), s4: f(a.s4), s5: f(a.s5), s6: f(a.s6), s7: f(a.s7) }

# ------------------------------------------------------------ tests

Act := [Move, Look, Jump, Far].{
	index : Act -> U64
	index = |a|
		match a {
			Move => 0
			Look => 7
			Jump => 8
			Far => 63
		}
}

acts : U64, U64, U64 -> Actions(Act)
acts = |d, p, r| Actions.of_masks({ down: d, pressed: p, released: r })

# Bits by index, the last one is 63.
expect {
	a = acts(0x8000_0000_0000_0100, 0x100, 0x8000_0000_0000_0000)
	a.down(Jump) and a.down(Far) and !a.down(Move) and a.pressed(Jump) and !a.pressed(Far) and a.released(Far) and !a.released(Jump)
}

# Indices 0 and 7 hold values, 8 does not.
expect {
	a = acts(0, 0, 0).set_value(0, { x: 1, y: 2, mx: 0, my: 0 }).set_value(7, { x: 3, y: 4, mx: 0, my: 0 }).set_value(8, { x: 9, y: 9, mx: 0, my: 0 })
	a.axis1(Move) == 1 and a.axis2(Move) == { x: 1, y: 2 } and a.axis2(Look) == { x: 3, y: 4 } and a.axis1(Jump) == 0
}

# The later view keeps the levels and drops edges and motion.
expect {
	a = acts(0x100, 0x100, 0x100).set_value(7, { x: 5, y: 6, mx: 4, my: 6 }).later(0x100)
	a.down(Jump) and !a.pressed(Jump) and !a.released(Jump) and a.axis2(Look) == { x: 1, y: 0 }
}

# A tap in a frame with no step: pressed, down and released reach the next step.
expect {
	m = Actions.merge(acts(0x100, 0x100, 0x100), acts(0, 0, 0))
	m.down(Jump) and m.pressed(Jump) and m.released(Jump)
}

# A press held into the next frame stays pressed, once.
expect {
	m = Actions.merge(acts(0x100, 0x100, 0), acts(0x100, 0, 0))
	m.down(Jump) and m.pressed(Jump) and !m.released(Jump)
}

# A release in the frame with no step is kept; the action is up.
expect {
	m = Actions.merge(acts(0, 0, 0x100), acts(0, 0, 0))
	!m.down(Jump) and m.released(Jump) and !m.pressed(Jump)
}

# A level of the kept frame alone does not stay down.
expect !Actions.merge(acts(0x100, 0, 0), acts(0, 0, 0)).down(Jump)

# Motion adds up; the level is the next frame's.
expect {
	kept = acts(1, 0, 0).set_value(0, { x: 3, y: 1, mx: 2, my: 1 })
	next = acts(1, 0, 0).set_value(0, { x: 5, y: 2, mx: 4, my: 2 })
	m = Actions.merge(kept, next)
	m.axis2(Move) == { x: 7, y: 3 } and m.later(1).axis2(Move) == { x: 1, y: 0 }
}

# The value of a tap of the kept frame shows; a held next value wins over it.
expect {
	tap = acts(1, 1, 1).set_value(0, { x: 1, y: 0, mx: 0, my: 0 })
	held = acts(1, 0, 0).set_value(0, { x: -1, y: 0, mx: 0, my: 0 })
	Actions.merge(tap, acts(0, 0, 0)).axis1(Move) == 1 and Actions.merge(tap, held).axis1(Move) == -1
}
