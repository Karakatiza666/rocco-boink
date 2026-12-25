#!/usr/bin/env python3
# Move every package folder to packages/<short name> and rewrite every reference to it (row RS7):
# rb-<x>/ to packages/<x>/, rocco-math/ to packages/math/, tests/mutants/<old>.py to
# tests/mutants/packages-<x>.py, and the names in headers, scripts, CI and documents.
#   python3 -I scripts/rename-packages.py
# A second run changes nothing. A branch in flight runs it and commits the result before its
# rebase. App-side import aliases (`rb:`, `rbgpu:`, `draw:`) do not change.
import glob, os, re, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SELF = "scripts/rename-packages.py"

KNOWN = ["assets", "cloth", "core", "crowd", "cull", "draw", "fluid", "game", "gpu", "gpu-prims", "input", "lint",
         "particles", "phys", "phys-auto", "phys-conformance", "phys-cpu", "phys-gpu", "phys-worker", "sound"]


def name_map():
    # Old folder name to new short name. A new rb- folder of a branch is found on disk.
    found = [os.path.basename(p) for p in glob.glob(os.path.join(ROOT, "rb-*")) if os.path.isdir(p)]
    out = {"rb-" + n: n for n in KNOWN}
    out.update({f: f.removeprefix("rb-") for f in found})
    out["rocco-math"] = "math"
    return out


NAMES = name_map()
TOKEN = re.compile(r"(?<![\w-])((?:\.\./)*)(tests/mutants/|tree/main/|blob/main/)?("
                   + "|".join(sorted(map(re.escape, NAMES), key=len, reverse=True)) + r")(?![\w-])(\.py\b|/)?")

# Text that the name rule alone does not get right. (file, old, new): applied after the name
# rule, and only where `old` is there and `new` is not.
FIXES = [
    (".github/workflows/ci.yml", "ls */main.roc ", "ls packages/*/main.roc "),
    (".github/workflows/ci.yml", "for f in */main.roc ", "for f in packages/*/main.roc "),
    ("scripts/release-order.py", 'glob.glob(os.path.join(ROOT, "*", "main.roc"))',
     'glob.glob(os.path.join(ROOT, "packages", "*", "main.roc"))'),
    ("scripts/release-order.py", 'os.path.join(ROOT, name, "main.roc")', 'os.path.join(ROOT, "packages", name, "main.roc")'),
    ("scripts/release-order.py", '{name}/main.roc: the dependency', 'packages/{name}/main.roc: the dependency'),
    ("scripts/release-order.py", 'CORE = "../.tmp/', 'CORE = "../../.tmp/'),
    ("scripts/release-order.py", r'r"(?:\.\./)+([^/]+)/main\.roc", path)', r'r"(?:\.\./)+packages/([^/]+)/main\.roc", path)'),
    ("scripts/release-order.py", 'name.removeprefix("rb-").replace("-", "")', 'name.replace("-", "")'),
    ("scripts/release-order.py", "its name without `rb-` and `-`.", "its name without `-`."),
    ("scripts/release.sh", 'find "$name" -maxdepth', 'find "packages/$name" -maxdepth'),
    ("scripts/release.sh", '"$name/package.toml"', '"packages/$name/package.toml"'),
    ("scripts/release.sh", "Every folder with a main.roc is one bundle", "Every folder of packages/ with a main.roc is one bundle"),
    ("scripts/release-check.sh", '"$name/package.toml"', '"packages/$name/package.toml"'),
    ("scripts/release-check.sh", "is not $name/package.toml", "is not packages/$name/package.toml"),
    ("scripts/package-toml.py", 'glob.glob(os.path.join(ROOT, "*", "main.roc"))',
     'glob.glob(os.path.join(ROOT, "packages", "*", "main.roc"))'),
    ("scripts/package-toml.py", 'os.path.join(ROOT, d, "package.toml")', 'os.path.join(ROOT, "packages", d, "package.toml")'),
    ("scripts/package-toml.py", 'glob.glob(os.path.join(ROOT, "*", "package.toml"))',
     'glob.glob(os.path.join(ROOT, "packages", "*", "package.toml"))'),
    ("scripts/package-toml.py", 'bad.append(f"{os.path.relpath(p, ROOT)}: a folder with no main.roc is not released")\n',
     'bad.append(f"{os.path.relpath(p, ROOT)}: a folder with no main.roc is not released")\n'
     '    for d in folders():\n'
     '        want = f\'docs = "{REPO}tree/main/packages/{d}"\'\n'
     '        path = os.path.join(ROOT, "packages", d, "package.toml")\n'
     '        if os.path.isfile(path) and want not in open(path, encoding="utf-8").read().splitlines():\n'
     '            bad.append(f"packages/{d}/package.toml: must have the line {want}")\n'),
    ("scripts/package-toml.py", 'bad += [f"{d}/package.toml: {b}"', 'bad += [f"packages/{d}/package.toml: {b}"'),
    ("scripts/package-toml.py", 'os.path.join(ROOT, "core", "package.toml")', 'os.path.join(ROOT, "packages", "core", "package.toml")'),
    ("tests/mutants.py", "    if only is not None and only not in packages:\n",
     '    if only is not None and "packages/" + only in packages:\n'
     '        only = "packages/" + only\n'
     "    if only is not None and only not in packages:\n"),
    ("README.md", "The `rb-` prefix in folder names will go: the folders will move under `packages/` with shorter\nnames.\n",
     "Each package is a folder of `packages/`; the names below are the folder names.\n"),
    ("README.md", "`python3 -I tests/mutants.py <package>` (each edit listed in `tests/mutants/<package>.py`",
     "`python3 -I tests/mutants.py packages/<name>` (each edit listed in `tests/mutants/packages-<name>.py`"),
    ("README.md", "| `rb-author` | Stub, moved.", "| `author` | Stub, moved."),
    ("NOTICE", "  math   Vec3", "  math         Vec3"),
    ("NOTICE", "  phys      port", "  phys         port"),
    ("README.md", "No package imports\n`core`: `Mapper.eval`", "No package imports the\n`core` of roc-boink: `Mapper.eval`"),
    (".roc-boink-version", "that input, the examples and CI", "that the examples and CI"),
    ("scripts/fetch-roc-boink.sh", "the path that input and\n# the examples name.", "the path that\n# the examples name."),
]


