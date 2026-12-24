import core.Controls
import Actions
import Source

## The facts of a frame to the actions of the game. `eval` runs once a frame with the contexts
## and `Frame.Input.controls`; it gives the view of the first fixed step and the view of the
## later ones, for `Game.step`:
##
## ```roc
## { mapper, first, later } = Mapper.eval(play.mapper, play.contexts, i.controls, i.now_ns)
## game = Game.step(spec, play.game, { now_ns: i.now_ns, first, later })
## ```
##
## The spec of the game has `merge: Actions.merge`.
Mapper(a) :: { was : U64, held : U64, since : List(U64), listening : Bool, heard : Source.Source }.{

	## Call it at run time (`init!` or a load task).
	new : {} -> Mapper(a)
	new = |_| { was: 0, held: 0, since: List.repeat(0, 64), listening: False, heard: Unbound }

	## Record the next press of a key or button instead of actions (a rebinding form).
	listen : Mapper(a) -> Mapper(a)
	listen = |m| { ..m, listening: True, heard: Unbound }

	listening : Mapper(a) -> Bool
	listening = |m| m.listening

	## The source that the listen heard; `Unbound` until then.
	heard : Mapper(a) -> Source.Source
	heard = |m| m.heard

	## How long the sources of the action have been held; 0 when they are up.
	held_ns : Mapper(a), a, U64 -> U64 where [a.index : a -> U64]
	held_ns = |m, action, now_ns| {
		i = action.index()
		since = m.since.get(i) ?? 0
		if (has_bit(m.held, i) and now_ns > since) now_ns - since else 0
	}

	## One frame. An index of 64 or above is left out.
	eval : Mapper(a), List(Source.Context(a)), Controls, U64 -> { mapper : Mapper(a), first : Actions(a), later : Actions(a) }
		where [a.index : a -> U64]
	eval = |m, contexts, facts, now_ns| {
		{ was, held: was_held, since, listening: waiting, heard: last } = m
		if waiting {
			found = first_press(facts)
			{
				mapper: { was: 0, held: 0, since, listening: found == Unbound, heard: found },
				first: Actions.none,
				later: Actions.none,
			}
		} else {
			# The raw state of the sources of each action: held, and pressed since the last frame.
			var $held = 0.U64
			var $edge = 0.U64
			var $ci = 0.U64
			for context in contexts {
				if context.on {
					for b in context.bindings {
						i = b.action.index()
						if i < 64 and !is_chord(b.trigger) and !taken(contexts, $ci, context.priority, b.source) {
							if level(facts, b.source) {
								$held = $held.bitwise_or(bit(i))
							}
							if edge(facts, b.source) {
								$edge = $edge.bitwise_or(bit(i))
							}
						}
					}
				}
				$ci = $ci + 1
			}
			# The start of each press, and the releases.
			rising = $edge.bitwise_or($held.bitwise_and(was_held.bitwise_not()))
			released = $held.bitwise_not().bitwise_and(was_held.bitwise_or($edge))
			var $since = since
			var $i = 0.U64
			while $i < 64 {
				if has_bit(rising, $i) {
					$since = $since.set($i, now_ns) ?? []
				}
				$i = $i + 1
			}
			times = $since
			# The values: the bindings with no chord, then the chords of the actions that are down.
			var $first = Actions.none
			var $later = Actions.none
			var $down = 0.U64
			var $stays = 0.U64
			var $pass = 0.U64
			while $pass < 2 {
				chords = $pass == 1
				chord_down = $down
				var $at = 0.U64
				for context in contexts {
					if context.on {
						for b in context.bindings {
							i = b.action.index()
							if i < 64 and is_chord(b.trigger) == chords and !taken(contexts, $at, context.priority, b.source) {
								since_i = times.get(i) ?? now_ns
								gap = if (now_ns > since_i) now_ns - since_i else 0
								motion = b.source == MouseDelta
								on_level = level(facts, b.source)
								on_edge = edge(facts, b.source)
								# Whether the binding gives its value in the first step, and in the later ones.
								(at_first, at_later) = fires(b.trigger, { motion, on_level, on_edge, held: has_bit($held, i), released: has_bit(released, i), gap, chord_down })
								if at_first {
									v = value(facts, b)
									if v.x != 0 or v.y != 0 {
										$down = $down.bitwise_or(bit(i))
									}
									$first = add($first, i, v, motion)
									if at_later {
										if v.x != 0 or v.y != 0 {
											$stays = $stays.bitwise_or(bit(i))
										}
										$later = add($later, i, v, motion)
									}
								}
							}
						}
					}
					$at = $at + 1
				}
				$pass = $pass + 1
			}
			down = down_of($first, $down)
			stays = down_of($later, $stays)
			pressed = down.bitwise_and(was.bitwise_not())
			# Up after down: since the last frame, or within this one.
			let_go = was.bitwise_and(down.bitwise_not()).bitwise_or(pressed.bitwise_and(stays.bitwise_not()))
			first = with_values(Actions.of_masks({ down, pressed, released: let_go }), $first)
			later = with_values(Actions.of_masks({ down: stays, pressed: 0, released: 0 }), $later)
			{
				mapper: { was: stays, held: $held, since: times, listening: waiting, heard: last },
				first,
				later,
			}
		}
	}
}

