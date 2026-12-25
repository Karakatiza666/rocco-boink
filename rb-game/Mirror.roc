## Mirrors: a kinematic proxy in a guest world for each body of a home world. Call `update` in
## each step, after the home's gate and before the guest's seal. It adds a proxy when a home
## body is first in the view, places it at the home pose of each view, and removes it with the
## home body. So a proxy is as many steps behind as the home world's latency, and nothing goes
## back to the home world. The list of links has its room from the start.
import cpu.Inline
import phys.Phys
import phys.Sim

Mirror :: { links : List(Mirror.Entry), stamp : U64, count : U64 }.{

	## One home slot. `gen`: of the home body. `seen`: the last `update` that saw it.
	Entry : { on : Bool, gen : U32, guest : Phys.Body, seen : U64 }

	## How a proxy looks in the guest world. `take`: which home bodies get one.
	Rule : { layer : U32, mask : U32, report : Bool, take : Phys.Body, Phys.Shape -> Bool }

	## For a home world of `capacity` bodies (`Config.capacity`).
	new : U32 -> Mirror
	new = |capacity| { links: List.repeat({ on: False, gen: 0, guest: Phys.Body.make(0, 0), seen: 0 }, capacity.to_u64()), stamp: 0, count: 0 }

	## The proxies that live now.
	count : Mirror -> U64
	count = |m| m.count

	## The proxy of a home body.
	proxy : Mirror, Phys.Body -> Try(Phys.Body, [Gone])
	proxy = |m, home|
		match m.links.get(home.slot().to_u64()) {
			Ok(l) => if (l.on and l.gen == home.gen()) Ok(l.guest) else Err(Gone)
			Err(_) => Err(Gone)
		}

	## True when `body` of the guest world is a proxy (for a mirror the other way round).
	is_proxy : Mirror, Phys.Body -> Bool
	is_proxy = |m, body| m.links.fold(False, |found, l| found or (l.on and l.guest == body))

	## The mirrors of a population that takes circles (`rb-particles`): forget the last ones, then
	## one for each home body that `radius` gives a size (`Err` for none). Call it in each step,
	## after the home's gate. No list of links is needed: a removed body is just not there.
	circles : fx, Sim(h), (Phys.Body, Phys.Shape -> Try(F32, [Skip])) -> fx
		where [fx.clear_mirrors : fx -> fx, fx.mirror : fx, Sim(h), Phys.Body, F32 -> fx]
	circles = |fx, home, radius|
		home.fold_bodies(
			fx.clear_mirrors(),
			|acc, body, _|
				match home.shape(body) {
					Ok(shape) =>
						match radius(body, shape) {
							Ok(r) => acc.mirror(home, body, r)
							Err(Skip) => acc
						}
					Err(_) => acc
				},
		)

	## Bring the proxies up to the home's view. A full guest world skips the body; it is tried
	## again in the next step.
	update : Mirror, Sim(h), Sim(g), Mirror.Rule -> (Mirror, Sim(g))
	update = |m, home, guest, rule| Mirror.update_as(m, home, guest, rule, |shape| shape)

	## As `update`, but the proxy of a home body has the shape `proxy_of` gives for its shape: a
	## guest world that holds fewer shapes (a GPU world has no capsules) takes a box for them.
	update_as : Mirror, Sim(h), Sim(g), Mirror.Rule, (Phys.Shape -> Phys.Shape) -> (Mirror, Sim(g))
	update_as = |m, home, guest, rule, proxy_of| {
		{ links, stamp, count: had } = m
		now = stamp + 1
		start = { links, guest, count: had, now }
		done = home.fold_bodies(start, |acc, body, pose| place(acc, home, rule, proxy_of, body, pose))
		swept = sweep(done)
		({ links: swept.links, stamp: now, count: swept.count }, swept.guest)
	}
}

Work(g) : { links : List(Mirror.Entry), guest : Sim(g), count : U64, now : U64 }

# Drive the proxy of one home body, or add it.
place : Work(g), Sim(h), Mirror.Rule, (Phys.Shape -> Phys.Shape), Phys.Body, Phys.Pose -> Work(g)
place = |acc, home, rule, proxy_of, body, pose| {
	{ links, guest, count, now } = acc
	i = body.slot().to_u64()
	old = links.get(i) ?? { on: False, gen: 0, guest: Phys.Body.make(0, 0), seen: 0 }
	if old.on and old.gen == body.gen() {
		{ links: links.set(i, { ..old, seen: now }) ?? [], guest: guest.drive(old.guest, Place(pose)), count, now }
	} else {
		cleared = if (old.on) guest.remove(old.guest) else guest
		had = if (old.on) count - 1 else count
		empty = { ..old, on: False }
		match home.shape(body) {
			Ok(shape) =>
				if (rule.take)(body, shape) {
					(added, got) = cleared.add({ kind: Kinematic, shape: proxy_of(shape), material: 0, layer: rule.layer, mask: rule.mask, report: rule.report, bullet: False, at: pose })
					match got {
						Ok(proxy) => { links: links.set(i, { on: True, gen: body.gen(), guest: proxy, seen: now }) ?? [], guest: added, count: had + 1, now }
						Err(_) => { links: links.set(i, empty) ?? [], guest: added, count: had, now }
					}
				} else {
					{ links: links.set(i, empty) ?? [], guest: cleared, count: had, now }
				}
			Err(_) => { links: links.set(i, empty) ?? [], guest: cleared, count: had, now }
		}
	}
}

# Remove the proxies whose home body this update did not see.
sweep : Work(g) -> Work(g)
sweep = |work| sweep_from(work, 0)

