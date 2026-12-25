## For the tests of `Port` only, not exposed: a command list that keeps its posts, and mail
## with the answers at byte offsets of one list, as `core.Frame.Arrivals` has them.
import phys.Wire

Fake :: [].{

	## One answer in flight: it arrives in turn `due`.
	Sent : { due : U64, tag : U32, stamp : U64, status : U32, bytes : List(U8) }

	Pen :: { list : List({ port : U32, stamp : U64, bytes : List(U8) }) }.{
		new : {} -> Fake.Pen
		new = |{}| { list: [] }

		post : Fake.Pen, U32, U64, List(U8) -> Fake.Pen
		post = |p, port, stamp, bytes| { list: p.list.append({ port, stamp, bytes }) }

		posts : Fake.Pen -> List({ port : U32, stamp : U64, bytes : List(U8) })
		posts = |p| p.list
	}

	Mail :: { records : List({ tag : U32, stamp : U64, frame : U64, status : U32, at : U64, len : U32 }), data : List(U8) }.{

		## Each answer has 32 bytes before it, so an offset that is wrong reads them.
		new : List(Fake.Sent) -> Fake.Mail
		new = |sent| {
			var $records = []
			var $data = []
			for s in sent {
				$data = $data.concat(List.repeat(0xEE, 32))
				$records = $records.append({ tag: s.tag, stamp: s.stamp, frame: 1, status: s.status, at: $data.len(), len: s.bytes.len().to_u32_wrap() })
				$data = $data.concat(s.bytes)
			}
			{ records: $records, data: $data }
		}

		fold : Fake.Mail, a, (a, { tag : U32, stamp : U64, frame : U64, status : U32, at : U64, len : U32 } -> a) -> a
		fold = |m, init, f| m.records.fold(init, f)

		u32_at : Fake.Mail, U64 -> U32
		u32_at = |m, at| Wire.word_at(m.data, at)
	}
}
