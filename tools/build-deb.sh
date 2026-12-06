#!/bin/bash
# Builds c4raven-server_<version>_all.deb (or, with PKG_NAME=c4raven-tak,
# c4raven-tak_<version>_all.deb: Raven on top of an existing TAK Server, see
# docs/tak-server-mode.md) by staging a package tree and
# calling `dpkg-deb --build` directly -- not dpkg-buildpackage/debhelper,
# since there's no compilation at package-build time (the backend's venv
# is built on the *target* machine by postinst, matching install.sh).
#
# Usage:
#   PKG_VERSION=2.3.0 ./tools/build-deb.sh
#   PKG_NAME=c4raven-tak PKG_VERSION=2.3.0 ./tools/build-deb.sh
#
# PKG_NAME picks the package: c4raven-server (default; control from
# packaging/debian/control, scripts packaging/debian/c4raven-server.*) or c4raven-tak (control
# from packaging/debian/c4raven-tak.control, scripts packaging/debian/c4raven-tak.*, no
# eud_handler units, the raven-tak-feed and raven-tak-helper units instead).
# Everything else -- the offline payload, templates, checks -- is shared.
#
# SERVER_SHA / UI_SHA (optional): pin the package to specific commits of
# c4raven-server / c4raven-ui. Defaults to each repo's current main tip
# at build time -- this is what makes a given .deb version reproducible:
# postinst checks out exactly this commit, not a floating branch.
#
# OFFLINE_PAYLOAD (optional, set by build-offline.sh -- don't set it by
# hand): a staged directory holding the prebuilt backend wheels, the built
# UI, mediamtx and the ATAK plugin. It is shipped at
# /usr/share/c4raven-server/offline, which switches postinst to installing
# from those files instead of cloning and building from GitHub, and needs
# no internet at install.
#
# Everything in that payload is a native binary (wheels, mediamtx, the
# venv postinst builds from them), so an offline .deb is per-architecture,
# not Architecture: all. The architecture is NOT guessed from the build
# host -- build-offline.sh can cross-build -- it is read from the payload's
# own MANIFEST, which must carry a line:
#
#   arch         amd64          (a dpkg architecture: amd64, arm64, ...)
#
# and that single value drives the Architecture: control field, the output
# filename, and which mediamtx tarball postinst extracts on the target.
set -euo pipefail

: "${PKG_VERSION:?Set PKG_VERSION, e.g. PKG_VERSION=2.3.0 ./tools/build-deb.sh}"
SERVER_SHA="${SERVER_SHA:-$(git ls-remote https://github.com/C4-Raven/c4raven-server.git refs/heads/main | cut -f1)}"
UI_SHA="${UI_SHA:-$(git ls-remote https://github.com/C4-Raven/c4raven-ui.git refs/heads/main | cut -f1)}"

# This script lives in tools/; HERE is the repo root.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PKG_NAME="${PKG_NAME:-c4raven-server}"
case "$PKG_NAME" in
  c4raven-server) CONTROL_SRC="$HERE/packaging/debian/control" ;;
  c4raven-tak)    CONTROL_SRC="$HERE/packaging/debian/c4raven-tak.control" ;;
  *) echo "error: PKG_NAME must be c4raven-server or c4raven-tak, not '$PKG_NAME'" >&2; exit 1 ;;
