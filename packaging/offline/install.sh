#!/bin/bash
# Offline installer for the C4 Raven server @VERSION@, Ubuntu @SUITE@ (@ARCH@).
#
#   sudo ./install.sh          installs; asks about Federation Hub
#   sudo ./install.sh --yes    does not ask about Federation Hub: installs it
#                              only if both of its files are found
#
# Installs @PKG@ and everything it depends on from ./repo only --
# no internet needed. apt treats ./repo as the sole package source for this
# run, so it never tries to reach a mirror, and it never downgrades a
# package the system already has at the same or a newer version. Safe to
# re-run, and running the bundle for a newer version upgrades in place.
# The package's own setup questions (domain name, web map, ...) come up
# while it installs; --yes does not answer those.
#
# Federation Hub (optional; c4raven-server only) needs two more files, best
# put in ~/Downloads or next to this bundle:
#   the Federation Hub bundle        federation-hub-offline_<ver>_@SUITE@_@ARCH@.tar
#   the TAK.gov Federation Hub file  takserver-fed-hub_<ver>_all.deb
# The Federation Hub bundle is not Federation Hub: it installs what the hub
# needs, then sets the hub up from the TAK.gov file.
#   RAVEN_FEDHUB_SKIP=1         no Federation Hub, no question
#   RAVEN_FEDHUB_ARTIFACT=PATH  the TAK.gov Federation Hub file (empty: no hub)
#   RAVEN_FEDHUB_BUNDLE=PATH    the Federation Hub bundle (.tar or unpacked folder)
#   RAVEN_FEDHUB_HOST=NAME      the name or IP address for the hub's certificate
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$HERE/repo"
# c4raven-server, or c4raven-tak (Raven on top of TAK Server); filled in by
# build-offline.sh like the other @...@ fields.
PKG="@PKG@"
ASK=1
FH_SUITE="@SUITE@"
FH_ARCH="@ARCH@"
FH_RAVEN_VERSION="@VERSION@"
FH_INSTALLER=install.sh
FH_TAKGOV="takserver-fed-hub_<ver>_all.deb"
# Offline only the .deb works (the Docker images would need the internet).
FH_TAKGOV_GLOBS="*fed*hub*.deb"

# >>> Federation Hub >>> (KEEP IDENTICAL in packaging/offline/install.sh and
# install-el9.sh; tests/unit checks they match.) Set before it: HERE, FH_SUITE,
# FH_ARCH, FH_RAVEN_VERSION, FH_INSTALLER, FH_TAKGOV, FH_TAKGOV_GLOBS and ASK.
#
# Federation Hub is optional and licensed. It takes two more files: the
# Federation Hub bundle (federation-hub-offline_<ver>_<system>.tar, from the
# same C4 Raven release) and the TAK.gov Federation Hub file. The bundle is
# not Federation Hub: its installer adds what the hub needs (database, Java or
# containers) and sets the hub up from the TAK.gov file. Here we ask early
# (fh_decide), find the bundle and run it once Raven is installed (fh_step),
# and report (fh_summary). Never fatal for Raven.
TTY=/dev/tty
FH_STATE_DIR="${RAVEN_STATE_DIR:-/var/lib/c4raven-server}"
# install-fedhub.sh remembers "never ask again" here (RAVEN_FEDHUB_DECLINED=1).
FH_ANSWERS="${RAVEN_FEDHUB_ANSWERS:-/opt/raven/.install-answers}"
# Where an installed hub's install-fedhub.sh is: the Federation Hub bundle's
# copy, or the updater's.
FH_CHECK_DIRS="${RAVEN_FEDHUB_CHECK_DIRS:-/usr/local/lib/c4raven-fedhub-offline/updater /usr/local/lib/c4raven-updater}"
FH_TMP_BASE="${RAVEN_FEDHUB_TMP:-/var/tmp}"
FEDHUB=no
FEDHUB_RESULT=""
FEDHUB_ASKED=0
FH_TMP=""
FH_FOUND=""

