#!/bin/bash
# Unit tests for lib/check_no_secrets.py, the guard every build runs before it
# packs: no private key, keystore, config.yml or live MediaMTX token may leave
# the build host inside an installer, .deb, .rpm or offline bundle.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/lib/assert.sh
. "$HERE/../lib/assert.sh"
harness_paths

CHECK="$HERE/../../lib/check_no_secrets.py"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/c4raven-secrets.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

fresh() { rm -rf "$WORK/t"; mkdir -p "$WORK/t/usr/share/c4raven-server"; }
run() { python3 -I "$CHECK" "$WORK/t" >"$WORK/out" 2>&1; }

echo "== clean tree passes"
fresh
echo 'print("hi")' > "$WORK/t/usr/share/c4raven-server/app.py"
printf 'runOnReady: curl -s http://localhost:8081/x?event=ready&token=MTX_TOKEN\n' \
  > "$WORK/t/usr/share/c4raven-server/mediamtx.yml"
# Library code that only names the PEM header (cryptography's ssh.py) is not a key.
printf '_PEM = b"-----BEGIN OPENSSH PRIVATE KEY-----"\n' > "$WORK/t/usr/share/c4raven-server/ssh.py"
t_true "a tree with only code, a template token and a bare PEM header passes" -- run

echo "== real private key fails"
fresh
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "$WORK/t/usr/share/c4raven-server/stray.pem" 2>/dev/null
t_false "a PEM private key (even named .pem) is refused" -- run
t_has "$(cat "$WORK/out")" "PEM private key" "...and named as one"

echo "== keystores and config files fail"
for f in server.key user.p12 fed.jks config.yml .env; do
  fresh
  echo x > "$WORK/t/usr/share/c4raven-server/$f"
  t_false "$f is refused" -- run
done

echo "== a key inside a wheel fails"
fresh
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:1024 -out "$WORK/k.pem" 2>/dev/null
python3 -I -c 'import sys, zipfile; z = zipfile.ZipFile(sys.argv[1], "w"); z.write(sys.argv[2], "raven/data/leftover.txt"); z.close()' \
  "$WORK/t/usr/share/c4raven-server/raven-1.0-py3-none-any.whl" "$WORK/k.pem"
t_false "a key hidden in a wheel member is refused" -- run
t_has "$(cat "$WORK/out")" "raven-1.0-py3-none-any.whl!raven/data/leftover.txt" "...with its path inside the wheel"

echo "== a filled-in MediaMTX token fails"
fresh
printf 'runOnReady: curl -s http://localhost:8081/x?event=ready&token=Q2xhdWRlV2FzSGVyZTEyMzQ1Ng\n' \
  > "$WORK/t/usr/share/c4raven-server/mediamtx.yml"
t_false "a real webhook token in mediamtx.yml is refused" -- run

echo "== third-party test fixtures are skipped"
fresh
mkdir -p "$WORK/t/usr/lib/python3/site-packages/twisted/test"
cp "$WORK/k.pem" "$WORK/t/usr/lib/python3/site-packages/twisted/test/server.pem"
t_true "a key under a tests/ directory passes" -- run

t_summary "test-secrets"