# `masks` with the values of `values`.
with_values : Actions(a), Actions(a) -> Actions(a)
with_values = |masks, values| {
	var $out = masks
	var $i = 0.U64
	while $i < 8 {
		$out = $out.set_value($i, values.value_at($i))
		$i = $i + 1
	}
	$out
}

# An action with axes is down when its sum is not 0; the others when a binding gave a value.
down_of : Actions(a), U64 -> U64
down_of = |values, any| {
	var $down = any
	var $i = 0.U64
	while $i < 8 {
		v = values.value_at($i)
		if v.x == 0 and v.y == 0 {
			$down = $down.bitwise_and(bit($i).bitwise_not())
		}
		$i = $i + 1
	}
	$down
}

add : Actions(a), U64, { x : F32, y : F32 }, Bool -> Actions(a)
add = |values, i, v, motion| {
	old = values.value_at(i)
	mx = if (motion) old.mx + v.x else old.mx
	my = if (motion) old.my + v.y else old.my
	values.set_value(i, { x: old.x + v.x, y: old.y + v.y, mx, my })
}

bit : U64 -> U64
bit = |i| (1.U64).shl_wrap(i.to_u8_wrap())

has_bit : U64, U64 -> Bool
has_bit = |mask, i| i < 64 and mask.bitwise_and(bit(i)) != 0

is_chord : Source.Trigger -> Bool
is_chord = |t|
	match t {
		Chord(_) => True
		_ => False
	}

# Whether a context above this one (`index`, `priority`) binds `source`.
taken : List(Source.Context(a)), U64, U32, Source.Source -> Bool
taken = |contexts, index, priority, source| {
	var $found = False
	var $i = 0.U64
	for context in contexts {
		higher = context.priority > priority or (context.priority == priority and $i < index)
		if context.on and higher and source != Unbound {
			for b in context.bindings {
				if b.source == source and !is_chord(b.trigger) {
					$found = True
				}
			}
		}
		$i = $i + 1
	}
	$found
}

level : Controls, Source.Source -> Bool
level = |facts, source|
	match source {
		Key(k) => facts.key_down(k)
		Button(b) => facts.button_down(b)
		MouseDelta => {
			d = facts.mouse_delta()
			d.dx != 0 or d.dy != 0
		}
		Unbound => False
	}

# Motion is a value and not a press.
edge : Controls, Source.Source -> Bool
edge = |facts, source|
	match source {
		Key(k) => facts.key_pressed(k)
		Button(b) => facts.button_pressed(b)
		MouseDelta => False
		Unbound => False
	}

Seen : { motion : Bool, on_level : Bool, on_edge : Bool, held : Bool, released : Bool, gap : U64, chord_down : U64 }

fires : Source.Trigger, Seen -> (Bool, Bool)
fires = |trigger, s|
	match trigger {
		Chord(other) => {
			on = has_bit(s.chord_down, other)
			(on and (s.on_level or s.on_edge), on and s.on_level and !s.motion)
		}
		_ => if (s.motion) (s.on_level, False) else fires_key(trigger, s)
	}

