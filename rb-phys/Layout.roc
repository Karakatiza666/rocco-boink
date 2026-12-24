## Sizes of the result layout (in words and bytes), for every backend and the decoder.
##
## A result is a header of 13 words and the sections poses, events, answers and snapshot. The
## header gives the byte offset of each section from the start of the result. A CPU backend
## packs the sections tight. A GPU backend puts each section at a fixed offset that is a
## multiple of `align`, at its capacity (`fixed`).
Layout :: [].{

	## The words of the result header: magic, step (2), epoch, hash (2), the pose, event and
	## answer counts, and the byte offsets of the poses, events, answers and snapshot.
	head_words : U64
	head_words = 13

	## The words of one pose record: the slot, 7 F32 of the pose, and 6 of the velocities.
	pose_words : Bool -> U64
	pose_words = |velocities| if (velocities) 14 else 8

	## The words of one event record: kind, slot a, gen a, slot b, gen b, impulse.
	event_words : U64
	event_words = 6

	## The words of one answer record: ask id, kind, slot, gen, point (3), normal (3).
	answer_words : U64
	answer_words = 10

	## The alignment of a section of a fixed layout.
	align : U64
	align = 256

	up : U64 -> U64
	up = |n| (n + Layout.align - 1) // Layout.align * Layout.align

	## The fixed layout of a result at capacity: the byte offsets and the total size. It has no
	## snapshot section; a backend puts an asked snapshot after `bytes`.
	fixed : { poses : U64, events : U64, answers : U64, velocities : Bool } -> { pose_at : U64, event_at : U64, answer_at : U64, bytes : U64 }
	fixed = |{ poses, events, answers, velocities }| {
		pose_at = Layout.up(Layout.head_words * 4)
		event_at = Layout.up(pose_at + poses * Layout.pose_words(velocities) * 4)
		answer_at = Layout.up(event_at + events * Layout.event_words * 4)
		{ pose_at, event_at, answer_at, bytes: Layout.up(answer_at + answers * Layout.answer_words * 4) }
	}
}

expect Layout.up(0) == 0 and Layout.up(1) == 256 and Layout.up(256) == 256 and Layout.up(257) == 512

expect Layout.fixed({ poses: 10, events: 2, answers: 1, velocities: False }) == { pose_at: 256, event_at: 768, answer_at: 1024, bytes: 1280 }

expect Layout.fixed({ poses: 10, events: 0, answers: 0, velocities: True }) == { pose_at: 256, event_at: 1024, answer_at: 1024, bytes: 1024 }

# Every section starts at a multiple of 256, also when the one before ends off it.
expect {
	l = Layout.fixed({ poses: 7, events: 11, answers: 3, velocities: False })
	l.event_at == 512 and l.answer_at == 1024 and l.bytes == 1280
}
