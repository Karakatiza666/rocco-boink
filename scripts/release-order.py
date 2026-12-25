#!/usr/bin/env python3
# The text work of scripts/release.sh and scripts/release-check.sh.
#   python3 -I scripts/release-order.py order                          the folders to release, dependencies first
#   python3 -I scripts/release-order.py rewrite MAIN URLS              relative dependencies of MAIN to URLs
#   python3 -I scripts/release-order.py manifest NEW VERSION COMMIT RUN ROC BASE
#   python3 -I scripts/release-order.py headers DIR                    each bundle of DIR depends only on bundles of DIR
#   python3 -I scripts/release-order.py all-package DIR OUT            a package that imports every exposed module
#   python3 -I scripts/release-order.py examples TREE DIR BOINK_URLS   the paths of TREE to the URLs of DIR and of roc-boink
import glob, hashlib, json, os, re, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
# The app aliases of header.roc, as in the examples. Another folder: its name without `-`.
ALIASES = {"core": "rb", "math": "math", "gpu": "rbgpu", "gpu-prims": "prims", "phys-cpu": "cpu",
           "phys-worker": "worker", "phys-gpu": "gpu", "phys-auto": "auto", "phys-conformance": "conformance",
           "particles": "fx"}
DEP = re.compile(r'"((?:\.\.?/)[^"]*\.roc)"')


def packages():
    return sorted(os.path.basename(os.path.dirname(p)) for p in glob.glob(os.path.join(ROOT, "packages", "*", "main.roc")))


def header(text):
    # The part of a main.roc before the first closing brace of the header record.
    text = re.sub(r"(?m)^\s*#.*\n?", "", text)
    return text[: text.index("}") + 1]


def deps(name):
    out = []
    for path in DEP.findall(header(open(os.path.join(ROOT, "packages", name, "main.roc")).read())):
        m = re.fullmatch(r"\.\./([^/]+)/main\.roc", path)
        if not m or m.group(1) not in packages():
            sys.exit(f"release-order: packages/{name}/main.roc: the dependency {path} is not a package of this repo")
        out.append(m.group(1))
    return out


def order():
    done, busy = [], []

    def add(name):
        if name in done:
            return
        if name in busy:
            sys.exit("release-order: a dependency cycle: " + " -> ".join(busy + [name]))
        busy.append(name)
        for d in deps(name):
            add(d)
        busy.pop()
        done.append(name)

    for name in packages():
        add(name)
    return done


def urls(dist):
    return dict(line.split() for line in open(os.path.join(dist, "urls.txt")) if line.strip())


def rewrite(main, urls_file):
    known = dict(line.split() for line in open(urls_file) if line.strip())
    text = open(main).read()

    def sub(m):
        path = m.group(1)
        name = path.split("/")[1]
        if name not in known:
            sys.exit(f"release-order: {main}: {name} has no bundle yet")
        return f'"{known[name]}"'

    new = DEP.sub(sub, text)
    if DEP.search(header(new)):
        sys.exit(f"release-order: {main}: a path dependency is left")
    open(main, "w").write(new)


def exposed(name):
    m = re.search(r"package\s*\[([^\]]*)\]", header(open(os.path.join(ROOT, "packages", name, "main.roc")).read()))
    return [s.strip() for s in m.group(1).split(",") if s.strip()]


def alias(name):
    return ALIASES.get(name, name.replace("-", ""))


def manifest(new, version, commit, run, roc, base):
    files = []
    for name, url in urls(new).items():
        file = url.rsplit("/", 1)[1]
        data = open(os.path.join(new, file), "rb").read()
        files.append({"name": name, "kind": "package", "alias": alias(name), "modules": exposed(name),
                      "hash": file[len(name) + 1 : -len(".tar.zst")], "file": file, "url": url,
                      "sha256": hashlib.sha256(data).hexdigest(), "bytes": len(data)})
    names = [f["alias"] for f in files] + ["pf", "roc"]
    if len(set(names)) != len(names):
        sys.exit(f"release-order: two packages have one app alias: {sorted(names)}")
    with open(os.path.join(new, "manifest.json"), "w") as f:
        json.dump({"version": version, "commit": commit, "run": run, "roc": roc, "base_url": base,
                   "files": files}, f, indent=2)
        f.write("\n")
    with open(os.path.join(new, "header.roc"), "w") as f:
        f.write(f"# An app with rocconstein {version}. Set pf to the platform of your host.\n")
        f.write("# Delete the packages that the app does not use.\n")
        f.write('app [Model, main] {\n\tpf: platform "<URL of the platform of your host>",\n')
        f.write("".join(f'\t{x["alias"]}: "{x["url"]}",\n' for x in sorted(files, key=lambda x: x["alias"])))
        f.write(f'\troc: "{roc}",\n}}\n')


