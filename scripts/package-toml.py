#!/usr/bin/env python3
# The package.toml of each release bundle: the metadata that the Talon registry shows, by the
# rules of roc-talon/talon docs/package-metadata.md, with the stricter ones of this repo (all four
# keys present, a description of at most 90 characters, no key or value that Talon would drop).
#   python3 -I scripts/package-toml.py                 check the package.toml of every folder with a main.roc
#   python3 -I scripts/package-toml.py check FILE...   check each FILE
#   python3 -I scripts/package-toml.py --self-test     each mutant of a good file must fail
import glob, os, re, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

KEYS = ("description", "tags", "license", "docs")
DROPPED = {"roc", "roc-lang", "package", "library", "platform"}
# Talon ignores a file over 16 KiB or with more than 512 bytes "." (registry rule R-MD5).
MAX_BYTES = 16 * 1024
MAX_DOTS = 512
MAX_DESCRIPTION = 90
REPO = "https://github.com/Karakatiza666/rocconstein/"


def slugs(path):
    # The anchors that GitHub gives the headings of a Markdown file.
    out, seen, fence = set(), {}, False
    for line in open(path, encoding="utf-8"):
        if line.startswith("```"):
            fence = not fence
            continue
        m = None if fence else re.match(r"#{1,6} +(.*?) *#* *$", line.rstrip("\n"))
        if not m:
            continue
        s = re.sub(r"[^\w\- ]", "", m.group(1).strip().lower()).replace(" ", "-")
        n = seen.get(s, 0)
        seen[s] = n + 1
        out.add(s if n == 0 else f"{s}-{n}")
    return out


def check_docs(url):
    if not isinstance(url, str) or not re.fullmatch(r"https://[^\s/?#\x00-\x1f\x7f][^\s\x00-\x1f\x7f]*", url):
        return ["docs: not a URL that starts with https:// and has a host"]
    if len(url.encode()) > 500:
        return ["docs: longer than 500 bytes"]
    m = re.fullmatch(re.escape(REPO) + r"(blob|tree)/main/([^#?]+)(?:#(.+))?", url)
    if not url.startswith(REPO):
        return []
    if not m:
        return [f"docs: a URL of this repo must be {REPO}blob/main/PATH or tree/main/PATH"]
    kind, rel, anchor = m.groups()
    path = os.path.join(ROOT, rel)
    if kind == "blob" and not os.path.isfile(path) or kind == "tree" and not os.path.isdir(path):
        return [f"docs: {rel} is not a {'file' if kind == 'blob' else 'folder'} of the repo"]
    if anchor and (not rel.endswith(".md") or anchor not in slugs(path)):
        return [f"docs: {rel} has no heading #{anchor}"]
    return []


def check_text(data):
    # The faults of one package.toml (bytes); an empty list when it is good.
    import tomllib

    if len(data) > MAX_BYTES:
        return [f"larger than {MAX_BYTES} bytes ({len(data)})"]
    try:
        doc = tomllib.loads(data.decode("utf-8"))
    except (UnicodeDecodeError, tomllib.TOMLDecodeError) as e:
        return [f"not valid TOML: {e}"]
    if data.count(b".") > MAX_DOTS:
        return [f"more than {MAX_DOTS} bytes '.'"]
    bad = [f"unknown key {k!r} (known: {', '.join(KEYS)})" for k in sorted(set(doc) - set(KEYS))]
    bad += [f"{k}: missing" for k in KEYS if k not in doc]
    if "description" in doc:
        d = doc["description"]
        if not isinstance(d, str) or not 1 <= len(d) <= MAX_DESCRIPTION:
            bad.append(f"description: not a string of 1 to {MAX_DESCRIPTION} characters")
        elif d != d.strip() or "  " in d or re.search(r"[\x00-\x1f\x7f-\x9f`*]", d):
            bad.append("description: not one line of plain text (no newline, control character, backtick, star, double or outer space)")
    if "tags" in doc:
        t = doc["tags"]
        if not isinstance(t, list) or len(t) > 8:
            bad.append("tags: not a list of at most 8")
        else:
            for x in t:
                if not isinstance(x, str) or not re.fullmatch(r"(?=.{1,30}\Z)[a-z0-9]([a-z0-9-]*[a-z0-9])?", x):
                    bad.append(f"tags: {x!r} is not 1 to 30 of a-z, 0-9 and - (not - first or last)")
                elif x in DROPPED:
                    bad.append(f"tags: Talon drops {x!r}")
            if len(set(map(str, t))) != len(t):
                bad.append("tags: a tag is there two times")
    if "license" in doc:
        s = doc["license"]
        if not isinstance(s, str) or len(s) > 100 or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9.+-]*", s):
            bad.append("license: not an SPDX id of at most 100 bytes")
    if "docs" in doc:
        bad += check_docs(doc["docs"])
    return bad


def check_file(path):
    try:
        data = open(path, "rb").read()
    except OSError as e:
        return [f"cannot read: {e}"]
    return check_text(data)


def folders():
    return sorted(os.path.basename(os.path.dirname(p)) for p in glob.glob(os.path.join(ROOT, "packages", "*", "main.roc")))


