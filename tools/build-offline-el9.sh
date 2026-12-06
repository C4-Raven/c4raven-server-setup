#!/bin/bash
# Builds the Rocky / Alma / RHEL 9 offline install of the C4 Raven server, for
# machines with no internet access at install time.
#
# Usage:
#   PKG_VERSION=2.5.24 ./tools/build-offline-el9.sh
#
# Produces, under build/el9/ (or BUILD_DIR):
#
#   c4raven-server-offline_<ver>_el9_<arch>.tar
#       The offline RPM (backend wheels, web UI, mediamtx, ATAK plugin), a dnf
#       repository with every package it depends on, the updater, install.sh.
#   SHA256SUMS
#
# The payload is the one tools/build-offline.sh stages for Ubuntu, built the
# same way, but ON EL9: its compiled wheels must not need a newer glibc than
# EL9 has. So everything after fetching the sources runs on Rocky 9:
#   * anywhere, as a normal user: in an unprivileged Rocky 9 root (bwrap, see
#     lib/el9_sandbox.sh), which is downloaded and kept in BUILD_DIR/rootfs
#   * on an EL9 machine or container, as root: directly
# Sources are fetched outside it, with any git credentials you have. Needs git, curl, python3, rsync, bwrap, ~10 GB and the internet.
# Builds only for this machine's architecture.
#
# Optional overrides:
#   BUILD_DIR               where outputs and the scratch tree go
#   SERVER_SRC, UI_SRC, UPDATER_SRC
#                           use this local checkout instead of cloning from
#                           GitHub. SERVER_SRC is taken as it stands, uncommitted
#                           changes included; UI_SRC and UPDATER_SRC are taken
#                           at their HEAD. UPDATER_SRC may be a plain folder.
#   SERVER_SHA, UI_SHA      commits to package (default: each repo's main tip)
#   PLUGIN_APK              plugin APK to bundle (default: the newest in
#                           c4raven-clear-plugin's releases/)
#   ROCKY_REPOS             Rocky package mirror
set -euo pipefail
umask 022   # the installed files must be readable by the raven user

: "${PKG_VERSION:?Set PKG_VERSION, e.g. PKG_VERSION=2.5.24 ./tools/build-offline-el9.sh}"
case "$PKG_VERSION" in
  *[!0-9A-Za-z.~]*) echo "error: PKG_VERSION may hold only letters, digits, '.' and '~' (RPM)" >&2; exit 1 ;;
esac
ARCH=$(uname -m)
case "$ARCH" in
  x86_64|aarch64) ;;
  *) echo "error: $ARCH is not supported (x86_64, aarch64)" >&2; exit 1 ;;
esac
ROCKY_REPOS="${ROCKY_REPOS:-https://dl.rockylinux.org/pub/rocky/9}"
NAME="c4raven-server-offline_${PKG_VERSION}_el9_${ARCH}"

# This script lives in tools/; HERE is the repo root.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

log() { printf '\n==> %s\n' "$*"; }
die() { echo "error: $*" >&2; exit 1; }

# Build tools on EL9, beyond what a minimal system has.
BUILD_PKGS=(git-core gcc gcc-c++ make binutils python3.12 python3.12-devel libpq-devel
            libffi-devel openssl-devel nodejs npm rpm-build systemd-rpm-macros
            createrepo_c dnf-plugins-core unzip findutils diffutils tar gzip xz rsync)

# On a machine at an older 9.x, installing Raven upgrades some of the system's own
# libraries, and dnf can only do that when every other installed package built
# from the same source comes along. So all of these are in the bundle (not the
# languages of glibc). tests/offline-el9.sh "older" shows what gets upgraded.
FAMILIES='^(glibc|openssl|libselinux|libsemanage|libsepol|audit|acl|sqlite|policycoreutils|systemd|util-linux)-[0-9]'
NOT_FAMILY='^glibc-(langpack|doc|benchtests)|-static$'

# Packages the bundle leaves out: kernels and firmware come with every machine,
# are most of a gigabyte, and nothing here can need a newer one.
NOT_BUNDLED='^(kernel(-core|-modules(-core)?)?|.*-firmware|microcode_ctl)-[0-9]'