fh_pattern() { printf 'federation-hub-offline_*_%s_%s' "$FH_SUITE" "$FH_ARCH"; }
fh_name() { printf 'federation-hub-offline_%s_%s_%s.tar' "$FH_RAVEN_VERSION" "$FH_SUITE" "$FH_ARCH"; }
fh_tty_ok() { { : < "$TTY"; } 2>/dev/null; }
# The invoking user's home (sudo makes HOME root's), for ~/Downloads.
fh_downloads() {
  local h=""
  [ -z "${SUDO_USER:-}" ] || h=$(getent passwd "$SUDO_USER" | cut -d: -f6 || true)
  printf '%s/Downloads' "${h:-$HOME}"
}
fh_abs() { readlink -f -- "$1" 2>/dev/null || printf '%s' "$1"; }
fh_cleanup() { [ -z "$FH_TMP" ] || rm -rf "$FH_TMP"; FH_TMP=""; }
# The Federation Hub bundle was made to run on its own: without this
# installer's network guard (its proxies point at a closed port).
FH_UNGUARD=(env -u http_proxy -u https_proxy -u HTTP_PROXY -u HTTPS_PROXY -u ftp_proxy
            -u all_proxy -u ALL_PROXY -u no_proxy -u NO_PROXY -u PIP_NO_INDEX
            -u PIP_CONFIG_FILE -u COREPACK_ENABLE_NETWORK)

# fh_takgov_beside DIR: the TAK.gov Federation Hub file in DIR, the Raven
# server bundle's folder or the folder above it (the bundle itself only looks
# in ~/Downloads). FH_TAKGOV_GLOBS in order of preference; newest name first.
fh_takgov_beside() {
  local g dir best globs=()
  read -r -a globs <<< "$FH_TAKGOV_GLOBS"
  for g in "${globs[@]}"; do
    best=$(for dir in "$1" "$HERE" "$(dirname "$HERE")"; do
             find "$dir" -mindepth 1 -maxdepth 1 -type f -iname "$g" -printf '%f\t%p\n' 2>/dev/null
           done | sort -t "$(printf '\t')" -k1,1V | tail -n 1 | cut -f2-)
    if [ -n "$best" ]; then printf '%s\n' "$best"; return 0; fi
  done
  return 1
}

fh_installed() {
  local d
  for d in $FH_CHECK_DIRS; do
    [ -f "$d/install-fedhub.sh" ] || continue
    RAVEN_OFFLINE_INSTALL=1 bash "$d/install-fedhub.sh" --check > /dev/null 2>&1 < /dev/null && return 0
  done
  return 1
}
fh_choice() { sed -n '1{s/[^a-z]//g;p}' "$FH_STATE_DIR/fedhub-choice" 2>/dev/null || true; }
# Only an answer typed at the question is remembered.
fh_save_choice() {
  [ "$FEDHUB_ASKED" = 1 ] || return 0
  { mkdir -p "$FH_STATE_DIR" && echo "$FEDHUB" > "$FH_STATE_DIR/fedhub-choice"; } 2>/dev/null || true
}

