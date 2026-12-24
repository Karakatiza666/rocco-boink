# Mutants of the packages: each edit must make an expect of its package fail (or crash it).
# From the repo root:
#   python3 -I tests/mutants.py [ROC]
# Exits 1 when a mutant survives, does not apply or does not compile.
import glob, os, re, shutil, subprocess, sys

roc = sys.argv[1] if len(sys.argv) > 1 else "tools/roc/roc"
LATE = ("rb-core", "Late.roc")
muts = [
    ("latency 0 is accepted", LATE, "if lag == 0 {", "if Bool.False {"),
    ("Fixed: too few areas", LATE, "base = lag.to_u64() + 2 + max_steps.to_u64()", "base = lag.to_u64() + max_steps.to_u64()"),
    ("WhenReady: the areas of Fixed", LATE, "if (ring > base) ring else base", "base"),
    ("Fixed: one step less than k", LATE, "if (m > lag) m - lag else 0", "if (m + 1 > lag) m + 1 - lag else 0"),
    ("Fixed: reads the newest answer", LATE, "Fixed(_) => if (need > late.done) need else late.done", "Fixed(_) => settled"),
    ("WhenReady: reads the oldest allowed answer", LATE, "WhenReady(_) => settled", "WhenReady(_) => if (need > late.done) need else late.done"),
    ("the events of skipped steps are not folded", LATE, "from = late.done + 1\n", "from = settled\n"),
    ("events are folded again", LATE, "done: to, view: $view, waiting: 0", "done: late.done, view: $view, waiting: 0"),
    ("a newer answer passes a pending older one", LATE, "== pending {\n\t\t\t\t$open = False", "== pending {\n\t\t\t\t$s = next"),
    ("a lost answer reads as ready", LATE, "result = if (missing) Lost(", "result = if (Bool.False) Lost("),
    ("a loss status is taken as done", LATE, "ok = status == status_done", "ok = status != 0"),
    ("a lost answer holds", LATE, "and (late.states.get(slot) ?? pending) == pending {", "and (late.states.get(slot) ?? pending) != here {"),
    ("Lost one frame early", LATE, "late = if (before.settled_upto() < need and before.stalled > before.stall_frames)", "late = if (before.settled_upto() < need and before.stalled >= before.stall_frames)"),
    ("a stall never ends", LATE, "late = if (before.settled_upto() < need and before.stalled > before.stall_frames) before.give_up(need) else before", "late = before"),
    ("a stall that ran out drops an answer of this turn", LATE, "and ($states.get($i) ?? pending) == pending {", "{"),
    ("arrival turns count frames of a stall", LATE, "if (!arrival_turn and waiting != 0)", "if (waiting != 0)"),
    ("the stall count goes on after the answer", LATE, "waiting: 0, stalled: 0,", "waiting: 0, stalled: before.stalled,"),
    ("a step that was never asked holds for ever", LATE, "asked2 = if (need > asked) need else asked", "asked2 = asked"),
    ("held stays set in the next turn", LATE, "held_now: False, arrival_turn, holds, lates }\n\t}", "held_now: late.held_now, arrival_turn, holds, lates }\n\t}"),
    ("a hold does not set held", LATE, "held_now: True", "held_now: False"),
    ("holds of arrival turns are counted", LATE, "holds2 = if (arrival_turn) holds else holds + 1", "holds2 = holds + 1"),
    ("late_count counts vsync steps", LATE, "lates2 = if (arrival_turn) lates + 1 else lates", "lates2 = lates + 1"),
    ("can_run ignores a pending answer", LATE, "late.settled_upto() >= late.need_of(m) or", "Bool.True or"),
    ("an area that was not read is taken", LATE, "} else if (steps.get(slot) ?? 0) > done {", "} else if Bool.False {"),
    ("ask takes an old step", LATE, "if step <= asked {", "if Bool.False {"),
    ("a second record replaces the first", LATE, "and (states.get(slot) ?? lost) == pending\n", "\n"),
]
work = os.path.join(".tmp", "mutants")
packages = [os.path.dirname(f) for f in glob.glob("*/main.roc")]
killed = 0
for name, (package, f), old, new in muts:
    shutil.rmtree(work, ignore_errors=True)
    for d in packages:
        shutil.copytree(d, os.path.join(work, d))
    path = os.path.join(work, package, f)
    text = open(path).read()
    if text.count(old) != 1:
        print("NOT APPLIED:", name)
        continue
    open(path, "w").write(text.replace(old, new))
    try:
        r = subprocess.run([roc, "test", "--specialize=yes", os.path.join(work, package, "main.roc")], capture_output=True, text=True, timeout=300)
    except subprocess.TimeoutExpired:
        print("TIMEOUT:", name)
        continue
    out = r.stdout + r.stderr
    # A failed expect or a crash, not a mutant that does not compile. Warnings alone also
    # give a non-zero exit, so the exit code does not tell.
    failed = bool(re.search(r"\b[1-9]\d* failed|crashed", out)) and not re.search(r"\b[1-9]\d* compiler error", out)
    broken = not failed and (r.returncode != 0 and "passed" not in out or bool(re.search(r"\b[1-9]\d* compiler error", out)))
    killed += failed
    print("killed  " if failed else "BROKEN  " if broken else "SURVIVED", name)
    if broken:
        print(out[-1500:])
shutil.rmtree(work, ignore_errors=True)
print(f"mutants: {killed} of {len(muts)} killed")
sys.exit(0 if killed == len(muts) else 1)