# =========================================================================
# On EL9 (this script again, with --on-el9): build and pack from $1 = WORK.
# =========================================================================
on_el9() {
  local W=$1 p missing=() PAYLOAD RPM ir B
  if [ "${EL9_SANDBOX:-0}" = 1 ]; then
    dnf -y module enable nodejs:22 >/dev/null
    dnf -y install "${BUILD_PKGS[@]}" >"$W/tools.log" 2>&1 || { tail -20 "$W/tools.log" >&2; die "could not install the build tools"; }
  else
    for p in "${BUILD_PKGS[@]}"; do rpm -q "$p" >/dev/null 2>&1 || missing+=("$p"); done
    [ ${#missing[@]} -eq 0 ] \
      || die "missing build packages. Run: dnf module enable nodejs:22 && dnf install ${missing[*]}"
  fi
  # EL9's python3 is 3.9 and its Node.js has no corepack; build-offline.sh
  # wants both under their usual names. Kept out of the system's own folders.
  mkdir -p "$W/bin"
  ln -sf "$(command -v python3.12)" "$W/bin/python3"
  [ -x "$W/node/bin/corepack" ] || npm install --silent -g --prefix "$W/node" corepack
  export PATH="$W/bin:$W/node/bin:$PATH" COREPACK_ENABLE_DOWNLOAD_PROMPT=0

  BUILD_DIR="$W" PAYLOAD_ONLY=1 PY_VERSIONS=3.12 GLIBC_MAX=2.34 \
    SERVER_SRC="$W/src/server" UI_REPO="$W/src/ui" UI_SHA="$(git -C "$W/src/ui" rev-parse HEAD)" \
    PLUGIN_APK="$(ls "$W"/src/plugin/*.apk)" PLUGIN_SRC="$(cat "$W/src/plugin/origin")" \
    "$HERE/tools/build-offline.sh"
  PAYLOAD="$W/offline-work/payload"

  log "Building the RPM"
  SERVER_SHA=$(awk '$1=="server" {print $2}' "$PAYLOAD/MANIFEST") UI_SHA=$(awk '$1=="ui" {print $2}' "$PAYLOAD/MANIFEST") \
    OFFLINE_PAYLOAD="$PAYLOAD" "$HERE/packaging/rpm/build-rpm.sh" > "$W/rpm.log" 2>&1 \
    || { tail -30 "$W/rpm.log" >&2; die "build-rpm.sh failed"; }
  RPM=$(ls "$HERE/build/rpm/RPMS/$ARCH/c4raven-server-$PKG_VERSION"-*.rpm)

  # --- the dnf repository -------------------------------------------------
  # Our own repository list, whatever this machine uses: what
  # c4raven-el9-repos.sh sets up for an online install. gpgcheck is off only
  # because verify-rpms.sh checks every signature right after.
  log "Package dependencies"
  mkdir -p "$W/repos.d"
  {
    local r
    for r in BaseOS AppStream CRB; do
      printf '[%s]\nname=%s\nbaseurl=%s/%s/%s/os/\ngpgcheck=0\n\n' "$r" "$r" "$ROCKY_REPOS" "$r" "$ARCH"
    done
    printf '[epel]\nname=epel\nmetalink=https://mirrors.fedoraproject.org/metalink?repo=epel-9&arch=%s\ngpgcheck=0\n\n' "$ARCH"
    printf '[rabbitmq-server]\nname=rabbitmq-server\nbaseurl=https://yum1.rabbitmq.com/rabbitmq/el/9/noarch https://yum2.rabbitmq.com/rabbitmq/el/9/noarch\ngpgcheck=0\n'
    if [ "$ARCH" = x86_64 ]; then
      printf '\n[rabbitmq-erlang]\nname=rabbitmq-erlang\nbaseurl=https://yum1.rabbitmq.com/erlang/el/9/x86_64 https://yum2.rabbitmq.com/erlang/el/9/x86_64\ngpgcheck=0\n'
    else
      # KEEP IN STEP with packaging/rpm/c4raven-el9-repos.sh: EPEL's erlang caps RabbitMQ.
      echo 'excludepkgs=rabbitmq-server-4.3.[3-9]* rabbitmq-server-4.3.[1-9][0-9]* rabbitmq-server-4.[4-9]* rabbitmq-server-[5-9]*'
    fi
  } > "$W/repos.d/build.repo"

  B="$W/bundle/$NAME"
  rm -rf "$W/bundle"
  mkdir -p "$B/repo"
  # Resolved against an EMPTY system, so the bundle holds the whole closure, with
  # the minimal install's own packages (see FAMILIES).
  ir="$W/installroot"
  rm -rf "$ir"; mkdir -p "$ir"
  local DNF=(dnf -y --installroot="$ir" --releasever=9 --setopt=install_weak_deps=0 --setopt=plugins=0
             --setopt=cachedir="$W/dnf-cache" install --downloadonly)
  "${DNF[@]}" --setopt=reposdir="$W/repos.d" --downloaddir="$B/repo" \
    "$RPM" postgis ffmpeg-free python3-certbot-nginx @minimal-environment glibc-langpack-en glibc-all-langpacks > "$W/resolve.log" 2>&1 \
    || { tail -30 "$W/resolve.log" >&2; die "could not resolve the package's dependencies"; }
  local Q=(dnf -q --setopt=reposdir="$W/repos.d" --setopt=cachedir="$W/dnf-cache")
  "${Q[@]}" repoquery --repo=BaseOS --repo=AppStream --latest-limit=1 --arch="$ARCH,noarch" --qf '%{sourcerpm} %{name}' \
    | awk -v fam="$FAMILIES" -v no="$NOT_FAMILY" '$1 ~ fam && $2 !~ no {print $2}' | sort -u > "$W/families"
  [ -s "$W/families" ] || die "found no packages for FAMILIES"
  xargs "${Q[@]}" download --arch="$ARCH" --arch=noarch --destdir="$B/repo" < "$W/families" > "$W/families.log" 2>&1 \
    || { tail -20 "$W/families.log" >&2; die "could not download the related packages"; }
  find "$B/repo" -name '*.rpm' -printf '%f\n' | { grep -E "$NOT_BUNDLED" || true; } \
    | while IFS= read -r p; do rm -f "$B/repo/$p"; done
  # A modular build has no module metadata here, and dnf refuses to install it.
  p=$(find "$B/repo" -name '*.rpm' -exec rpm -qp --nosignature --qf '%{NAME} %{MODULARITYLABEL}\n' {} + | { grep -v ' (none)$' || true; })
  [ -z "$p" ] || die "these are modular builds, which cannot be installed from a plain repository: $p"
  log "Checking package signatures"
  bash "$HERE/packaging/offline/verify-rpms.sh" "$B/repo" "$HERE/packaging/rpm/keys"
  cp "$RPM" "$B/repo/"
  createrepo_c --quiet "$B/repo"

  # Prove it is self-sufficient: the same install, from an empty system, with
  # this repository as the only source.
  rm -rf "$ir"; mkdir -p "$ir" "$W/repos-check.d"
  printf '[c4raven-offline]\nname=offline\nbaseurl=file://%s\ngpgcheck=0\n' "$B/repo" > "$W/repos-check.d/offline.repo"
  "${DNF[@]}" --setopt=reposdir="$W/repos-check.d" --setopt=cachedir="$W/dnf-check" \
    c4raven-server postgis ffmpeg-free python3-certbot-nginx > "$W/check.log" 2>&1 \
    || { tail -30 "$W/check.log" >&2; die "the bundle is missing packages"; }
  rm -rf "$ir" "$W/dnf-check"

  # --- the rest of the bundle ----------------------------------------------
  log "Packing"
  local f
  sed -e "s/@VERSION@/$PKG_VERSION/g" -e "s/@ARCH@/$ARCH/g" "$HERE/packaging/offline/install-el9.sh" > "$B/install.sh"
  {
    for f in "$HERE"/packaging/rpm/keys/*; do
      gpg --show-keys --with-colons "$f" 2>/dev/null \
        | awk -F: -v f="${f##*RPM-GPG-KEY-}" '$1=="fpr" && !n++ {printf "  %-16s %s\n", f, $10}'
    done
  } > "$W/fingerprints"
  [ "$(wc -l < "$W/fingerprints")" = "$(find "$HERE/packaging/rpm/keys" -type f | wc -l)" ] || die "could not read the key fingerprints"
  sed -e "/@KEYS@/{r $W/fingerprints" -e 'd}' -e "s/@VERSION@/$PKG_VERSION/g" -e "s/@ARCH@/$ARCH/g" \
    "$HERE/packaging/offline/README-el9.txt" > "$B/README.txt"
  install -m 755 "$HERE/packaging/offline/verify-rpms.sh" "$HERE/packaging/offline/c4raven-update" "$B/"
  chmod 755 "$B/install.sh"
  cp -r "$HERE/packaging/rpm/keys" "$B/keys"
  cp -r "$PAYLOAD/licenses" "$B/LICENSES"
  cp -r "$W/src/updater" "$B/updater"
  {
    cat "$PAYLOAD/MANIFEST"
    echo "updater      $(cat "$W/src/updater.origin")"
    echo "packages"
    (cd "$B/repo" && find . -name '*.rpm' -printf '  %f\n' | sort)
  } > "$B/MANIFEST"
  (cd "$B" && find . -type f ! -name SHA256SUMS -printf '%P\0' | sort -z | xargs -0 sha256sum > SHA256SUMS)
  python3 -I "$HERE/lib/check_no_secrets.py" "$B" || die "refusing to pack $NAME (see above)"
  tar -C "$W/bundle" --owner=0 --group=0 --numeric-owner --mode=go-w -cf "$W/$NAME.tar" "$NAME"
  echo "  $(find "$B/repo" -name '*.rpm' | wc -l) packages, $(du -h "$W/$NAME.tar" | cut -f1)"
}

if [ "${1:-}" = --on-el9 ]; then
  on_el9 "$2"
  exit 0
fi

# =========================================================================
# On the machine that has the git credentials: fetch the sources.
# =========================================================================
for t in git curl python3 sha256sum; do command -v "$t" >/dev/null || die "missing build tool: $t"; done
BUILD_DIR="${BUILD_DIR:-$HERE/build/el9}"
mkdir -p "$BUILD_DIR"
BUILD_DIR="$(cd "$BUILD_DIR" && pwd)"
WORK="$BUILD_DIR/work"
rm -rf "$WORK"
mkdir -p "$WORK/src/plugin"
export GIT_OPTIONAL_LOCKS=0   # never touch a checkout we only read

GH=https://github.com/C4-Raven

# clone DEST URL [SHA] -- URL may be a local checkout (or git worktree).
clone() {
  git clone --quiet --no-hardlinks "$2" "$1"
  [ -z "${3:-}" ] || git -C "$1" -c advice.detachedHead=false checkout --quiet "$3"
}

# add_local_edits DEST SRC -- SRC's uncommitted changes and new files on top.
add_local_edits() {
  git -C "$2" diff --binary HEAD > "$WORK/edits.patch"
  [ ! -s "$WORK/edits.patch" ] || git -C "$1" apply --binary "$WORK/edits.patch"
  git -C "$2" ls-files -z --others --exclude-standard | tar -C "$2" --null -T - -cf - | tar -C "$1" -xf -
}

log "Sources"
# This repo too: it is built from a copy, with any local edits, because a git
# worktree's .git points outside what the sandbox can see.
clone "$WORK/src/setup" "$HERE"
add_local_edits "$WORK/src/setup" "$HERE"
clone "$WORK/src/server" "${SERVER_SRC:-$GH/c4raven-server.git}" "${SERVER_SHA:-}"
[ -z "${SERVER_SRC:-}" ] || [ -n "${SERVER_SHA:-}" ] || add_local_edits "$WORK/src/server" "$SERVER_SRC"
clone "$WORK/src/ui" "${UI_SRC:-$GH/c4raven-ui.git}" "${UI_SHA:-}"
if [ -n "${UPDATER_SRC:-}" ] && [ ! -e "$UPDATER_SRC/.git" ]; then
  cp -r "$UPDATER_SRC" "$WORK/src/updater"
  echo "local folder" > "$WORK/src/updater.origin"
else
  clone "$WORK/src/updater" "${UPDATER_SRC:-$GH/c4raven-updater.git}"
  git -C "$WORK/src/updater" rev-parse HEAD > "$WORK/src/updater.origin"
  # git archive stamps the SNAPSHOT file. No .git: a server updates this from a
  # newer bundle, never with git pull.
  mv "$WORK/src/updater" "$WORK/src/updater.git"
  mkdir "$WORK/src/updater"
  git -C "$WORK/src/updater.git" archive HEAD | tar -xf - -C "$WORK/src/updater"
fi
[ -f "$WORK/src/updater/update.sh" ] || die "UPDATER_SRC is not a c4raven-updater checkout (no update.sh)"
rm -rf "$WORK/src/updater/.git" "$WORK/src/updater/.github"
if [ -n "${PLUGIN_APK:-}" ]; then
  cp "$PLUGIN_APK" "$WORK/src/plugin/"
  basename "$PLUGIN_APK" > "$WORK/src/plugin/origin"
else
  clone "$WORK/src/plugin-repo" "$GH/c4raven-clear-plugin.git"
  apk=$(find "$WORK/src/plugin-repo/releases" -maxdepth 1 -name '*.apk' | sort -V | tail -1)
  [ -n "$apk" ] || die "no APK in c4raven-clear-plugin/releases"
  cp "$apk" "$WORK/src/plugin/"
  echo "c4raven-clear-plugin@$(git -C "$WORK/src/plugin-repo" rev-parse HEAD):releases/$(basename "$apk")" > "$WORK/src/plugin/origin"
  rm -rf "$WORK/src/plugin-repo"
fi
for s in setup server ui; do printf '  %-8s %s\n' "$s" "$(git -C "$WORK/src/$s" rev-parse HEAD)"; done
printf '  %-8s %s\n' updater "$(cat "$WORK/src/updater.origin")" plugin "$(cat "$WORK/src/plugin/origin")"

# =========================================================================
# Then everything else, on EL9.
# =========================================================================
is_el9() { [ -r /etc/os-release ] && (. /etc/os-release; case "$ID:$VERSION_ID" in rocky:9*|almalinux:9*|rhel:9*|centos:9*) ;; *) exit 1 ;; esac); }
if is_el9 && [ "$(id -u)" = 0 ]; then
  log "Building on this EL9 machine"
  PKG_VERSION="$PKG_VERSION" ROCKY_REPOS="$ROCKY_REPOS" "$WORK/src/setup/tools/build-offline-el9.sh" --on-el9 "$WORK"
else
  command -v bwrap >/dev/null || die "missing build tool: bwrap (package bubblewrap); or run this as root on EL9"
  # shellcheck source=lib/el9_sandbox.sh
  . "$HERE/lib/el9_sandbox.sh"
  if [ ! -x "$BUILD_DIR/rootfs/usr/bin/dnf" ]; then
    log "Fetching a Rocky 9 root filesystem"
    el9_rm "$BUILD_DIR/rootfs"
    el9_rootfs "$BUILD_DIR/rootfs" "$BUILD_DIR/cache"
  fi
  log "Building in the Rocky 9 sandbox"
  el9_run "$BUILD_DIR/rootfs" --bind "$WORK" /work --setenv PKG_VERSION "$PKG_VERSION" \
    --setenv ROCKY_REPOS "$ROCKY_REPOS" --setenv EL9_SANDBOX 1 \
    -- bash /work/src/setup/tools/build-offline-el9.sh --on-el9 /work
fi

mv "$WORK/$NAME.tar" "$BUILD_DIR/"
(cd "$BUILD_DIR" && sha256sum "$NAME.tar" > SHA256SUMS)
log "Done"
ls -lh "$BUILD_DIR/$NAME.tar" "$BUILD_DIR/SHA256SUMS"