# fh_decide: FEDHUB=yes or no, before anything is changed.
fh_decide() {
  local reply
  if [ "${RAVEN_FEDHUB_SKIP:-}" = 1 ] || { [ -n "${RAVEN_FEDHUB_ARTIFACT+x}" ] && [ -z "$RAVEN_FEDHUB_ARTIFACT" ]; }; then
    FEDHUB=no; FEDHUB_RESULT="skipped (RAVEN_FEDHUB_SKIP or an empty RAVEN_FEDHUB_ARTIFACT)"
  elif fh_installed; then
    FEDHUB=no; FEDHUB_RESULT="installed already"
  elif [ -z "${RAVEN_FEDHUB_ARTIFACT:-}" ] \
       && [ "$(sed -n 's/^RAVEN_FEDHUB_DECLINED=//p' "$FH_ANSWERS" 2>/dev/null | tail -n 1)" = 1 ]; then
    FEDHUB=no; FEDHUB_RESULT="skipped (you chose 'never' earlier)"
  elif [ -z "${RAVEN_FEDHUB_ARTIFACT:-}" ] && [ "$(fh_choice)" = no ]; then
    FEDHUB=no; FEDHUB_RESULT="skipped (you said no when C4 Raven was installed)"
  elif [ -z "${RAVEN_FEDHUB_ARTIFACT:-}" ] && [ "$(fh_choice)" = yes ]; then
    FEDHUB=yes   # said yes before, but it is not installed yet: try again
  elif [ -n "${RAVEN_FEDHUB_ARTIFACT:-}" ] || [ -n "${RAVEN_FEDHUB_BUNDLE:-}" ] || [ "$ASK" = 0 ]; then
    FEDHUB=yes   # --yes: installed only if both files are found
  elif ! fh_tty_ok; then
    FEDHUB=no; FEDHUB_RESULT="skipped (no terminal to ask on)"
  else
    echo
    echo "Federation Hub links this server to other TAK servers. It needs two more files:"
    echo "  the Federation Hub bundle        $(fh_pattern).tar"
    echo "  the TAK.gov Federation Hub file  $FH_TAKGOV"
    echo "The Federation Hub bundle is not Federation Hub. It only installs what the hub needs."
    echo "Put both in $(fh_downloads) or next to the Raven server bundle."
    exec 9< "$TTY"   # opened once: every read takes the next line
    while :; do
      read -r -u 9 -p "Install Federation Hub too? [y/N] " reply || reply=n
      case "${reply:-n}" in
        [yY]|[yY][eE][sS]) FEDHUB=yes; break ;;
        [nN]|[nN][oO]) FEDHUB=no; FEDHUB_RESULT="skipped"; break ;;
      esac
    done
    exec 9<&-
    FEDHUB_ASKED=1
  fi
  # Relative paths would be looked up from the bundle's folder.
  if [ -n "${RAVEN_FEDHUB_ARTIFACT:-}" ]; then RAVEN_FEDHUB_ARTIFACT=$(fh_abs "$RAVEN_FEDHUB_ARTIFACT"); fi
  if [ -n "${RAVEN_FEDHUB_BUNDLE:-}" ]; then RAVEN_FEDHUB_BUNDLE=$(fh_abs "$RAVEN_FEDHUB_BUNDLE"); fi
  return 0
}

