#!/usr/bin/env python3
"""Write the third-party licence notices for what a Raven bundle ships.

  python3 -I collect_licenses.py wheels OUT DIR [DIR ...]
      Every .whl under the DIRs (the bundle's wheelhouse, i.e. exactly the
      Python code that ships), with its declared licence and the full text
      of each licence file inside the wheel. Raven's own wheel is skipped.

  python3 -I collect_licenses.py node UI_DIR OUT
      Every package reachable from UI_DIR/package.json's "dependencies"
      through node_modules (yarn nodeLinker: node-modules) -- the code the
      web UI bundle is built from. devDependencies are build tools and are
      not shipped.

Both modes exit non-zero if a package declares a licence that cannot be
combined with GPL-3.0 (see INCOMPATIBLE), so a dependency bump that pulls
one in fails the build instead of shipping.
"""
import json
import os
import re
import sys

LICENSE_FILE = re.compile(r"(LICEN[CS]E|COPYING|NOTICE|AUTHORS)([.-].*)?$", re.I)
# Licences that may not be combined with GPL-3.0 code in one distributed work.
INCOMPATIBLE = re.compile(
    r"\b(SSPL|BUSL|Business Source|Commons Clause|CC-BY-NC|Non-?Commercial|"
    r"Elastic License|JSON License|Proprietary|UNLICENSED|GPL-2\.0-only|GPLv2 only)\b",
    re.I,
)


# Packages whose wheel declares no licence at all; checked against upstream.
KNOWN = {
    "flask-cors": "MIT (upstream LICENSE, github.com/corydolphin/flask-cors)",
    "matplotlib-inline": "BSD-3-Clause (upstream LICENSE, github.com/ipython/matplotlib-inline)",
}


def _declared_python(meta):
    if (meta["Name"] or "").lower() in KNOWN:
        return KNOWN[meta["Name"].lower()]
    if meta.get("License-Expression"):
        return meta["License-Expression"]
    classifiers = [c.split("::")[-1].strip() for c in meta.get_all("Classifier") or []
                   if c.startswith("License ::")]
    lic = (meta.get("License") or "").strip()
    if lic and "\n" not in lic and len(lic) < 100:
        classifiers.insert(0, lic)
    return "; ".join(dict.fromkeys(classifiers)) or "UNKNOWN"


def wheel_entries(dirs):
    import email.parser
    import zipfile

    seen = {}
    for d in dirs:
        for root, _, files in os.walk(d):
            for f in sorted(files):
                if not f.endswith(".whl"):
                    continue
                with zipfile.ZipFile(os.path.join(root, f)) as z:
                    names = z.namelist()
                    meta_name = next(n for n in names if re.fullmatch(r"[^/]+\.dist-info/METADATA", n))
                    meta = email.parser.Parser().parsestr(z.read(meta_name).decode("utf-8", "replace"))
                    name = meta["Name"]
                    # Raven is not third-party; one entry per package even
                    # when a C extension ships one wheel per Python version.
                    if name.lower() == "raven" or name.lower() in seen:
                        continue
                    info = meta_name.split("/")[0]
                    texts = [(n, z.read(n).decode("utf-8", "replace")) for n in names
                             if n.startswith(info + "/") and LICENSE_FILE.match(os.path.basename(n))]
                seen[name.lower()] = (name, meta["Version"], _declared_python(meta), texts)
    return sorted(seen.values(), key=lambda e: e[0].lower())


def _node_license(pkg):
    lic = pkg.get("license") or pkg.get("licenses") or "UNKNOWN"
    if isinstance(lic, dict):
        lic = lic.get("type", "UNKNOWN")
    if isinstance(lic, list):
        lic = " OR ".join(x.get("type", "?") if isinstance(x, dict) else str(x) for x in lic)
    return str(lic)


