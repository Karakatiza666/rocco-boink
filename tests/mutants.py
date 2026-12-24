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
