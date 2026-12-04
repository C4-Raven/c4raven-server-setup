# shellcheck shell=bash
# A Rocky 9 root filesystem run with bwrap, unprivileged: how
# tools/build-offline-el9.sh builds EL9 packages on a machine that is not EL9,
# and how tests/offline-el9.sh installs them. Not shipped to any server.
#
# Sourced. Needs bwrap, curl, python3, tar with xz. No root, no daemon.

ROCKY_IMAGES="${ROCKY_IMAGES:-https://dl.rockylinux.org/pub/rocky/9/images}"
_EL9_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# el9_rootfs DIR [CACHE] -- unpack the Rocky 9 container base image into DIR
# (which must not exist yet).
el9_rootfs() {
  local dir=$1 cache=${2:-$(dirname "$1")} arch img want tmp manifest layer
  arch=$(uname -m)
  img=Rocky-9-Container-Base.latest.$arch.tar.xz
  mkdir -p "$cache"
  want=$(curl -fsSL "$ROCKY_IMAGES/$arch/CHECKSUM" | sed -n "s/^SHA256 ($img) = //p" | head -1)
  [ -n "$want" ] || { echo "error: no checksum for $img at $ROCKY_IMAGES" >&2; return 1; }
  if ! echo "$want  $cache/$img" | sha256sum -c --quiet >/dev/null 2>&1; then
    curl -fsSL -o "$cache/$img" "$ROCKY_IMAGES/$arch/$img" || return 1
    echo "$want  $cache/$img" | sha256sum -c --quiet \
      || { echo "error: $img does not match its checksum" >&2; return 1; }
  fi
  # An OCI layout: index.json -> manifest -> one layer.
  tmp=$(mktemp -d -p "$cache")
  tar -xJf "$cache/$img" -C "$tmp" || return 1
  manifest=$(python3 -I -c 'import json, sys
print(json.load(open(sys.argv[1]))["manifests"][0]["digest"].replace(":", "/"))' "$tmp/index.json") || return 1
  mkdir -p "$dir"
  for layer in $(python3 -I -c 'import json, sys
for l in json.load(open(sys.argv[1]))["layers"]: print(l["digest"].replace(":", "/"))' "$tmp/blobs/$manifest"); do
    tar -xf "$tmp/blobs/$layer" -C "$dir" --no-same-owner --exclude='dev/*' || return 1
  done
  # Directories without u+w would stop us (not root) deleting or updating them.
  find "$dir" -type d ! -perm -u+rwx -exec chmod u+rwx {} +
  rm -rf "$tmp"
}

# el9_rm DIR... -- packages ship read-only folders, which rm -rf stops at.
el9_rm() {
  local d
  for d in "$@"; do
    [ -d "$d" ] || continue
    find "$d" -type d ! -perm -u+rwx -exec chmod u+rwx {} + 2>/dev/null || true
    chmod -R u+rwX "$d" 2>/dev/null || true
    rm -rf "$d"
  done
}

# el9_run ROOT [BWRAP-OPTION...] -- COMMAND...
# Run COMMAND as (namespace) root inside ROOT, sharing the network unless
# --unshare-net is among the options. /tmp is the rootfs's own.
el9_run() {
  local root=$1 opts=() filter
  shift
  while [ "$1" != -- ]; do opts+=("$1"); shift; done
  shift
  filter=$(mktemp) || return 1
  python3 -I "$_EL9_LIB/seccomp_fakeroot.py" "$filter" || return 1
  # Opened, then deleted: bwrap reads the filter from the descriptor.
  {
    rm -f "$filter"
    env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
      HOME=/root LANG=C.UTF-8 TERM="${TERM:-dumb}" \
      bwrap --unshare-user --uid 0 --gid 0 --unshare-pid --unshare-ipc --unshare-uts \
        --hostname el9 --cap-add ALL --die-with-parent --seccomp 11 \
        --bind "$root" / --proc /proc --dev /dev --tmpfs /run \
        --ro-bind /etc/resolv.conf /etc/resolv.conf \
        "${opts[@]}" "$@"
  } 11< "$filter"
}
