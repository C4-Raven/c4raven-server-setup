#!/bin/bash
# Offline installer for the C4 Raven server @VERSION@, Ubuntu @SUITE@ (@ARCH@).
#
#   sudo ./install.sh
#
# Installs @PKG@ and everything it depends on from ./repo only --
# no internet needed. apt treats ./repo as the sole package source for this
# run, so it never tries to reach a mirror, and it never downgrades a
# package the system already has at the same or a newer version. Safe to
# re-run, and running the bundle for a newer version upgrades in place.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$HERE/repo"
# c4raven-server, or c4raven-tak (Raven on top of TAK Server); filled in by
# build-offline.sh like the other @...@ fields.
PKG="@PKG@"

if [ "$(id -u)" != 0 ]; then
  echo "Run as root: sudo $0" >&2
  exit 1
fi

# shellcheck source=/dev/null
. /etc/os-release
if [ "${VERSION_CODENAME:-}" != "@SUITE@" ]; then
  echo "This bundle is for Ubuntu @SUITE@; this system is ${PRETTY_NAME:-unknown}." >&2
  echo "Use the @PKG@-offline_@VERSION@_<release>_@ARCH@.tar built for it." >&2
  exit 1
fi
# Everything in repo/ is prebuilt for one architecture -- the .deb's own
# Architecture: field, the wheels inside it and the mediamtx binary. apt
# would refuse the .deb anyway, but say so plainly rather than making the
# operator read an apt error.
HAVE_ARCH="$(dpkg --print-architecture)"
if [ "$HAVE_ARCH" != "@ARCH@" ]; then
  echo "This bundle is for @ARCH@; this system is $HAVE_ARCH." >&2
  echo "Use the @PKG@-offline_@VERSION@_@SUITE@_${HAVE_ARCH}.tar built for it." >&2
  exit 1
fi

# The package's setup creates and starts systemd units. In a container without
# systemd as PID 1 it would unpack and then fail halfway; refuse up front.
# (sd_booted(3): systemd is running iff /run/systemd/system exists. Mirrors
# ih_require_systemd in lib/installer.sh, which is not on disk yet here.)
if [ ! -d /run/systemd/system ] && [ "${RAVEN_SKIP_SYSTEMD_CHECK:-0}" != 1 ]; then
  echo "This installer needs systemd running as PID 1 (PID 1 here is '$(cat /proc/1/comm 2>/dev/null || echo unknown)')." >&2
  echo "In a container, start it with systemd as init, e.g.:" >&2
  echo "    docker run -d --privileged --cgroupns=host --tmpfs /run --tmpfs /run/lock \\" >&2
  echo "      -v /sys/fs/cgroup:/sys/fs/cgroup:rw <image-with-systemd> /sbin/init" >&2
  echo "(podman: add --systemd=always), then run this inside it. Nothing was changed." >&2
  exit 1
fi

# c4raven-tak goes on top of TAK Server; without one its preinst refuses,
# so say it before apt pulls in anything.
if [ "$PKG" = c4raven-tak ]; then
  TAK_HOME="${RAVEN_TAK_HOME:-/opt/tak}"
  if ! dpkg-query -W -f='${db:Status-Abbrev}' takserver 2>/dev/null | grep -q '^ii' \
     && [ ! -f "$TAK_HOME/CoreConfig.xml" ] && [ ! -f "$TAK_HOME/certs/makeCert.sh" ]; then
    echo "This bundle installs Raven on top of TAK Server, but there is no TAK Server here" >&2
    echo "(no takserver package, no $TAK_HOME/CoreConfig.xml). Install TAK Server first," >&2
    echo "or use the c4raven-server-offline bundle for Raven on its own. Nothing was changed." >&2
    exit 1
  fi
fi

echo "Checking the bundle is intact..."
(cd "$HERE" && sha256sum --quiet -c SHA256SUMS)

