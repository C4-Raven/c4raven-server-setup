#!/bin/bash
# Offline installer for the C4 Raven server @VERSION@, Rocky / Alma / RHEL 9 (@ARCH@).
#
#   sudo ./install.sh
#
# Installs c4raven-server and everything it depends on from ./repo only: no
# internet needed, and no repository configured on this machine is used. Safe
# to re-run (repairs), and running the bundle for a newer version upgrades in
# place. A package the machine already has at a newer version is left alone.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Not $VERSION: os-release, sourced below, sets that.
BUNDLE_VERSION="@VERSION@"
ARCH="@ARCH@"
# The default home; a source install (install.sh) uses another one.
APP_HOME=/opt/raven

die() { printf '%s\n' "$@" >&2; exit 1; }

[ "$(id -u)" = 0 ] || die "Run as root: sudo $0"

# shellcheck source=/dev/null
. /etc/os-release
case "${ID:-}:${VERSION_ID:-}" in
  rocky:9*|almalinux:9*|rhel:9*|centos:9*|ol:9*) ;;
  *) die "This bundle is for Rocky Linux 9 (and AlmaLinux, RHEL 9); this system is ${PRETTY_NAME:-unknown}." \
         "Nothing was changed." ;;
esac
[ "$(uname -m)" = "$ARCH" ] \
  || die "This bundle is for $ARCH; this system is $(uname -m). Nothing was changed."

# The setup creates and starts systemd units. (sd_booted(3): systemd is running
# iff /run/systemd/system exists.)
[ -d /run/systemd/system ] || [ "${RAVEN_SKIP_SYSTEMD_CHECK:-0}" = 1 ] \
  || die "This installer needs systemd running as PID 1. Nothing was changed."

# An online install keeps its source checkout and is updated from it; putting
# this package beside it would leave two half-configured copies.
OWNER_HOME=$(getent passwd raven | cut -d: -f6 || true)
for d in "${OWNER_HOME:-$APP_HOME}" "$APP_HOME" /crw/raven; do
  if [ -d "$d/c4raven-server" ]; then
    die "This server was installed online ($d/c4raven-server)." \
        "Update it with c4raven-update while it has internet access, or use a fresh" \
        "machine for the offline install. Nothing was changed."
  fi
done
case "$OWNER_HOME" in
  ""|"$APP_HOME") ;;
  *) die "The 'raven' account already exists with home $OWNER_HOME; this package needs $APP_HOME." \
         "Nothing was changed." ;;
esac

# An older bundle over a newer install would run old setup on new data.
HAVE=$(rpm -q --qf '%{VERSION}\n' c4raven-server 2>/dev/null | head -1) || HAVE=""
if [ -n "$HAVE" ]; then
  CMP=$(rpm --eval "%{lua: print(rpm.vercmp('$HAVE', '$BUNDLE_VERSION'))}")
  [ "$CMP" != 1 ] \
    || die "C4 Raven $HAVE is installed, which is newer than this bundle ($BUNDLE_VERSION). Nothing was changed."
fi

echo "Checking the bundle is intact..."
(cd "$HERE" && sha256sum --quiet -c SHA256SUMS) \
  || die "The bundle is damaged or incomplete; copy it again. Nothing was changed."
bash "$HERE/verify-rpms.sh" "$HERE/repo" "$HERE/keys" || die "Nothing was changed."

T=$(mktemp -d /var/tmp/c4raven-offline.XXXXXX)
trap 'rm -rf "$T"' EXIT

# A dnf set up from scratch for this run, so nothing configured on the machine
# gets in the way: its repositories, plugins (subscription-manager, versionlock),
# proxy, excludes and best=True.
#   gpgcheck=0         every signature was checked just above
#   module_hotfixes=1  an enabled module stream (postgresql:16, nginx:1.24, ...)
#                      would otherwise hide the plain packages in repo/
#   best=0             keep an installed package when it is good enough
mkdir "$T/repos.d"
ln -s "$HERE/repo" "$T/repo"     # HERE may hold spaces, which baseurl= splits on
cat > "$T/dnf.conf" << CONF
[main]
reposdir=$T/repos.d
cachedir=$T/cache
plugins=0
best=0
install_weak_deps=0
gpgcheck=0
CONF
cat > "$T/repos.d/c4raven-offline.repo" << CONF
[c4raven-offline]
name=C4 Raven $BUNDLE_VERSION offline bundle
baseurl=file://$T/repo
enabled=1
gpgcheck=0
module_hotfixes=1
CONF
DNF=(dnf -y -c "$T/dnf.conf" --disablerepo='*' --enablerepo=c4raven-offline)

