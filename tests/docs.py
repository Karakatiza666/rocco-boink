#!/usr/bin/env python3
# The docs gate of the repository (CI job `repo`).
#   python3 -I tests/docs.py               check this repository
#   python3 -I tests/docs.py --self-test   each injected fault must make the check fail
#
# | Check | Rule |
# | --- | --- |
# | packages | a folder with a main.roc has a package.toml, a `##` package text and a README.md with `## Limits` (a table) and `## Determinism`; a folder with no main.roc has a README.md that says "Not built yet" |
# | capacity | each number of the root "Measured capacity" table is in the README of its package |
# | rows | the root package table and example table have one row for each folder and no other row; a stub row says "Not built yet"; each example has a README.md |
# | use | the root "Use" section has the Talon lines, the URL form and the Boink adapter `roc-boink/rocco` (artifact `rocco`) |
# | changelog | CHANGELOG.md has `## 0.1.0 (unreleased)` or `## 0.1.0 (YYYY-MM-DD)` with a table row for each built package and each example |
# | text | no double star in docs text, no em-dash, no `rb-` or `rocco-boink` name |
import os, re, shutil, subprocess, sys, tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
EM_DASH = "\u2014"
OLD_NAMES = re.compile(r"\brb-|rocco-boink|roc-boink-rocco")
# These files write the old names on purpose: the rename tool of the folders, and this gate.
OLD_NAMES_ALLOWED = {"scripts/rename-packages.py", "tests/docs.py"}
USE_NEEDS = (
    "tln add Karakatiza666/rocconstein/core@0.1.0",
    "tln add Karakatiza666/rocconstein/draw@0.1.0",
    "https://github.com/Karakatiza666/rocconstein/releases/download/0.1.0/core-<hash>.tar.zst",
    "tln add Karakatiza666/roc-boink/rocco@",
    "https://github.com/Karakatiza666/roc-boink/releases/download/",
    "`roc-boink/rocco`",
    "artifact `rocco`",
)


def tracked(root):
    # The files of the repository, with new ones that git does not ignore.
    out = subprocess.run(["git", "-C", root, "ls-files", "-z", "--cached", "--others", "--exclude-standard"], check=True, capture_output=True).stdout
    return sorted(p for p in out.decode().split("\0") if p and os.path.isfile(os.path.join(root, p)))


def read(root, rel):
    try:
        with open(os.path.join(root, rel), encoding="utf-8") as f:
            return f.read()
    except (OSError, UnicodeDecodeError):
        return ""


def section(text, title):
    # The text of the section `## title`, up to the next heading of level 1 or 2.
    m = re.search(rf"^## {re.escape(title)}\n(.*?)(?=^##? |\Z)", text, re.M | re.S)
    return m.group(1) if m else None


def rows(text):
    # The first cell and the rest of each table row whose first cell is one name in backticks.
    return re.findall(r"^\| `([^`|]+)` \|(.*)\|[ \t]*$", text or "", re.M)


def subfolders(files, top):
    return sorted({p.split("/")[1] for p in files if p.startswith(top + "/") and p.count("/") >= 2})


def check(root, files):
    bad = []
    readme = read(root, "README.md")
    packages = subfolders(files, "packages")
    built = [p for p in packages if f"packages/{p}/main.roc" in files]
    examples = subfolders(files, "examples")

    for p in packages:
        d = f"packages/{p}"
        doc = read(root, f"{d}/README.md")
        if p not in built:
            if "Not built yet" not in doc:
                bad.append(f"{d}/README.md: a folder with no main.roc must say \"Not built yet\"")
            continue
        if f"{d}/package.toml" not in files:
            bad.append(f"{d}: no package.toml")
        if not read(root, f"{d}/main.roc").startswith("## "):
            bad.append(f"{d}/main.roc: must start with a `##` package text")
        if not doc:
            bad.append(f"{d}: no README.md")
            continue
        if not re.search(r"^\| .+ \|$", section(doc, "Limits") or "", re.M):
            bad.append(f"{d}/README.md: no `## Limits` section with a table")
        if not (section(doc, "Determinism") or "").strip():
            bad.append(f"{d}/README.md: no `## Determinism` section")

    measured = []
    for line in (section(readme, "Measured capacity") or "").splitlines():
        cells = [c.strip() for c in line.split("|")[1:-1]]
        names = re.findall(r"`([^`]+)`", cells[0]) if len(cells) == 3 else []
        named = [n for n in names if n in packages]
        if named:
            measured.append((named[0], cells[1]))
    if not measured:
        bad.append("README.md: no rows in \"Measured capacity\"")
    for p, cell in measured:
        doc = read(root, f"packages/{p}/README.md")
        for number in re.findall(r"\d+(?:,\d{3})*", cell):
            if not re.search(rf"(?<![\d,]){number}(?![\d]|,\d)", doc):
                bad.append(f"packages/{p}/README.md: the measured number {number} of the root README is not there")

    for title, top, want in (("Packages", "packages", packages), ("Examples", "examples", examples)):
        table = rows(section(readme, title))
        names = [n for n, _ in table]
        bad += [f"README.md \"{title}\": no row for {top}/{n}" for n in want if n not in names]
        bad += [f"README.md \"{title}\": row `{n}` has no folder {top}/{n}" for n in names if n not in want]
        bad += [f"README.md \"{title}\": two rows for `{n}`" for n in sorted(set(names)) if names.count(n) > 1]
        if top == "packages":
            for n, rest in table:
                stub = rest.strip().startswith("Not built yet")
                if n in packages and stub == (n in built):
                    bad.append(f"README.md \"{title}\": `{n}` must {'not ' if n in built else ''}say \"Not built yet\"")
    bad += [f"examples/{e}: no README.md" for e in examples if f"examples/{e}/README.md" not in files]

    use = section(readme, "Use") or ""
    bad += [f"README.md \"Use\": missing {need!r}" for need in USE_NEEDS if need not in use]

    log = read(root, "CHANGELOG.md")
    head = re.search(r"^## (0\.1\.0 \((?:unreleased|\d{4}-\d\d-\d\d)\))$", log, re.M)
    release = section(log, head.group(1)) if head else None
    if release is None:
        bad.append("CHANGELOG.md: no `## 0.1.0 (unreleased)` or dated `## 0.1.0` section")
    else:
        for title, want in (("Packages", built), ("Examples", examples)):
            part = re.search(rf"^### {title}\n(.*?)(?=^### |\Z)", release, re.M | re.S)
            names = [n for n, _ in rows(part.group(1) if part else "")]
            bad += [f"CHANGELOG.md: no row for `{n}` under \"{title}\"" for n in want if n not in names]

    for rel in files:
        text = read(root, rel)
        for n, line in enumerate(text.splitlines(), 1):
            # A double star is docs markup in Markdown, TOML and `##` comments; in code it is not.
            docs = rel.endswith((".md", ".toml")) or (rel.endswith(".roc") and line.lstrip().startswith("#"))
            if docs and "**" in line:
                bad.append(f"{rel}:{n}: `**` in docs text")
            if EM_DASH in line:
                bad.append(f"{rel}:{n}: em-dash")
            if rel not in OLD_NAMES_ALLOWED and OLD_NAMES.search(line):
                bad.append(f"{rel}:{n}: old name {OLD_NAMES.search(line).group(0)!r}")
    return bad