# RabbitMQ names its node rabbit@<short hostname> (the part before the first
# dot) and will not start unless that name resolves. VMs cloned from a
# template and renamed, or with dots in the hostname (ubuntu-26.04-Template
# -> "ubuntu-26"), often lack it in /etc/hosts; rabbitmq-server then fails
# to start during the install. Add it before apt installs RabbitMQ.
# KEEP IN STEP with ih_ensure_hostname_resolves in lib/installer.sh (not on
# disk yet here).
ensure_hostname_resolves() {
  local short bak
  short=$(hostname -s 2>/dev/null || uname -n)
  short=${short%%.*}
  [ -n "$short" ] || return 0
  getent hosts "$short" >/dev/null 2>&1 && return 0
  case "$short" in
    *[!A-Za-z0-9-]*|-*)
      echo "WARNING: the short hostname '$short' does not resolve and RabbitMQ needs it to;" >&2
      echo "add '127.0.1.1 $short' to /etc/hosts (or set a simple hostname) if RabbitMQ fails to start." >&2
      return 0 ;;
  esac
  bak=""
  if [ -f /etc/hosts ]; then
    bak="/etc/hosts.bak-$(date +%Y%m%d%H%M%S)"
    cp -p /etc/hosts "$bak" || bak=""
  fi
  printf '127.0.1.1\t%s\t# added by the C4 Raven installer: RabbitMQ needs the short hostname to resolve\n' "$short" >> /etc/hosts
  echo "The short hostname '$short' did not resolve, and RabbitMQ will not start without it:"
  echo "added '127.0.1.1 $short' to /etc/hosts${bak:+ (previous copy: $bak)}."
}
ensure_hostname_resolves

LIST=$(mktemp /tmp/c4raven-offline.XXXXXX.list)
trap 'rm -f "$LIST"' EXIT
echo "deb [trusted=yes] file:$REPO ./" > "$LIST"
chmod 644 "$LIST"

# Only the bundled repository, for this run: no mirrors, no other lists
# deleted (List-Cleanup), and read as root so the bundle can live anywhere.
# DPkg::Lock::Timeout: wait for unattended-upgrades or another apt to finish
# rather than failing on the dpkg lock.
APT=(apt-get
  -o DPkg::Lock::Timeout=600
  -o Dir::Etc::SourceList="$LIST"
  -o Dir::Etc::SourceParts=-
  -o APT::Get::List-Cleanup=false
  -o APT::Sandbox::User=root)

# Network guard. Nothing in this install should need the internet: apt reads
# ./repo only, and the package's setup installs the backend, UI, mediamtx,
# icon sets and ATAK plugin from inside the .deb and skips Let's Encrypt
# (RAVEN_OFFLINE_INSTALL=1). Should anything still try to download, point
# HTTP(S) at a closed local port so it fails at once with a clear cause,
# instead of hanging on a network that silently drops packets or -- on a box
# that does have internet -- quietly succeeding and hiding the bug.
# RAVEN_OFFLINE_GUARD=0 turns the guard off.
export RAVEN_OFFLINE_INSTALL=1
if [ "${RAVEN_OFFLINE_GUARD:-1}" != 0 ]; then
  GUARD=http://127.0.0.1:9
  export http_proxy=$GUARD https_proxy=$GUARD HTTP_PROXY=$GUARD HTTPS_PROXY=$GUARD
  export ftp_proxy=$GUARD all_proxy=$GUARD ALL_PROXY=$GUARD
  export no_proxy=127.0.0.1,localhost,::1 NO_PROXY=127.0.0.1,localhost,::1
  export PIP_NO_INDEX=1 PIP_CONFIG_FILE=/dev/null COREPACK_ENABLE_NETWORK=0
fi

offline_failed() {
  echo >&2
  echo "The install did not finish (see above). Everything done so far is kept." >&2
  echo "If the error mentions 127.0.0.1:9, a proxy, a download or a host name," >&2
  echo "something tried to reach the internet: that is a bug in this bundle --" >&2
  echo "please report it with the output above." >&2
  echo "Otherwise fix the cause, then resume with:  sudo dpkg --configure -a" >&2
  echo "or simply re-run:                           sudo $0" >&2
  exit 1
}