esac
OFFLINE_PAYLOAD="${OFFLINE_PAYLOAD:-}"
if [ -n "$OFFLINE_PAYLOAD" ]; then
  [ -f "$OFFLINE_PAYLOAD/MANIFEST" ] || { echo "error: $OFFLINE_PAYLOAD is not a staged offline payload" >&2; exit 1; }
  ARCH=$(awk '$1 == "arch" { print $2; exit }' "$OFFLINE_PAYLOAD/MANIFEST")
  if [ -z "$ARCH" ]; then
    echo "error: $OFFLINE_PAYLOAD/MANIFEST has no 'arch' line." >&2
    echo "       build-offline.sh must record the payload's dpkg architecture, e.g." >&2
    echo "       \"arch         amd64\" -- it can't be inferred here, and guessing it" >&2
    echo "       from the build host would silently mislabel a cross-built payload." >&2
    exit 1
  fi
  # mediamtx names its release tarballs by its own arch strings, which only
  # partly match dpkg's. Mapping them here (rather than only in postinst)
  # lets the payload be checked at build time instead of failing on the
  # customer's machine, which for an offline bundle may be an air-gapped one.
  case "$ARCH" in
    amd64) MTX_ARCH=amd64 ;;
    arm64) MTX_ARCH=arm64 ;;
    armhf) MTX_ARCH=armv7 ;;
    armel) MTX_ARCH=armv6 ;;
    *)
      echo "error: MANIFEST declares arch '$ARCH', which has no mediamtx build." >&2
      echo "       Supported: amd64, arm64, armhf, armel." >&2
      exit 1
      ;;
  esac
  if ! compgen -G "$OFFLINE_PAYLOAD/mediamtx/mediamtx_*_linux_$MTX_ARCH.tar.gz" > /dev/null; then
    echo "error: MANIFEST says arch=$ARCH but the payload has no" >&2
    echo "       mediamtx_*_linux_$MTX_ARCH.tar.gz (it has:" \
         "$(cd "$OFFLINE_PAYLOAD/mediamtx" 2>/dev/null && ls 2>/dev/null | tr '\n' ' '))" >&2
    exit 1
  fi
else
  ARCH=all
fi
# BUILD_DIR: where the staging tree and the .deb go (default build/ here);
# build-offline.sh passes its own.
BUILD_DIR="${BUILD_DIR:-$HERE/build}"
STAGE="$BUILD_DIR/${PKG_NAME}_${PKG_VERSION}_${ARCH}"
OUT="$BUILD_DIR/${PKG_NAME}_${PKG_VERSION}_${ARCH}.deb"
# Where the package's data files go; the maintainer scripts use the same.
PKGDATA="$STAGE/usr/share/$PKG_NAME"

rm -rf "$STAGE"
mkdir -p "$STAGE/DEBIAN" "$STAGE/lib/systemd/system" "$PKGDATA"

# --- control + maintainer scripts -----------------------------------------
# packaging/debian/control has a source stanza (Source/Section/Priority/Maintainer/
# Standards-Version) followed by the binary stanza (Package: onward). Only
# the latter is valid in a binary package's control file, but Maintainer
# is mandatory there too (normally carried over by dpkg-buildpackage/
# debhelper -- there's none of that here, so this script does it by hand),
# along with a Version: field (no changelog to source it from either).
MAINTAINER=$(awk -F': ' '/^Maintainer:/{print $2; exit}' "$HERE/packaging/debian/control")
awk '/^Package:/{f=1} f' "$CONTROL_SRC" \
  | awk -v ver="$PKG_VERSION" -v maint="$MAINTAINER" \
      '/^Package:/{print; print "Version: " ver; print "Maintainer: " maint; next} 1' \
  > "$STAGE/DEBIAN/control"

