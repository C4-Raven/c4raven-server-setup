#!/bin/bash
# Unit tests for lib/collect_licenses.py: the offline build writes every
# bundled package's licence into the bundle and must refuse a package whose
# licence cannot ship alongside GPL-3.0 code.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/lib/assert.sh
. "$HERE/../lib/assert.sh"
harness_paths

COLLECT="$HERE/../../lib/collect_licenses.py"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/c4raven-licenses.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

# wheel NAME LICENSE [CLASSIFIER...] -- a minimal wheel with a LICENSE file
wheel() {
  local name=$1 lic=$2; shift 2
  python3 -I - "$WORK/wh" "$name" "$lic" "$@" <<'PY'
import sys, zipfile
out, name, lic, *cls = sys.argv[1:]
meta = f"Metadata-Version: 2.1\nName: {name}\nVersion: 1.0\nLicense: {lic}\n"
meta += "".join(f"Classifier: License :: {c}\n" for c in cls)
with zipfile.ZipFile(f"{out}/{name}-1.0-py3-none-any.whl", "w") as z:
    z.writestr(f"{name}-1.0.dist-info/METADATA", meta)
    z.writestr(f"{name}-1.0.dist-info/LICENSE", f"{lic} licence text for {name}\n")
PY
}
run() { python3 -I "$COLLECT" wheels "$WORK/out.txt" "$WORK/wh" >"$WORK/log" 2>&1; }

echo "== compatible wheels pass and are written out"
rm -rf "$WORK/wh"; mkdir -p "$WORK/wh"
wheel goodpkg MIT
wheel raven GPL-3.0-or-later
# androguard/qrcode carry this classifier next to their real licence.
wheel oddpkg "Apache-2.0" "Other/Proprietary License"
t_true "MIT + Apache-with-stray-classifier wheels pass" -- run
t_has "$(cat "$WORK/out.txt")" "MIT licence text for goodpkg" "...and the licence text is reproduced"
t_false "Raven's own wheel is not listed as third-party" -- grep -q 'raven 1.0' "$WORK/out.txt"

echo "== incompatible licences fail"
for lic in "SSPL-1.0" "Proprietary" "CC-BY-NC-4.0" "BUSL-1.1"; do
  rm -rf "$WORK/wh"; mkdir -p "$WORK/wh"
  wheel badpkg "$lic"
  t_false "$lic is refused" -- run
done
rm -rf "$WORK/wh"; mkdir -p "$WORK/wh"
wheel badpkg "" "Other/Proprietary License"
t_false "a wheel whose only licence is Other/Proprietary is refused" -- run

echo "== node mode walks dependencies, not devDependencies"
U="$WORK/ui"; rm -rf "$U"; mkdir -p "$U/node_modules/a/node_modules/b" "$U/node_modules/dev"
echo '{"dependencies":{"a":"1"},"devDependencies":{"dev":"1"}}' > "$U/package.json"
echo '{"name":"a","version":"1.0.0","license":"MIT","dependencies":{"b":"1"}}' > "$U/node_modules/a/package.json"
echo '{"name":"b","version":"2.0.0","license":"ISC"}' > "$U/node_modules/a/node_modules/b/package.json"
echo '{"name":"dev","version":"3.0.0","license":"SSPL-1.0"}' > "$U/node_modules/dev/package.json"
t_true "a dependency tree with a nested package passes" -- python3 -I "$COLLECT" node "$U" "$WORK/ui.txt"
t_true "...the nested dependency is listed" -- grep -qE '^  b +2\.0\.0 +ISC' "$WORK/ui.txt"
t_false "...and the SSPL devDependency is not" -- grep -q '^  dev ' "$WORK/ui.txt"

t_summary test-licenses
