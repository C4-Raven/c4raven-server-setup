#!/bin/bash
# C4 Raven server: one-line install and update for Rocky / AlmaLinux / RHEL 9.
#
#   curl -fsSL https://raw.githubusercontent.com/C4-Raven/c4raven-server-setup/master/install-rocky.sh | bash
#
# Run it as your normal user (it asks for your sudo password) or as root.
# It downloads the latest c4raven-server-online_<version>_el9.tar.gz from the
# GitHub release, checks its sha256, unpacks it and runs its install.sh, which
# asks a few questions and installs everything.
#
# Run the same command again later to update:
#   - a newer release: its install.sh upgrades the server in place
#   - no newer release: c4raven-update brings the code up to date
#   - a server installed with install.sh (the source install): its updater runs
#   - a server installed from the offline download: it says to use a newer one
#
# Options (after "bash -s --" when piped):
#   --yes      no questions: answers come from environment variables, as the
#              download's install.sh --help lists (RAVEN_DOMAIN, ...,
#              RAVEN_FEDHUB_ARTIFACT, RAVEN_FEDHUB_SKIP)
#   --update   only update; never install from scratch
#
#   curl -fsSL .../install-rocky.sh | RAVEN_DOMAIN=tak.example.org bash -s -- --yes
#
# For testing:
#   RAVEN_VERSION=X.Y.Z        that release instead of the latest
#   RAVEN_ONLINE_TARBALL=PATH  this download (a local path or a URL), with its
#                              .sha256 (or a SHA256SUMS) next to it
#   RAVEN_RELEASE_BASE=URL     download from URL/vX.Y.Z/ instead of GitHub
set -euo pipefail

REPO_URL="https://github.com/C4-Raven/c4raven-server-setup"
ONE_LINER="curl -fsSL https://raw.githubusercontent.com/C4-Raven/c4raven-server-setup/master/install-rocky.sh | bash"
UPDATER_CMD="${RAVEN_UPDATER_CMD:-/usr/local/sbin/c4raven-update}"
UPDATER_REPO="${UPDATER_REPO:-https://github.com/C4-Raven/c4raven-updater.git}"
TTY="${RAVEN_TTY:-/dev/tty}"
# Answers the download's install.sh reads. sudo starts with a clean
# environment, so these are passed across it by name (and RAVEN_FEDHUB_*).
ANSWERS="RAVEN_DOMAIN RAVEN_CERTBOT_EMAIL RAVEN_MAP_ENABLE
         RAVEN_ENABLE_TCP_STREAMING_PORT RAVEN_TURNSTILE_ENABLE RAVEN_TURNSTILE_SITE_KEY
         RAVEN_TURNSTILE_SECRET_KEY RAVEN_OPEN_FIREWALL RAVEN_INSTALL_COUNT
         http_proxy https_proxy no_proxy HTTP_PROXY HTTPS_PROXY NO_PROXY"
# Left by the download's install.sh until the server passes its checks.
INCOMPLETE="${RAVEN_STATE_DIR:-/var/lib/c4raven-server}/install-incomplete"
YES=0
UPDATE=0
WORK=""
KEEP_WORK=0

say() { printf '==> %s\n' "$*"; }
refuse() { printf '\nERROR: %s\n' "$1" >&2; exit 1; }

cleanup() {
  [ -n "$WORK" ] || return 0
  if [ "$KEEP_WORK" = 1 ]; then
    echo "The download is kept in $WORK." >&2
  else
    rm -rf "$WORK"
  fi
}

usage() {
  local self="${BASH_SOURCE[0]:-}"
  if [ -f "$self" ]; then
    sed -n '2,/^set -/{/^set -/d;s/^# \{0,1\}//;p}' "$self"
  else
    echo "Usage: see the comments at the top of $REPO_URL/blob/master/install-rocky.sh"
  fi
}

have_tty() { { : < "$TTY"; } 2>/dev/null; }

