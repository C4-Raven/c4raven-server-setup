#!/bin/bash
# Unit tests for the Rocky 9 offline bundle: the build script's guards, the
# checks install.sh makes before it changes anything, and c4raven-update.
# Nothing is built or installed. tests/offline-el9.sh does that.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/lib/assert.sh
. "$HERE/../lib/assert.sh"
harness_paths

WORK=$(mktemp -d "${TMPDIR:-/tmp}/c4raven-el9.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin"
# The scripts insist on root; pretend, so their next check is what is tested.
printf '#!/bin/sh\necho 0\n' > "$WORK/bin/id"
chmod 755 "$WORK/bin/id"
as_fake_root() { PATH="$WORK/bin:$PATH" "$@" 2>&1; }

# ===========================================================================
echo "== build-offline-el9.sh guards"
# ===========================================================================
out=$(env -u PKG_VERSION bash "$REPO_DIR/tools/build-offline-el9.sh" 2>&1); rc=$?
t_ne "$rc" 0 "refuses to run without PKG_VERSION"
t_has "$out" "PKG_VERSION" "and says so"
out=$(PKG_VERSION=2.5.24-1 bash "$REPO_DIR/tools/build-offline-el9.sh" 2>&1); rc=$?
t_ne "$rc" 0 "refuses a '-' in PKG_VERSION, which rpm reserves"

pat=$(sed -n "s/^NOT_BUNDLED='\(.*\)'$/\1/p" "$REPO_DIR/tools/build-offline-el9.sh")
t_eq "$(printf '%s\n' kernel-5.14.0-741.el9.x86_64.rpm kernel-core-5.14.0-741.el9.x86_64.rpm \
          kernel-modules-core-5.14.0-741.el9.x86_64.rpm linux-firmware-20261111-164.1.el9_9.noarch.rpm \
          iwl7260-firmware-25.30.13.0-164.1.el9_9.noarch.rpm kmod-libs-28-11.el9.x86_64.rpm \
          glibc-2.34-290.el9_9.x86_64.rpm | grep -vE "${pat:-unset}" | tr '\n' ' ')" \
     "kmod-libs-28-11.el9.x86_64.rpm glibc-2.34-290.el9_9.x86_64.rpm " \
     "kernels and firmware are left out of the bundle, libraries are not"

# ===========================================================================
echo "== install.sh for EL9"
# ===========================================================================
INST="$REPO_DIR/packaging/offline/install-el9.sh"
t_eq "$(grep -ohE '@[A-Z]+@' "$INST" | sort -u | tr '\n' ' ')" "@ARCH@ @VERSION@ " \
     "it has only the placeholders the build fills in"
t_eq "$(grep -ohE '@[A-Z]+@' "$REPO_DIR/packaging/offline/README-el9.txt" | sort -u | tr '\n' ' ')" "@ARCH@ @KEYS@ @VERSION@ " \
     "and so does the README"
if grep -qE '^ID="?(rocky|almalinux|rhel|centos|ol)"?' /etc/os-release 2>/dev/null; then
  t_ok "refusal on another distribution SKIPPED -- this is an EL machine"
else
  out=$(as_fake_root bash "$INST"); rc=$?
  t_ne "$rc" 0 "refuses a machine that is not EL9"
  t_has "$out" "Nothing was changed" "before touching anything"
fi
src=$(cat "$INST")
# /etc/os-release sets VERSION ("9.9 (Blue Onyx)") and more; reusing one of its
# names after sourcing it once made every upgrade look like one to "9.9".
t_eq "$(grep -cE '^(NAME|VERSION|ID|VARIANT|PRETTY_NAME)=' "$INST")" 0 "none of os-release's variable names are reused"
t_has "$src" "--disablerepo='*'" "no repository configured on the machine is used"
t_has "$src" "module_hotfixes=1" "an enabled module stream cannot hide the bundled packages"
t_has "$src" "best=0" "a newer package already installed is acceptable"
t_has "$(cat "$REPO_DIR/packaging/rpm/configure.sh")" 'RAVEN_SETUP_DEFER:-' \
      "the package's setup honours the RAVEN_SETUP_DEFER install.sh exports"

# ===========================================================================
echo "== install.sh for EL9: Federation Hub"
# ===========================================================================
# shellcheck source=tests/lib/offline-fedhub.sh
. "$REPO_DIR/tests/lib/offline-fedhub.sh"
offline_fedhub_tests "$INST" el9 x86_64 install-el9.sh takserver-fed-hub-5.6-RELEASE10.noarch.rpm takserver-fed-hub-docker-5.6-RELEASE-10.zip
fh_block() { sed -n '/^# >>> Federation Hub >>>/,/^# <<< Federation Hub <<</p' "$1"; }
t_ne "$(fh_block "$INST")" "" "the Federation Hub block is marked"
t_eq "$(fh_block "$INST")" "$(fh_block "$REPO_DIR/packaging/offline/install.sh")" \
     "it is the same in the Ubuntu and Rocky offline installers"
t_true "Federation Hub is asked about before anything changes (before the dnf setup)" -- \
  awk '/fh_decide$/ { f = 1 } /^T=\$\(mktemp/ { exit !f }' "$INST"
t_true "and installed after Raven's setup" -- \
  awk '/c4raven-setup \|\| die/ { f = 1 } /^fh_step$/ { exit !f }' "$INST"
t_true "the setup is told this script handles Federation Hub" -- grep -q 'RAVEN_FEDHUB_HANDLED=1 c4raven-setup' "$INST"

# ===========================================================================
echo "== verify-rpms.sh"
# ===========================================================================
mkdir -p "$WORK/repo" "$WORK/keys"
touch "$WORK/repo"/{signed-1.rpm,c4raven-server-2.5.24.rpm} "$WORK/keys/RPM-GPG-KEY-x"
cat > "$WORK/bin/rpmkeys" << 'STUB'
#!/bin/bash
# What rpm 4.16 prints, by file name.
case " $* " in *" --import "*) exit 0 ;; esac
for f in "$@"; do
  case "$f" in
    *signed-1.rpm)   [[ $f == *unsigned* ]] && echo "$f: digests OK" || echo "$f: digests signatures OK" ;;
    *foreign*.rpm)   echo "$f: digests SIGNATURES NOT OK" ;;
    *c4raven*.rpm)   echo "$f: digests OK" ;;
  esac