def self_test():
    files = tracked(ROOT)

    def edit(rel, old, new):
        def apply(root, names):
            text = read(root, rel)
            assert old in text, f"self-test: {old!r} is not in {rel}"
            with open(os.path.join(root, rel), "w", encoding="utf-8") as f:
                f.write(text.replace(old, new, 1))

        return apply

    def add(rel, text):
        def apply(root, names):
            os.makedirs(os.path.dirname(os.path.join(root, rel)), exist_ok=True)
            with open(os.path.join(root, rel), "a", encoding="utf-8") as f:
                f.write(text)
            if rel not in names:
                names.append(rel)

        return apply

    def drop(rel):
        def apply(root, names):
            os.remove(os.path.join(root, rel))
            names.remove(rel)

        return apply

    faults = {
        "no package README": drop("packages/cull/README.md"),
        "no package.toml": drop("packages/cull/package.toml"),
        "no Limits section": edit("packages/cloth/README.md", "## Limits", "## Bounds"),
        "no Determinism section": edit("packages/cloth/README.md", "## Determinism", "## Notes"),
        "measured number missing": edit("packages/cloth/README.md", "12,000", "1,000"),
        "package row missing": edit("README.md", "| `math` | vectors", "| math | vectors"),
        "package row with no folder": edit("README.md", "| `math` | vectors", "| `author` | Stub |\n| `math` | vectors"),
        "stub not marked": edit("README.md", "| `sound` | Not built yet.", "| `sound` | Planned."),
        "new package folder": add("packages/extra/main.roc", "## extra\n"),
        "no example README": drop("examples/pile/README.md"),
        "example row missing": edit("README.md", "| `pile` | a game", "| pile | a game"),
        "no Talon line": edit("README.md", "tln add Karakatiza666/rocconstein/core@0.1.0", "tln add core"),
        "old adapter artifact": edit("README.md", "artifact `rocco`", "artifact `roc-boink-rocco`"),
        "no CHANGELOG section": edit("CHANGELOG.md", "## 0.1.0 (2026-12-26)", "## 0.1.0"),
        "CHANGELOG without a package": edit("CHANGELOG.md", "| `cull` |", "| cull |"),
        "double star": add("packages/core/README.md", "A **bold** word.\n"),
        "em-dash": add("examples/pile/README.md", f"One {EM_DASH} two.\n"),
        "rb- name": add("packages/core/README.md", "See rb-gpu.\n"),
        "rocco-boink name": add("examples/pile/README.md", "The branch rocco-boink.\n"),
    }
    base = check(ROOT, files)
    if base:
        sys.exit("docs self-test: the repository must pass first:\n" + "\n".join(base))
    failed = []
    for what, fault in faults.items():
        with tempfile.TemporaryDirectory() as tmp:
            for rel in files:
                os.makedirs(os.path.dirname(os.path.join(tmp, rel)), exist_ok=True)
                shutil.copyfile(os.path.join(ROOT, rel), os.path.join(tmp, rel))
            names = list(files)
            fault(tmp, names)
            got = check(tmp, names)
        print(f"docs self-test: {what}: {'fails (good): ' + got[0] if got else 'PASSES (bad)'}")
        if not got:
            failed.append(what)
    if failed:
        sys.exit(f"docs self-test: {len(failed)} faults pass: {failed}")
    print(f"docs self-test: pass ({len(faults)} faults fail)")


def main(argv):
    if argv == ["--self-test"]:
        self_test()
    elif argv == []:
        bad = check(ROOT, tracked(ROOT))
        for b in bad:
            print(f"docs: {b}", file=sys.stderr)
        if bad:
            sys.exit(1)
        print("docs: pass")
    else:
        sys.exit("use: python3 -I tests/docs.py [--self-test]")


if __name__ == "__main__":
    main(sys.argv[1:])
