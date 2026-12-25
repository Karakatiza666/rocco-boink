## A loopback channel: messages in send order, each with the frame at which it arrives. It
## stands for the network between two peers in one page. The ring has its room from the start,
## so a send and a receive write in place. A send to a full ring drops the message and counts it.
Net(m) :: { items : List(Net.Item(m)), head : U64, count : U64, dropped : U64, sent : U64 }.{

	## One message and the frame at which it arrives.
	Item(m) : { at : U64, msg : m }

	## A ring of `capacity` messages; `filler` fills the free places.
	new : U64, m -> Net(m)
	new = |capacity, filler| { items: List.repeat({ at: 0, msg: filler }, capacity.max(1)), head: 0, count: 0, dropped: 0, sent: 0 }

	## Send `msg` that arrives at frame `at`. In send order: a later message waits for an
	## earlier one.
	send : Net(m), U64, m -> Net(m)
	send = |net, at, msg| {
		{ items, head, count, dropped, sent } = net
		cap = items.len()
		if count >= cap {
			{ items, head, count, dropped: dropped + 1, sent: sent + 1 }
		} else {
			{ items: items.set((head + count) % cap, { at, msg }) ?? [], head, count: count + 1, dropped, sent: sent + 1 }
		}
	}

	## The next message that has arrived at frame `now`, else `filler` and False.
	recv : Net(m), U64, m -> (Net(m), m, Bool)
	recv = |net, now, filler| {
		{ items, head, count, dropped, sent } = net
		item = items.get(head) ?? { at: 0, msg: filler }
		if count > 0 and item.at <= now {
			({ items, head: (head + 1) % items.len(), count: count - 1, dropped, sent }, item.msg, True)
		} else {
			({ items, head, count, dropped, sent }, filler, False)
		}
	}

	## Messages on the way.
	len : Net(m) -> U64
	len = |net| net.count

	## Messages dropped by a full ring.
	drops : Net(m) -> U64
	drops = |net| net.dropped

	## Messages sent, dropped ones too.
	sends : Net(m) -> U64
	sends = |net| net.sent
}

# Tests.

expect {
	n = Net.new(4, 0.U64).send(3, 7).send(5, 8)
	(n1, a, got_a) = n.recv(2, 0)
	(n2, b, got_b) = n1.recv(3, 0)
	(n3, c, got_c) = n2.recv(4, 0)
	(n4, d, got_d) = n3.recv(5, 0)
	!got_a and a == 0 and got_b and b == 7 and !got_c and c == 0 and got_d and d == 8 and n4.len() == 0 and n.len() == 2
}

# In order: a message that is due waits behind an earlier one that is not.
expect {
	n = Net.new(4, 0.U64).send(9, 1).send(2, 2)
	(n1, _, early) = n.recv(5, 0)
	(n2, a, _) = n1.recv(9, 0)
	(_, b, got) = n2.recv(9, 0)
	!early and a == 1 and b == 2 and got
}

# A full ring drops the message; the ring wraps.
expect {
	n = Net.new(2, 0.U64).send(1, 1).send(1, 2).send(1, 3)
	(n1, a, _) = n.recv(1, 0)
	n2 = n1.send(1, 4)
	(n3, b, _) = n2.recv(1, 0)
	(_, c, _) = n3.recv(1, 0)
	n.drops() == 1 and n.sends() == 3 and a == 1 and b == 2 and c == 4
}
