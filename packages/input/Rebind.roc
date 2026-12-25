import Source

## The edits of a rebinding form on the contexts of the model, and their saved text. The form
## calls `Mapper.listen`, reads `Mapper.heard`, shows `conflicts` and writes `rebind`. A task
## keeps `to_text` in `Storage` and gives it back to `from_text` at the next start.
Rebind :: [].{

	## The actions, other than `action`, that use `source` in the context `name`. Contexts are
	## not in conflict with each other: the higher one takes the source.
	conflicts : List(Source.Context(a)), Str, a, Source.Source -> List(a) where [a.index : a -> U64]
	conflicts = |contexts, name, action, source|
		contexts.fold(
			[],
			|found, context|
				if context.name == name and source != Unbound {
					context.bindings.fold(found, |acc, b| if (b.source == source and b.action.index() != action.index() and !acc.any(|x| x.index() == b.action.index())) acc.append(b.action) else acc)
				} else {
					found
				},
		)

	## In the context `name`, give the bindings of `action` with the source `old` the source
	## `new`. `Unbound` removes the binding and keeps its place in the saved text.
	rebind : List(Source.Context(a)), Str, a, Source.Source, Source.Source -> List(Source.Context(a)) where [a.index : a -> U64]
	rebind = |contexts, name, action, old, new|
		contexts.map(
			|context|
				if context.name == name {
					{ ..context, bindings: context.bindings.map(|b| if (b.action.index() == action.index() and b.source == old) { ..b, source: new } else b) }
				} else {
					context
				},
		)

	## One line a binding: context, action, source, modifiers, trigger, with tabs between.
	## `names` gives each action its saved name; a binding of an action with none is left out.
	to_text : List(Source.Context(a)), List((Str, a)) -> Str where [a.index : a -> U64]
	to_text = |contexts, names|
		contexts.fold(
			"",
			|text, context|
				context.bindings.fold(
					text,
					|acc, b|
						match name_of(names, b.action) {
							Ok(action) => {
								mods = Str.join_with(b.mods.map(mod_text), ",")
								trigger = trigger_text(b.trigger, names)
								"${acc}${context.name}\t${action}\t${Source.name(b.source)}\t${mods}\t${trigger}\n"
							}
							Err(NotFound) => acc
						},
				),
		)

	## `defaults` with the saved bindings. For each context and action that the text names, its
	## lines take the place of the default bindings; the others keep theirs (new actions of a
	## new version). A line that does not read is skipped.
	from_text : List(Source.Context(a)), List((Str, a)), Str -> List(Source.Context(a)) where [a.index : a -> U64]
	from_text = |defaults, names, text| {
		lines = text.split_on("\n")
		defaults.map(
			|context| {
				saved = lines.fold([], |found, line| read_line(found, context.name, names, line))
				kept = context.bindings.keep_if(|b| !saved.any(|s| s.action.index() == b.action.index()))
				{ ..context, bindings: kept.concat(saved) }
			},
		)
	}
}

name_of : List((Str, a)), a -> Try(Str, [NotFound]) where [a.index : a -> U64]
name_of = |names, action|
	names.fold(Err(NotFound), |found, (n, a)| if (a.index() == action.index()) Ok(n) else found)

action_of : List((Str, a)), Str -> Try(a, [NotFound])
action_of = |names, text|
	names.fold(Err(NotFound), |found, (n, a)| if (n == text) Ok(a) else found)

mod_text : Source.Mod -> Str
mod_text = |m|
	match m {
		DeadZone(r) => "DeadZone:${r.to_str()}"
		Negate => "Negate"
		Swizzle => "Swizzle"
		Scale(k) => "Scale:${k.to_str()}"
		Curve(e) => "Curve:${e.to_str()}"
	}

read_mod : Str -> Try(Source.Mod, [NotFound])
read_mod = |text|
	match text.split_on(":") {
		["Negate"] => Ok(Negate)
		["Swizzle"] => Ok(Swizzle)
		["DeadZone", n] => number(n).map_ok(|r| DeadZone(r))
		["Scale", n] => number(n).map_ok(|k| Scale(k))
		["Curve", n] => number(n).map_ok(|e| Curve(e))
		_ => Err(NotFound)
	}

number : Str -> Try(F32, [NotFound])
number = |text|
	match F32.from_str(text) {
		Ok(n) => Ok(n)
		Err(_) => Err(NotFound)
	}

count : Str -> Try(U64, [NotFound])
count = |text|
	match U64.from_str(text) {
		Ok(n) => Ok(n)
		Err(_) => Err(NotFound)
	}

# A chord names its action; its index is found through `names` at the read.
trigger_text : Source.Trigger, List((Str, a)) -> Str where [a.index : a -> U64]
trigger_text = |t, names|
	match t {
		Down => "Down"
		Pressed => "Pressed"
		Released => "Released"
		Hold(ns) => "Hold:${ns.to_str()}"
		Tap(ns) => "Tap:${ns.to_str()}"
		Chord(i) => "Chord:${names.fold("", |found, (n, a)| if (a.index() == i) n else found)}"
	}

read_trigger : Str, List((Str, a)) -> Try(Source.Trigger, [NotFound]) where [a.index : a -> U64]
read_trigger = |text, names|
	match text.split_on(":") {
		["Down"] => Ok(Down)
		["Pressed"] => Ok(Pressed)
		["Released"] => Ok(Released)
		["Hold", n] => count(n).map_ok(|ns| Hold(ns))
		["Tap", n] => count(n).map_ok(|ns| Tap(ns))
		["Chord", n] => action_of(names, n).map_ok(|a| Chord(a.index()))
		_ => Err(NotFound)
	}