"${APT[@]}" update

# Same version already installed: apt would do nothing, so reinstall it --
# that re-runs the package's setup (idempotent), which is what re-running
# this script is for (repairing a half-finished or damaged install).
# A newer bundle over an older install is an ordinary upgrade.
WANT_VER=$(awk -v pkg="$PKG" '$1 == "Package:" { p = $2 } p == pkg && $1 == "Version:" { print $2; exit }' "$REPO/Packages")
HAVE_VER=$(dpkg-query -W -f='${db:Status-Abbrev} ${Version}' "$PKG" 2>/dev/null | awk '$1 == "ii" { print $2 }' || true)
REINSTALL=()
if [ -n "$HAVE_VER" ] && [ "$HAVE_VER" = "$WANT_VER" ]; then
  echo "$PKG $HAVE_VER is already installed; reinstalling it to re-run its setup."
  REINSTALL=(--reinstall)
elif [ -n "$HAVE_VER" ]; then
  echo "Upgrading $PKG $HAVE_VER -> $WANT_VER. Config, certificates, database and uploads are kept."
fi

# --- after an in-place Ubuntu release upgrade (e.g. 25.10 -> 26.04) ----------
# do-release-upgrade leaves the Raven database in the old PostgreSQL cluster
# (still running on the old major's binaries, which the new release no longer
# updates), and a 24.04 -> 26.04 jump leaves RabbitMQ 4.x unable to start on
# 3.12's data. Both are fixed here, before the package's setup runs, so that
# setup finds the new cluster on the usual port and a running broker. The
# backend venv needs nothing here: the package builds a fresh one for this
# release's python3 on every install. Only runs over an existing install;
# RAVEN_SKIP_MIGRATION=1 skips it.
SERVICES="raven cot_parser eud_handler eud_handler_ssl"
[ "$PKG" = c4raven-tak ] && SERVICES="raven cot_parser raven-tak-feed"
DB_NAME=raven

pg_q() {  # pg_q PORT SQL -- one value from the cluster on PORT, as postgres
  su postgres -c "psql -p $1 -XtAc \"$2\"" 2>/dev/null || true
}