def node_entries(ui_dir):
    def resolve(name, from_dir):
        # Node's lookup: nearest node_modules/<name> walking up to ui_dir.
        d = from_dir
        while True:
            cand = os.path.join(d, "node_modules", name)
            if os.path.isfile(os.path.join(cand, "package.json")):
                return cand
            if os.path.samefile(d, ui_dir) or os.path.dirname(d) == d:
                return None
            d = os.path.dirname(d)

    with open(os.path.join(ui_dir, "package.json")) as fh:
        root = json.load(fh)
    todo = [(n, ui_dir) for n in root.get("dependencies", {})]
    found, missing = {}, []
    while todo:
        name, from_dir = todo.pop()
        path = resolve(name, from_dir)
        if path is None:
            missing.append(name)
            continue
        real = os.path.realpath(path)
        if real in found:
            continue
        with open(os.path.join(path, "package.json")) as fh:
            pkg = json.load(fh)
        texts = []
        for f in sorted(os.listdir(path)):
            if LICENSE_FILE.match(f) and os.path.isfile(os.path.join(path, f)):
                with open(os.path.join(path, f), encoding="utf-8", errors="replace") as fh:
                    texts.append((f, fh.read()))
        found[real] = (pkg.get("name", name), pkg.get("version", "?"), _node_license(pkg), texts)
        deps = dict(pkg.get("dependencies", {}))
        deps.update(pkg.get("optionalDependencies", {}))
        todo.extend((n, path) for n in deps)
    # An optional dependency for another platform is legitimately absent.
    unique = {(e[0], e[1]): e for e in found.values()}
    entries = sorted(unique.values(), key=lambda e: (e[0].lower(), e[1]))
    return entries, sorted(set(missing))


def _incompatible(declared):
    # Some packages add the "Other/Proprietary License" trove classifier next to
    # their real licence (androguard: Apache-2.0, qrcode: BSD); only a package
    # whose sole declared licence is incompatible counts.
    parts = [p.strip() for p in declared.split(";")]
    real = [p for p in parts if p != "Other/Proprietary License"]
    return bool(real) is False or all(INCOMPATIBLE.search(p) for p in real)


def write(out, title, entries):
    bad = [e for e in entries if _incompatible(e[2]) and e[2] != "UNKNOWN"]
    unknown = [e for e in entries if e[2] == "UNKNOWN" and not e[3]]
    with open(out, "w", encoding="utf-8") as fh:
        fh.write(f"{title}\n{'=' * len(title)}\n\n")
        fh.write("Each package below is distributed under its own licence, reproduced\n"
                 "after the summary. Raven itself is GPL-3.0-or-later; see LICENSE and NOTICE.\n\n")
        w = max((len(e[0]) for e in entries), default=10)
        for name, ver, lic, _ in entries:
            fh.write(f"  {name:<{w}}  {ver:<12}  {lic}\n")
        for name, ver, lic, texts in entries:
            fh.write(f"\n\n{'-' * 72}\n{name} {ver} -- {lic}\n{'-' * 72}\n")
            if not texts:
                fh.write("(no licence file shipped in the package; declared licence above)\n")
            for fname, text in texts:
                fh.write(f"\n[{fname}]\n\n{text.rstrip()}\n")
    print(f"  {len(entries)} packages -> {out}")
    for e in unknown:
        print(f"  warning: {e[0]} {e[1]} declares no licence and ships no licence file")
    if bad:
        for e in bad:
            print(f"  error: {e[0]} {e[1]} is {e[2]}, which cannot ship in a GPL-3.0 work",
                  file=sys.stderr)
        sys.exit(1)


def main(argv):
    if len(argv) >= 4 and argv[1] == "wheels":
        write(argv[2], "Third-party Python packages bundled with Raven", wheel_entries(argv[3:]))
    elif len(argv) == 4 and argv[1] == "node":
        entries, missing = node_entries(os.path.abspath(argv[2]))
        for m in missing:
            print(f"  note: {m} not installed (optional dependency for another platform)")
        write(argv[3], "Third-party JavaScript packages bundled in the Raven web UI", entries)
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main(sys.argv)