fires_key : Source.Trigger, Seen -> (Bool, Bool)
fires_key = |trigger, s|
	match trigger {
		Down => (s.on_level or s.on_edge, s.on_level)
		Pressed => (s.on_edge, False)
		Released => (s.released, False)
		Hold(ns) => {
			on = s.held and s.gap >= ns
			(on, on)
		}
		Tap(ns) => (s.released and s.gap <= ns, False)
		Chord(_) => (False, False)
	}

# The value of a source after the modifiers of the binding.
value : Controls, Source.Binding(a) -> { x : F32, y : F32 }
value = |facts, binding| {
	var $v = match binding.source {
		MouseDelta => {
			d = facts.mouse_delta()
			{ x: d.dx, y: d.dy }
		}
		_ => { x: 1, y: 0 }
	}
	for m in binding.mods {
		$v = modify($v, m)
	}
	$v
}

modify : { x : F32, y : F32 }, Source.Mod -> { x : F32, y : F32 }
modify = |v, m|
	match m {
		DeadZone(r) => dead_zone(v, r)
		Negate => { x: 0 - v.x, y: 0 - v.y }
		Swizzle => { x: v.y, y: v.x }
		Scale(k) => { x: v.x * k, y: v.y * k }
		Curve(e) => { x: curve(v.x, e), y: curve(v.y, e) }
	}

dead_zone : { x : F32, y : F32 }, F32 -> { x : F32, y : F32 }
dead_zone = |v, r| {
	len = (v.x * v.x + v.y * v.y).sqrt()
	if len <= r {
		{ x: 0, y: 0 }
	} else {
		k = if (r < 1) (len - r) / (1 - r) / len else 1
		{ x: v.x * k, y: v.y * k }
	}
}

curve : F32, F32 -> F32
curve = |v, e|
	if v < 0 {
		0 - (0 - v).pow(e)
	} else if v == 0 {
		0
	} else {
		v.pow(e)
	}

# The first key or button that went down, else `Unbound`.
first_press : Controls -> Source.Source
first_press = |facts| {
	var $found = Unbound
	for (_, k) in Source.keys {
		if $found == Unbound and facts.key_pressed(k) {
			$found = Key(k)
		}
	}
	for (_, b) in Source.buttons {
		if $found == Unbound and facts.button_pressed(b) {
			$found = Button(b)
		}
	}
	$found
}

# ------------------------------------------------------------ tests

Act := [Move, Look, Jump, Fire, Use, Off, Long, Quick, Combo, Far].{
	index : Act -> U64
	index = |a|
		match a {
			Move => 0
			Look => 1
			Jump => 8
			Fire => 9
			Use => 10
			Off => 11
			Long => 12
			Quick => 13
			Combo => 14
			Far => 72
		}
}

# The facts of a frame as a test writes them; `controls_of` makes core's `Controls` of them.
Pad : { down : List(Source.Key), pressed : List(Source.Key), held : List(Source.Button), clicked : List(Source.Button), dx : F32, dy : F32 }

# The bytes that a host writes (`Controls.decode`): a key's bit is its place in `Source.keys`.
controls_of : Pad -> Controls
controls_of = |p| {
	motion = le(F32.to_bits(p.dx).to_u64(), 4).concat(le(F32.to_bits(p.dy).to_u64(), 4))
	bytes = key_bits(p.down)
		.concat(key_bits(p.pressed))
		.concat(List.repeat(0.U8, 8))
		.concat(motion)
		.concat(le(button_bits(p.held), 4))
		.concat(le(button_bits(p.clicked), 4))
		.concat(le(0, 4))
	Controls.decode(bytes, 0)
}