# --- this machine ------------------------------------------------------------
check_system() {
  # shellcheck source=/dev/null
  . "${OS_RELEASE:-/etc/os-release}"
  case "${ID:-}:${VERSION_ID:-}" in
    rocky:9*|almalinux:9*|rhel:9*|centos:9*) ;;
    *) refuse "This installer is for Rocky Linux, AlmaLinux, RHEL or CentOS Stream 9; this is ${PRETTY_NAME:-unknown}. Ubuntu: curl -fsSL https://raw.githubusercontent.com/C4-Raven/c4raven-server-setup/master/install.sh | bash" ;;
  esac
  case "$(uname -m)" in
    x86_64|aarch64) ;;
    *) refuse "C4 Raven runs on x86_64 and aarch64; this machine is $(uname -m)." ;;
  esac
  if [ "$(id -u)" != 0 ] && ! command -v sudo >/dev/null 2>&1; then
    refuse "sudo is not installed. Run this as root, or as a user who can use sudo."
  fi
}

# check_sudo: before anything is downloaded, make sure this user may use sudo.
check_sudo() {
  local me
  [ "$(id -u)" != 0 ] || return 0
  if have_tty; then sudo -v < "$TTY" && return 0
  else sudo -n true 2>/dev/null && return 0; fi
  me=$(id -un)
  have_tty || refuse "sudo needs a password and there is no terminal to type it on. Run this from a terminal, or as root."
  refuse "Your account ($me) can't use sudo, and installing or updating C4 Raven needs it.
An administrator can allow it (then log out and back in, and run this again):
    sudo usermod -aG wheel $me        (as another admin account), or
    su -  then  usermod -aG wheel $me (with the root password)
Or run this whole command as root:  su -  then the same curl ... | bash"
}

# installed_kind: what is on this machine already. Sets KIND to one of
#   none     no C4 Raven
#   online   the online download's noarch package (HAVE = its version)
#   offline  the offline download's package
#   source   installed by install.sh (RAVEN_SRC_HOME = its folder)
# "source" is the same test the download's install.sh refuses on.
KIND=""
HAVE=""
RAVEN_SRC_HOME=""
installed_kind() {
  local arch home
  if rpm -q c4raven-tak >/dev/null 2>&1; then
    refuse "This machine runs Raven on top of TAK Server (the c4raven-tak package). This command is for a plain C4 Raven server; update that one with:
    curl -fsSL https://raw.githubusercontent.com/C4-Raven/c4raven-server-setup/master/install-tak.sh | bash"
  fi
  arch=$(rpm -q --qf '%{ARCH}' c4raven-server 2>/dev/null) || arch=""
  if [ -n "$arch" ]; then
    HAVE=$(rpm -q --qf '%{VERSION}' c4raven-server 2>/dev/null) || HAVE=""
    if [ "$arch" = noarch ]; then KIND=online; else KIND=offline; fi
    return 0
  fi
  home=$(getent passwd raven | cut -d: -f6 || true)
  if { [ -n "$home" ] && [ "$home" != /opt/raven ]; } || [ -f "${UNIT_DIR:-/etc/systemd/system}/raven.service" ]; then
    RAVEN_SRC_HOME=${home:-/crw/raven}
    KIND=source
    return 0
  fi
  KIND=none
}

# decide KIND HAVE WANT MODE [INCOMPLETE] -> what to do. MODE is install or
# update; INCOMPLETE=1 when the last install stopped before its checks passed.
#   install      download and install
#   upgrade      download a newer release and run its install.sh
#   code-update  run c4raven-update
#   source       run the source install's updater
#   offline      tell them to use a newer offline download
#   not-installed  --update on a machine with nothing to update
decide() {
  local kind=$1 have=$2 want=$3 mode=$4 incomplete=${5:-0} newest
  case "$kind" in
    offline) echo offline ;;
    source) echo source ;;
    none) if [ "$mode" = update ]; then echo not-installed; else echo install; fi ;;
    online)
      newest=$(printf '%s\n%s\n' "$have" "$want" | sort -V | tail -n 1)
      if [ "$want" != "$have" ] && [ "$newest" = "$want" ]; then echo upgrade
      elif [ "$incomplete" = 1 ]; then echo finish
      else echo code-update; fi ;;
  esac
}

