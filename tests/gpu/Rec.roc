import rbgpu.Cpu
import rbgpu.Rg

## The recording pen of the GPU twin check and the JSON of one case.
##
## `Rec` runs each record on the CPU executor and keeps it, so one run of a graph gives the
## command stream and the buffers that the GPU must reach with it.
Rec :: { cpu : Cpu, out : List(Str), wid : U64, woff : U64, wleft : U64, wbytes : List(U8) }.{
	new : Cpu -> Rec
	new = |cpu| { cpu, out: [], wid: 0, woff: 0, wleft: 0, wbytes: [] }

	cleared : Rec -> Rec
	cleared = |t| {
		{ cpu, out, wid, woff, wleft, wbytes } = t
		{ cpu, out: out.clear(), wid, woff, wleft, wbytes }
	}

	with_cpu : Rec, Cpu -> Rec
	with_cpu = |t, c| {
		{ cpu: _, out, wid, woff, wleft, wbytes } = t
		{ cpu: c, out, wid, woff, wleft, wbytes }
	}

	write_header : Rec, Cpu.Buf, U64, U32 -> Rec
	write_header = |t, buf, offset, count| {
		{ cpu, out, wid: _, woff: _, wleft: _, wbytes } = t
		{ cpu: cpu.write_header(buf, offset, count), out, wid: buf.id, woff: offset, wleft: count.to_u64(), wbytes: wbytes.clear() }
	}

	u32 : Rec, U32 -> Rec
	u32 = |t, w| {
		{ cpu, out, wid, woff, wleft, wbytes } = t
		b = wbytes.append(w.to_u8_wrap()).append(w.shr_zf_wrap(8).to_u8_wrap()).append(w.shr_zf_wrap(16).to_u8_wrap()).append(w.shr_zf_wrap(24).to_u8_wrap())
		left = if (wleft >= 4) wleft - 4 else 0
		out2 = if (left == 0) out.append("[\"write\",${wid.to_str()},${woff.to_str()},\"${hex(b)}\"]") else out
		{ cpu: cpu.u32(w), out: out2, wid, woff, wleft: left, wbytes: b }
	}

	f32 : Rec, F32 -> Rec
	f32 = |t, x| t.u32(x.to_bits())

	dispatch_groups : Rec, U32, { x : U32, y : U32, z : U32 }, U32 -> Rec
	dispatch_groups = |t, pipe, g, n| {
		{ cpu, out, wid, woff, wleft, wbytes } = t
		{ cpu: cpu.dispatch_groups(pipe, g, n), out: out.append("[\"dispatch\",${pipe.to_str()},${g.x.to_str()},${g.y.to_str()},${g.z.to_str()}]"), wid, woff, wleft, wbytes }
	}

	bind_at : Rec, U64, U64, U64 -> Rec
	bind_at = |t, id, offset, size| {
		{ cpu, out, wid, woff, wleft, wbytes } = t
		{ cpu: cpu.bind_at(id, offset, size), out: out.append("[\"bind\",${id.to_str()},${offset.to_str()},${size.to_str()}]"), wid, woff, wleft, wbytes }
	}

	copy_buffer : Rec, Cpu.Buf, U64, Cpu.Buf, U64, U64 -> Rec
	copy_buffer = |t, s, so, d, to, n| {
		{ cpu, out, wid, woff, wleft, wbytes } = t
		{ cpu: cpu.copy_buffer(s, so, d, to, n), out: out.append("[\"copy\",${s.id.to_str()},${so.to_str()},${d.id.to_str()},${to.to_str()},${n.to_str()}]"), wid, woff, wleft, wbytes }
	}

	clear_buffer : Rec, Cpu.Buf, U64, U64 -> Rec
	clear_buffer = |t, b, o, n| {
		{ cpu, out, wid, woff, wleft, wbytes } = t
		{ cpu: cpu.clear_buffer(b, o, n), out: out.append("[\"clear\",${b.id.to_str()},${o.to_str()},${n.to_str()}]"), wid, woff, wleft, wbytes }
	}

	read_buffer : Rec, Cpu.Buf, U64, U32, { tag : U32, stamp : U64 } -> Rec
	read_buffer = |t, b, o, n, r| {
		{ cpu, out, wid, woff, wleft, wbytes } = t
		{ cpu: cpu.read_buffer(b, o, n, r), out, wid, woff, wleft, wbytes }
	}

	executor : Rec -> Cpu
	executor = |t| t.cpu

	## The commands since `cleared`, and the bytes of the buffers in `ids` as they are now.
	frame : Rec, List(U64) -> Str
	frame = |t, ids| "{\"commands\":[${Str.join_with(t.out, ",")}],\"expect\":${Rec.contents(t.cpu, ids)}}"

	## `frame` with more records before those of the pen.
	frame_after : Rec, List(Str), List(U64) -> Str
	frame_after = |t, before, ids| "{\"commands\":[${Str.join_with(before.concat(t.out), ",")}],\"expect\":${Rec.contents(t.cpu, ids)}}"

	## The bytes of the buffers in `ids`, as a JSON object from id to hex.
	contents : Cpu, List(U64) -> Str
	contents = |cpu, ids| "{${Str.join_with(ids.map(|id| "\"${id.to_str()}\":\"${hex(cpu.bytes_at(id))}\""), ",")}}"

	## The buffers in `ids` with their bytes, which the replay starts from.
	filled : Cpu, List(U64) -> List(Str)
	filled = |cpu, ids| ids.map(|id| "{\"id\":${id.to_str()},\"init\":\"${hex(cpu.bytes_at(id))}\"}")

	## The buffers in `ids` with their sizes only: the replay starts from zero bytes.
	zeroed : Cpu, List(U64) -> List(Str)
	zeroed = |cpu, ids| ids.map(|id| "{\"id\":${id.to_str()},\"size\":${cpu.bytes_at(id).len().to_str()}}")

	## One case as the line that run.mjs reads. `extra`: more JSON members, each with its comma.
	case : { name : Str, faults : U64, kernels : List(Rg.Kernel), buffers : List(Str), frames : List(Str), extra : Str } -> Str
	case = |c| "CASE {\"name\":\"${c.name}\",\"faults\":${c.faults.to_str()},\"buffers\":[${Str.join_with(c.buffers, ",")}],\"kernels\":[${Str.join_with(c.kernels.map(kernel_json), ",")}],\"frames\":[${Str.join_with(c.frames, ",")}]${c.extra}}"

	## A JSON string body.
	esc : Str -> Str
	esc = |s| s.replace_each("\\", "\\\\").replace_each("\"", "\\\"").replace_each("\n", "\\n").replace_each("\t", "\\t")

	hex : List(U8) -> Str
	hex = |bytes| Str.from_utf8_lossy(bytes.fold(List.with_capacity(2 * bytes.len()), |o, b| o.append(digit(b // 16)).append(digit(b % 16))))
}

digit : U8 -> U8
digit = |n| if (n < 10) 48 + n else 87 + n

kernel_json : Rg.Kernel -> Str
kernel_json = |k| "{\"entry\":\"${k.gpu.entry}\",\"source\":\"${Rec.esc(k.gpu.source)}\",\"slots\":[${Str.join_with(k.gpu.bindings.map(|b| b.slot.to_str()), ",")}]}"
