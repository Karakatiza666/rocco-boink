# Mutants of the packages: each edit must make an expect of its package fail (or crash it).
# Run: python3 -I tests/mutants.py [--roc PATH] [--jobs N] [--only PACKAGE]
# Exits 1 when a mutant survives, does not apply or does not compile.
import os, re, shutil, subprocess, sys, tempfile, time
from concurrent.futures import ThreadPoolExecutor

# One list per package. An entry is (name, file, old, new); old must occur exactly once in the file.
MUTANTS = {}

MUTANTS["rb-core"] = [
    ("latency 0 is accepted", "Late.roc", "if lag == 0 {", "if Bool.False {"),
    ("Fixed: too few areas", "Late.roc", "base = lag.to_u64() + 2 + max_steps.to_u64()", "base = lag.to_u64() + max_steps.to_u64()"),
    ("WhenReady: the areas of Fixed", "Late.roc", "if (ring > base) ring else base", "base"),
    ("Fixed: one step less than k", "Late.roc", "if (m > lag) m - lag else 0", "if (m + 1 > lag) m + 1 - lag else 0"),
    ("Fixed: reads the newest answer", "Late.roc", "Fixed(_) => if (need > late.done) need else late.done", "Fixed(_) => settled"),
    ("WhenReady: reads the oldest allowed answer", "Late.roc", "WhenReady(_) => settled", "WhenReady(_) => if (need > late.done) need else late.done"),
    ("the events of skipped steps are not folded", "Late.roc", "from = late.done + 1\n", "from = settled\n"),
    ("events are folded again", "Late.roc", "done: to, view: $view, waiting: 0", "done: late.done, view: $view, waiting: 0"),
    ("a newer answer passes a pending older one", "Late.roc", "== pending {\n\t\t\t\t$open = False", "== pending {\n\t\t\t\t$s = next"),
    ("a lost answer reads as ready", "Late.roc", "result = if (missing) Lost(", "result = if (Bool.False) Lost("),
    ("a loss status is taken as done", "Late.roc", "ok = status == status_done", "ok = status != 0"),
    ("a lost answer holds", "Late.roc", "and (late.states.get(slot) ?? pending) == pending {", "and (late.states.get(slot) ?? pending) != here {"),
    ("Lost one frame early", "Late.roc", "late = if (before.settled_upto() < need and before.stalled > before.stall_frames)", "late = if (before.settled_upto() < need and before.stalled >= before.stall_frames)"),
    ("a stall never ends", "Late.roc", "late = if (before.settled_upto() < need and before.stalled > before.stall_frames) before.give_up(need) else before", "late = before"),
    ("a stall that ran out drops an answer of this turn", "Late.roc", "and ($states.get($i) ?? pending) == pending {", "{"),
    ("arrival turns count frames of a stall", "Late.roc", "if (!arrival_turn and waiting != 0)", "if (waiting != 0)"),
    ("the stall count goes on after the answer", "Late.roc", "waiting: 0, stalled: 0,", "waiting: 0, stalled: before.stalled,"),
    ("a step that was never asked holds for ever", "Late.roc", "asked2 = if (need > asked) need else asked", "asked2 = asked"),
    ("held stays set in the next turn", "Late.roc", "held_now: False, arrival_turn, holds, lates }\n\t}", "held_now: late.held_now, arrival_turn, holds, lates }\n\t}"),
    ("a hold does not set held", "Late.roc", "held_now: True", "held_now: False"),
    ("holds of arrival turns are counted", "Late.roc", "holds2 = if (arrival_turn) holds else holds + 1", "holds2 = holds + 1"),
    ("late_count counts vsync steps", "Late.roc", "lates2 = if (arrival_turn) lates + 1 else lates", "lates2 = lates + 1"),
    ("can_run ignores a pending answer", "Late.roc", "late.settled_upto() >= late.need_of(m) or", "Bool.True or"),
    ("an area that was not read is taken", "Late.roc", "} else if (steps.get(slot) ?? 0) > done {", "} else if Bool.False {"),
    ("ask takes an old step", "Late.roc", "if step <= asked {", "if Bool.False {"),
    ("a second record replaces the first", "Late.roc", "and (states.get(slot) ?? lost) == pending\n", "\n"),
]

MUTANTS["rocco-math"] = [
    # Math.roc
    ("sqrt with two Newton steps", "Math.roc", "newton(wide, newton(wide, newton(wide, newton(wide, guess)))).to_f32_wrap()", "newton(wide, newton(wide, guess)).to_f32_wrap()"),
    ("sqrt of a negative is zero", "Math.roc", "if x < 0.0 {\n\t\t\tF32.nan", "if x < 0.0 {\n\t\t\t0.0"),
    ("sqrt drops the sign of zero", "Math.roc", "} else if x == 0.0 or x.is_infinite() {\n\t\t\tx\n", "} else if x == 0.0 {\n\t\t\t0.0\n\t\t} else if x.is_infinite() {\n\t\t\tx\n"),
    ("sin drops the sign of zero", "Math.roc", "} else if x == 0.0 {\n\t\t\tx\n\t\t} else {\n\t\t\tturn", "} else if x == 0.0 {\n\t\t\t0.0\n\t\t} else {\n\t\t\tturn"),
    ("cos is sin", "Math.roc", "turn(x.to_f64(), 1)", "turn(x.to_f64(), 0)"),
    ("domain is 2^20", "Math.roc", "x.abs() <= 16777216.0", "x.abs() <= 1048576.0"),
    ("domain is 2^26", "Math.roc", "x.abs() <= 16777216.0", "x.abs() <= 67108864.0"),
    ("pi/2 without its third part", "Math.roc", "- count * half_pi_3", ""),
    ("pi/2 without its second part", "Math.roc", "- count * half_pi_2)", ")"),
    ("k truncates", "Math.roc", "(if (scaled < 0.0) scaled - 0.5 else scaled + 0.5)", "scaled"),
    ("quadrant 2 keeps the sign", "Math.roc", "-sin_kernel(r)\n", "sin_kernel(r)\n"),
    ("quadrant 3 keeps the sign", "Math.roc", "-cos_kernel(r)\n", "cos_kernel(r)\n"),
    ("sin series without r^9", "Math.roc", "p9 = 1.0 / 362880.0 + z * p11", "p9 = z * p11"),
    ("sin series wrong r^7", "Math.roc", "p7 = -1.0 / 5040.0 + z * p9", "p7 = -1.0 / 5000.0 + z * p9"),
    ("cos series without r^10", "Math.roc", "p10 = -1.0 / 3628800.0 + z * p12", "p10 = z * p12"),
    ("cos series wrong r^8", "Math.roc", "p8 = 1.0 / 40320.0 + z * p10", "p8 = 1.0 / 40000.0 + z * p10"),
    ("atan series without u^17", "Math.roc", "p17 = 1.0 / 17.0 + z * p19", "p17 = z * p19"),
    ("atan never reduces", "Math.roc", "if t > tan_eighth_pi {", "if t > 2.0 {"),
    ("atan2 both infinite", "Math.roc", "} else if x.is_infinite() and y.is_infinite() {\n\t\t\t\t\t1.0", "} else if x.is_infinite() and y.is_infinite() {\n\t\t\t\t\t0.0"),
    ("atan2 ignores the sign of a zero x", "Math.roc", "if (sign_set(x)) F64", "if (x < 0.0) F64"),
    ("atan2 ignores the sign of a zero y", "Math.roc", "if (sign_set(y)) -angle", "if (y < 0.0) -angle"),
    ("atan2 NaN y passes", "Math.roc", "if x.is_nan() or y.is_nan() {", "if x.is_nan() {"),
    # Vec2.roc
    ("Vec2 sub adds y", "Vec2.roc", "y: a.y - b.y }", "y: a.y + b.y }"),
    ("Vec2 cross sign", "Vec2.roc", "a.x * b.y - a.y * b.x", "a.x * b.y + a.y * b.x"),
    ("Vec2 rotate is clockwise", "Vec2.roc", "{ x: c * v.x - s * v.y, y: s * v.x + c * v.y }", "{ x: c * v.x + s * v.y, y: c * v.y - s * v.x }"),
    ("Vec2 lerp from b", "Vec2.roc", "add(a, scale(sub(b, a), t))", "add(b, scale(sub(b, a), t))"),
    # Vec3.roc
    ("Vec3 cross y sign", "Vec3.roc", "y: a.z * b.x - a.x * b.z,", "y: a.x * b.z - a.z * b.x,"),
    ("Vec3 dot drops z", "Vec3.roc", "a.x * b.x + a.y * b.y + a.z * b.z", "a.x * b.x + a.y * b.y"),
    ("Vec3 normalize of zero is one", "Vec3.roc", "if len == 0.0 {\n\t\t\tzero", "if len == 0.0 {\n\t\t\tone"),
    # Vec4.roc
    ("Vec4 dot drops w", "Vec4.roc", " + a.w * b.w", ""),
    ("Vec4 neg keeps w", "Vec4.roc", "w: -v.w", "w: v.w"),
    ("Vec4 length is the square", "Vec4.roc", "Math.sqrt(dot(v, v))", "dot(v, v)"),
    # Quat.roc
    ("Quat mul order", "Quat.roc", "x: a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,", "x: a.w * b.x + a.x * b.w - a.y * b.z + a.z * b.y,"),
    ("Quat full angle", "Quat.roc", "half = angle / 2.0", "half = angle"),
    ("Quat conjugate keeps z", "Quat.roc", "z: -q.z, w: q.w }", "z: q.z, w: q.w }"),
    ("Quat between opposite is identity", "Quat.roc", "if w < 0.000001 {", "if w < -1.0 {"),
    ("Quat normalize of zero", "Quat.roc", "if len == 0.0 {\n\t\t\tidentity", "if len == 0.0 {\n\t\t\tq"),
    ("Quat rotate drops the double", "Quat.roc", "Vec3.scale(Vec3.cross(u, v), 2.0)", "Vec3.cross(u, v)"),
    # Pose.roc
    ("Pose compose order", "Pose.roc", "rot: Quat.mul(parent.rot, local.rot),", "rot: Quat.mul(local.rot, parent.rot),"),
    ("Pose relative keeps the offset", "Pose.roc", "Vec3.sub(world.pos, parent.pos)", "world.pos"),
    # Golden.roc
    ("golden chain uses another angle", "Golden.roc", "n * 0.37 + 0.2", "n * 0.37 + 0.20001"),
]

