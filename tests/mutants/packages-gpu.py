# Mutants of the package packages/gpu: each edit must make an expect of it fail (or crash it).
# Run by tests/mutants.py, which reads PACKAGE and MUTANTS. An entry is (name, file, old, new);
# old must occur exactly once in the file.
PACKAGE = "packages/gpu"

MUTANTS = [
    # Rg.roc: the walk
    ("a pass that writes Next does not flip", "Rg.roc", "$flips = $flips.bitwise_or(bit)", "$flips = $flips"),
    ("the parity is not kept", "Rg.roc", "$parity = $parity.bitwise_xor(plan.flips)", "$parity = $parity"),
    ("Cur binds the other buffer", "Rg.roc", "if (flipped) w.b else w.a", "if (flipped) w.a else w.b\n\t} else if Bool.False {\n\t\tw.a"),
    ("Next binds the Cur buffer", "Rg.roc", "if (flipped) w.a else w.b", "if (flipped) w.b else w.a"),
    ("the event count is not cleared", "Rg.roc", "Ok(buf) => $pen.clear_buffer(buf, 0, 4)", "Ok(_) => $pen"),
    ("a read takes the Cur of the last step", "Rg.roc", "src = if (x.side == cur_side and $parity.bitwise_and(x.bit) != 0) x.b else x.a", "src = if (x.side == cur_side and store.parity.bitwise_and(x.bit) != 0) x.b else x.a"),
    ("sections are not aligned to 256", "Rg.roc", "up256 = |n| (n + 255) // 256 * 256", "up256 = |n| n"),
    ("the stamp is the next step", "Rg.roc", "{ tag: spec.tag, stamp })", "{ tag: spec.tag, stamp: stamp + 1 })"),
    ("the step is not asked", "Rg.roc", "next: stamp + 1, late: late2, area, dropped }, $pen)", "next: stamp + 1, late, area, dropped }, $pen)"),
    ("Count window is the items window", "Rg.roc", "Count(_) => (0, 4)", "Count(_) => (256, 4)"),
    ("Items window at offset 0", "Rg.roc", "_ => (256, ev.cap.to_u64() * ev.stride.to_u64())", "_ => (0, ev.cap.to_u64() * ev.stride.to_u64())"),
    ("event buffers ignore the params buffer", "Rg.roc", "params_buf + (if (spec.params_windows > 0) 1 else 0) + e.to_u64()", "params_buf + e.to_u64()"),
    ("a doubled stream counts one buffer", "Rg.roc", "n + (if (s.doubled) 2 else 1)", "n + 1"),
    ("put writes the other buffer", "Rg.roc", "Ok(s) => if (s.doubled and store.parity.bitwise_and((1.U64).shl_wrap(i.to_u8_wrap())) != 0) s.b else s.a", "Ok(s) => if (s.doubled) s.a else s.a"),
    ("put at the slot, not its byte", "Rg.roc", "pen.write_header(buf, first.to_u64() * s.stride,", "pen.write_header(buf, first.to_u64(),"),
    ("params is not cut to 256", "Rg.roc", "count.min(256))", "count)"),
    # Rg.roc: the answers
    ("take takes every tag", "Rg.roc", "if a.tag != spec.tag {", "if Bool.False {"),
    ("a short record is read", "Rg.roc", "a.len.to_u64() != out_size) 0 else a.status", "Bool.False) 0 else a.status"),
    ("answers go to area 0", "Rg.roc", "area, slot * out_size), dropped }", "area, 0), dropped }"),
    ("no Overflow view", "Rg.roc", "if count.to_u64() > sec.cap {", "if Bool.False {"),
    ("overflow gives all items", "Rg.roc", "n = if (count.to_u64() > sec.cap) sec.cap else count.to_u64()", "n = count.to_u64()"),
    ("items start at byte 0", "Rg.roc", "at: base + 256 + $i * sec.stride", "at: base + $i * sec.stride"),
    ("can_run of a store with no reads", "Rg.roc", "can_run = |store| store.sections.is_empty() or store.late.can_run(store.next)", "can_run = |store| store.late.can_run(store.next)"),
    # Rg.roc: slots
    ("spawn takes a live slot", "Rg.roc", "(store.live.get($i) ?? 1) != 0 {", "Bool.False {"),
    ("remove keeps the low mark", "Rg.roc", "low: if (i < low) i else low,", "low,"),
    ("spawn keeps the generation", "Rg.roc", "gen = (gens.get(i) ?? 0) + 1", "gen = (gens.get(i) ?? 0) + 1 - (if (i == 1) 1 else 0)"),
    # Rg.roc: the checks
    ("no binding limit", "Rg.roc", "if pass.binds.len() > limits.storage_buffers.to_u64() {", "if Bool.False {"),
    ("no binding count", "Rg.roc", "if pass.binds.len() != bindings.len() {", "if Bool.False {"),
    ("no workgroup limit", "Rg.roc", "if g.x > limits.workgroups or g.y", "if g.y"),
    ("Next may be read only", "Rg.roc", "if w.side == next_side and !writes {", "if Bool.False {"),
    ("a Surface binding passes", "Rg.roc", "Surface => return Err(Access(p, $j))", "Surface => Bool.False"),
    ("no window offset rule", "Rg.roc", "if w.offset % limits.storage_offset.to_u64() != 0 or", "if"),
    ("no window stride rule", "Rg.roc", " or (binding.stride != 0 and w.size % binding.stride.to_u64() != 0)", ""),
    ("no usage scope rule", "Rg.roc", "if key == w.key and other != writes {", "if Bool.False {"),
    ("Cur and Next are one buffer", "Rg.roc", "key: 4 * i.to_u64() + (if (side == next_side) 1 else 0)", "key: 4 * i.to_u64()"),
    ("Cur on a stream that is not doubled", "Rg.roc", "} else if !stream(i).doubled {", "} else if Bool.False {"),
    ("Fixed on a doubled stream", "Rg.roc", "} else if stream(i).doubled {", "} else if Bool.False {"),
    ("no workgroup check", "Rg.roc", "if wg == 0 or wg > limits.invocations {", "if wg == 0 {"),
    ("no readback limit", "Rg.roc", "answer_size(spec) * spec.max_steps.to_u64() > limits.readback_bytes or", "Bool.False or"),
    ("a read of Next passes", "Rg.roc", "Next(_) => Err(ReadNext(r))", "Next(i) => Ok((i, Bool.True))"),
    ("a read of a role of the other kind", "Rg.roc", "if s.doubled != doubled {", "if Bool.False {"),
    ("sorted Append under its cap is Device", "Rg.roc", "AppendSorted => if (spec.cap >= capacity) Device else Loose", "AppendSorted => Device"),
    # Cpu.roc
    ("a part word writes 4 bytes", "Cpu.roc", "n = if (cpu.write_left < 4) cpu.write_left else 4", "n = 4"),
    ("a dispatch runs before its last entry", "Cpu.roc", "if (c.entries.len() == c.want) c.run() else c", "c.run()"),
    ("read windows are written back", "Cpu.roc", "if k.writes.get($i) ?? Bool.False {", "if Bool.True {"),
    ("clear of 0 bytes clears nothing", "Cpu.roc", "n = if (count == 0 and offset <= len) len - offset else count", "n = count"),
    ("overlapping copies pass", "Cpu.roc", "overlap = source.id == target.id and", "overlap = Bool.False and"),
    ("a readback length without its header", "Cpu.roc", "put_word($out, (8 + words).to_u32_wrap())", "put_word($out, words.to_u32_wrap())"),
    ("the frame does not go up", "Cpu.roc", "readbacks: [1, 0, 0, 0], frame: c.frame + 1 }", "readbacks: [1, 0, 0, 0], frame: c.frame }"),
    ("a range past the end passes", "Cpu.roc", "or offset + count > len {", "{"),
    ("a broken record is read", "Cpu.roc", "if size < 32 or $at + size > b.len()", "if $at + size > b.len()"),
    # Words.roc
    ("each runs one workgroup", "Words.roc", "width = groups.x * workgroup", "width = workgroup"),
]
