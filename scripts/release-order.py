#!/usr/bin/env python3
# The text work of scripts/release.sh and scripts/release-check.sh.
#   python3 -I scripts/release-order.py order                          the folders to release, dependencies first
#   python3 -I scripts/release-order.py rewrite MAIN CORE_URL URLS     relative dependencies of MAIN to URLs
#   python3 -I scripts/release-order.py manifest NEW VERSION COMMIT RUN ROC BASE CORE HTML WEB BOINK_COMMIT
#   python3 -I scripts/release-order.py all-app DIR OUT                an app that imports every exposed module
#   python3 -I scripts/release-order.py examples TREE DIR              the paths of TREE to the URLs of DIR
import glob, hashlib, json, os, re, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CORE = "../../.tmp/roc-boink/packages/core/main.roc"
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
        if path == CORE:
            continue
        m = re.fullmatch(r"\.\./([^/]+)/main\.roc", path)
        if not m or m.group(1) not in packages():
            sys.exit(f"release-order: packages/{name}/main.roc: the dependency {path} is not a package of this repo or roc-boink's core")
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


def rewrite(main, core, urls_file):
    known = dict(line.split() for line in open(urls_file) if line.strip())
    text = open(main).read()

    def sub(m):
        path = m.group(1)
        if path == CORE:
            return f'"{core}"'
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


def manifest(new, version, commit, run, roc, base, core, html, web, boink_commit):
    files = []
    for name, url in urls(new).items():
        file = url.rsplit("/", 1)[1]
        data = open(os.path.join(new, file), "rb").read()
        files.append({"name": name, "kind": "package", "alias": alias(name), "modules": exposed(name),
                      "hash": file[len(name) + 1 : -len(".tar.zst")], "file": file, "url": url,
                      "sha256": hashlib.sha256(data).hexdigest(), "bytes": len(data)})
    names = [f["alias"] for f in files] + ["pf", "core", "html", "roc"]
    if len(set(names)) != len(names):
        sys.exit(f"release-order: two packages have one app alias: {sorted(names)}")
    boink = {"commit": boink_commit, "core_url": core, "html_url": html, "web_url": web}
    with open(os.path.join(new, "manifest.json"), "w") as f:
        json.dump({"version": version, "commit": commit, "run": run, "roc": roc, "base_url": base,
                   "roc_boink": boink, "files": files}, f, indent=2)
        f.write("\n")
    deps_ = sorted([("core", core), ("html", html)] + [(f["alias"], f["url"]) for f in files])
    with open(os.path.join(new, "header.roc"), "w") as f:
        f.write(f"# An app on roc-boink and rocconstein {version}. Delete the packages that the app does not use.\n")
        f.write(f'app [Model, main] {{\n\tpf: platform "{web}",\n')
        f.write("".join(f'\t{a}: "{u}",\n' for a, u in deps_))
        f.write(f'\troc: "{roc}",\n}}\n')


BODY = """
import core.App
import core.View
import core.Ctx
import html.Html

Model : { n : U64 }

init! : Str, Ctx(Model) => Model
init! = |_flags, _ctx| { n: 0 }

view : View(Model)
view = Html.el("button", [Html.on_click(|m| { n: m.n + 1 })], [Html.text_of(|m| m.n.to_str())])

main = App.{ init!, view }
"""


def all_app(dist, out):
    doc = json.load(open(os.path.join(dist, "manifest.json")))
    imports = "".join(f"import {f['alias']}.{m}\n" for f in doc["files"] for m in f["modules"])
    text = open(os.path.join(dist, "header.roc")).read() + BODY.replace("\nModel :", imports + "\nModel :", 1)
    open(out, "w").write(text)


def examples(tree, dist):
    doc = json.load(open(os.path.join(dist, "manifest.json")))
    known = {f["name"]: f["url"] for f in doc["files"]}
    boink = doc["roc_boink"]
    fixed = {"packages/core/main.roc": boink["core_url"], "packages/html/main.roc": boink["html_url"],
             "platforms/web/main.roc": boink["web_url"]}

    def sub(m):
        path = m.group(1)
        b = re.fullmatch(r"(?:\.\./)+\.tmp/roc-boink/(.+)", path)
        if b and b.group(1) in fixed:
            return f'"{fixed[b.group(1)]}"'
        p = re.fullmatch(r"(?:\.\./)+packages/([^/]+)/main\.roc", path)
        if p and p.group(1) in known:
            return f'"{known[p.group(1)]}"'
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
        {"rewrite": rewrite, "manifest": manifest, "all-app": all_app, "examples": examples}[cmd](*args)


if __name__ == "__main__":
    main(sys.argv[1:])
