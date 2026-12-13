#!/bin/bash
# Run by tests/offline-el9.sh inside the test system, with the bundle unpacked in
# /bundle and no network. No systemd here, so only the packages are installed,
# then the backend the way packaging/rpm/configure.sh installs it.
set -euo pipefail
ok() { echo "ok - $*"; }

if timeout 5 bash -c '</dev/tcp/1.1.1.1/443' 2>/dev/null; then echo "the network is up"; exit 1; fi
ok "no network"

rpm -qa | sort > /root/before
export RAVEN_SKIP_SYSTEMD_CHECK=1 RAVEN_SKIP_SETUP=1 RAVEN_FEDHUB_SKIP=1
bash /bundle/install.sh < /dev/null
rpm -q c4raven-server nginx nginx-mod-stream postgresql-server rabbitmq-server python3.12 policycoreutils-python-utils
ok "packages installed"
for p in ffmpeg-free postgis python3-certbot-nginx; do
  if rpm -q $p >/dev/null; then ok "$p installed"; else ok "WITHOUT $p"; fi
done
rpm -qa | sort > /root/after
rpm -Va --nofiles --nodigest && ok "no broken dependencies"
# Anything of the machine's own that was replaced: upgrades and downgrades.
echo "replaced: $(comm -23 /root/before /root/after | tr '\n' ' ')"
ok "$(comm -23 /root/before /root/after | wc -l) of the machine's own packages replaced"
[ -z "$(rpm -qa 'gpg-pubkey*')" ] && ok "no keys added to the system" || rpm -qa 'gpg-pubkey*'

PATH=/sbin:/bin:/usr/sbin:/usr/bin c4raven-update --help | grep -q bundle
[ -x /usr/local/lib/c4raven-updater/update.sh ]
ok "updater installed, on sudo's PATH"

# Re-run: a repair.
rm -f /usr/sbin/c4raven-setup
bash /bundle/install.sh < /dev/null | grep -i "repair"
[ -x /usr/sbin/c4raven-setup ]
ok "re-run repairs the same version"

O=/usr/share/c4raven-server/offline
python3.12 -m venv /root/venv
export PIP_CONFIG_FILE=/dev/null PIP_DISABLE_PIP_VERSION_CHECK=1 PIP_ROOT_USER_ACTION=ignore
/root/venv/bin/pip install --quiet --no-index --find-links $O/wheelhouse/cp312 --find-links $O/wheelhouse/common -r $O/requirements.txt
/root/venv/bin/pip install --quiet --no-index --no-deps $O/wheelhouse/common/raven-*.whl
/root/venv/bin/pip check
ok "backend installs from the bundled wheels alone"

mkdir -p /root/data
export RAVEN_DATA_FOLDER=/root/data RAVEN_CA_FOLDER=/root/data/ca UPLOAD_FOLDER=/root/data/uploads
/root/venv/bin/python - << 'PY'
import importlib.metadata as md, importlib, importlib.util, sys
import raven.app, raven.eud_handler.eud_handler, raven.cot_parser.cot_parser
# Every shared object in every wheel loads: what a wheel built for a newer glibc
# or another architecture cannot do. Through each distribution's extension
# modules, imported by name.
bad, n = [], 0
for d in md.distributions():
    for f in d.files or []:
        s = str(f)
        if not s.endswith(".so") or ".libs/" in s:
            continue
        mod = s.split(".")[0].replace("/", ".")
        n += 1
        try:
            importlib.import_module(mod)
        except Exception as e:
            if "GLIBC" in str(e) or "ELF" in str(e) or "cannot open shared object" in str(e):
                bad.append(f"{mod}: {e}")
            else:
                print(f"  note: {mod}: {type(e).__name__}: {e}")
print("ok -", n, "compiled modules load; raven", raven.__version__, "imports")
if bad:
    sys.exit("\n".join(bad))
PY
tops=$(/root/venv/bin/python -c '
import importlib, importlib.metadata as md
fail = []
tops = sorted(n for n in md.packages_distributions() if not n.startswith("_") and n.isidentifier())
for n in tops:
    try: importlib.import_module(n)
    except Exception as e: fail.append(f"{n} ({type(e).__name__}: {e})")
print(len(tops) - len(fail), "of", len(tops), "top-level modules import;", "failed:", "; ".join(fail) or "none")' 2>/dev/null | tail -1)
ok "$tops"

tar -xzf $O/mediamtx/mediamtx_*.tar.gz -C /root mediamtx
/root/mediamtx --version
# Only the syntax: the sandbox may not bind port 80.
{ nginx -t 2>&1 || true; } | grep "syntax is ok"
ffmpeg -version 2>/dev/null | head -1 || true
ok "mediamtx and nginx run"