sweep_from : Work(g), U64 -> Work(g)
sweep_from = |work, i| {
	{ links, guest, count, now } = work
	match links.get(i) {
		Err(_) => { links, guest, count, now }
		Ok(l) =>
			if l.on and l.seen != now {
				sweep_from({ links: links.set(i, { ..l, on: False }) ?? [], guest: guest.remove(l.guest), count: count - 1, now }, i + 1)
			} else {
				sweep_from({ links, guest, count, now }, i + 1)
			}
	}
}

# Tests.

ball : F32 -> Phys.Spec
ball = |x| { kind: Static, shape: Sphere({ r: 0.5 }), material: 0, layer: 1, mask: 1, report: False, bullet: False, at: { ..Phys.identity, x } }

world : U32 -> Sim(Inline)
world = |n| Sim.start(Phys.config(n), Inline.new([])) ?? crash "refused"

step : Sim(Inline) -> Sim(Inline)
step = |s| {
	(s1, _) = s.turn(Vsync).take({}).gate()
	(s2, _) = s1.seal({})
	s2.take({})
}

all : Mirror.Rule
all = { layer: 2, mask: 4, report: True, take: |_, _| True }

home_with : List(F32) -> Sim(Inline)
home_with = |xs| step(xs.fold(world(8), |s, x| s.add(ball(x)).0))

# The view of the home world at step 2 is that of step 1.
viewed : Sim(Inline) -> Sim(Inline)
viewed = |s| {
	(s1, _) = s.turn(Vsync).take({}).gate()
	s1
}

# One proxy for each body in the view, at its pose.
expect {
	home = viewed(home_with([1, 3]))
	(m, guest) = Mirror.new(8).update(home, world(8), all)
	stepped = viewed(step(guest))
	proxy = m.proxy(Phys.Body.make(1, 0)) ?? Phys.Body.make(9, 9)
	m.count() == 2 and proxy == Phys.Body.make(1, 0) and (stepped.pose(proxy) ?? Phys.identity).x == 3
		and m.is_proxy(proxy) and !m.is_proxy(Phys.Body.make(7, 0)) and m.proxy(Phys.Body.make(2, 0)) == Err(Gone)
}

# The proxy follows, and goes with its home body.
expect {
	home = viewed(home_with([1, 3]))
	(m1, g1) = Mirror.new(8).update(home, world(8), all)
	moved = viewed(step(home.drive(Phys.Body.make(0, 0), Place({ ..Phys.identity, x: 5 }))))
	(m2, g2) = m1.update(moved, step(g1), all)
	at = (viewed(step(g2)).pose(Phys.Body.make(0, 0)) ?? Phys.identity).x
	(m3, g3) = m2.update(moved.remove(Phys.Body.make(0, 0)), g2, all)
	at == 5 and m2.count() == 2 and m3.count() == 1 and g3.pose(Phys.Body.make(0, 0)) == Err(Gone) and g3.pose(Phys.Body.make(1, 0)) != Err(Gone)
}

# A reused home slot gets a new proxy and the old one goes.
expect {
	home = viewed(home_with([1]))
	(m1, g1) = Mirror.new(8).update(home, world(8), all)
	(again, _) = home.remove(Phys.Body.make(0, 0)).add(ball(2))
	next = viewed(step(again))
	(m2, g2) = m1.update(next, step(g1), all)
	m2.count() == 1 and m2.proxy(Phys.Body.make(0, 1)).is_ok() and m2.proxy(Phys.Body.make(0, 0)) == Err(Gone) and g2.pose(Phys.Body.make(0, 0)) == Err(Gone)
}

# `take` chooses; a full guest world skips the body and tries again.
expect {
	home = viewed(home_with([1, 3]))
	picked = { ..all, take: |b, _| b.slot() == 1 }
	(m1, _) = Mirror.new(8).update(home, world(8), picked)
	(m2, g2) = Mirror.new(8).update(home, world(1), all)
	(m3, _) = m2.update(home, g2, all)
	m1.count() == 1 and m1.proxy(Phys.Body.make(1, 0)).is_ok() and m2.count() == 1 and m3.count() == 1
}

# `update_as` gives the proxy the mapped shape.
expect {
	home = viewed(home_with([1]))
	cube : Phys.Shape -> Phys.Shape
	cube = |_| Box({ hx: 0.5, hy: 0.5, hz: 0.5 })
	(m, guest) = Mirror.new(8).update_as(home, world(8), all, cube)
	proxy = m.proxy(Phys.Body.make(0, 0)) ?? Phys.Body.make(9, 9)
	m.count() == 1 and guest.shape(proxy) == Ok(Box({ hx: 0.5, hy: 0.5, hz: 0.5 }))
}

Spots := { seen : List((U32, F32)) }.{
	clear_mirrors : Spots -> Spots
	clear_mirrors = |_| { seen: [] }

	mirror : Spots, Sim(Inline), Phys.Body, F32 -> Spots
	mirror = |s, home, body, r| { seen: s.seen.append((body.slot(), r + (home.pose(body) ?? Phys.identity).x)) }
}

# Circles: the old ones go, one for each body with a radius.
expect {
	home = viewed(home_with([1, 3]))
	old : Spots
	old = { seen: [(9, 9)] }
	picked = Mirror.circles(old, home, |b, _| if (b.slot() == 1) Ok(0.5) else Err(Skip))
	both = Mirror.circles(
		old,
		home,
		|_, shape| match shape {
			Sphere(s) => Ok(s.r)
			_ => Err(Skip)
		},
	)
	picked.seen == [(1, 3.5)] and both.seen == [(0, 1.5), (1, 3.5)]
}