MUTANTS["rb-gpu"] = [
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


MUTANTS["rb-phys"] = [
    ("sections are not aligned", "Layout.roc", "up = |n| (n + Layout.align - 1) // Layout.align * Layout.align", "up = |n| n"),
    ("result header of 9 words", "Layout.roc", "head_words = 13", "head_words = 9"),
    ("latency above 2 accepted", "Phys.roc", "(k < 1 or k > 2, ", "(k < 1 or k > 3, "),
    ("minimum latency ignored", "Phys.roc", "(k < caps.min_latency, ", "(Bool.False, "),
    ("Fixed(1) below a GPU minimum of 2", "Phys.roc", "(k < caps.min_latency, ", "(k < caps.min_latency or (caps.determinism == Device and k < 2), "),
    ("max_steps 0 accepted", "Phys.roc", "(c.max_steps == 0, ", "(Bool.False, "),
    ("capacity not limited", "Phys.roc", "or c.capacity > caps.capacity, ", ", "),
    ("3D on a 2D backend", "Phys.roc", "(c.dims == D3 and !caps.dims3, ", "(Bool.False, "),
    ("history not limited", "Phys.roc", "(c.history > caps.history, ", "(Bool.False, "),
    ("lockstep takes a Device world", "Phys.roc", "and c.class == Gameplay and det != Exact, ", "and c.class == Gameplay and det == Loose, "),
    ("lockstep refuses a cosmetic GPU world", "Phys.roc", "and c.class == Gameplay and det != Exact, ", "and det != Exact, "),
    ("lockstep takes WhenReady", "Phys.roc", "(c.sync == Lockstep and when_ready, ", "(Bool.False, "),
    ("predict without restore", "Phys.roc", "(c.sync == Predict and !caps.restore, ", "(Bool.False, "),
    ("authority takes a Loose world", "Phys.roc", "(c.sync == Authority and det == Loose, ", "(Bool.False, "),
    ("readback of one step only", "Phys.roc", "Phys.result_bytes(c) * c.max_steps.to_u64() > caps.readback_bytes", "Phys.result_bytes(c) > caps.readback_bytes"),
    ("NoPoses keeps the poses", "Phys.roc", "NoPoses => 0\n\t\t\t_ => c.capacity", "NoPoses => c.capacity.to_u64()\n\t\t\t_ => c.capacity"),
    ("unsorted Append is Device", "Phys.roc", "if (a.sorted and a.cap >= c.capacity) caps.determinism else Loose", "if (a.cap >= c.capacity) caps.determinism else Loose"),
    ("a sorted Append that can overflow is Device", "Phys.roc", "a.cap >= c.capacity) caps.determinism", "a.cap > 0) caps.determinism"),
    ("Append lowers an Exact backend", "Phys.roc", "if caps.determinism == Exact {", "if Bool.False {"),
    ("shape not checked", "Phys.roc", "if !caps.shapes.contains(Phys.shape_tag(s.shape)) {", "if Bool.False {"),
    ("character not checked", "Phys.roc", "s.kind == Character and !caps.character", "Bool.False"),
    ("bullet not checked", "Phys.roc", "s.bullet and !caps.bullet", "Bool.False"),
    ("hash skips the high byte", "Hash.roc", "step(h3, w.shr_zf_wrap(24))", "h3"),
    ("hash leaves out the velocity", "Hash.roc", "h4 = Hash.f32(Hash.f32(Hash.f32(h3, v.vx), v.vy), v.vz)", "h4 = h3"),
    ("hash leaves out the generation", "Hash.roc", "Hash.word(Hash.word(h, slot), gen)", "Hash.word(h, slot)"),
    ("hash at every step", "Hash.roc", "every != 0 and step % every.to_u64() == 0", "every != 0"),
    ("long record form cut", "Wire.roc", "if args + 1 <= 0xFFFF {", "if args <= 0xFFFF {"),
    ("long form not read", "Wire.roc", "if (short == 0) (", "if (Bool.False) ("),
    ("record past the end accepted", "Wire.roc", "or end > b.len() {", " {"),
    ("setup loses the velocities", "Wire.roc", "if (c.out.velocities) 1 else 0", "0"),
    ("spawn flags swapped", "Wire.roc", "if (s.report) 1 else 0, if (s.bullet) 2 else 0", "if (s.report) 2 else 0, if (s.bullet) 1 else 0"),
    ("Past is read as Now", "Wire.roc", "at: if (past == 0) Now else Past(past)", "at: Now"),
    ("Move loses the jump", "Wire.roc", "if (m.jump) 1 else 0", "0"),
    ("drive kind 0 read as a Place", "Wire.roc", "if (kind < 1 or kind > 5) Err", "if (kind > 5) Err"),
    ("result magic not checked", "Wire.roc", "or w(0) != Wire.result_magic {", " {"),
    ("pose section not bounded", "Wire.roc", "if inside(h.pose_at, h.poses, Layout.pose_words(velocities)) and", "if"),
    ("snapshot section not bounded", "Wire.roc", "and snapshot_fits {", " {"),
    ("answer section not in the end", "Wire.roc", ".max(end(h.answer_at, h.answers, Layout.answer_words))\n", ""),
    ("patch of the counts is swapped", "Wire.roc", "p(p(p(b0, 6, poses), 7, events), 8, answers)", "p(p(p(b0, 6, poses), 8, events), 7, answers)"),
    ("snapshot private for any version", "Snapshot.roc", "p.backend == backend and p.version == version", "p.backend == backend"),
    ("snapshot private for any backend", "Snapshot.roc", "p.backend == backend and p.version == version", "p.version == version"),
    ("snapshot loses the sleep state", "Snapshot.roc", "asleep: w(24) != 0,", "asleep: False,"),
    ("snapshot count not bounded", "Snapshot.roc", "if 16 + count * Snapshot.body_words * 4 + 8 > b.len() {", "if Bool.False {"),
    ("ray hits its own body", "Cast.roc", "if c <= 0.0 or b > 0.0 or disc < 0.0 {", "if b > 0.0 or disc < 0.0 {"),
    ("ray past its length", "Cast.roc", "if h.t > len {", "if Bool.False {"),
    ("box ignores a parallel miss", "Cast.roc", "if (o.abs() > h) Outside else", "if (Bool.False) Outside else"),
    ("box hit from inside", "Cast.roc", "if enter > exit or enter < 0.0 {", "if enter > exit {"),
    ("box turned the wrong way", "Cast.roc", "d = Quat.rotate(dir, back)", "d = Quat.rotate(dir, turn)"),
    ("capsule side has no ends", "Cast.roc", "if t < 0.0 or y.abs() > half {", "if t < 0.0 {"),
    ("capsule without its caps", "Cast.roc", "nearer(side, nearer(top, bottom))", "side"),
    ("overlap beyond r", "Cast.roc", "if gap > r {", "if gap > r + 1.0 {"),
    ("overlap of a box from its centre", "Cast.roc", "Box(s) => Core({ x: clamp(c.x, s.hx), y: clamp(c.y, s.hy), z: clamp(c.z, s.hz) }, 0.0)", "Box(_) => Core({ x: 0.0, y: 0.0, z: 0.0 }, 1.0)"),
    ("a reused slot keeps its generation", "Bodies.roc", "if (reuse) e.gen.plus_wrap(1) else e.gen", "e.gen"),
    ("a slot is used before its views are gone", "Bodies.roc", "delay: if (keep == 0) 0 else keep.to_u64() + 2", "delay: 0"),
    ("remove of a stale handle", "Bodies.roc", "if !bodies.live(body) {", "if Bool.False {"),
    ("live ignores the generation", "Bodies.roc", "e.gen == body.gen() and e.died == 0", "e.died == 0"),
    ("the free ring does not go round", "Bodies.roc", "head2 = if (reuse) (head + 1) % cap else head", "head2 = head"),
    ("an older step replaces a newer row", "Ring.roc", "old.step > h.step or (", "("),
    ("an older epoch replaces a newer one", "Ring.roc", "old.epoch > h.epoch", "Bool.False"),
    ("events above the capacity are kept", "Ring.roc", "ne = h.events.to_u64().min(event_cap)", "ne = h.events.to_u64()"),
    ("event kinds swapped", "Ring.roc", "if kind == 1 {", "if kind == 2 {"),
    ("admission skipped", "Sim.roc", "Phys.admit(wanted, able)?\n", ""),
    ("no config in the first batch", "Sim.roc", "out = Wire.put_setup(Wire.put_batch_head(List.with_capacity(4096), 1, 0), wanted)", "out = Wire.put_batch_head(List.with_capacity(4096), 1, 0)"),
    ("kept views share rows with steps in flight", "Sim.roc", "rows = late.capacity() + wanted.keep.to_u64()", "rows = late.capacity()"),
    ("a drive of a stale handle is sent", "Sim.roc", "if (bodies.live(body)) Wire.put_drive(out, body.slot(), body.gen(), what) else out", "Wire.put_drive(out, body.slot(), body.gen(), what)"),
    ("a remove of a stale handle is sent", "Sim.roc", "if (removed) Wire.put_remove", "if (Bool.True) Wire.put_remove"),
    ("asks not limited", "Sim.roc", "s.build.asks >= s.world.limits.asks_cap", "Bool.False"),
    ("the ask count is not reset", "Sim.roc", "build: { step: next, epoch, out: out2, bodies, ids, asks: 0, tickets },", "build: { step: next, epoch, out: out2, bodies, ids, asks, tickets },"),
    ("Past beyond the history", "Sim.roc", "and n + history >= s.build.step", ""),
    ("Past of an unsealed step", "Sim.roc", "n < s.build.step and", ""),
    ("correct keeps the epoch", "Sim.roc", "epoch2 = epoch.plus_wrap(1)", "epoch2 = epoch"),
    ("correct does not patch the batch", "Sim.roc", "Wire.put_correct(Wire.patch(out, 12, epoch2), n, data)", "Wire.put_correct(out, n, data)"),
    ("correct without restore", "Sim.roc", "or !s.world.able.restore {", " {"),
    ("correct of an unsealed step", "Sim.roc", "if n >= s.build.step or", "if"),
    ("arrival turns count as vsync", "Sim.roc", "if (kind == Vsync) Vsync else Arrival", "Vsync"),
    ("a lost status waits for the stall", "Sim.roc", "(l, _) = $late.arrive(arrival.stamp, arrival.status)", "l = $late"),
    ("a broken result waits for the stall", "Sim.roc", "(l, _) = $late.arrive(arrival.stamp, 0)", "l = $late"),
    ("a result of an unsealed step is taken", "Sim.roc", "h.step < sealed and ", ""),
    ("only the first result of an answer", "Sim.roc", "$more = h.step > $last and end < $left", "$more = False"),
    ("a snapshot is given twice", "Sim.roc", "done, snapshot: NoSnapshot } }, stored)", "done, snapshot: stored } }, stored)"),
    ("snapshot bytes in the wrong order", "Sim.roc", "shift = (($i % 4) * 8).to_u8_wrap()", "shift = ((3 - $i % 4) * 8).to_u8_wrap()"),
    ("a hold loses the view", "Sim.roc", "Hold => ({ world, build, seen: { late: late2, ring, asked, view, from, done,", "Hold => ({ world, build, seen: { late: late2, ring, asked, view: 0, from, done,"),
    ("events from the start", "Sim.roc", "view: r.view, from: r.from, done: r.to, snapshot: stored } }, Ready", "view: r.view, from: 1, done: r.to, snapshot: stored } }, Ready"),
    ("a removed body still has a pose", "Sim.roc", "pose = |s, body| {\n\t\tif !s.build.bodies.live(body) {", "pose = |s, body| {\n\t\tif Bool.False {"),
    ("a new body reads an old view", "Sim.roc", "} else if view < entry.born {\n\t\t\tErr(NotInView)\n\t\t} else {\n\t\t\ts.seen.ring.pose", "} else if Bool.False {\n\t\t\tErr(NotInView)\n\t\t} else {\n\t\t\ts.seen.ring.pose"),
    ("no spawn pose before the first result", "Sim.roc", "if view == 0 and entry.born == 1 {", "if Bool.False {"),
    ("fold_bodies gives removed bodies", "Sim.roc", "e.born <= view and e.died == 0", "e.born <= view"),
    ("answers show before their view", "Sim.roc", "if a.step > s.seen.done {", "if Bool.False {"),
    ("an unsealed ask is Gone", "Sim.roc", "return Pending\n", "return Gone\n"),
    ("ray_at of any old view", "Sim.roc", "or n + s.world.limits.keep.to_u64() < view ", ""),
    ("ray_at ignores the mask", "Sim.roc", "and query.mask.bitwise_and(e.layer) != 0", ""),
    ("ray_at hits a body from before its add", "Sim.roc", "there = e.born <= n and", "there ="),
    ("ray_at keeps the last hit, not the nearest", "Sim.roc", "(Hit(h), Found(f)) => h.t < f.t", "(Hit(_), Found(_)) => True"),
    ("ray_at takes the higher slot of equals", "Sim.roc", "(Hit(h), Found(f)) => h.t < f.t", "(Hit(h), Found(f)) => h.t <= f.t"),
    ("ray direction is not unit", "Sim.roc", "dir = Vec3.normalize({ x: r.dx, y: r.dy, z: r.dz })", "dir = { x: r.dx, y: r.dy, z: r.dz }"),
    ("hash of a step without one", "Sim.roc", "every != 0 and n % every == 0", "Bool.True"),
]

MUTANTS["rb-gpu-prims"] = [
    ('the cursor is not the start', 'Grid.roc', '$counts = put($counts, $c, word(starts, $c))', '$counts = put($counts, $c, 0)'),
    ('the radix scatter reads the counts', 'Sort.roc', 'g.offsets, Next(g.stream)]', 'g.table, Next(g.stream)]'),
    ('scan levels read the wrong scratch', 'Scan.roc', 'p.scratch.get(i - 1) ?? Fixed(missing)', 'p.scratch.get(0) ?? Fixed(missing)'),
    ("stride rounds down", "Grid.roc", "((words.to_u64() + capacity.to_u64() - 1) // capacity.to_u64())", "(words.to_u64() // capacity.to_u64())"),
    ("stride of no words is 0", "Grid.roc", "4 * (if (per == 0) 1 else per)", "4 * per"),
    ("the counts are not cleared", "Grid.roc", "$counts = put($counts, $c, 0)", "$counts = $counts"),
    ("a key past the last cell is counted", "Grid.roc", "if key < cells {\n\t\t\t$counts", "if key <= cells {\n\t\t\t$counts"),
    ("the cursor does not move", "Grid.roc", "$cursor = put($cursor, key.to_u64(), at + 1)", "$cursor = $cursor"),
    ("a key past the last cell is placed", "Grid.roc", "if key < cells {\n\t\t\tat", "if key <= cells {\n\t\t\tat"),
    ("the cell sort falls", "Grid.roc", "if (a < b) Before else if (a > b) After else Same", "if (a > b) Before else if (a < b) After else Same"),
    ("the cell sort leaves a run of two", "Grid.roc", "if end > first + 1 {", "if end > first + 2 {"),
    ("the used slots ignore n", "Grid.roc", "word(params, 0).to_u64().min(keys.len() // 4)", "keys.len() // 4"),
    ("params swaps n and cells", "Grid.roc", ".u32(v.n).u32(v.cells)", ".u32(v.cells).u32(v.n)"),
    ("the scatter pass is not the fourth kernel", "Grid.roc", "{ kernel: g.kernel + 4, binds", "{ kernel: g.kernel + 3, binds"),
    ("the clear pass covers one workgroup only", "Grid.roc", "items: Count(g.cells), repeat: 1 },\n\t\t\t{ kernel: g.kernel + 1", "items: Count(1), repeat: 1 },\n\t\t\t{ kernel: g.kernel + 1"),
    ("no flip stage", "Sort.roc", "$out = $out.append($k - 1)", "$out = $out"),
    ("disperse stops early", "Sort.roc", "while $j > 0 {", "while $j > 1 {"),
    ("stages for one item short of a power of two", "Sort.roc", "while $k < capacity {", "while $k * 2 < capacity {"),
    ("a partner at n is read", "Sort.roc", "if other < n {", "if other <= n {"),
    ("values are not compared", "Sort.roc", "before = tk < mk or (tk == mk and tv < mv)\n\t\t\tafter = mk < tk or (mk == tk and mv < tv)", "before = tk < mk\n\t\t\tafter = mk < tk"),
    ("the higher index keeps the lower pair", "Sort.roc", "($i < other and before) or ($i > other and after)", "($i < other and after) or ($i > other and before)"),
    ("bitonic params swap mask and n", "Sort.roc", ".u32(mask).u32(n)", ".u32(n).u32(mask)"),
    ("one stage window is reused", "Sort.roc", "$w = $w + 1\n\t\t}\n\t\t$pen", "$w = $w\n\t\t}\n\t\t$pen"),
    ("radix digits round down", "Sort.roc", "else (bits + 3) // 4", "else (bits // 4).max(1)"),
    ("the table is one block short", "Sort.roc", "16 * ((capacity + 255) // 256)", "16 * (capacity // 256).max(1)"),
    ("the radix shift does not move", "Sort.roc", ".u32(n).u32(4 * $d)", ".u32(n).u32(0)"),
    ("only one radix digit", "Sort.roc", "while $d < Sort.radix_digits(g.bits) {", "while $d < 1 {"),
    ("the digit of the table is block major", "Sort.roc", "$table = put($table, $d * blocks + $b, count)", "$table = put($table, $b * 16 + $d, count)"),
    ("the radix rank goes on over blocks", "Sort.roc", "$next = List.repeat(0.U32, 16)\n\t\t}", "$next = $next\n\t\t}"),
    ("equal digits swap", "Sort.roc", "rank = $next.get(d) ?? 0", "rank = (if ($i % 256 < 2) 1 - ($next.get(d) ?? 0).min(1) else $next.get(d) ?? 0)"),
    ("radix uses all pairs", "Sort.roc", "n = used(word(params, 0), src)\n\tshift = word(params, 1)\n\tblocks = (n + 255) // 256\n\tvar $out", "n = src.len() // 8\n\tshift = word(params, 1)\n\tblocks = (n + 255) // 256\n\tvar $out"),
]


# rb-gpu-prims: reduce, scan and compaction.
MUTANTS.setdefault("rb-gpu-prims", []).extend([
    # Reduce.roc
    ("reduce: sum is max", "Reduce.roc", "apply: |a, b| a.plus_wrap(b) }", "apply: |a, b| if (a > b) a else b }"),
    ("reduce: min is max", "Reduce.roc", "apply: |a, b| if (a < b) a else b }", "apply: |a, b| if (a > b) a else b }"),
    ("reduce: the identity of min is 0", "Reduce.roc", "identity: 0xFFFF_FFFF, apply", "identity: 0, apply"),
    ("reduce: max is min", "Reduce.roc", "apply: |a, b| if (a > b) a else b }", "apply: |a, b| if (a < b) a else b }"),
    ("reduce: the fold drops the last word", "Reduce.roc", "words.fold(op.identity,", "words.drop_last(1).fold(op.identity,"),
    ("reduce: the identity is not spliced", "Reduce.roc", "\"const IDENTITY : u32 = ${op.identity.to_str()}u;\"", "\"const IDENTITY : u32 = 0u;\""),
    ("reduce: the op is not spliced", "Reduce.roc", "//@op\", op.wgsl)", "//@op\", \"fn op(a : u32, b : u32) -> u32 { return a + b; }\")"),
    ("reduce: a block reads 63 words", "Reduce.roc", "while $i < n and $i < b * 64 + 64 {", "while $i < n and $i < b * 64 + 63 {"),
    ("reduce: a block starts one late", "Reduce.roc", "var $i = b * 64\n", "var $i = b * 64 + 1\n"),
    ("reduce: a level rounds down", "Reduce.roc", "(if ($n % 64 == 0) 0 else 1)", "0"),
    ("reduce: the chain stops early", "Reduce.roc", "$on = $n > 1", "$on = $n > 2"),
    ("reduce: the last level writes scratch", "Reduce.roc", "to = if ($i + 1 == lens.len()) p.out else", "to = if (Bool.False) p.out else"),
    ("reduce: a level reads the input", "Reduce.roc", "$from = to\n", "$from = p.input\n"),
    # Scan.roc
    ("scan: the reference is inclusive", "Scan.roc", "$out = $out.append($total)\n\t\t\t$total = $total.plus_wrap(w)", "$total = $total.plus_wrap(w)\n\t\t\t$out = $out.append($total)"),
    ("scan: the block sum is max", "Scan.roc", "Reduce.kernel(Reduce.sum),", "Reduce.kernel(Reduce.max),"),
    ("scan: a level rounds down", "Scan.roc", "(if ($n % 64 == 0) 0 else 1)", "0"),
    ("scan: 65 words are one block", "Scan.roc", "while $n > 64 {", "while $n > 65 {"),
    ("scan: top writes inclusive sums", "Scan.roc", "v = Words.get(from, 4 * $i)\n\t\t$out = Words.set($out, 4 * $i, $acc)\n\t\t$acc = $acc.plus_wrap(v)", "v = Words.get(from, 4 * $i)\n\t\t$acc = $acc.plus_wrap(v)\n\t\t$out = Words.set($out, 4 * $i, $acc)"),
    ("scan: in place is inclusive", "Scan.roc", "v = Words.get($out, 4 * $i)\n\t\t$out = Words.set($out, 4 * $i, $acc)\n\t\t$acc = $acc.plus_wrap(v)", "v = Words.get($out, 4 * $i)\n\t\t$acc = $acc.plus_wrap(v)\n\t\t$out = Words.set($out, 4 * $i, $acc)"),
    ("scan: a block ignores its base", "Scan.roc", "sum_into(words, o, b * 64, smaller(b * 64 + 64, n), Words.get(base, 4 * b))", "sum_into(words, o, b * 64, smaller(b * 64 + 64, n), 0)"),
    ("scan: a level in place ignores its base", "Scan.roc", "sum_inplace(o, b * 64, smaller(b * 64 + 64, n), Words.get(base, 4 * b))", "sum_inplace(o, b * 64, smaller(b * 64 + 64, n), 0)"),
    ("scan: a block is 63 words", "Scan.roc", "sum_into(words, o, b * 64, smaller(b * 64 + 64, n),", "sum_into(words, o, b * 64, smaller(b * 64 + 63, n),"),
    ("scan: no up pass", "Scan.roc", "while $i < k {", "while $i + 1 < k {"),
    ("scan: the top is not scanned", "Scan.roc", "$passes = $passes.append(pass(p.at + 2, [whole(k)], 1))", "$passes = $passes"),
    ("scan: the middle levels are not added", "Scan.roc", "while $j > 0 {", "while $j > 1 {"),
    ("scan: a short input reads scratch", "Scan.roc", "[whole(0), output], 1))", "[whole(1), output], 1))"),
    # Compact.roc
    ("compact: kind 1 only", "Compact.roc", "if Words.get(records, $at) != 0 {", "if Words.get(records, $at) == 1 {"),
    ("compact: the count stops at cap", "Compact.roc", "}\n\t\t\t\t$count = $count + 1\n", "\t$count = $count + 1\n\t\t\t\t}\n"),
    ("compact: one record past cap", "Compact.roc", "if $count < cap {", "if $count <= cap {"),
    ("compact: the words are not spliced", "Compact.roc", "\"const WORDS : u32 = ${words.to_str()}u;\"", "\"const WORDS : u32 = 1u;\""),
    ("compact: flag reads the next word", "Compact.roc", "if (Words.get(records, 4 * words.to_u64() * i) != 0) 1 else 0", "if (Words.get(records, 4 * words.to_u64() * i + 4) != 0) 1 else 0"),
    ("compact: the flag is inverted", "Compact.roc", "!= 0) 1 else 0)", "!= 0) 0 else 1)"),
    ("compact: the count drops the last flag", "Compact.roc", "at.to_u32_wrap() + flag)", "at.to_u32_wrap())"),
    ("compact: the count of the first slot", "Compact.roc", "if (i + 1 == n)", "if (i == 0)"),
    ("compact: only the first word is copied", "Compact.roc", "while $b < size {", "while $b < 4 {"),
    ("compact: the last slot is not scattered", "Compact.roc", "items: Count(p.len),\n\t\t\trepeat: 1,\n\t\t}\n\t\t[flag]", "items: Count(p.len - 1),\n\t\t\trepeat: 1,\n\t\t}\n\t\t[flag]"),
    ("compact: the scan reads the records", "Compact.roc", "input: p.flags,", "input: p.records,"),
])

MUTANTS["rb-phys-cpu"] = [
    # Collide.roc
    ("sphere normal from b to a", "Collide.roc", "n = if (dist > 0.0) Vec3.scale(d, 1.0 / dist) else ey", "n = if (dist > 0.0) Vec3.scale(d, -1.0 / dist) else ey"),
    ("spheres with no gap", "Collide.roc", "reach = ra + rb + gap", "reach = ra + rb"),
    ("sphere in a box: depth without the face distance", "Collide.roc", "Found({ ..l, x: sign(l.x) * h.hx }, { x: sign(l.x), y: 0.0, z: 0.0 }, r + dx)", "Found({ ..l, x: sign(l.x) * h.hx }, { x: sign(l.x), y: 0.0, z: 0.0 }, r)"),
    ("sphere and box: no flip of the normal", "Collide.roc", "put(out, point, if (box_first) out_n else Vec3.neg(out_n), depth)", "put(out, point, out_n, depth)"),
    ("capsule axis along local x", "Collide.roc", "axis = Vec3.scale(Quat.rotate(ey, q), half)", "axis = Vec3.scale(Quat.rotate(ex, q), half)"),
    ("capsule and box: no middle point", "Collide.roc", "if (far(e0) and far(e1)) sphere_box(o1, gap, mid, r, h, pb, qb, box_first) else o1", "o1"),
    ("segments: the first point of a clamped t", "Collide.roc", "(clamp(-c / a, 0.0, 1.0), 0.0)", "(0.0, 0.0)"),
    ("boxes apart give contacts", "Collide.roc", "if o < -gap {", "if o < -gap - 10.0 {"),
    ("boxes: the axis keeps its sign", "Collide.roc", "n = if (Vec3.dot($axis, t) < 0.0) Vec3.neg($axis) else $axis", "n = $axis"),
    ("clip: the face that looks along w", "Collide.roc", "face_n = if (Vec3.dot(axis_m, w) > 0.0) Vec3.neg(axis_m) else axis_m", "face_n = axis_m"),
    ("clip: the bottom of the reference face", "Collide.roc", "top = Vec3.dot(ref.p, w) + half_of(ref.h, k)", "top = Vec3.dot(ref.p, w) - half_of(ref.h, k)"),
    ("clip: no crossing points", "Collide.roc", "\t\t\t\t\t$out = keep($out, cross)", "\t\t\t\t\t$out = $out"),
    ("clip: no reference corners", "Collide.roc", "\t\t\t\t$out = keep($out, on)", "\t\t\t\t$out = $out"),
    ("mesh: no flip of the normal", "Collide.roc", "normal: if (mesh_first) n else Vec3.neg(n)", "normal: n"),
    ("mesh and sphere: the first corner", "Collide.roc", "q = closest_on_triangle(c, tri.a, tri.b, tri.c)\n\td = Vec3.sub(c, q)", "q = tri.a\n\td = Vec3.sub(c, q)"),
    ("mesh and box: only corners above the plane", "Collide.roc", "if s < gap and s > -below {", "if s < gap and s > 0.0 {"),
    ("triangle: the edge bc is its corner b", "Collide.roc", "return Vec3.add(b, Vec3.scale(Vec3.sub(c, b), (d4 - d3) / ((d4 - d3) + (d5 - d6))))", "return b"),
    ("bounds of a turned box", "Collide.roc", "x: a.x.abs() * hx + b.x.abs() * hy + c.x.abs() * hz,", "x: hx,"),
    # Mesh.roc
    ("mesh normal left hand", "Mesh.roc", "n = Vec3.normalize(Vec3.cross(Vec3.sub(b, a), Vec3.sub(c, a)))", "n = Vec3.normalize(Vec3.cross(Vec3.sub(c, a), Vec3.sub(b, a)))"),
    ("mesh decode past the end", "Mesh.roc", "if body + points * 12 + indices * 4 > b.len() {", "if Bool.False {"),
    ("mesh find any id", "Mesh.roc", "if d.id == id {", "if Bool.True {"),
    # CpuWorld.roc
    ("no gravity", "CpuWorld.roc", "accel = Vec3.add(gravity, Vec3.scale(b0.force, b0.inv_m))", "accel = Vec3.scale(b0.force, b0.inv_m)"),
    ("no push", "CpuWorld.roc", "accel = Vec3.add(gravity, Vec3.scale(b0.force, b0.inv_m))", "accel = gravity"),
    ("kick is a velocity", "CpuWorld.roc", "v: Vec3.add(b.v, Vec3.scale({ x: i.ix, y: i.iy, z: i.iz }, b.inv_m))", "v: Vec3.add(b.v, { x: i.ix, y: i.iy, z: i.iz })"),
    ("aim without its force limit", "CpuWorld.roc", "Vec3.add(v1, if (len > most and len > 0.0) Vec3.scale(dv, most / len) else dv)", "Vec3.add(v1, dv)"),
    ("no friction", "CpuWorld.roc", "friction = 0.5", "friction = 0.0"),
    ("friction with no limit", "CpuWorld.roc", "jt2 = (c.jt2 - c.mt2 * Vec3.dot(v2, c.t2)).max(-limit).min(limit)", "jt2 = c.jt2 - c.mt2 * Vec3.dot(v2, c.t2)"),
    ("contacts pull", "CpuWorld.roc", "jn = (c.jn + c.mn * (c.vmin - vn)).max(0.0)", "jn = c.jn + c.mn * (c.vmin - vn)"),
    ("never sleeps", "CpuWorld.roc", "if still >= sleep_steps {", "if Bool.False {"),
    ("sleeps while fast", "CpuWorld.roc", "still = if (Vec3.dot(v, v) < slow and Vec3.dot(b.w, b.w) < slow) b.still + 1 else 0", "still = b.still + 1"),
    ("a contact does not wake", "CpuWorld.roc", "wake = |list, slot, x| if (touching and x.kind == kind_dynamic and x.asleep)", "wake = |list, slot, x| if (Bool.False and x.asleep)"),
    ("a removal does not wake", "CpuWorld.roc", "$bodies = wake_around($bodies.set(x.slot.to_u64(), { ..b, live: False }) ?? [], b.lo, b.hi)", "$bodies = $bodies.set(x.slot.to_u64(), { ..b, live: False }) ?? []"),
    ("resting touches are not carried", "CpuWorld.roc", "if a.live and b.live and a.gen == t.ga and b.gen == t.gb and !a.act and !b.act {", "if Bool.False {"),
    ("no Hit events", "CpuWorld.roc", "(o2, c2) = if (y.impulse > 0.0) put(o1, c1, Hit({ a: body(y.a, y.ga), b: body(y.b, y.gb), impulse: y.impulse })) else (o1, c1)\n\t\t\t$out = o2", "(o2, c2) = (o1, c1)\n\t\t\t$out = o2"),
    ("events_cap ignored", "CpuWorld.roc", "put = |o, c, e| if (c < cap) (o.event(e), c + 1) else (o, c)", "put = |o, c, e| (o.event(e), c + 1)"),
    ("no End events", "CpuWorld.roc", "(o, c) = put($out, $count, End({ a: body(x.a, x.ga), b: body(x.b, x.gb) }))", "(o, c) = ($out, $count)"),
    ("a speculative contact is a touch", "CpuWorld.roc", "touching = got.any(|c| c.depth > -Collide.margin)", "touching = Bool.True"),
    ("hash every step", "CpuWorld.roc", "hash = if (Hash.due(n, setup.hash_every)) hash_of(bodies6) else 0", "hash = hash_of(bodies6)"),
    ("Reporting gives every pose", "CpuWorld.roc", "if b.live and (b.report or !only_report) {", "if b.live {"),
    ("no velocities in poses", "CpuWorld.roc", "$out = if (set.velocities) $out.moving(", "$out = if (Bool.False) $out.moving("),
    ("past asks read any row", "CpuWorld.roc", "if row.step == n and n != 0 {", "if n != 0 {"),
    ("asks take the farthest body", "CpuWorld.roc", "Found(f) => if (h.t < f.t) Found(", "Found(f) => if (h.t > f.t) Found("),
    ("asks ignore the mask", "CpuWorld.roc", "if ask.mask.bitwise_and(layer) == 0 {", "if Bool.False {"),
    ("asks_cap ignored", "CpuWorld.roc", "if $asks.len() < $setup.asks_cap.to_u64() {", "if Bool.True {"),
    ("correct runs nothing again", "CpuWorld.roc", "while $more and $k < upto {", "while Bool.False {"),
    ("runs again with epoch 0", "CpuWorld.roc", "(w3, o3) = CpuWorld.once(w2, prev.batch, $k, epoch, True, $out)", "(w3, o3) = CpuWorld.once(w2, prev.batch, $k, 0, True, $out)"),
    ('restore ignores its private block', 'CpuWorld.roc', 'match Snapshot.private_for(s, CpuWorld.name, CpuWorld.version) {', 'match Snapshot.private_for(s, "other", CpuWorld.version) {'),
    ("kept batches lose their step", "CpuWorld.roc", "list.set(row, { step: n, batch: prev.batch.clear().concat(batch) }) ?? []", "list.set(row, { step: 0, batch: prev.batch.clear().concat(batch) }) ?? []"),
    ("characters find no ground", "CpuWorld.roc", "$ground = $ground or up > 0.7", "$ground = $ground"),
    ("characters jump in the air", "CpuWorld.roc", "vy = if (b.jump and b.ground) b.walk.y else b.fall + gravity.y * dt", "vy = if (b.jump) b.walk.y else b.fall + gravity.y * dt"),
    ("characters go into dynamic bodies", "CpuWorld.roc", "if $j != i and o.live and filter(c, o)", "if $j != i and o.live and o.kind != kind_dynamic and filter(c, o)"),
    ("characters move in one step", "CpuWorld.roc", "while $parts < 8 and $parts.to_f32() * r * 0.5 < len {", "while Bool.False {"),
    ("bullets do not stop", "CpuWorld.roc", "if $best < len {", "if Bool.False {"),
    ("kinematic bodies stay", "CpuWorld.roc", "{ ..b, p: b.goal_p, q: b.goal_q }", "b"),
    ("D2 does not lock", "CpuWorld.roc", "lock = setup.dims == D2", "lock = Bool.False"),
    ("a mesh body can move", "CpuWorld.roc", "kind = if (is_mesh(spec.shape)) kind_static else kind0", "kind = kind0"),
    ("the sweep ignores layers", "CpuWorld.roc", " and ei.mask.bitwise_and(ej.layer) != 0 and ej.mask.bitwise_and(ei.layer) != 0 {", " {"),
    ("the sort goes down", "CpuWorld.roc", "before = |a, b| a.x < b.x or (a.x == b.x and a.slot < b.slot)", "before = |a, b| a.x > b.x or (a.x == b.x and a.slot < b.slot)"),
    ("the sweep stops at the low bound", "CpuWorld.roc", "if ej.x > ei.hi.x {", "if ej.x > ei.lo.x {"),
    ("solved velocities are dropped", "CpuWorld.roc", "$bodies = $bodies.set($i, { ..b, v: s.v, w: s.w }) ?? []", "$bodies = $bodies.set($i, b) ?? []"),
    ("bodies do not turn", "CpuWorld.roc", "spin = Quat.mul({ x: b.w.x, y: b.w.y, z: b.w.z, w: 0.0 }, b.q)", "spin = { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }"),
    ("min_latency 2", "CpuWorld.roc", "min_latency: 1,", "min_latency: 2,"),
    ("capacity 8192", "CpuWorld.roc", "capacity: 4096,", "capacity: 8192,"),
    ("hulls are promised", "CpuWorld.roc", "shapes: [Sphere, Box, Capsule, Mesh],", "shapes: [Sphere, Box, Capsule, Hull, Mesh],"),
    # Inline.roc
    ("Inline results are lost", "Inline.roc", "arrivals.append({ stamp: step, status: 200, at: start,", "arrivals.append({ stamp: step, status: 11, at: start,"),
    ("Inline results all at 0", "Inline.roc", "arrivals.append({ stamp: step, status: 200, at: start,", "arrivals.append({ stamp: step, status: 200, at: 0,"),
    # Golden.roc: the golden hashes of the small scene
    ("golden: one solver pass less", "CpuWorld.roc", "passes = 8", "passes = 7"),
    ("golden: more push back", "CpuWorld.roc", "push_back = 0.2", "push_back = 0.25"),
    ("golden: higher hills", "Golden.roc", "Math.cos(iz * 0.7) * 0.35", "Math.cos(iz * 0.7) * 0.36"),
]

MUTANTS["rb-phys-worker"] = [
    ("the mail of every port is read", "Port.roc", "if r.tag == id {", "if Bool.True {"),
    ("the mail of the other ports is read", "Port.roc", "if r.tag == id {", "if r.tag != id {"),
    ("the post goes to another port", "Port.roc", "pen.post(port.id, step, batch)", "pen.post(0, step, batch)"),
    ("the stamp is not the step", "Port.roc", "pen.post(port.id, step, batch)", "pen.post(port.id, step + 1, batch)"),
    ("the batch is not posted", "Port.roc", "pen.post(port.id, step, batch)", "pen.post(port.id, step, [])"),
    ("a lost answer reads as done", "Port.roc", "status: r.status,", "status: 200,"),
    ("the arrival loses its stamp", "Port.roc", "stamp: r.stamp,", "stamp: 0,"),
    ("the arrival loses its offset", "Port.roc", "at: r.at,", "at: 0,"),
    ("the arrival loses its length", "Port.roc", "len: r.len }", "len: 0 }"),
    ("the service forgets its world", "Service.roc", "({ world: world2, out: out2 }, answer)", "({ world, out: out2 }, answer)"),
    ("the answers pile up", "Service.roc", "world.run(batch, out.clear())", "world.run(batch, out)"),
    ("the meshes of the start are dropped", "Service.roc", "Ok(meshes) => Ok(Service.of(meshes))", "Ok(_) => Ok(Service.of([]))"),
    ("bad start bytes are accepted", "Service.roc", 'Err(_) => Err("rb-phys: the start bytes are not a mesh list")', "Err(_) => Ok(Service.of([]))"),
    ("the start bytes hold no mesh", "Service.roc", "else Mesh.encode(meshes)", "else []"),
]

MUTANTS["rb-core"] += [
    # Store.roc
    ("each skips the last entity", "Store.roc", "\t\twhile $i < n {\n\t\t\t$items = $items.update($i, g) ?? []", "\t\twhile $i + 1 < n {\n\t\t\t$items = $items.update($i, g) ?? []"),
    ("snapshot keeps the old pose", "Store.roc", "$prev = $prev.set($i, pose) ?? []", "$prev = $prev"),
    ("sweep keeps the dead", "Store.roc", "Ok(item) => !item.alive()", "Ok(item) => !item.alive() and False"),
    ("sweep skips index 0", "Store.roc", "\twhile $i > 0 {\n\t\t\t$i = $i - 1", "\twhile $i > 1 {\n\t\t\t$i = $i - 1"),
    ("remove takes the last, not the dead", "Store.roc", "items: pop(items.swap(i, last) ?? []),", "items: pop(items),"),
    ("remove leaves the start pose of the dead", "Store.roc", "prev: pop(prev.swap(i, last) ?? []),", "prev: pop(prev),"),
    ("the moved entity keeps its old dense index", "Store.roc", "dense_of: dense_of.set(moved.to_u64(), i.to_u32_wrap()) ?? [],", "dense_of,"),
    ("a removed slot keeps its generation", "Store.roc", "gens: gens.update(slot.to_u64(), |g| g + 1) ?? [],", "gens,"),
    ("a freed slot is not used again", "Store.roc", "\t\tfree: free.append(slot),", "\t\tfree,"),
    ("spawn gives a reused slot generation 0", "Store.roc", "\t\t\t\t\t{ slot, gen },", "\t\t\t\t\t{ slot, gen: 0 },"),
    ("get ignores the generation", "Store.roc", "if (s.gens.get(slot) ?? 0) == id.gen and slot < s.gens.len() {", "if slot < s.gens.len() {"),
    ("get of a slot past the end", "Store.roc", "if (s.gens.get(slot) ?? 0) == id.gen and slot < s.gens.len() {", "if (s.gens.get(slot) ?? 0) == id.gen {"),
    ("the draw pose is now, not between", "Store.roc", "mix = |a, b, t| a + (b - a) * t", "mix = |_a, b, _t| b"),
    ("pop clears a list of two", "Store.roc", "pop = |l| if (l.len() <= 1) l.clear() else l.drop_last(1)", "pop = |l| if (l.len() <= 2) l.clear() else l.drop_last(1)"),
    ("a hatch of another length keeps the ids", "Store.roc", "\t\tif after.len() == n {", "\t\tif True {"),
    ("rebuild keeps the old generations", "Store.roc", "$gens = $gens.append((old_gens.get($k) ?? 0) + 1)", "$gens = $gens.append(old_gens.get($k) ?? 0)"),
    # Game.roc
    ("the clock ignores max_steps", "Game.roc", "((acc // step_ns).min(max_steps), acc % step_ns)", "(acc // step_ns, acc % step_ns)"),
    ("the clock keeps no rest", "Game.roc", "((acc // step_ns).min(max_steps), acc % step_ns)", "((acc // step_ns).min(max_steps), 0)"),
    ("the first frame runs steps", "Game.roc", "gap = if (last_ns == 0 or input.now_ns < last_ns) 0 else input.now_ns - last_ns", "gap = if (input.now_ns < last_ns) 0 else input.now_ns - last_ns"),
    ("every step gets the first input", "Game.roc", "input: if ($k == 0) first else input.later", "input: first"),
    ("ticks count from 0", "Game.roc", "tick: done + $k + 1, input", "tick: done + $k, input"),
    ("no snapshot before the systems", "Game.roc", "\tfor p in spec.stores {\n\t\t$w = (p.snap)($w)\n\t}", "\tfor p in [] {\n\t\t$w = (p.snap)($w)\n\t}"),
    ("no sweep after react", "Game.roc", "\tfor p in spec.stores {\n\t\t$w = (p.sweep)($w)\n\t}", "\tfor p in [] {\n\t\t$w = (p.sweep)($w)\n\t}"),
    ("react before the systems", "Game.roc", "\tfor s in spec.systems {\n\t\t$w = (s.run)($w, ctx)\n\t}\n\t$w = (spec.react)($w, ctx)", "\t$w = (spec.react)($w, ctx)\n\tfor s in spec.systems {\n\t\t$w = (s.run)($w, ctx)\n\t}"),
    ("an empty store sets its bit", "Game.roc", "if c > 0 or c != ($counts.get($i) ?? 0) {", "if True {"),
    ("a store that emptied keeps its bit clear", "Game.roc", "if c > 0 or c != ($counts.get($i) ?? 0) {", "if c > 0 {"),
    ("HUD bits start at label 0", "Game.roc", "$bits = $bits.bitwise_or(bit(first + $i))", "$bits = $bits.bitwise_or(bit($i))"),
    ("a HUD number that did not change sets its bit", "Game.roc", "if v != ($last.get($i) ?? 0) {", "if True {"),
    ("a frame with no step reports its bits", "Game.roc", "changed: if (n == 0) 0 else store_bits.bitwise_or(hud_bits),", "changed: store_bits.bitwise_or(hud_bits),"),
    ("label 63 is bit 62", "Game.roc", "bit = |i| (1.U64).shl_wrap(i.min(63).to_u8_wrap())", "bit = |i| (1.U64).shl_wrap(i.min(62).to_u8_wrap())"),
    ("labels drop the prefix", "Game.roc", "spec.stores.map(|p| \"user.${p.name}\")", "spec.stores.map(|p| p.name)"),
    ("the input of a frame with no step is lost", "Game.roc", "carry: if (n == 0) Held(first) else Empty,", "carry: Empty,"),
    ("the kept input is not joined", "Game.roc", "Held(kept) => (spec.merge)(kept, input.first)", "Held(_) => input.first"),
    ("alpha is 0", "Game.roc", "alpha: if (step_ns == 0) 0 else rest.to_f32() / step_ns.to_f32(),", "alpha: 0,"),
]

MUTANTS["rb-draw"] = [
    # Pen.roc
    ("sprite_of drops the size", "Pen.roc", "{ look: cell.min(255) + 256 * size.min(0xFF_FFFF) }", "{ look: cell.min(255) }"),
    ("sprite_of lets a cell past 255", "Pen.roc", "cell.min(255) + 256", "cell + 256"),
    ("sprite drops y", "Pen.roc", "|> word(at.y.to_bits()) |> word(at.angle.to_bits())", "|> word(at.angle.to_bits()) |> word(at.angle.to_bits())"),
    ("sprite past the limit", "Pen.roc", "\t\tif count < limit {", "\t\tif count <= limit {"),
    ("batch length without its header", "Pen.roc", "patch(open + 4, 6 + 4 * count)", "patch(open + 4, 4 + 4 * count)"),
    ("batch byte count in words", "Pen.roc", "patch(open + 20, 16 * count)", "patch(open + 20, 4 * count)"),
    ("batch offset in instances", "Pen.roc", "offset = 16 * first.to_u64()", "offset = first.to_u64()"),
    ("batch offset high word dropped", "Pen.roc", "word(offset.shr_zf_wrap(32).to_u32_wrap())", "word(0)"),
    ("pass draws an empty batch", "Pen.roc", "\t\t\tif n > 0 {", "\t\t\tif True {"),
    ("pass draws from instance 0", "Pen.roc", "|> word(n) |> word(0) |> word(first)", "|> word(n) |> word(0) |> word(0)"),
    ("pass draws 4 vertices", "Pen.roc", "|> word(0x0107 + 65536 * 5) |> word(6)", "|> word(0x0107 + 65536 * 5) |> word(4)"),
    ("pass keeps the target", "Pen.roc", "|> word(0)\n\t\t\t|> word(p.clear.r.to_bits())", "|> word(1)\n\t\t\t|> word(p.clear.r.to_bits())"),
    ("reset keeps the batches", "Pen.roc", "batches: batches.clear() }", "batches }"),
    ("reset drops the contract word", "Pen.roc", "{ bytes: bytes.clear() |> word(1), open: 0", "{ bytes: bytes.clear(), open: 0"),
    ("write4 length", "Pen.roc", "word(0x0201 + 65536 * 9)", "word(0x0201 + 65536 * 8)"),
    ("dangerous_record never long", "Pen.roc", "head = if (len <= 65535)", "head = if (True)"),
    ("patch skips the high byte", "Pen.roc", "\tb2.set(at + 3, w.shr_zf_wrap(24).to_u8_wrap()) ?? []", "\tb2"),
    # Draw.roc
    ("instance_bytes in words", "Draw.roc", "instance_bytes = |limits| 16 * limits", "instance_bytes = |limits| 4 * limits"),
    ("batches overlap", "Draw.roc", "first: first + limit }", "first }"),
    ("begin does not restart the batches", "Draw.roc", "ready: on, first: _ } = draw\n\t\tkey = Key.make({})\n\t\tview = (size.width.to_f32().to_bits(), size.height.to_f32().to_bits(), scene.cells.to_f32().to_bits(), 0)\n\t\t{ pen: if (on) pen.reset(key).write4(key, scene.view, view) else pen.reset(key), scene, ready: on, first: 0 }", "ready: on, first } = draw\n\t\tkey = Key.make({})\n\t\tview = (size.width.to_f32().to_bits(), size.height.to_f32().to_bits(), scene.cells.to_f32().to_bits(), 0)\n\t\t{ pen: if (on) pen.reset(key).write4(key, scene.view, view) else pen.reset(key), scene, ready: on, first }"),
    ("the view gets the height twice", "Draw.roc", "view = (size.width.to_f32().to_bits(), size.height", "view = (size.height.to_f32().to_bits(), size.height"),
    ("commands before ready", "Draw.roc", "commands = |draw| if (draw.ready) draw.pen.commands(Key.make({})) else []", "commands = |draw| draw.pen.commands(Key.make({}))"),
    ("retarget keeps the old target", "Draw.roc", "scene: { ..scene, target }, ready: on, first }", "scene, ready: on, first }"),
    # Sprites.roc
    ("atlas cells wrong", "Sprites.roc", "cell = $x // px", "cell = $x % px"),
    ("atlas byte order", "Sprites.roc", "$bytes.append(c.to_u8_wrap()).append(c.shr_zf_wrap(8)", "$bytes.append(c.shr_zf_wrap(8).to_u8_wrap()).append(c.shr_zf_wrap(8)"),
    ("disc edge is opaque", "Sprites.roc", "else if (r < 0.25) rgb.bitwise_or(0x8000_0000)", "else if (r < 0.25) rgb.bitwise_or(0xFF00_0000)"),
    ("shape blends by replace", "Sprites.roc", "color_targets: [{ format, blend: Alpha }],", "color_targets: [{ format, blend: Replace }],"),
]

# rb-phys-gpu: the GPU backend of rb-phys (twins of the kernels and the backend).
MUTANTS["rb-phys-gpu"] = [
    # Kernels.roc
    ("integrate: no gravity", "Kernels.roc", "v1y = v0y + (p.gy + dg(2) * m) * dt + dg(4) * m", "v1y = v0y + (dg(2) * m) * dt + dg(4) * m"),
    ("integrate: a kick has no inverse mass", "Kernels.roc", "+ dg(3) * m\n", "+ dg(3)\n"),
    ("integrate: aim has no force limit", "Kernels.roc", "if amax > 0.0 and len > lim {", "if Bool.False {"),
    ("integrate: a kinematic Place keeps the position", "Kernels.roc", "{ x: px, y: py, vx: (px - b.x) / dt", "{ x: b.x, y: b.y, vx: (px - b.x) / dt"),
    ("integrate: a kinematic aim is left out", "Kernels.roc", "(vx, vy) = if (aim) (dg(5), dg(6)) else (b.vx, b.vy)", "(vx, vy) = (b.vx, b.vy)"),
    ("integrate: drives are not cleared", "Kernels.roc", "$drive = Words.set($drive, 40 * $i + 4 * $k, 0)", "$drive = $drive"),
    ("cells round toward 0", "Kernels.roc", "if (c < t.to_f32()) t - 1 else t", "t"),
    ("cells do not wrap below 0", "Kernels.roc", "(((c % m) + m) % m).to_u32_wrap()", "(c % m).to_u32_wrap()"),
    ("solve: no mean of the pushes", "Kernels.roc", "{ ..b, x: b.x + acc.x / acc.n, y: b.y + acc.y / acc.n }", "{ ..b, x: b.x + acc.x, y: b.y + acc.y / acc.n }"),
    ("solve: no inverse mass weights", "Kernels.roc", "k = h.depth * (s.inv_mass / wsum)", "k = h.depth"),
    ("solve: masks are left out", "Kernels.roc", "collides = |a, b| a.mask.bitwise_and(b.layer) != 0 and b.mask.bitwise_and(a.layer) != 0", "collides = |_, _| Bool.True"),
    ("solve: a large body tests only its cells", "Kernels.roc", "if s.flags.bitwise_and(2) != 0 {\n\t\tvar $j = 0.U32", "if Bool.False {\n\t\tvar $j = 0.U32"),
    ("solve: the large bodies are not visited", "Kernels.roc", "$acc = f($acc, Words.get(g.large, 4 * $l.to_u64()))", "$acc = $acc"),
    ("contact: two circles at one point go the same way", "Kernels.roc", "{ nx: if (i < j) 1.0 else -1.0, ny: 0.0, depth }", "{ nx: 1.0, ny: 0.0, depth }"),
    ("contact: circle on box with the box normal", "Kernels.roc", "{ nx: -h.nx, ny: -h.ny, depth: h.depth }", "{ nx: h.nx, ny: h.ny, depth: h.depth }"),
    ("contact: box on box normal does not point to j", "Kernels.roc", "k = sign1(dx * u4.x + dy * u4.y)", "k = 1.0"),
    ("contact: a box in its frame turns the wrong way", "Kernels.roc", "lx = b.c * rx + b.s * ry\n\tly = b.c * ry - b.s * rx\n\tqx", "lx = rx\n\tly = ry\n\tqx"),
    ("finish: the velocity of a dynamic body is that of integrate", "Kernels.roc", "(vx, vy) = if (s.kind == 3) ((b.x - b.ox) / p.dt", "(vx, vy) = if (Bool.False) ((b.x - b.ox) / p.dt"),
    ("finish: the pose keeps no turn", "Kernels.roc", "$poses = Words.set($poses, at + 12 + 4 * $k, Words.get(look, 20 * $i + 4 * $k))", "$poses = $poses"),
    ("events: touch needs an overlap", "Kernels.roc", ".depth > -p.skin", ".depth > 0.0"),
    ("events: pairs that do not report", "Kernels.roc", "or s.flags.bitwise_or(sj.flags).bitwise_and(1) == 0 {", "{"),
    ("events: no End", "Kernels.roc", "(2, q, gen)", "(0, q, gen)"),
    ("events: the partner is not kept", "Kernels.roc", "if sp.kind != 0 and sp.gen == gen and touches(q, sp) {", "if Bool.False {"),
    ("events: the upper slot gives one too", "Kernels.roc", "if j <= i or j >= lo {", "if j == i or j >= lo {"),
    ("poses: Reporting keeps every body", "Kernels.roc", "keep = s.kind != 0 and (p.pose_mode == 0 or", "keep = s.kind != 0 and (Bool.True or"),
    ("head: another magic", "Kernels.roc", "\t\t0x314F4850,\n", "\t\t0x314F4851,\n"),
    ("answer: a ray from inside a box hits it", "Kernels.roc", "if enter > exit or enter < 0.0 {\n\t\t\t\tmiss", "if enter > exit {\n\t\t\t\tmiss"),
    ("answer: the last hit, not the nearest", "Kernels.roc", "if h.t < $hit.t {", "if h.t < far {"),
    ("answer: an overlap without its radius", "Kernels.roc", "if gap <= q.w {", "if gap <= 0.0 {"),
    ("answer: the box normal points in", "Kernels.roc", "(if (ldx > 0.0) -1.0 else 1.0, 0.0)", "(if (ldx > 0.0) 1.0 else -1.0, 0.0)"),
    ("answer: the mask is left out", "Kernels.roc", "if sj.kind != 0 and mask.bitwise_and(sj.layer) != 0 {", "if sj.kind != 0 {"),
    ("params: a field out of order", "Kernels.roc", "dt: f(8),\n\t\t\tgx: f(9),", "dt: f(9),\n\t\t\tgx: f(8),"),
    # GpuBack.roc
    ("plan: 3D is not refused", "GpuBack.roc", "(c.dims == D3, \"dims", "(Bool.False, \"dims"),
    ("plan: a small grid is not refused", "GpuBack.roc", "(o.grid.w < 3 or o.grid.h < 3,", "(o.grid.w < 2 or o.grid.h < 3,"),
    ("setup: the step is in ms", "GpuBack.roc", "$dt = s.step_ns.to_f32() / 1.0e9", "$dt = s.step_ns.to_f32() / 1.0e6"),
    ("send: the grid params are never written", "GpuBack.roc", "var $pen = if (world.grid_set) pen else Grid.params(st, pen, 1, { n, cells: pl.cells })", "var $pen = pen"),
    ("send: the large bodies are not written", "GpuBack.roc", "if $large_changed and !$large.is_empty() {", "if Bool.False {"),
    ("send: a body is never large", "GpuBack.roc", "if (2.0 * extent > cell) 2 else 0", "0"),
    ("send: a removed body stays in the world", "GpuBack.roc", "$shapes = set_shape($shapes, r.slot, dead)\n\t\t\t\t\t\t\t\t$pen = put_shape", "$pen = put_shape"),
    ("send: Place keeps the look", "GpuBack.roc", "$pen = put_look(st, $pen, r.slot, pose)", "$pen = $pen"),
    ("send: the turn of a pose is always 0", "GpuBack.roc", "if (m > 0.0) ((pose.qw * pose.qw - pose.qz * pose.qz) / m, 2.0 * pose.qw * pose.qz / m) else (1.0, 0.0)", "(1.0, 0.0)"),
    ("send: kicks of one step do not add", "GpuBack.roc", "ix: d.ix + i.ix", "ix: i.ix"),
    ("send: the drive table is not cleared", "GpuBack.roc", "$dslot = $dslot.set(d.slot.to_u64(), 0) ?? $dslot", "$dslot = $dslot"),
    ("send: dynamic bodies have no mass", "GpuBack.roc", "inv_mass = if (kind == 3 and mass > 0.0) 1.0 / mass else 0.0", "inv_mass = if (kind == 3 and mass > 0.0) 1.0 else 0.0"),
    ("send: the poses are not copied", "GpuBack.roc", "p1 = copy(pen2, stream_pose_out, pl.pose_at,", "p1 = copy(pen2, stream_pose_out, pl.answer_at,"),
    ("send: the answers go to the events", "GpuBack.roc", "p3 = copy(p2, stream_answers, pl.answer_at,", "p3 = copy(p2, stream_answers, pl.event_at,"),
    ("send: the events are not copied", "GpuBack.roc", "p2 = copy(p1, stream_event_out, pl.event_at, events)", "p2 = p1"),
    ("send: the read has another stamp", "GpuBack.roc", "{ tag: o.tag, stamp: step }", "{ tag: o.tag, stamp: step + 1 }"),
    ("take: every tag", "GpuBack.roc", "if (r.tag == tag) f(", "if (Bool.True) f("),
    ("caps: a minimum latency of 2", "GpuBack.roc", "min_latency: 1,", "min_latency: 2,"),
]


# rb-particles.
MUTANTS["rb-particles"] = [
    ("gravity is not applied", "Kernels.roc", "vy = (at(input, 32, i, 3) + gy * dt) * damp", "vy = at(input, 32, i, 3) * damp"),
    ("gravity x is y", "Kernels.roc", "vx = (at(input, 32, i, 2) + gx * dt) * damp", "vx = (at(input, 32, i, 2) + gy * dt) * damp"),
    ("drag does not slow", "Kernels.roc", "+ gy * dt) * damp", "+ gy * dt)"),
    ("the move uses the old speed", "Kernels.roc", "y: at(input, 32, i, 1) + vy * dt", "y: at(input, 32, i, 1) + at(input, 32, i, 3) * dt"),
    ("a dead particle ages", "Kernels.roc", "if age < at(input, 32, i, 5) {", "if age < 1000 {"),
    ("the age stays", "Kernels.roc", "32 * i + 16, age + dt)", "32 * i + 16, age)"),
    ("a mirror does not push", "Kernels.roc", "{ x: cx + nx * reach, y: cy + ny * reach,", "{ x: p.x, y: p.y,"),
    ("a mirror has no particle radius", "Kernels.roc", "reach = at(mirrors, 20, m, 2) + radius", "reach = at(mirrors, 20, m, 2)"),
    ("a mirror gives no speed", "Kernels.roc", "into = (p.vx - at(mirrors, 20, m, 3)) * nx", "into = p.vx * nx"),
    ("a mirror pulls speed that leaves", "Kernels.roc", "k = if (into < 0) (1 + bounce) * into else 0", "k = (1 + bounce) * into"),
    ("a mirror does not bounce", "Kernels.roc", "(1 + bounce) * into else", "into else"),
    ("the middle of a mirror goes down", "Kernels.roc", "ny = if (d > 0) dy / d else -1", "ny = if (d > 0) dy / d else 1"),
    ("the low wall keeps the speed", "Kernels.roc", "(radius, abs(v) * bounce)", "(radius, v * bounce)"),
    ("the high wall keeps the speed", "Kernels.roc", "(size - radius, 0 - abs(v) * bounce)", "(size - radius, v * bounce)"),
    ("the high wall is at the size", "Kernels.roc", "} else if x > size - radius {", "} else if x > size {"),
    ("walls with one size", "Kernels.roc", "if width > 0 and height > 0 {", "if width > 0 {"),
    ("a dead particle gets a cell", "Kernels.roc", "} else if at(input, 32, i, 4) < at(input, 32, i, 5) {", "} else if at(input, 32, i, 4) < 1000 {"),
    ("the cell row is the column", "Kernels.roc", "key = index_of(at(input, 32, i, 1), cell, rows) * cols", "key = index_of(at(input, 32, i, 0), cell, rows) * cols"),
    ("a cell past the end is not clamped", "Kernels.roc", "last = count - 1\n", "last = count\n"),
    ("only the own row is searched", "Kernels.roc", "var $y = if (cy == 0) 0 else cy - 1", "var $y = cy"),
    ("only the columns up to the own are searched", "Kernels.roc", "while $x <= (cx + 1).min(cols - 1) {", "while $x <= cx {"),
    ("a particle pushes itself", "Kernels.roc", "if j != i {", "if Bool.True {"),
    ("each of a pair takes all", "Kernels.roc", "$px = $px + nx * (near - d) * 0.5", "$px = $px + nx * (near - d)"),
    ("one point: both go one way", "Kernels.roc", "else if (i < j) -1 else 1", "else 1"),
    ("the push gives no speed", "Kernels.roc", "at(input, 32, i, 2) + px * kick", "at(input, 32, i, 2)"),
    ("a dead particle is pushed", "Kernels.roc", "if at(input, 32, i, 4) < at(input, 32, i, 5) {\n\t\t\t\tcx", "if at(input, 32, i, 4) < 1000 {\n\t\t\t\tcx"),
    ("contacts with no radius", "Particles.roc", "c.collide and c.radius > 0 and", "c.collide and"),
    ("contacts with no height", "Particles.roc", "c.bounds.width > 0 and c.bounds.height > 0", "c.bounds.width > 0"),
    ("the cells are not capped", "Particles.roc", "cell = if (near * 1023 < long) long / 1023 else near", "cell = near"),
    ("mirrors above the capacity", "Particles.roc", "c.mirrors.min(c.capacity)", "c.mirrors"),
    ("one mirror too many", "Particles.roc", "if mirrors.len() < 5 * Particles.mirror_limit(cfg).to_u64() {", "if mirrors.len() <= 5 * Particles.mirror_limit(cfg).to_u64() {"),
    ("the grid stream of counts is short", "Particles.roc", "words = g.cols * g.rows + 1", "words = 1"),
    ("a burst is not cut to the ring", "Particles.roc", "count = burst.count.to_u64().min(cap)", "count = burst.count.to_u64()"),
    ("the ring does not wrap", "Particles.roc", "store.put_range(first, 0, 0, rest.to_u32_wrap())", "store.put_range(first, 0, 1, rest.to_u32_wrap())"),
    ("the cursor does not wrap", "Particles.roc", "(at + count) % cap", "at + count"),
    ("clear keeps the mirrors", "Particles.roc", "mirrors: mirrors.clear() }", "mirrors }"),
    ("a mirror y is not flipped", "Particles.roc", "y: t.y + t.scale_y * at.y", "y: t.y + at.y"),
    ("the radius of a flipped world is negative", "Particles.roc", "(if (t.scale_x < 0) 0 - t.scale_x else t.scale_x)", "t.scale_x"),
    ("drag turns a particle", "Particles.roc", "(if (damp > 0) damp else 0)", "damp"),
    ("the push gives the offset as speed", "Particles.roc", "cfg.stiffness / dt", "cfg.stiffness"),
    ("the mirrors are not written", "Particles.roc", "p2 = if (count == 0) p1 else write_floats(store.put_range(p1, 1, 0, count), mirrors, 0)", "p2 = p1"),
    ("the draw clears", "Particles.roc", ".u32(target.to_u32_wrap())\n\t\t.u32(1)", ".u32(target.to_u32_wrap())\n\t\t.u32(0)"),
    ("the draw always uses group a", "Particles.roc", "if (c.id == fx.buffers.a.id) s.a else s.b", "s.a"),
    ("the burst ignores the spread", "Particles.roc", "burst.spread * (2 * noise(seed, key, 1) - 1)", "0"),
    ("the speed is the minimum", "Particles.roc", "(burst.speed_max - burst.speed_min) * noise(seed, key, 2)", "0"),
    ("the upload skips a word", "Particles.roc", "write_bytes(pen.u32(Words.get(bytes, at)), bytes, at + 4)", "write_bytes(pen.u32(Words.get(bytes, at)), bytes, at + 8)"),
]


def run(root, roc, package, mutant):
    name, file, old, new = mutant
    label = f"{package}: {name}"
    with tempfile.TemporaryDirectory() as tmp:
        work = os.path.join(tmp, "repo")
        # A package may import a sibling by a relative path, so copy the whole repo.
        shutil.copytree(root, work, ignore=shutil.ignore_patterns(".git", ".tmp", "tools"))
        path = os.path.join(work, package, file)
        with open(path) as f:
            text = f.read()
        if text.count(old) != 1:
            return label, "NOT APPLIED", f"old text found {text.count(old)} times in {file}"
        with open(path, "w") as f:
            f.write(text.replace(old, new, 1))
        cmd = [roc, "test", "--specialize=yes", os.path.join(package, "main.roc")]
        try:
            test = subprocess.run(cmd, cwd=work, capture_output=True, text=True, timeout=300)
        except subprocess.TimeoutExpired:
            return label, "TIMEOUT", ""
    out = test.stdout + test.stderr
    # A failed expect or a crash, not a mutant that does not compile. Warnings alone also
    # give a non-zero exit, so the exit code does not tell.
    if re.search(r"\b[1-9]\d* compiler error", out):
        return label, "BAD MUTANT", out[-1500:]
    if re.search(r"\b[1-9]\d* failed|crashed", out):
        return label, "killed", ""
    if test.returncode != 0 and "passed" not in out:
        return label, "BAD MUTANT", out[-1500:]
    return label, "SURVIVED", ""


def main():
    args = sys.argv[1:]
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    roc, jobs, only = os.path.join(root, "tools/roc/roc"), min(4, os.cpu_count() or 2), None
    while args:
        key = args.pop(0)
        if key == "--roc":
            roc = args.pop(0)
        elif key == "--jobs":
            jobs = int(args.pop(0))
        elif key == "--only":
            only = args.pop(0)
        else:
            sys.exit(f"unknown argument {key}")
    if os.sep in roc:
        roc = os.path.abspath(roc)
    todo = [(p, m) for p, muts in MUTANTS.items() if only in (None, p) for m in muts]
    start, bad = time.time(), 0
    with ThreadPoolExecutor(jobs) as pool:
        for label, verdict, why in pool.map(lambda t: run(root, roc, *t), todo):
            bad += verdict != "killed"
            print(f"{verdict:11} {label}{' | ' + why if why else ''}", flush=True)
    print(f"mutants: {len(todo) - bad} of {len(todo)} killed in {time.time() - start:.1f} s")
    sys.exit(1 if bad or not todo else 0)


main()
