#!/bin/bash
# Offline installer for the C4 Raven server @VERSION@, Rocky / Alma / RHEL 9 (@ARCH@).
#
#   sudo ./install.sh          installs; asks about Federation Hub
#   sudo ./install.sh --yes    no questions: Federation Hub is installed only
#                              if both of its files are found
#
# Installs c4raven-server and everything it depends on from ./repo only: no
# internet needed, and no repository configured on this machine is used. Safe
# to re-run (repairs), and running the bundle for a newer version upgrades in
# place. A package the machine already has at a newer version is left alone.
#
# Federation Hub (optional) needs two more files, best put in ~/Downloads or
# next to this bundle:
#   the Federation Hub bundle        federation-hub-offline_<ver>_el9_@ARCH@.tar
#   the TAK.gov Federation Hub file  the Federation Hub .rpm or Docker .zip
# The Federation Hub bundle is not Federation Hub: it installs what the hub
# needs, then sets the hub up from the TAK.gov file.
#   RAVEN_FEDHUB_SKIP=1         no Federation Hub, no question
#   RAVEN_FEDHUB_ARTIFACT=PATH  the TAK.gov Federation Hub file (empty: no hub)
#   RAVEN_FEDHUB_BUNDLE=PATH    the Federation Hub bundle (.tar or unpacked folder)
#   RAVEN_FEDHUB_HOST=NAME      the name or IP address for the hub's certificate
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Not $VERSION: os-release, sourced below, sets that.
BUNDLE_VERSION="@VERSION@"
ARCH="@ARCH@"
# The default home; a source install (install.sh) uses another one.
APP_HOME=/opt/raven
ASK=1
FH_SUITE=el9
FH_ARCH=$ARCH
FH_RAVEN_VERSION=$BUNDLE_VERSION
FH_INSTALLER=install-el9.sh
FH_TAKGOV="the Federation Hub .rpm or Docker .zip"
FH_TAKGOV_GLOBS="*fed*hub*.rpm *fed*hub*docker*.zip"

die() { printf '%s\n' "$@" >&2; exit 1; }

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
    *) die "Unknown option: $arg (try --help)" ;;
  esac
done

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

# RAVEN_SKIP_SETUP: Raven is not set up, so there is no Federation Hub step.
[ "${RAVEN_SKIP_SETUP:-0}" = 1 ] || fh_decide

T=$(mktemp -d /var/tmp/c4raven-offline.XXXXXX)
trap 'rm -rf "$T"; fh_cleanup' EXIT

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
fh_save_choice
# RAVEN_FEDHUB_HANDLED: Federation Hub is this script's last step, so the
# setup does not print its own note about it.
RAVEN_FEDHUB_HANDLED=1 c4raven-setup || die "" \
  "The packages are installed but the setup did not finish (see above). Nothing was" \
  "rolled back. If the error mentions 127.0.0.1:9, a proxy or a download, something" \
  "tried to reach the internet: that is a bug in this bundle, please report it." \
  "Otherwise fix the cause and re-run:  sudo $0"

echo
echo "C4 Raven $BUNDLE_VERSION installed from the offline bundle."
echo "To update later, copy a newer bundle here and run:  sudo c4raven-update <bundle.tar>"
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

fh_step
fh_summary
sign_in_reminder