# --- which release -----------------------------------------------------------
# tag_from_url URL: GitHub sends .../releases/latest on to .../releases/tag/vX.Y.Z.
tag_from_url() {
  local tag=${1##*/tag/}
  tag=${tag%%[/?#]*}
  [[ "$tag" =~ ^v([0-9]+\.[0-9]+\.[0-9]+)$ ]] && echo "${BASH_REMATCH[1]}"
}

# latest_version: from the redirect, not the GitHub API (which rate-limits).
latest_version() {
  local n=1 delay="${RETRY_DELAY:-5}" url ver
  while :; do
    url=$(curl -sS -o /dev/null --max-time 30 -w '%{redirect_url}' "$REPO_URL/releases/latest" 2>/dev/null) || url=""
    if [ -n "$url" ]; then
      ver=$(tag_from_url "$url") && { echo "$ver"; return 0; }
      echo "GitHub sent $REPO_URL/releases/latest to $url, which is not a release." >&2
      return 1
    fi
    [ "$n" -lt 5 ] || return 1
    echo "Could not reach GitHub (try $n of 5); trying again in ${delay}s." >&2
    sleep "$delay"
    n=$((n + 1)); delay=$((delay * 2))
  done
}

# release_version: RAVEN_VERSION, else the download's file name, else the latest.
release_version() {
  local base
  if [ -n "${RAVEN_VERSION:-}" ]; then
    [[ "$RAVEN_VERSION" =~ ^v?[0-9]+\.[0-9]+\.[0-9]+$ ]] || refuse "RAVEN_VERSION is not a version (example: 2.5.27): $RAVEN_VERSION"
    echo "${RAVEN_VERSION#v}"
  elif [ -n "${RAVEN_ONLINE_TARBALL:-}" ]; then
    base=${RAVEN_ONLINE_TARBALL##*/}
    [[ "$base" =~ ^c4raven-server-online_([0-9]+\.[0-9]+\.[0-9]+)_el9\.tar\.gz$ ]] \
      || refuse "Can't tell the version from the name $base. Set RAVEN_VERSION too."
    echo "${BASH_REMATCH[1]}"
  else
    latest_version || refuse "Could not find the latest release at $REPO_URL/releases. Check this server's internet access, DNS and proxy."
  fi
}

# --- download ----------------------------------------------------------------
# A release can exist before its Rocky download is attached (the release
# workflow publishes the .deb first). has_download VERSION: is it there?
# Only for the published releases (not RAVEN_ONLINE_TARBALL).
download_url() {
  echo "${RAVEN_RELEASE_BASE:-$REPO_URL/releases/download}/v$1/c4raven-server-online_${1}_el9.tar.gz"
}
has_download() {
  [ -z "${RAVEN_ONLINE_TARBALL:-}" ] || return 0
  local url n=1 rc
  url=$(download_url "$1")
  is_url "$url" || return 0
  while :; do
    rc=0
    curl -fsSLI --connect-timeout 20 -o /dev/null "$url" || rc=$?
    case "$rc" in 0) return 0 ;; 22|37) return 1 ;; esac
    [ "$n" -lt 3 ] || return 0   # network trouble: let the download say so
    n=$((n + 1)); sleep "${RETRY_DELAY:-5}"
  done
}
# newest_with_download: the newest release that has the Rocky download, from
# GitHub's release list (the API, only needed in this rare case).
newest_with_download() {
  curl -fsSL --connect-timeout 20 "${RAVEN_RELEASES_API:-https://api.github.com/repos/C4-Raven/c4raven-server-setup/releases?per_page=20}" 2>/dev/null \
    | grep -o 'releases/download/v[0-9]*\.[0-9]*\.[0-9]*/c4raven-server-online_[0-9.]*_el9\.tar\.gz"' \
    | sed -E 's#.*/v([0-9.]+)/.*#\1#' | sort -V | tail -n 1
}

is_url() { case "$1" in http://*|https://*|file://*) return 0 ;; *) return 1 ;; esac; }

# fetch SOURCE OUT: copy a local file, or download a URL. Network errors are
# tried 5 times; "not found" (curl's exit 22) is not tried again.
fetch() {
  local n=1 delay="${RETRY_DELAY:-5}" rc
  if ! is_url "$1"; then
    [ -f "$1" ] || return 22
    cp "$1" "$2"
    return
  fi
  while :; do
    rc=0
    curl -fsSL --connect-timeout 20 -o "$2" "$1" || rc=$?
    [ "$rc" != 0 ] || return 0
    # 22: the server said no (404...); 37: a file:// path that isn't there.
    case "$rc" in 22|37) return 22 ;; esac
    [ "$n" -lt 5 ] || return "$rc"
    echo "Download failed (try $n of 5); trying again in ${delay}s." >&2
    sleep "$delay"
    n=$((n + 1)); delay=$((delay * 2))
  done
}

# expected_sha TARBALL_SOURCE DIR: the published sha256 of the download, from
# its .sha256 file or else the release's SHA256SUMS. Printed, or nothing.
expected_sha() {
  local src=$1 dir=$2 name sum
  name=${src##*/}
  if fetch "$src.sha256" "$dir/sum" 2>/dev/null; then
    sum=$(awk 'NR == 1 { print $1 }' "$dir/sum")
  elif fetch "${src%/*}/SHA256SUMS" "$dir/sum" 2>/dev/null; then
    sum=$(awk -v n="$name" '$2 == n || $2 == "*" n { print $1; exit }' "$dir/sum")
  fi
  rm -f "$dir/sum"
  [[ "${sum:-}" =~ ^[0-9a-fA-F]{64}$ ]] && echo "$sum"
}

# ensure_tar: Rocky's and Alma's Minimal installs have no tar, and the download
# is a .tar.gz. Checked before downloading, so a failure costs nothing.
ensure_tar() {
  ! command -v tar >/dev/null 2>&1 || return 0
  say "Installing tar, which this system does not have yet"
  run_attached as_root dnf install -y tar && hash -r && command -v tar >/dev/null 2>&1 \
    || refuse "Could not install tar, which unpacks the download. Install it with
    sudo dnf install -y tar
and run this again."
}

# download VERSION: fetch, check and unpack the online download into $WORK.
# Sets DL to the unpacked folder (the one with install.sh).
DL=""
download() {
  local ver=$1 name src want got
  ensure_tar
  name="c4raven-server-online_${ver}_el9.tar.gz"
  src=${RAVEN_ONLINE_TARBALL:-${RAVEN_RELEASE_BASE:-$REPO_URL/releases/download}/v$ver/$name}
  case "$src" in /*|http://*|https://*|file://*) ;; *) src="$PWD/$src" ;; esac
  WORK=$(mktemp -d -t c4raven-online.XXXXXXXX)
  say "Downloading $src"
  fetch "$src" "$WORK/download.tar.gz" || refuse "Could not download $src."
  want=$(expected_sha "$src" "$WORK") \
    || refuse "Could not get the sha256 of $name (looked for $src.sha256 and SHA256SUMS beside it)."
  got=$(sha256sum "$WORK/download.tar.gz" | awk '{ print $1 }')
  if [ "${got,,}" != "${want,,}" ]; then
    refuse "The download is damaged or not the published one: its sha256 is $got, the release says $want. Nothing was installed. Try again."
  fi
  echo "sha256 checked: $got"
  mkdir "$WORK/x"
  tar -xzf "$WORK/download.tar.gz" -C "$WORK/x" || refuse "Could not unpack $name."
  DL=$(find "$WORK/x" -mindepth 2 -maxdepth 2 -name install.sh -printf '%h\n' | head -n 1)
  [ -n "$DL" ] || refuse "$name has no install.sh inside."
}

# --- run ---------------------------------------------------------------------
# as_root CMD...: through sudo unless already root. The answers go across
# sudo in a private file, not on its command line (sudo logs that, and ps
# shows it to everyone); set-but-empty ones too (RAVEN_DOMAIN= means "no
# domain").
as_root() {
  local v f rc=0
  export RAVEN_RERUN_HINT="$ONE_LINER"
  if [ "$(id -u)" = 0 ]; then
    "$@"
    return
  fi
  f=$(mktemp -t c4raven-answers.XXXXXXXX)   # 0600, ours
  # shellcheck disable=SC2086
  for v in RAVEN_RERUN_HINT $ANSWERS $(compgen -e | grep '^RAVEN_FEDHUB_' || true); do
    [ -z "${!v+x}" ] || printf 'export %s=%q\n' "$v" "${!v}" >> "$f"
  done
  local -a cmd=(bash -c '. "$1" && rm -f "$1" && shift && exec "$@"' as_root "$f" "$@")
  if have_tty; then sudo "${cmd[@]}" || rc=$?; else sudo -n "${cmd[@]}" || rc=$?; fi
  rm -f "$f" 2>/dev/null || true
  return "$rc"
}

# run_attached CMD...: stdin is the terminal, never this script's own pipe
# (under curl | bash that is the rest of this file).
run_attached() {
  if have_tty; then "$@" < "$TTY"; else "$@" < /dev/null; fi
}

run_installer() {
  local rc=0 args=()
  [ "$YES" = 0 ] || args+=(--yes)
  if ! have_tty && [ "$YES" = 0 ]; then
    refuse "No terminal to ask questions on. Use --yes, with the answers as environment variables:
    $ONE_LINER -s -- --yes
  (the download's install.sh --help lists them; without a terminal, sudo must not need a password)"
  fi
  run_attached as_root bash "$DL/install.sh" ${args[@]+"${args[@]}"} || rc=$?
  [ "$rc" = 0 ] || KEEP_WORK=1
  return "$rc"
}

run_code_update() {
  if [ ! -x "$UPDATER_CMD" ]; then
    say "c4raven-update is missing; running the release's installer, which puts it back"
    download "$1"
    run_installer
    return
  fi
  say "Running c4raven-update"
  run_attached "$UPDATER_CMD"
}

# The source install keeps its updater in ~/c4raven-updater (install.sh puts it
# there); fetch it if it is gone.
run_source_update() {
  local dir="$HOME/c4raven-updater"
  echo "C4 Raven was installed here with install.sh (in $RAVEN_SRC_HOME), not from the"
  echo "Rocky download, so it is updated with c4raven-updater."
  if [ ! -f "$dir/update.sh" ]; then
    say "Downloading c4raven-updater to $dir"
    git clone --quiet --depth 1 "$UPDATER_REPO" "$dir" \
      || refuse "Could not download $UPDATER_REPO."
  fi
  say "Running $dir/update.sh"
  run_attached bash "$dir/update.sh"
}

main() {
  local arg ver action older
  for arg in "$@"; do
    case "$arg" in
      -y|--yes) YES=1 ;;
      --update) UPDATE=1 ;;
      -h|--help) usage; exit 0 ;;
      *) refuse "Unknown option: $arg (try --help)" ;;
    esac
  done
  trap cleanup EXIT
  # The installer runs from another folder: a relative path would miss.
  if [ -n "${RAVEN_FEDHUB_ARTIFACT:-}" ]; then
    RAVEN_FEDHUB_ARTIFACT=$(readlink -f -- "$RAVEN_FEDHUB_ARTIFACT" || echo "$RAVEN_FEDHUB_ARTIFACT")
    export RAVEN_FEDHUB_ARTIFACT
  fi

  check_system
  check_sudo
  installed_kind
  case "$KIND" in
    offline)
      refuse "This server was installed from the offline download. Update it with a newer one: copy c4raven-server-offline_<version>_el9_<arch>.tar here and run
    sudo c4raven-update c4raven-server-offline_<version>_el9_<arch>.tar" ;;
    source)
      run_source_update
      return ;;
  esac

  ver=$(release_version)
  if ! has_download "$ver"; then
    if [ "$KIND" = online ]; then
      echo "Release $ver has no Rocky download yet; updating this server's code with c4raven-update instead."
      echo "(Run this command again later to move to the $ver package.)"
      run_attached "$UPDATER_CMD"
      return
    fi
    older=$(newest_with_download || true)
    [ -n "$older" ] || refuse "Release $ver has no Rocky download yet, and no earlier release with one was found. Try again later."
    echo "Release $ver has no Rocky download yet; using $older, the newest release that has one."
    ver=$older
  fi
  action=$(decide "$KIND" "$HAVE" "$ver" "$([ "$UPDATE" = 1 ] && echo update || echo install)" \
                 "$([ -e "$INCOMPLETE" ] && echo 1 || echo 0)")
  case "$action" in
    not-installed)
      refuse "C4 Raven is not installed here, so there is nothing to update. To install it, run the same command without --update." ;;
    install)
      say "Installing C4 Raven $ver"
      download "$ver"
      run_installer ;;
    upgrade)
      say "Updating C4 Raven $HAVE to $ver"
      download "$ver"
      run_installer ;;
    finish)
      say "The last install of C4 Raven $HAVE stopped before it finished; running its installer again"
      download "$ver"
      run_installer ;;
    code-update)
      echo "C4 Raven $HAVE is installed and $ver is the latest release; updating the code."
      run_code_update "$ver" ;;
  esac
}

# Everything above is only definitions, so under curl | bash the whole file
# has been read before anything runs. The unit tests source it.
if [ "${BASH_SOURCE[0]:-$0}" = "$0" ]; then main "$@"; fi