# fh_usable PATH: the Federation Hub bundle for this system, as a .tar or an
# unpacked folder? If not, says why.
fh_usable() {
  local base=${1##*/} pat
  pat=$(fh_pattern)
  if [ -f "$1" ]; then
    # shellcheck disable=SC2053
    [[ $base == $pat.tar ]] && return 0
    echo "  $1 is not the Federation Hub bundle for this system ($pat.tar)."
  elif [ -d "$1" ]; then
    # shellcheck disable=SC2053
    [ -f "$1/$FH_INSTALLER" ] && [[ $base == $pat ]] && return 0
    echo "  $1 is not the unpacked Federation Hub bundle for this system ($pat)."
  else
    echo "  No such file: $1"
  fi
  return 1
}

# fh_find: the Federation Hub bundle in the Raven server bundle's folder, the
# folder above it or ~/Downloads. The one of this Raven version, else the
# newest; a .tar before an unpacked folder of the same version.
fh_find() {
  local dir f pat ver list="" want
  pat=$(fh_pattern)
  for dir in "$HERE" "$(dirname "$HERE")" "$(fh_downloads)"; do
    [ -d "$dir" ] || continue
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      [ -f "$f" ] || [ -f "$f/$FH_INSTALLER" ] || continue
      ver=${f##*/federation-hub-offline_}; ver=${ver%.tar}; ver=${ver%"_${FH_SUITE}_${FH_ARCH}"}
      list+="$ver"$'\t'"$f"$'\n'
    done < <(find "$dir" -mindepth 1 -maxdepth 1 -type f -name "$pat.tar" 2>/dev/null | sort
             find "$dir" -mindepth 1 -maxdepth 1 -type d -name "$pat" 2>/dev/null | sort)
  done
  [ -n "$list" ] || return 1
  want=$FH_RAVEN_VERSION
  printf '%s' "$list" | cut -f1 | grep -qxF -- "$want" \
    || want=$(printf '%s' "$list" | cut -f1 | sort -V | tail -n 1)
  printf '%s' "$list" | awk -F'\t' -v v="$want" '$1 == v { print $2; exit }'
}

# fh_locate: FH_FOUND = the bundle to use, or return 1 (skip).
fh_locate() {
  local ans
  FH_FOUND=""
  if [ -n "${RAVEN_FEDHUB_BUNDLE:-}" ]; then
    if fh_usable "$RAVEN_FEDHUB_BUNDLE"; then FH_FOUND=$RAVEN_FEDHUB_BUNDLE; return 0; fi
    echo "RAVEN_FEDHUB_BUNDLE does not name the Federation Hub bundle; looking for it instead."
  fi
  FH_FOUND=$(fh_find || true)
  if [ -n "$FH_FOUND" ]; then echo "Found the Federation Hub bundle: $FH_FOUND"; return 0; fi
  if [ "$ASK" = 0 ] || ! fh_tty_ok; then
    echo "The Federation Hub bundle ($(fh_pattern).tar) is not next to the"
    echo "Raven server bundle or in $(fh_downloads), so Federation Hub was skipped."
    return 1
  fi
  echo
  echo "The Federation Hub bundle is missing. Copy $(fh_name)"
  echo "(from the same C4 Raven release) into $(fh_downloads)."
  echo "The Federation Hub bundle is not Federation Hub. You also need the"
  echo "TAK.gov Federation Hub file ($FH_TAKGOV) in the same folder."
  exec 9< "$TTY"
  while :; do
    read -r -u 9 -p "Press Enter to look again, type the path to it, or type 'skip': " ans || ans=skip
    ans=${ans#"${ans%%[![:space:]]*}"}; ans=${ans%"${ans##*[![:space:]]}"}
    ans=${ans#[\"\']}; ans=${ans%[\"\']}
    case "$ans" in
      skip|q|quit) exec 9<&-; return 1 ;;
      "")
        FH_FOUND=$(fh_find || true)
        if [ -n "$FH_FOUND" ]; then echo "Found: $FH_FOUND"; exec 9<&-; return 0; fi
        echo "  Not in $(fh_downloads) yet." ;;
      *)
        ans=$(fh_abs "$ans")
        if fh_usable "$ans"; then FH_FOUND=$ans; exec 9<&-; return 0; fi ;;
    esac
  done
}

# fh_guide [BUNDLE]: how to add Federation Hub later, copy-paste ready.
fh_guide() {
  local pat
  pat=$(fh_pattern)
  echo "To add Federation Hub later:"
  echo "  1. Copy the Federation Hub bundle ($pat.tar) and the"
  echo "     TAK.gov Federation Hub file ($FH_TAKGOV) into ~/Downloads."
  echo "  2. Run:"
  echo "       cd ~/Downloads && tar -xf $pat.tar"
  echo "       cd $pat && sudo ./$FH_INSTALLER"
}

# fh_step: find the Federation Hub bundle and run its installer.
fh_step() {
  local rc=0 dir old_int art args=()
  [ "$FEDHUB" = yes ] || return 0
  printf '\n==> Federation Hub\n'
  if ! fh_locate; then FEDHUB_RESULT="skipped (the Federation Hub bundle was not found)"; return 0; fi
  if [ -f "$FH_FOUND" ]; then
    if ! FH_TMP=$(mktemp -d "$FH_TMP_BASE/c4raven-fedhub.XXXXXX"); then
      echo "WARNING: no room to unpack the Federation Hub bundle in $FH_TMP_BASE." >&2
      FEDHUB_RESULT=failed; FH_TMP=""; return 0
    fi
    # Steps run as the raven user must be able to read it; nobody else can write.
    chmod 755 "$FH_TMP"
    echo "Unpacking $(basename "$FH_FOUND")..."
    if ! tar -xf "$FH_FOUND" -C "$FH_TMP" --no-same-owner; then
      echo "WARNING: the Federation Hub bundle could not be unpacked (damaged copy?)." >&2
      fh_cleanup; FEDHUB_RESULT=failed; return 0
    fi
    dir="$FH_TMP/$(basename "$FH_FOUND" .tar)"
  else
    dir=$FH_FOUND
  fi
  if [ ! -f "$dir/$FH_INSTALLER" ]; then
    echo "WARNING: $FH_FOUND has no $FH_INSTALLER: not a Federation Hub bundle." >&2
    fh_cleanup; FEDHUB_RESULT=failed; return 0
  fi
  art=${RAVEN_FEDHUB_ARTIFACT:-}
  if [ -z "$art" ]; then
    art=$(fh_takgov_beside "$(dirname "$FH_FOUND")" || true)
    if [ -n "$art" ]; then echo "Found the TAK.gov Federation Hub file: $art"; fi
  fi
  if [ -n "$art" ]; then args+=(--artifact "$art"); fi
  if [ -n "${RAVEN_FEDHUB_HOST:-}" ]; then args+=(--host "$RAVEN_FEDHUB_HOST"); fi
  old_int=$(trap -p INT)
  trap ':' INT   # Ctrl-C ends only this step ('' would be ignored by the child too)
  if [ "$ASK" = 1 ] && fh_tty_ok; then
    (cd "$dir" && "${FH_UNGUARD[@]}" bash "./$FH_INSTALLER" ${args[@]+"${args[@]}"}) < "$TTY" || rc=$?
  else
    # No controlling terminal either, so nothing in it can stop to ask.
    (cd "$dir" && setsid -w "${FH_UNGUARD[@]}" bash "./$FH_INSTALLER" --yes ${args[@]+"${args[@]}"}) < /dev/null || rc=$?
  fi
  if [ -n "$old_int" ]; then eval "$old_int"; else trap - INT; fi
  fh_cleanup
  case "$rc" in
    0) echo "  PASS  Federation Hub installed and connected to Raven"; FEDHUB_RESULT=installed ;;
    2|130) echo "Federation Hub skipped."; FEDHUB_RESULT=skipped ;;
    *) echo "WARNING: Federation Hub was not installed (exit $rc; the cause is above). C4 Raven is not affected." >&2
       FEDHUB_RESULT=failed ;;
  esac
  return 0
}