if [ -n "$OFFLINE_PAYLOAD" ]; then
  # Nothing is cloned or built on the target, so git, Node.js and the
  # compiler toolchain drop out of Depends; everything else is still needed
  # at runtime (python3-venv makes the venv, python3-yaml edits config.yml).
  #
  # `skip` drops the trailing Description paragraphs from " Building the UI
  # needs" onward (the Node.js note and the Architecture: all note, neither
  # of which is true here) and replaces them with the offline wording -- so
  # that marker line must stay the start of the LAST block in
  # packaging/debian/control. The guards below fail the build if any of this stops
  # matching rather than shipping a .deb with a stale Depends line, and the
  # END block aborts if the marker itself has gone -- without that, a reworded
  # Description silently ships an offline package whose own long description
  # claims it is Architecture: all and needs Node.js from NodeSource.
  #
  # The other half of that coupling -- "the marker paragraph must be LAST" --
  # is enforced by the `skip` rule itself: everything it drops has to be
  # Description continuation prose (a line starting with a space). A control
  # FIELD or a new stanza written below the marker would be deleted from the
  # offline package with nothing said, so refuse to build instead. Both
  # halves are restated in packaging/debian/control's own header comment.
  awk -v arch="$ARCH" '
    /^Architecture:/ { print "Architecture: " arch; next }
    /^ (git|build-essential|python3-pip|python3-dev|nodejs[^,]*),$/ { next }
    /^ Building the UI needs/ { skip = 1 }
    skip {
      if ($0 !~ /^[ \t]/) {
        print "error: packaging/debian/control line " NR " is below the \" Building the UI" > "/dev/stderr"
        print "       needs\" marker, which the offline build drops to end of file:" > "/dev/stderr"
        print "" > "/dev/stderr"
        print "         " $0 > "/dev/stderr"
        print "" > "/dev/stderr"
        print "       That line would vanish from the offline package without a word." > "/dev/stderr"
        print "       Only Description continuation lines (leading space, including" > "/dev/stderr"
        print "       the \" .\" separators) may follow the marker -- move any control" > "/dev/stderr"
        print "       field, new stanza or build-independent prose ABOVE it." > "/dev/stderr"
        bad = 1
        exit 1
      }
      next
    }
    { print }
    END {
      if (bad) { exit 1 }
      if (!skip) {
        print "error: packaging/debian/control has no \" Building the UI needs\" line, so the" > "/dev/stderr"
        print "       online-only Description paragraphs (Node.js, Architecture: all)" > "/dev/stderr"
        print "       were not dropped from the offline control file. Keep that line" > "/dev/stderr"
        print "       as the start of the LAST Description block, or update the marker" > "/dev/stderr"
        print "       in build-deb.sh to match." > "/dev/stderr"
        exit 1
      }
      print " This is the offline build: the backend wheels, the built UI, mediamtx"
      print " and the CROW Remote Clear ATAK plugin are all inside the package, so"
      print " installing it needs no internet access and no Node.js. It is built"
      print " for one architecture (" arch ") because all of that is native code."
    }' "$STAGE/DEBIAN/control" > "$STAGE/DEBIAN/control.new"
  mv "$STAGE/DEBIAN/control.new" "$STAGE/DEBIAN/control"
  sed -i 's/^\(Description: .*\)$/\1 (offline)/' "$STAGE/DEBIAN/control"
  grep -qx "Architecture: $ARCH" "$STAGE/DEBIAN/control" \
    || { echo "error: offline control rewrite did not set Architecture: $ARCH" >&2; exit 1; }
  if grep -qE '^ (git|build-essential|python3-pip|python3-dev|nodejs)' "$STAGE/DEBIAN/control"; then
    echo "error: offline control still Depends on a build-time-only package" >&2
    echo "       (the Depends line's spelling changed -- update the awk filter above)" >&2
    exit 1
  fi
  grep -q 'no internet access' "$STAGE/DEBIAN/control" \
    || { echo "error: offline Description paragraph was not appended" >&2; exit 1; }
fi

for f in preinst postinst prerm postrm config; do
  [ -f "$HERE/packaging/debian/$PKG_NAME.$f" ] || continue
  cp "$HERE/packaging/debian/$PKG_NAME.$f" "$STAGE/DEBIAN/$f"
  chmod 755 "$STAGE/DEBIAN/$f"
done
cp "$HERE/packaging/debian/$PKG_NAME.templates" "$STAGE/DEBIAN/templates"

