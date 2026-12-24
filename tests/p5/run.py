# The engine token of rb-draw (doc 3 rule P5) across a package boundary: a user package that
# calls an engine method of `Pen` must fail `roc check`, with the expected error; a package that
# only draws must pass. Run: python3 -I tests/p5/run.py [--roc PATH]. Exits 1 on a wrong result.
import os, subprocess, sys

root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
args = sys.argv[1:]
roc = os.path.abspath(args[1]) if args[:1] == ["--roc"] else os.path.join(root, "tools/roc/roc")
cases = [
    ("key", "package module is private"),
    ("forge", "type mismatch"),
    ("ok", None),
]
bad = 0
for name, want in cases:
    out = subprocess.run([roc, "check", "--specialize=yes", f"tests/p5/{name}/main.roc"], cwd=root, capture_output=True, text=True, timeout=300)
    text = out.stdout + out.stderr
    if want is None:
        ok = out.returncode == 0 and "No errors" in text
    else:
        ok = out.returncode != 0 and want in text
    bad += not ok
    print(f"{'PASS' if ok else 'FAIL'} {name}: {'checks' if want is None else 'refused with ' + repr(want)}")
    if not ok:
        print(text[-1500:])
sys.exit(1 if bad else 0)