fh_summary() {
  echo
  case "$FEDHUB_RESULT" in
    installed|"installed already") echo "Federation Hub: $FEDHUB_RESULT." ;;
    failed) echo "Federation Hub: not installed (see above)."; fh_guide ;;
    *) echo "Federation Hub: ${FEDHUB_RESULT:-skipped}."; fh_guide ;;
  esac
}
# <<< Federation Hub <<<

# Sourced by the unit tests, which call the functions above one by one.
[ "${BASH_SOURCE[0]}" = "$0" ] || return 0

for arg in "$@"; do
  case "$arg" in
    -y|--yes) ASK=0 ;;
    -h|--help) sed -n '2,/^set -/{/^set -/d;s/^# \{0,1\}//;p}' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) echo "Unknown option: $arg (try --help)" >&2; exit 1 ;;
  esac
done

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

# Federation Hub in TAK Server mode is not supported yet.
[ "$PKG" != c4raven-server ] || fh_decide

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
trap 'rm -f "$LIST"; fh_cleanup' EXIT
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

if [ "$PKG" = c4raven-server ]; then
  fh_save_choice
  # The package's setup then leaves Federation Hub to this script.
  export RAVEN_FEDHUB_HANDLED=1
fi
"${APT[@]}" install -y --no-install-recommends "${REINSTALL[@]}" "$PKG" || offline_failed

echo
echo "C4 Raven ($PKG) @VERSION@ installed from the offline bundle."
# The first sign-in, repeated as the very last lines: apt/dnf and the
# Federation Hub step print a lot after the setup's own "Sign in with:".
# seed_admin.py prints it again only while the default Admin account still
# has its default password (a new install); otherwise this prints nothing.
sign_in_reminder() {
  local py=/opt/raven/venv/bin/python seed=/usr/share/c4raven-server/seed_admin.py data=/opt/raven/data out u ip
  [ -x "$py" ] && [ -f "$seed" ] && [ -d "$data" ] || return 0
  out=$(cd "$data" && runuser -u raven -- env FLASK_APP=raven.app RAVEN_DATA_FOLDER="$data" "$py" "$seed" 2>/dev/null) || return 0
  u=$(printf '%s\n' "$out" | sed -n "s/^First login: username '\([^']*\)'.*/\1/p" | tail -n 1)
  [ -n "$u" ] || return 0
  ip=$(hostname -I 2>/dev/null | awk '{print $1}')
  echo
  [ -n "$ip" ] || ip="<server address>"
  echo "Sign in at https://$ip (or its domain name) with:"
  echo "  Username: $u"
  echo "  Password: password   (you set your own at the first sign-in)"
}

if [ "$PKG" = c4raven-server ]; then
  fh_step
  fh_summary
  sign_in_reminder
fi