done
STUB
chmod 755 "$WORK/bin/rpmkeys"
as_fake_root bash "$REPO_DIR/packaging/offline/verify-rpms.sh" "$WORK/repo" "$WORK/keys" >/dev/null; rc=$?
t_eq "$rc" 0 "accepts signed packages plus the unsigned c4raven-server"
touch "$WORK/repo/unsigned-1.rpm"
out=$(as_fake_root bash "$REPO_DIR/packaging/offline/verify-rpms.sh" "$WORK/repo" "$WORK/keys"); rc=$?
t_ne "$rc" 0 "refuses any other unsigned package"
t_has "$out" "unsigned-1.rpm" "and names it"
mv "$WORK/repo/unsigned-1.rpm" "$WORK/repo/foreign-1.rpm"
as_fake_root bash "$REPO_DIR/packaging/offline/verify-rpms.sh" "$WORK/repo" "$WORK/keys" >/dev/null; rc=$?
t_ne "$rc" 0 "refuses a package signed by an unknown key"

# ===========================================================================
echo "== c4raven-update"
# ===========================================================================
UPD="$REPO_DIR/packaging/offline/c4raven-update"
out=$(bash "$UPD" --help)
t_has "$out" "sudo c4raven-update BUNDLE.tar" "--help works without root"
t_hasnt "$out" "set -euo" "and prints only the help"
mkdir -p "$WORK/usb"
touch "$WORK/usb/c4raven-server-offline_2.5.9_el9_$(uname -m).tar" "$WORK/usb/c4raven-server-offline_2.5.24_el9_$(uname -m).tar"
out=$(cd "$WORK/usb" && echo n | SUDO_USER=nobody as_fake_root bash "$UPD"); rc=$?
t_has "$out" "_2.5.24_" "with no argument it offers the newest bundle it finds"
t_eq "$rc" 0 "and stops on 'n'"
out=$(as_fake_root bash "$UPD" "$WORK/none.tar"); rc=$?
t_ne "$rc" 0 "a missing file is an error"

# ===========================================================================
echo "== the sandbox's seccomp filter"
# ===========================================================================
out=$(python3 -I - "$REPO_DIR/lib/seccomp_fakeroot.py" << 'PY'
import importlib.util, struct, sys
spec = importlib.util.spec_from_file_location("f", sys.argv[1])
f = importlib.util.module_from_spec(spec); spec.loader.exec_module(f)

def run(prog, arch, nr):
    ins = [struct.unpack("=HBBI", prog[i:i + 8]) for i in range(0, len(prog), 8)]
    pc = acc = 0
    while True:
        code, jt, jf, k = ins[pc]
        pc += 1
        if code == 0x20: acc = {0: nr, 4: arch}[k]
        elif code == 0x15: pc += jt if acc == k else jf
        else: return k

for machine, (audit, calls) in f.ARCHES.items():
    p = f.program(machine)
    for name, nr in calls.items():
        assert run(p, audit, nr) == f.ERRNO_0, (machine, name)
    assert run(p, audit, 1000) == f.ALLOW, machine          # any other call
    assert run(p, 0x40000003, 92) == f.ALLOW, machine       # i386's numbering
print("filter ok")
PY
)
t_eq "$out" "filter ok" "fakes exactly the ownership calls, on both architectures"

t_summary