def check_all():
    bad = []
    for d in folders():
        bad += [f"packages/{d}/package.toml: {b}" for b in check_file(os.path.join(ROOT, "packages", d, "package.toml"))]
    for p in glob.glob(os.path.join(ROOT, "packages", "*", "package.toml")):
        if os.path.basename(os.path.dirname(p)) not in folders():
            bad.append(f"{os.path.relpath(p, ROOT)}: a folder with no main.roc is not released")
    for d in folders():
        want = f'docs = "{REPO}tree/main/packages/{d}"'
        path = os.path.join(ROOT, "packages", d, "package.toml")
        if os.path.isfile(path) and want not in open(path, encoding="utf-8").read().splitlines():
            bad.append(f"packages/{d}/package.toml: must have the line {want}")
    for b in bad:
        print(f"package-toml: {b}", file=sys.stderr)
    if bad:
        sys.exit(1)
    print(f"package-toml: {len(folders())} package.toml files pass")


def self_test():
    good = open(os.path.join(ROOT, "packages", "core", "package.toml"), "rb").read().decode()
    assert not check_text(good.encode()), check_text(good.encode())

    def sub(old, new):
        assert re.search(old, good, re.M), old
        return re.sub(old, new, good, count=1, flags=re.M)

    base = REPO + "blob/main/"
    mutants = {
        "no description": sub(r'^description = .*$', ""),
        "no tags": sub(r"^tags = .*$", ""),
        "no license": sub(r"^license = .*$", ""),
        "no docs": sub(r"^docs = .*$", ""),
        "description of 91 characters": sub(r'^description = ".*"$', 'description = "' + "a" * 91 + '"'),
        "empty description": sub(r'^description = ".*"$', 'description = ""'),
        "description of two lines": sub(r'^description = ".*"$', 'description = """one\ntwo"""'),
        "description with two spaces": sub(r'^description = ".*"$', 'description = "a  b"'),
        "tag with - first": sub(r"^tags = \[", 'tags = ["-x", '),
        "docs with no host": sub(r'^docs = ".*"$', 'docs = "https:///x"'),
        "docs of 501 bytes": sub(r'^docs = ".*"$', 'docs = "https://example.com/' + "a" * 481 + '"'),
        "license of 101 bytes": sub(r'^license = ".*"$', 'license = "' + "a" * 101 + '"'),
        "more than 512 dots": good + "# " + "." * MAX_DOTS + "\n",
        "description with a backtick": sub(r'^description = ".*"$', 'description = "the `View` type"'),
        "upper-case tag": sub(r"^tags = \[", 'tags = ["Ui", '),
        "9 tags": sub(r"^tags = .*$", "tags = [" + ", ".join(f'"t{i}"' for i in range(9)) + "]"),
        "tag of 31 characters": sub(r"^tags = \[", 'tags = ["' + "a" * 31 + '", '),
        "dropped tag roc": sub(r"^tags = \[", 'tags = ["roc", '),
        "tag two times": sub(r"^tags = \[", 'tags = ["x", "x", '),
        "tags as a string": sub(r"^tags = .*$", 'tags = "ui"'),
        "docs with http://": sub(r'^docs = ".*"$', 'docs = "http://example.com/"'),
        "docs to a missing file": sub(r'^docs = ".*"$', f'docs = "{base}docs/NO_SUCH.md"'),
        "docs to a missing heading": sub(r'^docs = ".*"$', f'docs = "{base}README.md#no-such-heading"'),
        "license with a space": sub(r'^license = ".*"$', 'license = "UPL 1.0"'),
        "unknown key": good + '\nicon = "x.png"\n',
        "key examples": good + 'examples = "x"\n',
        "invalid TOML": good + "\n[broken\n",
        "file larger than 16 KiB": good + "\n# " + "x" * MAX_BYTES + "\n",
    }
    edge = sub(r'^description = ".*"$', 'description = "' + "a" * MAX_DESCRIPTION + '"')
    assert not check_text(edge.encode()), check_text(edge.encode())
    failed = []
    for what, text in mutants.items():
        got = check_text(text.encode())
        print(f"package-toml self-test: {what}: {'fails (good)' if got else 'PASSES (bad)'}{': ' + got[0] if got else ''}")
        if not got:
            failed.append(what)
    if failed:
        sys.exit(f"package-toml self-test: {len(failed)} cases are wrong: {failed}")
    print(f"package-toml self-test: pass ({len(mutants)} mutants fail, the good file passes)")


def main(argv):
    if argv == []:
        check_all()
    elif argv == ["--self-test"]:
        self_test()
    elif len(argv) >= 2 and argv[0] == "check":
        bad = [f"{p}: {b}" for p in argv[1:] for b in check_file(p)]
        for b in bad:
            print(f"package-toml: {b}", file=sys.stderr)
        sys.exit(1 if bad else 0)
    else:
        sys.exit("".join(l[2:] for l in open(os.path.abspath(__file__)).readlines()[1:6]).rstrip())


if __name__ == "__main__":
    main(sys.argv[1:])
