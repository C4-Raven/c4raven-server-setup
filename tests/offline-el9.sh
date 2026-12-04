#!/bin/bash
# Install the Rocky 9 offline bundle into fresh minimal systems, with no network
# at all, unprivileged (bwrap). Covers what dnf and Python can get wrong; what
# needs a booted machine (services, SELinux, firewalld) is not covered.
#
#   tests/offline-el9.sh BUNDLE.tar [SCENARIO...]
#
#   same     minimal Rocky 9, current minor
#   older    minimal Rocky 9.4 (the bundle's packages are newer than its own)
#   newer    minimal CentOS Stream 9 (its packages are newer than the bundle's)
#   modules  Rocky 9 with the postgresql:16 and nginx:1.24 streams enabled
#
# Default: all. WORK_DIR (default build/offline-el9-test) needs ~10 GB; the
# installed minimal systems are kept there and reused.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/el9_sandbox.sh
. "$HERE/lib/el9_sandbox.sh"

BUNDLE=$(realpath "${1:?usage: tests/offline-el9.sh BUNDLE.tar [SCENARIO...]}")
shift
[ $# -gt 0 ] || set -- same older newer modules
WORK_DIR="${WORK_DIR:-$HERE/build/offline-el9-test}"
mkdir -p "$WORK_DIR"
WORK_DIR=$(cd "$WORK_DIR" && pwd)
ARCH=$(uname -m)
FAILED=()

# minimal NAME BASEURL-PREFIX -- a minimal install of that release, without the
# kernel and firmware. Made from the container image by moving it to the release's
# packages: an unprivileged sandbox may not chroot, so no dnf --installroot.
minimal() {
  local dir="$WORK_DIR/base-$1" url=$2 r
  [ ! -f "$WORK_DIR/base-$1.ready" ] || return 0
  el9_rm "$dir"; mkdir -p "$WORK_DIR/repos-$1"
  for r in BaseOS AppStream; do
    printf '[%s]\nname=%s\nbaseurl=%s/%s/%s/os/\ngpgcheck=0\n' "$r" "$r" "$url" "$r" "$ARCH"
  done > "$WORK_DIR/repos-$1/base.repo"
  el9_rootfs "$dir" "$WORK_DIR/cache"
  cp "$HERE/tests/lib/offline-el9-base.sh" "$dir/root/"
  el9_run "$dir" --ro-bind "$WORK_DIR/repos-$1" /repos -- bash /root/offline-el9-base.sh > "$WORK_DIR/base-$1.log" 2>&1 || return 1
  chmod -R u+rwX "$dir"          # so that it can be copied
  touch "$WORK_DIR/base-$1.ready"
}

run_scenario() {
  local s=$1 base url root
  case "$s" in
    same|modules) base=same; url=https://dl.rockylinux.org/pub/rocky/9 ;;
    older)        base=older; url=https://dl.rockylinux.org/vault/rocky/9.4 ;;
    newer)        base=newer; url=https://mirror.stream.centos.org/9-stream ;;
    *) echo "unknown scenario: $s" >&2; return 2 ;;
  esac
  minimal "$base" "$url" || { tail -5 "$WORK_DIR/base-$base.log"; return 1; }
  root="$WORK_DIR/run-$s"
  el9_rm "$root"
  cp -a "$WORK_DIR/base-$base" "$root"
  if [ "$s" = modules ]; then
    # Enabled, with the module metadata dnf keeps for later (modulefailsafe).
    el9_run "$root" --ro-bind "$WORK_DIR/repos-same" /etc/yum.repos.d -- \
      dnf -y --setopt=plugins=0 module enable postgresql:16 nginx:1.24 >/dev/null || return 1
  fi
  rm -rf "$root/bundle"; mkdir "$root/bundle"
  tar -xf "$BUNDLE" -C "$root/bundle" --strip-components=1
  cp "$HERE/tests/lib/offline-el9-inside.sh" "$root/root/check.sh"
  grep PRETTY "$root/etc/os-release"
  el9_run "$root" --unshare-net -- bash /root/check.sh
}

for s in "$@"; do
  printf '\n=== %s\n' "$s"
  if run_scenario "$s" > "$WORK_DIR/$s.log" 2>&1; then
    grep '^ok' "$WORK_DIR/$s.log" || true
    echo "PASS $s"
    el9_rm "$WORK_DIR/run-$s"
  else
    tail -25 "$WORK_DIR/$s.log"
    echo "FAIL $s (log: $WORK_DIR/$s.log)"
    FAILED+=("$s")
  fi
done
[ ${#FAILED[@]} -eq 0 ] || { echo "failed: ${FAILED[*]}"; exit 1; }