def rewrite(rel, text):
    in_package = rel.startswith(("packages/", "tests/mutants/packages-"))

    def sub(m):
        ups, lead, old, tail = m.group(1), m.group(2) or "", m.group(3), m.group(4) or ""
        new = NAMES[old]
        if lead == "tests/mutants/":
            return ups + lead + ("packages-" if tail == ".py" else "") + new + tail
        if lead:
            return ups + lead + "packages/" + new + tail
        if tail == "/" or ups:
            # One step up from a file of a package is a sibling package.
            sibling = ups == "../" and in_package
            return ups + ("" if sibling else "packages/") + new + tail
        return new + tail

    if rel.startswith("tests/mutants/"):
        text = re.sub(r'(?m)^PACKAGE = "(' + "|".join(map(re.escape, NAMES)) + r')"$',
                      lambda m: f'PACKAGE = "packages/{NAMES[m.group(1)]}"', text)
        # A package name in the header comment, with its folder.
        text = re.sub(r"(?m)^(# Mutants of the package )(" + "|".join(map(re.escape, NAMES)) + r")(?=:)",
                      lambda m: m.group(1) + "packages/" + NAMES[m.group(2)], text)
    text = TOKEN.sub(sub, text)
    for file, old, new in FIXES:
        if file == rel and old in text and new not in text:
            text = text.replace(old, new)
    return text


def git(*args):
    return subprocess.run(["git", *args], cwd=ROOT, check=True, capture_output=True, text=True).stdout


def files():
    return [f for f in git("ls-files", "-z", "--cached", "--others", "--exclude-standard").split("\0") if f]


def move(old, new):
    if old == new:
        return
    if os.path.exists(os.path.join(ROOT, new)):
        sys.exit(f"rename-packages: {old} and {new} are both there; merge them by hand")
    os.makedirs(os.path.dirname(os.path.join(ROOT, new)), exist_ok=True)
    tracked = git("ls-files", "--", old).strip()
    if tracked:
        git("mv", old, new)
    else:
        os.rename(os.path.join(ROOT, old), os.path.join(ROOT, new))


def main():
    moved = changed = 0
    for rel in files():
        path = os.path.join(ROOT, rel)
        top = rel.split("/", 1)[0]
        new = None
        if "/" in rel and top in NAMES:
            new = f"packages/{NAMES[top]}/{rel.split('/', 1)[1]}"
        m = re.fullmatch(r"tests/mutants/([^/]+)\.py", rel)
        if m and m.group(1) in NAMES:
            new = f"tests/mutants/packages-{NAMES[m.group(1)]}.py"
        if new and os.path.exists(path):
            move(rel, new)
            moved += 1
    for old in NAMES:
        # Empty folders that the moves leave.
        for base, _, _ in os.walk(os.path.join(ROOT, old), topdown=False):
            if not os.listdir(base):
                os.rmdir(base)
        if os.path.isdir(os.path.join(ROOT, old)):
            print(f"rename-packages: {old}/ still holds ignored files", file=sys.stderr)
    for rel in files():
        path = os.path.join(ROOT, rel)
        if rel == SELF or os.path.islink(path) or not os.path.isfile(path):
            continue
        try:
            text = open(path, encoding="utf-8", newline="").read()
        except UnicodeDecodeError:
            continue
        new = rewrite(rel, text)
        if new != text:
            with open(path, "w", encoding="utf-8", newline="") as f:
                f.write(new)
            changed += 1
    print(f"rename-packages: {moved} files moved, {changed} files rewritten")


if __name__ == "__main__":
    main()