migrate_postgres() {
  command -v pg_lsclusters >/dev/null 2>&1 || return 0
  # The major this release uses: what the bundle's postgresql metapackage pulls in.
  local new_pg
  new_pg=$(awk '$1 == "Package:" { p = $2 }
    p == "postgresql" && $1 == "Depends:" && match($0, /postgresql-[0-9]+/) {
      print substr($0, RSTART + 11, RLENGTH - 11); exit }' "$REPO/Packages")
  [ -n "$new_pg" ] || return 0

  # Find the older cluster holding the Raven database (start it to look).
  local ver name port status old_ver="" old_name="" new_exists=0
  while read -r ver name port status _; do
    case "$ver" in ''|*[!0-9]*) continue ;; esac
    if [ "$ver" = "$new_pg" ] && [ "$name" = main ]; then new_exists=1; continue; fi
    [ "$ver" -lt "$new_pg" ] || continue
    if [ "$status" != online ]; then
      [ -x "/usr/lib/postgresql/$ver/bin/postgres" ] || {
        if [ -d "/var/lib/postgresql/$ver/$name" ]; then
          echo "PostgreSQL $ver's programs were removed by the release upgrade, but its" >&2
          echo "data is still in /var/lib/postgresql/$ver/$name and cannot be moved to $new_pg" >&2
          echo "without them. Nothing was changed. Ask for help on the C4 Raven Discord." >&2
          exit 1
        fi
        continue
      }
      pg_ctlcluster "$ver" "$name" start 2>/dev/null || continue
    fi
    if [ "$(pg_q "$port" "SELECT 1 FROM pg_database WHERE datname = '$DB_NAME'")" = 1 ]; then
      old_ver=$ver; old_name=$name; break
    fi
  done < <(pg_lsclusters -h 2>/dev/null)
  [ -n "$old_ver" ] || return 0

  echo
  echo "The Raven database is still in PostgreSQL $old_ver; this Ubuntu release uses $new_pg."
  echo "Moving it to PostgreSQL $new_pg (the $old_ver cluster is kept, stopped, as a fallback)..."

  # The new major's server + PostGIS, from this bundle.
  "${APT[@]}" install -y --no-install-recommends postgresql postgresql-postgis || offline_failed

  # The release upgrade may have created an empty $new_pg/main; it is in the way.
  if [ "$new_exists" = 1 ] || pg_lsclusters -h 2>/dev/null | awk -v v="$new_pg" '$1 == v && $2 == "main" { f = 1 } END { exit !f }'; then
    local new_port dbs
    new_port=$(pg_lsclusters -h | awk -v v="$new_pg" '$1 == v && $2 == "main" { print $3 }')
    pg_ctlcluster "$new_pg" main start 2>/dev/null || true
    dbs=$(pg_q "$new_port" "SELECT count(*) FROM pg_database WHERE datname NOT IN ('postgres', 'template0', 'template1')")
    if [ "$dbs" != 0 ]; then
      echo "PostgreSQL $new_pg already has a 'main' cluster with databases in it, so the" >&2
      echo "Raven database was not moved. Check it with: sudo pg_lsclusters" >&2
      exit 1
    fi
    echo "Removing the empty PostgreSQL $new_pg cluster the release upgrade created..."
    pg_dropcluster --stop "$new_pg" main
  fi

  # Nothing may write to the database while it is copied.
  # shellcheck disable=SC2086
  systemctl stop $SERVICES 2>/dev/null || true
  if ! pg_upgradecluster -m dump -v "$new_pg" "$old_ver" "$old_name"; then
    echo >&2
    echo "Moving the database to PostgreSQL $new_pg failed (see above). The data in" >&2
    echo "PostgreSQL $old_ver is untouched. Restart it and Raven with:" >&2
    echo "    sudo pg_ctlcluster $old_ver $old_name start && sudo systemctl start $SERVICES" >&2
    exit 1
  fi
  pg_ctlcluster "$old_ver" "$old_name" stop 2>/dev/null || true
  echo "Database moved to PostgreSQL $new_pg. Once Raven checks out, free the old copy with:"
  echo "    sudo pg_dropcluster $old_ver $old_name"
}

repair_rabbitmq() {
  dpkg-query -W -f='${db:Status-Abbrev}' rabbitmq-server 2>/dev/null | grep -q '^ii' || return 0
  "${APT[@]}" install -y --no-install-recommends rabbitmq-server || offline_failed
  systemctl is-active --quiet rabbitmq-server && return 0
  systemctl restart rabbitmq-server 2>/dev/null && return 0
  local mnesia=/var/lib/rabbitmq/mnesia
  [ -d "$mnesia" ] || return 0
  # RabbitMQ 4 cannot start on 3.12's data (it needs 3.13 in between). Raven
  # keeps nothing durable in the broker, so start it on fresh data; the old
  # data is moved aside, not deleted.
  local bak
  bak="$mnesia.bak-$(date +%Y%m%d%H%M%S)"
  echo "RabbitMQ will not start on its existing data (left by an older release);"
  echo "moving it aside to $bak and starting fresh..."
  systemctl stop rabbitmq-server 2>/dev/null || true
  mv "$mnesia" "$bak"
  systemctl start rabbitmq-server || {
    echo "RabbitMQ still does not start; see: sudo journalctl -u rabbitmq-server" >&2
    exit 1
  }
}

if [ -n "$HAVE_VER" ] && [ "${RAVEN_SKIP_MIGRATION:-0}" != 1 ]; then
  # c4raven-tak keeps its database in TAK Server's PostgreSQL, which is
  # TAK's to upgrade: never moved from here.
  [ "$PKG" = c4raven-tak ] || migrate_postgres
  repair_rabbitmq
fi

"${APT[@]}" install -y --no-install-recommends "${REINSTALL[@]}" "$PKG" || offline_failed

echo
echo "C4 Raven ($PKG) @VERSION@ installed from the offline bundle."