key_bits : List(Source.Key) -> List(U8)
key_bits = |held| {
	var $words = [0.U64, 0, 0, 0]
	var $i = 0.U64
	for (_, k) in Source.keys {
		if held.contains(k) {
			w = $words.get($i // 64) ?? 0
			$words = $words.set($i // 64, w.bitwise_or(bit($i % 64))) ?? []
		}
		$i = $i + 1
	}
	var $bytes = []
	for w in $words {
		$bytes = $bytes.concat(le(w, 8))
	}
	$bytes
}

button_bits : List(Source.Button) -> U64
button_bits = |held| {
	var $bits = 0.U64
	var $i = 0.U64
	for (_, b) in Source.buttons {
		if held.contains(b) {
			$bits = $bits.bitwise_or(bit($i))
		}
		$i = $i + 1
	}
	$bits
}

le : U64, U64 -> List(U8)
le = |v, len| {
	var $out = []
	var $i = 0.U64
	while $i < len {
		$out = $out.append(v.shr_zf_wrap(($i * 8).to_u8_wrap()).to_u8_wrap())
		$i = $i + 1
	}
	$out
}

# Each key and button of the lists is read back as itself, alone.
expect Source.keys.fold(
	True,
	|all, (_, k)| {
		c = controls_of(press(k))
		all and Source.keys.keep_if(|(_, other)| c.key_pressed(other)) == Source.keys.keep_if(|(_, other)| other == k)
	},
)

expect Source.buttons.fold(
	True,
	|all, (_, b)| {
		c = controls_of({ ..idle, held: [b] })
		all and Source.buttons.keep_if(|(_, other)| c.button_down(other)) == Source.buttons.keep_if(|(_, other)| other == b)
	},
)

idle : Pad
idle = { down: [], pressed: [], held: [], clicked: [], dx: 0, dy: 0 }

# The first frame of a press, a held frame, and a tap between two frames.
press : Source.Key -> Pad
press = |k| { ..idle, down: [k], pressed: [k] }

hold : Source.Key -> Pad
hold = |k| { ..idle, down: [k] }

tap : Source.Key -> Pad
tap = |k| { ..idle, pressed: [k] }

gameplay : Source.Context(Act)
gameplay = {
	name: "gameplay",
	priority: 1,
	on: True,
	bindings: [
		Source.bind(Jump, Key(Space), Down),
		Source.bind(Fire, Key(KeyF), Pressed),
		Source.bind(Use, Key(KeyE), Released),
		Source.bind(Long, Key(KeyH), Hold(500)),
		Source.bind(Quick, Key(KeyT), Tap(300)),
		Source.bind(Combo, Key(KeyK), Chord(8)),
		Source.bind(Move, Key(ArrowRight), Down),
		{ action: Move, source: Key(ArrowLeft), mods: [Negate], trigger: Down },
		{ action: Move, source: Key(ArrowUp), mods: [Swizzle], trigger: Down },
		{ action: Look, source: MouseDelta, mods: [Scale(2)], trigger: Down },
		Source.bind(Far, Key(KeyZ), Down),
	],
}

menu : Source.Context(Act)
menu = { name: "menu", priority: 9, on: True, bindings: [Source.bind(Off, Key(Space), Down)] }

Frame : { mapper : Mapper(Act), first : Actions(Act), later : Actions(Act) }

# Frames at times 1000, 2000, ... (nanoseconds), each with its facts.
run : List(Source.Context(Act)), List(Pad) -> Frame
run = |contexts, pads| run_from(contexts, pads, { mapper: Mapper.new({}), first: Actions.none, later: Actions.none }, 1000)

run_from : List(Source.Context(Act)), List(Pad), Frame, U64 -> Frame
run_from = |contexts, pads, f, now|
	match pads {
		[] => f
		[p, .. as rest] => run_from(contexts, rest, Mapper.eval(f.mapper, contexts, controls_of(p), now), now + 1000)
	}

one : List(Pad) -> Frame
one = |pads| run([gameplay], pads)

# Down: pressed in the frame of the press, down while held, released once.
expect {
	a = one([press(Space)])
	a.first.down(Jump) and a.first.pressed(Jump) and !a.first.released(Jump) and a.later.down(Jump) and !a.later.pressed(Jump)
}

expect {
	a = one([press(Space), hold(Space)])
	a.first.down(Jump) and !a.first.pressed(Jump) and !a.first.released(Jump)
}

expect {
	a = one([press(Space), hold(Space), idle])
	!a.first.down(Jump) and a.first.released(Jump) and !a.later.released(Jump)
}

expect !one([press(Space), idle, idle]).first.released(Jump)

# A tap inside one frame: down, pressed and released in the first step only.
expect {
	a = one([tap(Space)])
	a.first.down(Jump) and a.first.pressed(Jump) and a.first.released(Jump) and !a.later.down(Jump) and !a.later.released(Jump)
}

# Press, hold and release inside one frame after that: the tap is not released twice.
expect !one([tap(Space), idle]).first.released(Jump)

# Pressed: one step only, even while the key stays held.
expect {
	a = one([press(KeyF)])
	a.first.down(Fire) and a.first.pressed(Fire) and !a.later.down(Fire)
}

expect !one([press(KeyF), hold(KeyF)]).first.down(Fire)

# Released: the step of the release only, held or tapped.
expect !one([press(KeyE)]).first.down(Use) and !one([press(KeyE), hold(KeyE)]).first.down(Use)

expect !one([press(KeyE), idle]).later.down(Use)

expect one([press(KeyE), idle]).first.pressed(Use) and !one([press(KeyE), idle, idle]).first.down(Use)

expect one([tap(KeyE)]).first.pressed(Use)

# Hold: after 500 ns, not before; it stays in later steps; a tap is too short.
expect !one([press(KeyH)]).first.down(Long)

expect {
	a = one([press(KeyH), hold(KeyH)])
	a.first.down(Long) and a.first.pressed(Long) and a.later.down(Long)
}

expect !one([tap(KeyH)]).first.down(Long)

# Up again after a long press: the hold is over.
expect !one([press(KeyH), hold(KeyH), hold(KeyH), idle]).first.down(Long)

expect {
	f = one([press(KeyH), hold(KeyH), hold(KeyH)])
	f.first.down(Long) and !f.first.pressed(Long) and f.mapper.held_ns(Long, 5000) == 4000 and one([press(KeyH), idle]).mapper.held_ns(Long, 5000) == 0
}

# A repress between two frames starts the hold again.
expect !one([press(KeyH), press(KeyH)]).first.down(Long)

# Tap: within 300 ns in one frame yes; released a frame (1000 ns) later no.
expect one([tap(KeyT)]).first.pressed(Quick)

expect !one([press(KeyT), idle]).first.down(Quick)

expect !one([press(KeyT)]).first.down(Quick)

expect {
	slow = { ..gameplay, bindings: [Source.bind(Quick, Key(KeyT), Tap(1000))] }
	run([slow], [press(KeyT), idle]).first.pressed(Quick)
}

# Chord: only while the other action is down.
expect !one([press(KeyK)]).first.down(Combo)

expect {
	a = one([{ ..idle, down: [Space, KeyK], pressed: [KeyK] }])
	a.first.down(Combo) and a.first.pressed(Combo) and a.later.down(Combo)
}

# A chord stays down while both are held, with no new press.
expect one([{ ..idle, down: [Space, KeyK], pressed: [KeyK] }, { ..idle, down: [Space, KeyK] }]).first.down(Combo)

# Motion under a chord is in the first step only, as without one.
expect {
	aim = { ..gameplay, bindings: [Source.bind(Jump, Button(Secondary), Down), Source.bind(Look, MouseDelta, Chord(8))] }
	a = run([aim], [{ ..idle, held: [Secondary], clicked: [Secondary], dx: 3 }])
	a.first.axis2(Look) == { x: 3, y: 0 } and a.later.axis2(Look) == { x: 0, y: 0 } and !a.later.down(Look) and !run([aim], [{ ..idle, dx: 3 }]).first.down(Look)
}

# The value is the sum of the bindings after their modifiers; opposite keys cancel.
expect one([hold(ArrowRight)]).first.axis1(Move) == 1 and one([hold(ArrowLeft)]).first.axis1(Move) == -1

expect one([hold(ArrowUp)]).first.axis2(Move) == { x: 0, y: 1 }

expect {
	a = one([{ ..idle, down: [ArrowRight, ArrowLeft] }])
	!a.first.down(Move) and a.first.axis1(Move) == 0
}

# Motion: in the first step only.
expect {
	a = one([{ ..idle, dx: 3, dy: -1 }])
	a.first.axis2(Look) == { x: 6, y: -2 } and a.first.down(Look) and a.later.axis2(Look) == { x: 0, y: 0 } and !a.later.down(Look)
}

# A frame with no step: the merge of the two frames keeps the press and the motion.
expect {
	k = one([{ ..tap(Space), dx: 1 }])
	n = Mapper.eval(k.mapper, [gameplay], controls_of({ ..idle, dx: 2 }), 2000)
	m = Actions.merge(k.first, n.first)
	m.pressed(Jump) and m.released(Jump) and m.down(Jump) and m.axis2(Look) == { x: 6, y: 0 }
}

# A higher context takes its source; off, it takes nothing.
expect {
	a = run([gameplay, menu], [press(Space)])
	a.first.down(Off) and !a.first.down(Jump)
}

expect {
	a = run([gameplay, { ..menu, on: False }], [press(Space)])
	a.first.down(Jump) and !a.first.down(Off)
}

# Nor does it hold its actions.
expect run([{ ..menu, on: False }], [press(Space), hold(Space)]).mapper.held_ns(Off, 5000) == 0

# Of two equal priorities the first in the list wins.
expect {
	low = { ..menu, priority: 1 }
	!run([low, gameplay], [press(Space)]).first.down(Jump) and run([gameplay, low], [press(Space)]).first.down(Jump)
}

# Other sources of the lower context still work.
expect run([gameplay, menu], [press(KeyF)]).first.pressed(Fire)

# A held key is taken by a context that comes on: the action goes up once.
expect {
	a = run([gameplay], [press(Space)])
	b = Mapper.eval(a.mapper, [gameplay, menu], controls_of(hold(Space)), 2000)
	!b.first.down(Jump) and b.first.released(Jump) and b.first.pressed(Off)
}

# A chord binding takes no source away.
expect {
	chord = { ..menu, bindings: [Source.bind(Off, Key(Space), Chord(9))] }
	run([gameplay, chord], [press(Space)]).first.down(Jump)
}

# An index of 64 or above never fires, and reaches no other action (72 is not Jump).
expect {
	a = one([press(KeyZ)])
	!a.first.down(Far) and !a.first.down(Jump) and !a.first.pressed(Jump)
}

expect {
	clicks = { ..gameplay, bindings: [Source.bind(Fire, Button(Primary), Down)] }
	a = run([clicks], [{ ..idle, held: [Primary], clicked: [Primary] }])
	a.first.pressed(Fire) and a.later.down(Fire)
}

expect {
	unbound = { ..gameplay, bindings: [Source.bind(Fire, Unbound, Down)] }
	!run([unbound], [{ ..idle, down: [Space], pressed: [Space] }]).first.down(Fire)
}

# The modifiers.
expect modify({ x: 0.1, y: 0 }, DeadZone(0.2)) == { x: 0, y: 0 } and modify({ x: 0.6, y: 0 }, DeadZone(0.2)).x > 0.49 and modify({ x: 0.6, y: 0 }, DeadZone(0.2)).x < 0.51

# Radial: the length counts, not each axis.
expect modify({ x: 0.15, y: 0.15 }, DeadZone(0.2)).x > 0

expect modify({ x: 1, y: 0 }, DeadZone(0.2)).x == 1

expect modify({ x: -3, y: 2 }, Curve(2)) == { x: -9, y: 4 }

expect modify({ x: 2, y: 3 }, Negate) == { x: -2, y: -3 } and modify({ x: 2, y: 3 }, Swizzle) == { x: 3, y: 2 } and modify({ x: 2, y: 3 }, Scale(3)) == { x: 6, y: 9 }

# Modifiers run in list order.
expect {
	b = { action: Move, source: Key(KeyA), mods: [Scale(3), Swizzle, Negate], trigger: Down }
	value(controls_of(idle), b) == { x: 0, y: -3 }
}

# Listening: no actions, the first press is heard, then actions again.
expect {
	m = Mapper.listen(Mapper.new({}))
	a = Mapper.eval(m, [gameplay], controls_of(idle), 1000)
	b = Mapper.eval(a.mapper, [gameplay], controls_of(press(Space)), 2000)
	c = Mapper.eval(b.mapper, [gameplay], controls_of(press(KeyF)), 3000)
	m.listening() and a.mapper.listening() and a.mapper.heard() == Unbound and !b.mapper.listening() and b.mapper.heard() == Key(Space) and !b.first.down(Jump) and c.first.pressed(Fire)
}

expect Mapper.eval(Mapper.listen(Mapper.new({})), [gameplay], controls_of({ ..idle, clicked: [Middle] }), 1).mapper.heard() == Button(Middle)
