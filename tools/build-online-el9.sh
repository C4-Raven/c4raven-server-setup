#!/bin/bash
# Builds the Rocky 9 online download:
#
#   build/c4raven-server-online_<version>_el9.tar.gz  (+ .sha256)
#
#   PKG_VERSION=2.5.24 tools/build-online-el9.sh
#
# Inside: the noarch RPM (packaging/rpm/build-rpm.sh), the repository setup, install.sh
# (packaging/online/install-el9.sh), a README and the updater. The customer's server
# downloads the backend and UI source from the public GitHub repositories and
# builds them; nothing here holds a credential.
#
# UPDATER_SRC  c4raven-updater checkout (its HEAD commit is packed) or a plain
#              folder (packed as it is). Default: a fresh clone of its master.
# OUT_DIR      where the download goes. Default: build/
# SERVER_SHA, UI_SHA, as for packaging/rpm/build-rpm.sh. Default: the v<version> tag when
#              it exists, otherwise main.
#
# Needs rpmbuild. Without it (Ubuntu: apt install rpm) but with
# lib/el9_sandbox.sh and bwrap, the RPM is built in a Rocky 9 sandbox kept in
# build/el9-sandbox.
set -euo pipefail

: "${PKG_VERSION:?Set PKG_VERSION, e.g. PKG_VERSION=2.5.24 tools/build-online-el9.sh}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="${OUT_DIR:-$HERE/build}"
NAME="c4raven-server-online_${PKG_VERSION}_el9"
die() { echo "error: $*" >&2; exit 1; }

mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
D="$WORK/$NAME"
mkdir -p "$D/updater"

commit_of() {  # commit_of REPO: the release tag's commit, else main's
  local refs sha
  refs=$(git ls-remote "https://github.com/C4-Raven/$1.git" "refs/tags/v$PKG_VERSION" "refs/tags/v$PKG_VERSION^{}" refs/heads/main)
  # An annotated tag lists the tag object first, its commit (^{}) after.
  sha=$(awk '$2 ~ /^refs\/tags\// { print $1 }' <<< "$refs" | tail -n 1)
  [ -n "$sha" ] || sha=$(awk '$2 == "refs/heads/main" { print $1 }' <<< "$refs")
  [ -n "$sha" ] || die "could not read $1's commits from GitHub"
  echo "$sha"
}
SERVER_SHA="${SERVER_SHA:-$(commit_of c4raven-server)}"
UI_SHA="${UI_SHA:-$(commit_of c4raven-ui)}"
export PKG_VERSION SERVER_SHA UI_SHA

# --- the updater ---
if [ -z "${UPDATER_SRC:-}" ]; then
  UPDATER_SRC="$WORK/updater-src"
  git clone --quiet --depth 1 https://github.com/C4-Raven/c4raven-updater.git "$UPDATER_SRC"
fi
[ -f "$UPDATER_SRC/update.sh" ] || die "UPDATER_SRC=$UPDATER_SRC has no update.sh"
if [ -e "$UPDATER_SRC/.git" ]; then
  # git archive also fills in SNAPSHOT, which tells the updater how old it is.
  git -C "$UPDATER_SRC" archive HEAD | tar -x -C "$D/updater"
else
  cp -r "$UPDATER_SRC/." "$D/updater/"
fi

# --- the RPM ---
rpm_path="build/rpm/RPMS/noarch/c4raven-server-$PKG_VERSION-1.el9.noarch.rpm"
rm -f "$HERE/$rpm_path"
if command -v rpmbuild >/dev/null 2>&1; then
  "$HERE/packaging/rpm/build-rpm.sh"
elif [ -f "$HERE/lib/el9_sandbox.sh" ] && command -v bwrap >/dev/null 2>&1; then
  # shellcheck source=/dev/null
  . "$HERE/lib/el9_sandbox.sh"
  sandbox="$HERE/build/el9-sandbox"
  [ -d "$sandbox" ] || el9_rootfs "$sandbox" "$HERE/build"
  el9_run "$sandbox" --bind "$HERE" /mnt \
    --setenv PKG_VERSION "$PKG_VERSION" --setenv SERVER_SHA "$SERVER_SHA" --setenv UI_SHA "$UI_SHA" -- \
    bash -c 'command -v rpmbuild >/dev/null || dnf -y -q install rpm-build; /mnt/packaging/rpm/build-rpm.sh'
else
  die "rpmbuild not found. Ubuntu/Debian: apt install rpm. Rocky: dnf install rpm-build"
fi
[ -f "$HERE/$rpm_path" ] || die "packaging/rpm/build-rpm.sh did not produce $rpm_path"
cp "$HERE/$rpm_path" "$D/"

# --- the rest ---
install -m 755 "$HERE/packaging/rpm/c4raven-el9-repos.sh" "$D/"
cp "$HERE/LICENSE" "$HERE/NOTICE" "$D/"
sed "s/@VERSION@/$PKG_VERSION/g" "$HERE/packaging/online/install-el9.sh" > "$D/install.sh"
sed "s/@VERSION@/$PKG_VERSION/g" "$HERE/packaging/online/README.txt" > "$D/README.txt"
chmod 755 "$D/install.sh"
chmod -R u=rwX,go=rX "$D"

python3 -I "$HERE/lib/check_no_secrets.py" "$D" || die "refusing to build the download (see above)"

(cd "$D" && find . -type f ! -name SHA256SUMS -print0 | sort -z | xargs -0 sha256sum > SHA256SUMS)
tar -czf "$OUT_DIR/$NAME.tar.gz" -C "$WORK" --owner=0 --group=0 --sort=name "$NAME"
(cd "$OUT_DIR" && sha256sum "$NAME.tar.gz" > "$NAME.tar.gz.sha256")

echo
echo "Built: $OUT_DIR/$NAME.tar.gz"
echo "  c4raven-server @ $SERVER_SHA"
echo "  c4raven-ui     @ $UI_SHA"