# The binding of `line` appended to `found`, when the line is of this context and reads.
read_line : List(Source.Binding(a)), Str, List((Str, a)), Str -> List(Source.Binding(a)) where [a.index : a -> U64]
read_line = |found, context, names, line|
	match line.split_on("\t") {
		[of, action_text, source_text, mods_text, trigger_name] => {
			parts = mods_text.split_on(",").keep_if(|p| p != "")
			mods = parts.fold(
				[],
				|acc, p| match read_mod(p) {
					Ok(m) => acc.append(m)
					Err(NotFound) => acc
				},
			)
			match (action_of(names, action_text), Source.parse(source_text), read_trigger(trigger_name, names)) {
				(Ok(action), Ok(source), Ok(trigger)) =>
					if of == context and mods.len() == parts.len() {
						found.append({ action, source, mods, trigger })
					} else {
						found
					}
				_ => found
			}
		}
		_ => found
	}

# ------------------------------------------------------------ tests

Act := [Jump, Fire, Move].{
	index : Act -> U64
	index = |a|
		match a {
			Jump => 8
			Fire => 9
			Move => 0
		}

	is_eq : Act, Act -> Bool
	is_eq = |a, b| a.index() == b.index()
}

saved_names : List((Str, Act))
saved_names = [("Jump", Jump), ("Fire", Fire), ("Move", Move)]

gameplay : Source.Context(Act)
gameplay = {
	name: "gameplay",
	priority: 0,
	on: True,
	bindings: [
		Source.bind(Jump, Key(Space), Down),
		Source.bind(Fire, Button(Primary), Chord(8)),
		{ action: Move, source: Key(KeyA), mods: [Negate, Scale(2), DeadZone(0.5), Curve(2), Swizzle], trigger: Down },
		Source.bind(Move, Key(KeyD), Hold(300)),
		Source.bind(Jump, Key(KeyJ), Tap(200)),
		Source.bind(Fire, Key(KeyF), Released),
		Source.bind(Fire, Key(KeyG), Pressed),
	],
}

menu : Source.Context(Act)
menu = { name: "menu", priority: 1, on: False, bindings: [Source.bind(Fire, Key(Space), Down)] }

all : List(Source.Context(Act))
all = [gameplay, menu]

# A source of another action in the same context is a conflict.
expect Rebind.conflicts(all, "gameplay", Fire, Key(Space)) == [Jump]

# The same action is none, another context is none, and Unbound is none.
expect Rebind.conflicts(all, "gameplay", Jump, Key(Space)) == []

expect Rebind.conflicts(all, "menu", Fire, Key(Space)) == []

expect Rebind.conflicts(all, "menu", Jump, Key(Space)) == [Fire]

expect {
	unbound = Rebind.rebind(all, "gameplay", Jump, Key(Space), Unbound)
	Rebind.conflicts(unbound, "gameplay", Fire, Unbound) == []
}

# Each action once.
expect {
	two = [{ ..gameplay, bindings: [Source.bind(Jump, Key(KeyA), Down), Source.bind(Jump, Key(KeyA), Tap(1)), Source.bind(Move, Key(KeyA), Down)] }]
	Rebind.conflicts(two, "gameplay", Fire, Key(KeyA)) == [Jump, Move]
}

# Rebind changes that action's binding with that source, in that context only.
expect {
	new = Rebind.rebind(all, "gameplay", Jump, Key(Space), Key(Enter))
	new.map(|c| c.bindings.map(|b| b.source)) == [
		[Key(Enter), Button(Primary), Key(KeyA), Key(KeyD), Key(KeyJ), Key(KeyF), Key(KeyG)],
		[Key(Space)],
	]
}

# Another action with the same source keeps it.
expect Rebind.rebind(all, "menu", Jump, Key(Space), Key(Enter)) == all

# The saved text reads back to the same contexts, with every trigger and modifier.
expect Rebind.from_text(all, saved_names, Rebind.to_text(all, saved_names)) == all

expect Rebind.to_text([menu], saved_names) == "menu\tFire\tSpace\t\tDown\n"

# Saved bindings take the place of the defaults of their action only, in their context only.
expect {
	loaded = Rebind.from_text(all, saved_names, "gameplay\tJump\tEnter\t\tDown\n")
	loaded.map(|c| c.bindings.map(|b| b.source)) == [
		[Button(Primary), Key(KeyA), Key(KeyD), Key(KeyF), Key(KeyG), Key(Enter)],
		[Key(Space)],
	]
}

# A removed binding stays removed.
expect {
	removed = Rebind.rebind(all, "menu", Fire, Key(Space), Unbound)
	Rebind.from_text(all, saved_names, Rebind.to_text(removed, saved_names)) == removed
}

# Lines that do not read are skipped.
expect {
	bad = "gameplay\tFly\tSpace\t\tDown\ngameplay\tJump\tHyper\t\tDown\ngameplay\tJump\tSpace\tWarp\tDown\ngameplay\tJump\tSpace\t\tSoon\nshort\n\n"
	Rebind.from_text(all, saved_names, bad) == all
}

# An action with no saved name is not written.
expect Rebind.to_text([menu], [("Jump", Jump)]) == ""