# --- systemd units (static, no templating needed -- see postinst comment) -
if [ "$PKG_NAME" = c4raven-tak ]; then
  # TAK Server owns 8089/8088, so no eud_handler units, and no
  # raven-crl-reload (Raven's own CA revokes no device certificates here).
  # raven.service waits for cot_parser only and brings up the CoT feed;
  # the same filter install-tak.sh applies (tak_raven_unit_filter).
  for unit in cot_parser.service mediamtx.service raven-tak-feed.service \
              raven-tak-helper.service raven-tak-helper.socket; do
    cp "$HERE/packaging/debian/$unit" "$STAGE/lib/systemd/system/$unit"
  done
  sed -e 's/^Requires=.*/Requires=cot_parser.service/' \
      -e '/^Requires=/a Wants=raven-tak-feed.service' \
      "$HERE/packaging/debian/raven.service" > "$STAGE/lib/systemd/system/raven.service"
  if cat "$STAGE"/lib/systemd/system/* | grep -v '^#' | grep -q eud_handler; then
    echo "error: a c4raven-tak unit still refers to eud_handler" >&2
    exit 1
  fi
else
  for svc in raven eud_handler eud_handler_ssl cot_parser mediamtx; do
    cp "$HERE/packaging/debian/$svc.service" "$STAGE/lib/systemd/system/$svc.service"
  done
  # Reloads nginx when a certificate revocation rewrites ca.crl (ssl_crl)
  for unit in raven-crl-reload.path raven-crl-reload.service; do
    cp "$HERE/packaging/debian/$unit" "$STAGE/lib/systemd/system/$unit"
  done
fi
if [ -n "$OFFLINE_PAYLOAD" ]; then
  # The offline install has no source checkout: the backend lives in a
  # plain venv (/opt/raven/venv, a symlink postinst swaps on upgrade).
  sed -i -e 's~/opt/raven/c4raven-server/\.venv/~/opt/raven/venv/~' \
         -e 's~^WorkingDirectory=/opt/raven/c4raven-server$~WorkingDirectory=/opt/raven/data~' \
         "$STAGE"/lib/systemd/system/*.service
  if grep -q 'c4raven-server' "$STAGE"/lib/systemd/system/*.service; then
    echo "error: a unit still points into the source checkout" >&2
    exit 1
  fi
fi

# --- data files -------------------------------------------------------
# The nginx/mediamtx/rabbitmq templates are shared with install.sh, which
# fills in the cert/data paths with sed at install time. Every one of those
# paths is a fixed constant under /opt/raven for the .deb, so do the same
# substitution here, at build time, from the ONE copy of each template --
# a second hand-maintained copy under usr/share/ drifted from the
# templates within days.
DATA_DIR=/opt/raven/data
# c4raven-tak has no CA of its own: the web UI's certificate is
# lib/tak.sh's tak_web_cert pair.
if [ "$PKG_NAME" = c4raven-tak ]; then
  SERVER_CERT_PATH="$DATA_DIR/tak/web.pem"
  SERVER_KEY_PATH="$DATA_DIR/tak/web.key"
else
  SERVER_CERT_PATH="$DATA_DIR/ca/certs/raven/raven.pem"
  SERVER_KEY_PATH="$DATA_DIR/ca/certs/raven/raven.nopass.key"
fi
subst() {
  sed -e "s~RAVEN_DATA_PLACEHOLDER~$DATA_DIR~g" \
      -e "s~SERVER_CERT_FILE~$SERVER_CERT_PATH~g" \
      -e "s~SERVER_KEY_FILE~$SERVER_KEY_PATH~g" \
      -e "s~CA_CERT_FILE~$DATA_DIR/ca/ca.pem~g" \
      -e "s~CA_CRL_FILE~$DATA_DIR/ca/ca.crl~g" \
      "$1" > "$2"
}
mkdir -p "$PKGDATA/nginx_configs"
if [ "$PKG_NAME" = c4raven-tak ]; then
  # Only the web UI site and the video/MQTT TLS front ends: TAK Server owns
  # 8443/8446/8089, so Raven's own CoT server sites are not shipped.
  NGINX_FILES="raven_tak_https raven_tak_http mediamtx rabbitmq"
else
  NGINX_FILES=$(cd "$HERE/nginx_configs" && ls)
fi
for f in $NGINX_FILES; do
  subst "$HERE/nginx_configs/$f" "$PKGDATA/nginx_configs/$f"
done
subst "$HERE/mediamtx.yml" "$PKGDATA/mediamtx.yml"
cp "$HERE/lib/rabbitmq.conf" "$HERE/seed_admin.py" "$HERE/lib/seed_plugin.py" "$HERE/lib/seed_icons.py" \
  "$PKGDATA/"
# The shared distro/firewall shim, shipped exactly where the RPM puts it
# (packaging/rpm/build-rpm.sh) so postinst can open the same ports install.sh and
# packaging/rpm/configure.sh do. Optional in the same way it is for the RPM: postinst
# degrades to printing the ports if it isn't here, so a checkout without
# lib/ still builds -- but say so, because the resulting .deb is the odd
# one out of the three install paths.
if [ -f "$HERE/lib/distro.sh" ]; then
  install -D -m 644 "$HERE/lib/distro.sh" "$PKGDATA/lib/distro.sh"
else
  echo "warning: no lib/distro.sh in this checkout -- the .deb will not open" >&2
  echo "         firewall ports, unlike install.sh and the RPM." >&2
fi
# Install-time helpers (systemd/container preflight, migration check),
# shared with install.sh. Required: the maintainer script sources it.
[ -f "$HERE/lib/installer.sh" ] || { echo "error: lib/installer.sh is missing from this checkout" >&2; exit 1; }
install -D -m 644 "$HERE/lib/installer.sh" "$PKGDATA/lib/installer.sh"
# Poetry's pinned, hashed requirements (ih_poetry_install). Required too.
[ -f "$HERE/lib/poetry-requirements.txt" ] || { echo "error: lib/poetry-requirements.txt is missing from this checkout" >&2; exit 1; }
install -D -m 644 "$HERE/lib/poetry-requirements.txt" "$PKGDATA/lib/poetry-requirements.txt"
# TAK Server mode helpers (detection, ports, raven-admin cert, database).
if [ "$PKG_NAME" = c4raven-tak ]; then
  [ -f "$HERE/lib/tak.sh" ] || { echo "error: lib/tak.sh is missing from this checkout" >&2; exit 1; }
  install -D -m 644 "$HERE/lib/tak.sh" "$PKGDATA/lib/tak.sh"
  install -D -m 644 "$HERE/lib/git_verified_blob.py" "$PKGDATA/lib/git_verified_blob.py"
fi
# The X-Ssl-Cert patcher: postinst runs it over the site files it does not
# overwrite (certbot-modified ones), so an upgrade fixes those too -- with
# no download, which the offline install could not do.
install -D -m 644 "$HERE/lib/nginx_clear_ssl_cert.py" "$PKGDATA/lib/nginx_clear_ssl_cert.py"
# lib/ holds the install-time scripts that fill such tokens in, so it names them.
if grep -rq --exclude-dir=lib 'RAVEN_DATA_PLACEHOLDER\|SERVER_CERT_FILE\|SERVER_KEY_FILE\|CA_CERT_FILE\|CA_CRL_FILE' "$PKGDATA/"; then
  echo "error: unsubstituted placeholder left in staged data files" >&2
  exit 1
fi
# The one placeholder that is NOT build-time: raven_certificate_enrollment_domain's
# DOMAIN_NAME is the admin's domain, filled in by the installer only after
# certbot has a certificate for it. It has to arrive intact.
if [ "$PKG_NAME" != c4raven-tak ] && ! grep -q 'DOMAIN_NAME' "$PKGDATA/nginx_configs/raven_certificate_enrollment_domain"; then
  echo "error: staged raven_certificate_enrollment_domain lost its DOMAIN_NAME placeholder" >&2
  exit 1
fi
echo -n "$SERVER_SHA" > "$PKGDATA/SERVER_SHA"
echo -n "$UI_SHA" > "$PKGDATA/UI_SHA"
if [ -n "$OFFLINE_PAYLOAD" ]; then
  cp -a "$OFFLINE_PAYLOAD" "$PKGDATA/offline"
  echo -n "$PKG_VERSION" > "$PKGDATA/offline/VERSION"
fi

# go-w: nothing in the package is writable by others. a+rX: everything is
# readable -- postinst reads the offline payload as the app user, and a
# 0600 file (mktemp's default) staged by root would be unreadable to it.
# Debian policy 12.5: the licence of what the package itself carries. The
# installer and packaging in this repo are C4 Raven's own work, except the
# config templates NOTICE names (from OpenTAKServer-Installer). An offline
# .deb also carries the backend, UI and third-party code; their notices and
# source sit under /usr/share/c4raven-server/offline/{licenses,source}.
mkdir -p "$STAGE/usr/share/doc/$PKG_NAME"
{
  echo "Format: https://www.debian.org/doc/packaging-manuals/copyright-format/1.0/"
  echo "Upstream-Name: $PKG_NAME"
  echo
  echo "Files: *"
  echo "Copyright: 2026 C4 Raven"
  echo "License: GPL-3.0-or-later"
  echo
  echo "Files: usr/share/$PKG_NAME/nginx_configs/* usr/share/$PKG_NAME/mediamtx.yml"
  echo " usr/share/$PKG_NAME/rabbitmq.conf"
  echo "Copyright: 2023-2026 Brian Wallen and OpenTAKServer contributors"
  echo "           2026 C4 Raven"
  echo "Comment: derived from OpenTAKServer-Installer"
  echo " (https://github.com/brian7704/OpenTAKServer-Installer), modified by C4 Raven"
  echo "License: GPL-3.0-or-later"
  if [ -n "$OFFLINE_PAYLOAD" ]; then
    echo
    echo "Files: usr/share/$PKG_NAME/offline/*"
    echo "Copyright: see usr/share/$PKG_NAME/offline/licenses/"
    echo "License: GPL-3.0-or-later (Raven backend and web UI; see NOTICE-* there),"
    echo " each bundled third-party package under its own licence (THIRD-PARTY-*.txt)."
    echo " Corresponding source: usr/share/$PKG_NAME/offline/source/"
  fi
  echo
  echo "License: GPL-3.0-or-later"
  echo " On Debian systems the full text is in /usr/share/common-licenses/GPL-3."
} > "$STAGE/usr/share/doc/$PKG_NAME/copyright"
chmod -R go-w,a+rX "$STAGE"
# -Zxz pins the compressor rather than taking dpkg-deb's default, which is
# zstd on dpkg >= 1.21.18 (noble and newer) -- an offline bundle is carried
# to air-gapped machines that may run an older dpkg than the build host, and
# xz is the format every dpkg since 2013 can unpack. No -z level: the wheels
# and APK are already compressed, and -9 roughly doubles build time for a
# percent or two. This applies to the online Architecture: all build too;
# only the container format changes, nothing about the package contents.
# Nothing secret leaves the build host: no private key, keystore, config.yml
# or filled-in MediaMTX token, in the tree or inside the bundled wheels/APK.
python3 -I "$HERE/lib/check_no_secrets.py" "$STAGE" \
  || { echo "error: refusing to build $OUT (see above)" >&2; exit 1; }
dpkg-deb -Zxz --build --root-owner-group "$STAGE" "$OUT"

echo
echo "Built: $OUT"
echo "  c4raven-server @ $SERVER_SHA"
echo "  c4raven-ui     @ $UI_SHA"