# Network guard, as in the Ubuntu bundle: nothing here needs the internet, and
# anything that tries anyway fails at once on a closed local port instead of
# hanging or quietly succeeding. RAVEN_OFFLINE_GUARD=0 turns it off.
export RAVEN_OFFLINE_INSTALL=1
if [ "${RAVEN_OFFLINE_GUARD:-1}" != 0 ]; then
  GUARD=http://127.0.0.1:9
  export http_proxy=$GUARD https_proxy=$GUARD HTTP_PROXY=$GUARD HTTPS_PROXY=$GUARD
  export ftp_proxy=$GUARD all_proxy=$GUARD ALL_PROXY=$GUARD
  export no_proxy=127.0.0.1,localhost,::1 NO_PROXY=127.0.0.1,localhost,::1
  export PIP_NO_INDEX=1 PIP_CONFIG_FILE=/dev/null
fi

# The package's own scriptlet would run the setup inside the rpm transaction and
# cannot report failure; it is run below instead.
export RAVEN_SETUP_DEFER=1

if [ "$HAVE" = "$BUNDLE_VERSION" ]; then
  echo "C4 Raven $BUNDLE_VERSION is already installed; reinstalling it to repair it."
  "${DNF[@]}" reinstall c4raven-server || die "The packages could not be reinstalled (see above)."
elif [ -n "$HAVE" ]; then
  echo "Upgrading C4 Raven $HAVE to $BUNDLE_VERSION. Config, certificates, database and uploads are kept."
fi
"${DNF[@]}" install c4raven-server || die "" \
  "The packages could not be installed (see above), and Raven was not set up." \
  "If dnf reports conflicts with packages this machine already has, please report" \
  "it with the output above."

# Raven runs without these: PostGIS is not used yet, ffmpeg-free only makes stream
# thumbnails and YouTube restreams, and certbot needs the internet. They pull in
# many libraries, so they must not be able to stop the install.
for p in postgis ffmpeg-free python3-certbot-nginx; do
  "${DNF[@]}" install "$p" > "$T/optional.log" 2>&1 || {
    tail -5 "$T/optional.log" >&2
    echo "WARNING: $p could not be installed (see above). Raven works without it." >&2
  }
done

# The updater and its command (see README.txt). Beside, then swapped in.
LIB=/usr/local/lib/c4raven-updater
install -d -m 755 /usr/local/lib /usr/local/sbin
rm -rf "$LIB.new"
cp -r "$HERE/updater" "$LIB.new"
chown -R root:root "$LIB.new"
rm -rf "$LIB"
mv -T "$LIB.new" "$LIB"
install -m 755 "$HERE/c4raven-update" /usr/local/sbin/c4raven-update
# sudo's PATH on EL9 has no /usr/local/sbin.
[ -e /usr/sbin/c4raven-update ] || ln -s /usr/local/sbin/c4raven-update /usr/sbin/c4raven-update
command -v restorecon >/dev/null 2>&1 && restorecon -RF "$LIB" /usr/local/sbin/c4raven-update || true

if [ "${RAVEN_SKIP_SETUP:-0}" = 1 ]; then
  echo "Packages installed. RAVEN_SKIP_SETUP=1: finish with  sudo c4raven-setup"
  exit 0
fi
unset RAVEN_SETUP_DEFER
c4raven-setup || die "" \
  "The packages are installed but the setup did not finish (see above). Nothing was" \
  "rolled back. If the error mentions 127.0.0.1:9, a proxy or a download, something" \
  "tried to reach the internet: that is a bug in this bundle, please report it." \
  "Otherwise fix the cause and re-run:  sudo $0"

echo
echo "C4 Raven $BUNDLE_VERSION installed from the offline bundle."
echo "To update later, copy a newer bundle here and run:  sudo c4raven-update <bundle.tar>"
echo "Federation Hub (optional): bring the TAK.gov Federation Hub Docker release .zip and"
echo "federation-hub-offline_${BUNDLE_VERSION}_el9_<arch>.tar from the same release, unpack"
echo "that, and in its folder run:  sudo ./install-el9.sh --artifact /path/to/the.zip"