def headers(dist):
    known = set(urls(dist).values())
    for name, url in urls(dist).items():
        file = os.path.join(dist, url.rsplit("/", 1)[1])
        text = subprocess.run(["tar", "--zstd", "-xOf", file, "main.roc"], check=True,
                              capture_output=True, text=True).stdout
        head = header(text)
        for dep in re.findall(r'"([^"]*(?:\.roc|\.tar\.zst))"', head):
            if dep not in known:
                sys.exit(f"release-order: {name}: the dependency {dep} is not a bundle of this release")


def all_package(dist, out):
    doc = json.load(open(os.path.join(dist, "manifest.json")))
    modules = [m for f in doc["files"] for m in f["modules"]]
    with open(os.path.join(out, "main.roc"), "w") as f:
        f.write("package [All] {\n")
        f.write("".join(f'\t{x["alias"]}: "{x["url"]}",\n' for x in doc["files"]))
        f.write(f'\troc: "{doc["roc"]}",\n}}\n')
    with open(os.path.join(out, "All.roc"), "w") as f:
        for x in doc["files"]:
            for m in x["modules"]:
                # Two packages can have a module of one name (Golden, Field).
                as_ = f' as {x["alias"].capitalize()}{m}' if modules.count(m) > 1 else ""
                f.write(f"import {x['alias']}.{m}{as_}\n")
        f.write("\nAll := [].{}\n")


def examples(tree, dist, boink_urls):
    doc = json.load(open(os.path.join(dist, "manifest.json")))
    known = {f["name"]: f["url"] for f in doc["files"]}
    boink = dict(line.split() for line in open(boink_urls) if line.strip())
    fixed = {"packages/core/main.roc": boink["roc-boink-core"], "packages/html/main.roc": boink["roc-boink-html"],
             "platforms/web/main.roc": boink["roc-boink-web"]}

    def sub(m):
        path = m.group(1)
        b = re.fullmatch(r"(?:\.\./)+\.tmp/roc-boink/(.+)", path)
        if b and b.group(1) in fixed:
            return f'"{fixed[b.group(1)]}"'
        p = re.fullmatch(r"(?:\.\./)+packages/([^/]+)/main\.roc", path)
        if p and p.group(1) in known:
            return f'"{known[p.group(1)]}"'
        # The adapter of roc-boink (scripts/rocco-adapter.sh): its bundle, when that release has it.
        if re.fullmatch(r"(?:\.\./)+\.tmp/rocco/main\.roc", path) and "rocco" in boink:
            return f'"{boink["rocco"]}"'
        return m.group(0)

    bad = []
    for path in glob.glob(os.path.join(tree, "**", "*.roc"), recursive=True):
        text = open(path).read()
        if not re.search(r"(?m)^(app|package)\b", text):
            continue
        new = DEP.sub(sub, text)
        open(path, "w").write(new)
        # A path that stays in the examples (one example imports the package of another) is good.
        here, top = os.path.dirname(path), os.path.abspath(tree) + os.sep
        bad += [f"{os.path.relpath(path, tree)}: {d}" for d in DEP.findall(header(new))
                if d.startswith("../") and not os.path.abspath(os.path.join(here, d)).startswith(top)]
    if bad:
        sys.exit("release-order: paths left in the examples: " + ", ".join(bad))


def main(argv):
    cmd, args = argv[0], argv[1:]
    if cmd == "order":
        print("\n".join(order()))
    else:
        {"rewrite": rewrite, "manifest": manifest, "headers": headers, "all-package": all_package, "examples": examples}[cmd](*args)


if __name__ == "__main__":
    main(sys.argv[1:])
