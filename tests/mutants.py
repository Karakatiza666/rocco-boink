# Mutants of the packages: each edit must make an expect of its package fail (or crash it).
# One file per package in tests/mutants/, which defines PACKAGE and MUTANTS (an entry is
# (name, file, old, new); old must occur exactly once in the file).
# Run: python3 -I tests/mutants.py [--roc PATH] [--jobs N] [PACKAGE]   (--only PACKAGE works too)
# Exits 1 when a mutant survives, does not apply or does not compile.
import glob, os, re, shutil, subprocess, sys, tempfile, time
from concurrent.futures import ThreadPoolExecutor


def load_packages(here):
    packages = {}
    for path in sorted(glob.glob(os.path.join(here, "mutants", "*.py"))):
        ns = {}
        with open(path) as f:
            exec(compile(f.read(), path, "exec"), ns)
        packages[ns["PACKAGE"]] = ns["MUTANTS"]
    return packages


def run(root, roc, package, mutant):
    name, file, old, new = mutant
    label = f"{package}: {name}"
    with tempfile.TemporaryDirectory() as tmp:
        work = os.path.join(tmp, "repo")
        # A package may import a sibling by a relative path, so copy the whole repo.
        shutil.copytree(root, work, ignore=shutil.ignore_patterns(".git", ".tmp", "tools"))
        # Example packages import core from the roc-boink checkout (scripts/fetch-roc-boink.sh).
        boink = os.path.join(root, ".tmp", "roc-boink")
        if os.path.isdir(boink):
            os.mkdir(os.path.join(work, ".tmp"))
            os.symlink(os.path.realpath(boink), os.path.join(work, ".tmp", "roc-boink"))
        path = os.path.join(work, package, file)
        with open(path) as f:
            text = f.read()
        if text.count(old) != 1:
            return label, "NOT APPLIED", f"old text found {text.count(old)} times in {file}"
        with open(path, "w") as f:
            f.write(text.replace(old, new, 1))
        # -j1: nightly-2026-12-16 can segfault when its own threads lower with --specialize=yes.
        cmd = [roc, "test", "-j1", "--specialize=yes", os.path.join(package, "main.roc")]
        for attempt in (1, 2):
            try:
                test = subprocess.run(cmd, cwd=work, capture_output=True, text=True, timeout=300)
            except subprocess.TimeoutExpired:
                return label, "TIMEOUT", ""
            out = test.stdout + test.stderr
            if attempt == 2 or "in the Roc compiler" not in out:
                break
            print(f"retried     {label} | the Roc compiler crashed", flush=True)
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
    packages = load_packages(os.path.dirname(os.path.abspath(__file__)))
    roc, jobs, only = os.path.join(root, "tools/roc/roc"), min(4, os.cpu_count() or 2), None
    while args:
        key = args.pop(0)
        if key == "--roc":
            roc = args.pop(0)
        elif key == "--jobs":
            jobs = int(args.pop(0))
        elif key == "--only":
            only = args.pop(0)
        elif key.startswith("--"):
            sys.exit(f"unknown argument {key}")
        else:
            only = key
    if os.sep in roc:
        roc = os.path.abspath(roc)
    if only is not None and "packages/" + only in packages:
        only = "packages/" + only
    if only is not None and only not in packages:
        sys.exit(f"no package {only}; packages: {', '.join(packages)}")
    todo = [(p, m) for p, muts in packages.items() if only in (None, p) for m in muts]
    start, bad = time.time(), 0
    with ThreadPoolExecutor(jobs) as pool:
        for label, verdict, why in pool.map(lambda t: run(root, roc, *t), todo):
            bad += verdict != "killed"
            print(f"{verdict:11} {label}{' | ' + why if why else ''}", flush=True)
    print(f"mutants: {len(todo) - bad} of {len(todo)} killed in {time.time() - start:.1f} s")
    sys.exit(1 if bad or not todo else 0)


main()
