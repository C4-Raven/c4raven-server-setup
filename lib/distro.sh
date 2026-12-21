# shellcheck shell=bash
# Sourced, never executed, so no shebang -- and the variables detect_distro
# sets are all read by the caller, not here.
# shellcheck disable=SC2034
#
# C4 Raven TAK Server -- distro/architecture shim.
#
# Sourced by install.sh (and by the RPM's scriptlets) so that everything else
# can say "install these packages", "open this port" or "drop the nginx site
# here" without caring whether it's running on Ubuntu/Debian or Rocky/RHEL, on
# amd64 or arm64.
#
#   . lib/distro.sh
#   detect_distro
#   pkg_refresh
#   pkg_install nginx openssl
#
# Nothing in this file changes the system on its own: detect_distro() only
# reads. Every function below is safe to source under `set -euo pipefail` and
# safe to run twice.
#
# Supported today:
#   debian family -- Ubuntu 24.04/25.10/26.04             (amd64, arm64)
#   rhel   family -- Rocky/Alma/RHEL 9                    (x86_64, aarch64)
# Ubuntu 22.04 and Debian 12 are not: their python3 (3.10, 3.11.2) is below
# the backend's 3.11.5.

# Run privileged commands through sudo when we're not already root: install.sh
# runs as an ordinary sudo-capable user, but RPM/DEB scriptlets run as root on
# systems that may not even have sudo installed.
# Note that every caller passes a plain argv -- no `VAR=value cmd` prefixes
# and no sudo flags. Those only work when sudo is really in front: as root
# `"$@"` runs the first word as the command name, so `_sudo FOO=1 apt ...`
# would look for a program literally called "FOO=1". Use `_sudo env FOO=1 ...`
# instead, which behaves the same either way.
_sudo() {
  if [ "$(id -u)" -eq 0 ]; then
    "$@"
  else
    sudo "$@"
  fi
}

# Same, but keeps the invoking user's environment (`sudo -E`), for a command
# that needs http_proxy/https_proxy to survive if the box has one. As root there is no sudo to strip anything, so it's a no-op.
_sudo_E() {
  if [ "$(id -u)" -eq 0 ]; then
    "$@"
  else
    sudo -E "$@"
  fi
}

# ---------------------------------------------------------------------------
# detect_distro -- sets everything else in this file depends on.
#
#   DISTRO_FAMILY     debian | rhel
#   DISTRO_ID         ubuntu, debian, rocky, rhel, almalinux, ...
#   DISTRO_NAME       pretty name, for messages
#   DISTRO_VERSION_ID 24.04, 9.5, ...
#   DISTRO_MAJOR      24, 9, ...
#   ARCH_DEB          amd64 | arm64 | armhf      (dpkg/debian spelling)
#   ARCH_MTX          amd64 | arm64 | armv7      (mediamtx release asset)
#   PKG_MGR           apt | dnf
#   PYTHON_BIN        python3 | python3.12       (see below)
#   NGINX_*           see below
#   PG_SERVICE, PG_DATA_DIR, RABBIT_SERVICE
# ---------------------------------------------------------------------------
detect_distro() {
  # Guarded: a bare `. /etc/os-release` on a box that hasn't got one (some
  # minimal container images) fails, and under `set -e` that kills the whole
  # installer with no message at all. Falling through leaves DISTRO_ID
  # "unknown" -> DISTRO_FAMILY "unknown", which distro_supported() reports.
  #
  # Caveat for callers: this *does* dump os-release's own variables (NAME,
  # VERSION, ID, CPE_NAME, HOME_URL, ...) into the caller's scope. Nothing in
  # install.sh or packaging/rpm/configure.sh uses those names today, but don't start.
  if [ -r /etc/os-release ]; then
    # shellcheck source=/dev/null
    . /etc/os-release
  fi
  DISTRO_ID="${ID:-unknown}"
  DISTRO_NAME="${NAME:-$DISTRO_ID}"
  DISTRO_VERSION_ID="${VERSION_ID:-}"
  DISTRO_MAJOR="${DISTRO_VERSION_ID%%.*}"

  case " $DISTRO_ID ${ID_LIKE:-} " in
    *" ubuntu "*|*" debian "*) DISTRO_FAMILY=debian ;;
    *" rhel "*|*" fedora "*|*" centos "*) DISTRO_FAMILY=rhel ;;
    *) DISTRO_FAMILY=unknown ;;
  esac

  # ARCH_MTX names this machine the way mediamtx names its release tarballs
  # (mediamtx_v<ver>_linux_{amd64,arm64,armv6,armv7}.tar.gz); ARCH_DEB is the
  # same split in dpkg's spelling, for .deb names and NodeSource paths.
  #
  # install.sh:275 feeds ARCH_MTX straight into `lastversion --filter
  # '~*linux_$ARCH_MTX'`, so a wrong answer here downloads a binary that
  # unpacks cleanly and then dies with "Exec format error" the first time
  # mediamtx.service starts. This is the same mapping, with the same two
  # rules, as packaging/debian/c4raven-server.postinst:
  #
  #   1. Ask dpkg when dpkg is there. A 32-bit armhf userland on a 64-bit
  #      kernel -- the stock Raspberry Pi OS layout -- has `uname -m` report
  #      aarch64, and the arm64 build will not run on it. dpkg knows what the
  #      userland is; uname only knows what the kernel is. EL has no dpkg and
  #      no 32-bit EL9, so the question does not arise there.
  #   2. No catch-all. The old `*) ARCH_MTX=armv7` handed riscv64, ppc64el and
  #      s390x a 32-bit ARM binary. mediamtx publishes nothing for any of
  #      them, so say so now rather than at first boot. Reported by returning
  #      non-zero at the end of this function, once every other variable has
  #      been set -- callers that only want the nginx/pkg layout (see
  #      packaging/rpm/configure.sh, which runs `detect_distro || true`) still get it.
  local _dpkg_arch="" _arch_bad=""
  if command -v dpkg >/dev/null 2>&1; then
    _dpkg_arch=$(dpkg --print-architecture 2>/dev/null) || _dpkg_arch=""
  fi
  if [ -n "$_dpkg_arch" ]; then
    # dpkg answered, so that answer is the whole story -- do not second-guess
    # it with uname, which is exactly the disagreement rule 1 exists to settle.
    case "$_dpkg_arch" in
      amd64) ARCH_DEB=amd64; ARCH_MTX=amd64 ;;
      arm64) ARCH_DEB=arm64; ARCH_MTX=arm64 ;;
      armhf) ARCH_DEB=armhf; ARCH_MTX=armv7 ;;
      armel) ARCH_DEB=armel; ARCH_MTX=armv6 ;;
      *)     ARCH_DEB=""; ARCH_MTX=""; _arch_bad="$_dpkg_arch" ;;
    esac
  else
    # No dpkg: the kernel's answer is all EL ever has.
    case "$(uname -m)" in
      x86_64)        ARCH_DEB=amd64; ARCH_MTX=amd64 ;;
      aarch64|arm64) ARCH_DEB=arm64; ARCH_MTX=arm64 ;;
      # armv8l is a 32-bit userland on a 64-bit core -- the armv7 build.
      armv7l|armv8l) ARCH_DEB=armhf; ARCH_MTX=armv7 ;;
      armv6l)        ARCH_DEB=armel; ARCH_MTX=armv6 ;;
      *)             ARCH_DEB=""; ARCH_MTX=""; _arch_bad="$(uname -m)" ;;
    esac
  fi

  case "${DISTRO_FAMILY:-}" in
    rhel)
      PKG_MGR=dnf
      # c4raven-server's pyproject pins python = ">=3.11.5, <3.15" and EL9's
      # `python3` is 3.9 -- poetry pointed at it fails the constraint outright.
      # python3.12 is a plain (non-modular) AppStream package on both x86_64
      # and aarch64, so it is the one everything python-ish must be run with.
      PYTHON_BIN=python3.12
      NGINX_CONF=/etc/nginx/nginx.conf
      # EL nginx has no sites-available/sites-enabled at all: everything in
      # /etc/nginx/conf.d/*.conf is included from inside http{} directly, so
      # there is nothing to symlink and the filenames must end in .conf.
      NGINX_SITES_DIR=/etc/nginx/conf.d
      NGINX_SITES_ENABLED_DIR=""
      # No EL equivalent exists for the stream block, so we make one and point
      # our own `stream { include ...; }` at it (see nginx_stream_include).
      NGINX_STREAMS_DIR=/etc/nginx/stream.d
      NGINX_STREAMS_ENABLED_DIR=""
      NGINX_CONF_SUFFIX=".conf"
      NGINX_USER=nginx
      PG_SERVICE=postgresql
      PG_DATA_DIR=/var/lib/pgsql/data
      RABBIT_SERVICE=rabbitmq-server
      ;;
    *)
      # debian, and anything unrecognised: Ubuntu's layout is the historical
      # default and the one the nginx_configs/ files were written for.
      PKG_MGR=apt
      PYTHON_BIN=python3
      NGINX_CONF=/etc/nginx/nginx.conf
      NGINX_SITES_DIR=/etc/nginx/sites-available
      NGINX_SITES_ENABLED_DIR=/etc/nginx/sites-enabled
      NGINX_STREAMS_DIR=/etc/nginx/streams-available
      NGINX_STREAMS_ENABLED_DIR=/etc/nginx/streams-enabled
      NGINX_CONF_SUFFIX=""
      NGINX_USER=www-data
      PG_SERVICE=postgresql
      PG_DATA_DIR=""   # Debian keeps per-cluster dirs; nothing here needs it
      RABBIT_SERVICE=rabbitmq-server
      ;;
  esac

  if [ -n "$_arch_bad" ]; then
    echo "distro.sh: mediamtx publishes no Linux build for $_arch_bad --" >&2
    echo "  video streaming cannot be installed on this architecture." >&2
    return 1
  fi
  return 0
}

# True when this is a combination we actually test. Anything else still
# installs, but the caller should warn first.
distro_supported() {
  case "${DISTRO_FAMILY:-}" in
    debian) [ "${DISTRO_ID:-}" = ubuntu ] && [ "${DISTRO_MAJOR:-0}" -ge 24 ] 2>/dev/null ;;
    rhel)   [ "${DISTRO_MAJOR:-0}" -ge 9 ] 2>/dev/null ;;
    *)      return 1 ;;
  esac
}

# ---------------------------------------------------------------------------
# Packages
# ---------------------------------------------------------------------------

# Refresh metadata and bring the system up to date -- same intent on both
# families (apt update && apt upgrade).
# Every apt call goes through here so none of them can stop to ask anything:
# DEBIAN_FRONTEND=noninteractive for debconf, NEEDRESTART_MODE=a for
# needrestart's "which services to restart?", --force-confdef/--force-confold
# for dpkg's "configuration file modified, keep or replace?" (keep the admin's
# copy). And stdin from /dev/null: under `curl ... | bash` stdin IS the rest
# of this script, and anything that does read it would swallow the installer.
# Acquire::Retries re-fetches a file a mirror dropped; DPkg::Lock::Timeout
# waits (up to 10 min) for the dpkg lock instead of failing at once -- on a
# freshly booted cloud image unattended-upgrades nearly always holds it.
# The -o options go last -- apt accepts options anywhere on its command line.
apt_noninteractive() {
  _sudo env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a apt "$@" \
    -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold \
    -o Acquire::Retries=5 -o DPkg::Lock::Timeout=600 </dev/null
}

pkg_refresh() {
  case "${DISTRO_FAMILY:-}" in
    rhel) _sudo dnf -y upgrade --refresh ;;
    *)    apt_noninteractive update && apt_noninteractive upgrade -y ;;
  esac
}

pkg_install() {
  case "${DISTRO_FAMILY:-}" in
    rhel) _sudo dnf install -y "$@" ;;
    *)    apt_noninteractive install -y "$@" ;;
  esac
}

# Like pkg_install, but for packages the install can survive without (see
# ffmpeg-free / postgis on EL).
#
# NOTE FOR CALLERS: returning non-zero does NOT make this non-fatal on its
# own. Under `set -e` a bare `pkg_install_optional foo` still aborts the
# caller exactly like pkg_install would -- the name is the only difference.
# The call site has to neutralise it:
#
#     pkg_install_optional ffmpeg-free || warn "no ffmpeg: thumbnails off"
#
# It prints its own warning so a skipped package is never silent.
pkg_install_optional() {
  if ! case "${DISTRO_FAMILY:-}" in
         rhel) _sudo dnf install -y "$@" ;;
         *)    apt_noninteractive install -y "$@" ;;
       esac
  then
    echo "distro.sh: optional package(s) not installed: $*" >&2
    return 1
  fi
}

pkg_installed() {
  case "${DISTRO_FAMILY:-}" in
    rhel) rpm -q "$1" >/dev/null 2>&1 ;;
    *)    dpkg -s "$1" >/dev/null 2>&1 ;;
  esac
}

# ---------------------------------------------------------------------------
# nginx layout helpers
# ---------------------------------------------------------------------------

# Absolute path of the site/stream config named $1, with the suffix this
# distro's include glob requires.
nginx_site_file()   { printf '%s/%s%s' "$NGINX_SITES_DIR" "$1" "$NGINX_CONF_SUFFIX"; }
nginx_stream_file() { printf '%s/%s%s' "$NGINX_STREAMS_DIR" "$1" "$NGINX_CONF_SUFFIX"; }

# The glob our `stream { include ...; }` block in nginx.conf points at.
nginx_stream_include() {
  if [ -n "$NGINX_STREAMS_ENABLED_DIR" ]; then
    printf '%s/*' "$NGINX_STREAMS_ENABLED_DIR"
  else
    printf '%s/*%s' "$NGINX_STREAMS_DIR" "${NGINX_CONF_SUFFIX:-}"
  fi
}

# Enable a site/stream. On Debian that's the sites-enabled symlink; on EL the
# file is already inside an included directory, so there is nothing to do.
nginx_enable_site() {
  [ -n "$NGINX_SITES_ENABLED_DIR" ] || return 0
  _sudo ln -sf "$(nginx_site_file "$1")" "$NGINX_SITES_ENABLED_DIR/"
}
nginx_enable_stream() {
  [ -n "$NGINX_STREAMS_ENABLED_DIR" ] || return 0
  _sudo ln -sf "$(nginx_stream_file "$1")" "$NGINX_STREAMS_ENABLED_DIR/"
}

# The inverse of writing a site file + nginx_enable_site: remove both. On EL
# removing the conf.d file is the whole job; on Debian the sites-enabled
# symlink goes too, so nginx is not left with a dangling include. Safe to run
# when neither exists.
nginx_remove_site() {
  if [ -n "$NGINX_SITES_ENABLED_DIR" ]; then
    _sudo rm -f "$NGINX_SITES_ENABLED_DIR/$1"
  fi
  _sudo rm -f "$(nginx_site_file "$1")"
}

# Get the stock distro welcome page out of the way of raven_http.
#
# Debian ships it as a file in sites-enabled, so clearing that directory is
# enough (and is what install.sh has always done). EL has no sites-enabled:
# its welcome page is a `listen 80 default_server` block written *inline* in
# nginx.conf, serving /usr/share/nginx/html. Left there it answers every
# port-80 request whose Host doesn't match -- which is all of them, since
# raven_http matches on `server_name raven_8080` -- instead of raven_http's
# redirect to HTTPS. Comment it out once, reversibly, keeping a backup.
nginx_disable_default_site() {
  if [ -n "$NGINX_SITES_ENABLED_DIR" ]; then
    _sudo rm -f "$NGINX_SITES_ENABLED_DIR"/*
    return 0
  fi
  grep -q '/usr/share/nginx/html' "$NGINX_CONF" 2>/dev/null || return 0
  if grep -q 'c4raven: stock default_server disabled' "$NGINX_CONF" 2>/dev/null; then
    return 0
  fi

  # Brace-matching in python rather than sed: the block spans lines and
  # nginx.conf's exact wording has changed between EL point releases.
  local tmp
  tmp=$(mktemp)
  if ! "${PYTHON_BIN:-python3}" - "$NGINX_CONF" > "$tmp" << 'PYEOF'
import re, sys
src = open(sys.argv[1]).read()
hit = src.find('/usr/share/nginx/html')
# The *keyword* that opens the block, not just the substring: a plain
# rfind('server') lands on the `server_name _;` line inside it and the
# brace match below then runs off the end, leaving nginx.conf unbalanced.
opens = [m for m in re.finditer(r'\bserver\s*\{', src) if m.start() < hit] if hit != -1 else []
start = opens[-1].start() if opens else -1
end = None
if start != -1:
    depth = 0
    for j in range(src.index('{', start), len(src)):
        if src[j] == '{':
            depth += 1
        elif src[j] == '}':
            depth -= 1
            if depth == 0:
                end = j + 1
                break
if end is None:
    sys.stdout.write(src)
else:
    commented = '\n'.join('#' + line for line in src[start:end].split('\n'))
    sys.stdout.write(src[:start]
                     + '# c4raven: stock default_server disabled (raven_http owns port 80)\n'
                     + commented + src[end:])
PYEOF
  then
    rm -f "$tmp"
    return 0
  fi
  # Only touch nginx.conf once we have a complete rewrite in hand, and keep
  # the original next to it so the change can be undone by hand.
  if [ -s "$tmp" ] && ! cmp -s "$tmp" "$NGINX_CONF"; then
    _sudo cp -a "$NGINX_CONF" "$NGINX_CONF.c4raven.bak"
    _sudo cp "$tmp" "$NGINX_CONF"
    # This is the one place the installer rewrites a file it did not author,
    # by brace-matching text whose wording changes between EL point releases.
    # If the result does not parse, put the original back rather than leaving
    # a box whose nginx will not start -- and leave no marker comment behind,
    # so a later run with a fixed matcher tries again.
    if command -v nginx >/dev/null 2>&1 && ! _sudo nginx -t >/dev/null 2>&1; then
      _sudo cp -a "$NGINX_CONF.c4raven.bak" "$NGINX_CONF"
      _sudo rm -f "$NGINX_CONF.c4raven.bak"
      rm -f "$tmp"
      echo "distro.sh: could not disable nginx's stock default_server (the" >&2
      echo "  rewrite did not pass 'nginx -t'); $NGINX_CONF left untouched." >&2
      echo "  Comment out the 'server { listen 80 default_server; ... }' block" >&2
      echo "  in it by hand, or raven_http will not answer on port 80." >&2
      return 1
    fi
  fi
  rm -f "$tmp"
  return 0
}

# ---------------------------------------------------------------------------
# firewall_open 443/tcp 8189/udp ...
#
# A no-op unless a firewall is actually running, which is the normal case on
# Ubuntu Server (ufw ships disabled) and never the case in a container. Rocky
# runs firewalld enforcing by default, where the whole stack is unreachable
# until these are opened.
#
# This only ever *adds* allow rules. It will not enable a firewall that is
# switched off -- turning ufw on mid-install would drop the SSH session the
# installer is running in.
#
# Nor does it reopen a port an admin closed. The ports it has dealt with are
# kept in a record ($RAVEN_FIREWALL_RECORD, one per line), and a port that is
# in the record but no longer open was closed on purpose: it stays closed, and
# a note says how to open it. Only ports not in the record yet are opened
# (the first install, or a port a newer release added). With no record at all
# (an install from before 2.5.25, re-run or repaired) nothing can tell an
# admin's closing from a port never opened, so nothing is opened either; the
# open and closed ports are recorded as they are. A fresh install starts an
# empty record first (firewall_record_start), so everything gets opened, also
# by a finish-install.sh run after an install that failed halfway.
# RAVEN_FIREWALL_REOPEN=1 opens every listed port whatever the record says.
#
# FW_ASKED_PORTS (space-separated) names ports this run's answers asked for
# that no release before 2.5.26 ever opened (8088/tcp, the unencrypted device
# port, when it is turned on). With no record, a closed one of those cannot be
# an admin's closing of a port Raven opened, so it is opened. With a record it
# is treated like any other port.
# ---------------------------------------------------------------------------
firewall_record_file() { printf '%s' "${RAVEN_FIREWALL_RECORD:-/var/lib/c4raven-server/firewall-opened}"; }

# firewall_record_start -- a fresh install: start an empty record (kept if
# there is one already).
firewall_record_start() {
  local f
  f=$(firewall_record_file)
  _sudo test -e "$f" && return 0
  _sudo mkdir -p "$(dirname "$f")" && _sudo sh -c ': > "$1"' sh "$f" || true
  return 0
}

# firewall_select IS_OPEN_COMMAND PORT... -- the ports to open, one per line,
# by the rules above; a note on stderr for the ones it leaves closed.
# IS_OPEN_COMMAND PORT answers 0 when PORT is open now.
firewall_select() {
  local is_open=$1 f p rec="" have=0 closed=""; shift
  f=$(firewall_record_file)
  if _sudo test -f "$f"; then have=1; rec=$(_sudo cat "$f" 2>/dev/null) || rec=""; fi
  # shellcheck disable=SC2086  # FW_ASKED_PORTS is a word list
  for p in "$@"; do
    "$is_open" "$p" && continue
    if [ "${RAVEN_FIREWALL_REOPEN:-0}" = 1 ]; then printf '%s\n' "$p"; continue; fi
    case $'\n'"$rec"$'\n' in
      *$'\n'"$p"$'\n'*) closed="$closed $p" ;;
      *) if [ "$have" = 1 ] || _fw_in "$p" ${FW_ASKED_PORTS:-}; then printf '%s\n' "$p"; else closed="$closed $p"; fi ;;
    esac
  done
  if [ -n "$closed" ]; then
    printf '  firewall: left closed (found closed, or closed by an admin):%s\n' "$closed" >&2
    if [ "$have" != 1 ]; then
      # No record: an install from before 2.5.25, or one whose first run
      # left the firewall alone (RAVEN_OPEN_FIREWALL=false then).
      printf '  (There is no record of the ports Raven opened here, so it cannot tell whether\n   an admin closed them, and leaves them as they are.)\n' >&2
    fi
    printf '  RAVEN_FIREWALL_REOPEN=1 on the next run opens them (or open them in the firewall yourself).\n' >&2
  fi
  return 0
}

# firewall_record PORT... -- add the ports to the record.
firewall_record() {
  local f rec="" p add=""
  f=$(firewall_record_file)
  rec=$(_sudo cat "$f" 2>/dev/null) || rec=""
  for p in "$@"; do
    case $'\n'"$rec"$'\n'"$add" in *$'\n'"$p"$'\n'*) ;; *) add="$add$p"$'\n' ;; esac
  done
  [ -n "$add" ] || return 0
  _sudo mkdir -p "$(dirname "$f")" \
    && printf '%s' "${rec:+$rec$'\n'}$add" | _sudo sh -c 'cat > "$1"' sh "$f" \
    || echo "  warning: could not write $f (the record of the firewall ports Raven opened)" >&2
  return 0
}

_fw_in() { local x=$1 y; shift; for y in "$@"; do [ "$y" = "$x" ] && return 0; done; return 1; }
_fw_firewalld_open() { _sudo firewall-cmd --permanent --query-port="$1" >/dev/null 2>&1; }
_fw_ufw_open() {
  local l
  while IFS= read -r l; do
    case "$l" in "$1 "*ALLOW*) return 0 ;; esac
  done <<< "$_FW_UFW_STATUS"
  return 1
}

firewall_open() {
  local p fw_want=() fw_done=()
  if command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld 2>/dev/null; then
    mapfile -t fw_want < <(firewall_select _fw_firewalld_open "$@")
    for p in "${fw_want[@]}"; do
      _sudo firewall-cmd --permanent --add-port="$p" >/dev/null || true
    done
    [ "${#fw_want[@]}" = 0 ] || _sudo firewall-cmd --reload >/dev/null || true
    # Recorded: what is open now, and what it left closed on purpose; not a
    # port whose rule failed, so the next run tries it again.
    for p in "$@"; do
      if _fw_firewalld_open "$p" || ! _fw_in "$p" "${fw_want[@]}"; then fw_done+=("$p"); fi
    done
    firewall_record "${fw_done[@]}"
    return 0
  fi
  if command -v ufw >/dev/null 2>&1; then
    # NOT `ufw status | head -1 | grep -q active`. That is wrong twice over:
    #   - "Status: inactive" contains the substring "active", so a disabled
    #     ufw was read as enabled; and
    #   - under `set -o pipefail` head can close the pipe before ufw finishes
    #     writing, killing it with SIGPIPE and failing the test even when it
    #     did match (the same trap as the `tr ... | head -c` note in
    #     install.sh).
    # A command substitution reads the whole output, so neither can happen.
    local st
    st=$(_sudo ufw status 2>/dev/null) || st=""
    case "$st" in
      "Status: active"*)
        _FW_UFW_STATUS=$st
        mapfile -t fw_want < <(firewall_select _fw_ufw_open "$@")
        for p in "$@"; do
          if _fw_in "$p" "${fw_want[@]}"; then
            # ufw wants 443/tcp too, same spelling.
            _sudo ufw allow "$p" >/dev/null || continue
          fi
          fw_done+=("$p")
        done
        firewall_record "${fw_done[@]}"
        ;;
    esac
    return 0
  fi
  return 0
}

# firewall_close_retired PORT... -- close ports an earlier release opened for
# something Raven no longer runs (8883/tcp: Meshtastic's MQTTS, gone in
# 2.5.29). Only a port in the record (firewall_record_file) is closed, so a
# rule an admin added for something of their own stays; it is then dropped
# from the record. With no record nothing is touched. No-op without a running
# firewall.
firewall_close_retired() {
  local f rec p left shut st
  f=$(firewall_record_file)
  _sudo test -f "$f" || return 0
  rec=$(_sudo cat "$f" 2>/dev/null) || return 0
  for p in "$@"; do
    case $'\n'"$rec"$'\n' in *$'\n'"$p"$'\n'*) ;; *) continue ;; esac
    shut=0
    if command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld 2>/dev/null; then
      if ! _fw_firewalld_open "$p"; then
        shut=1
      elif _sudo firewall-cmd --permanent --remove-port="$p" >/dev/null; then
        _sudo firewall-cmd --reload >/dev/null || true
        echo "  firewall: closed $p (no longer used by Raven)"
        shut=1
      fi
    elif command -v ufw >/dev/null 2>&1; then
      st=$(_sudo ufw status 2>/dev/null) || st=""
      case "$st" in
        "Status: active"*)
          _FW_UFW_STATUS=$st
          if ! _fw_ufw_open "$p"; then
            shut=1
          elif _sudo ufw delete allow "$p" >/dev/null; then
            echo "  firewall: closed $p (no longer used by Raven)"
            shut=1
          fi
          ;;
      esac
    fi
    # Off the record only once it is shut, so a firewall that is down now
    # is still dealt with by a later run.
    [ "$shut" = 1 ] || continue
    left=$(printf '%s\n' "$rec" | grep -vxF -- "$p" || true)
    printf '%s' "${left:+$left$'\n'}" | _sudo sh -c 'cat > "$1"' sh "$f" || true
    rec=$left
  done
  return 0
}

# ---------------------------------------------------------------------------
# SELinux
#
# Rocky/RHEL ship targeted policy in enforcing mode. Three things bite us:
#
#   1. nginx (httpd_t) may not open outbound sockets at all unless
#      httpd_can_network_connect is on -- without it every proxy_pass to
#      127.0.0.1:8081 / :8888 / :8889 and every stream proxy returns 502 while
#      the backend itself tests perfectly healthy on localhost.
#   2. nginx may only bind ports labelled http_port_t. 80/443/8443 already are;
#      8080, 8446 and the TLS media proxies (8322 rtsps, 1936 rtmps) are
#      not.
#   3. Files only get the right label if something sets it. A webroot created
#      under /var/www inherits var_t from its parent at creation time rather
#      than the httpd_sys_content_t the policy maps it to, so nginx 403s every
#      asset until it's relabelled -- and the same is true again after every
#      rsync of a new UI build.
#
# All of this is a no-op on Debian and on any EL box with SELinux disabled.
# ---------------------------------------------------------------------------
selinux_enforcing() {
  [ "${DISTRO_FAMILY:-}" = rhel ] || return 1
  command -v getenforce >/dev/null 2>&1 || return 1
  [ "$(getenforce 2>/dev/null)" != "Disabled" ]
}

selinux_fixup() {
  selinux_enforcing || return 0

  _sudo setsebool -P httpd_can_network_connect 1 || true

  if command -v semanage >/dev/null 2>&1; then
    local p
    for p in 8080 8443 8446 8322 1936; do
      _sudo semanage port -a -t http_port_t -p tcp "$p" 2>/dev/null \
        || _sudo semanage port -m -t http_port_t -p tcp "$p" 2>/dev/null \
        || true
    done
  fi

  [ -n "${WEBROOT:-}" ] && selinux_fix_webroot "$WEBROOT"
  return 0
}

# Label (and re-label) the directory nginx serves the UI out of.
selinux_fix_webroot() {
  local dir="$1"
  selinux_enforcing || return 0
  [ -d "$dir" ] || return 0
  if command -v semanage >/dev/null 2>&1; then
    _sudo semanage fcontext -a -t httpd_sys_content_t "${dir}(/.*)?" 2>/dev/null \
      || _sudo semanage fcontext -m -t httpd_sys_content_t "${dir}(/.*)?" 2>/dev/null \
      || true
  fi
  command -v restorecon >/dev/null 2>&1 && _sudo restorecon -R "$dir" || true
  return 0
}

# A top-level folder like /crw gets default_t, which confined services
# (nginx reading the CA's certificates) may not even look inside. Label it
# the same as /opt, the old home, so everything under it behaves as before.
selinux_label_like_opt() {
  local dir="$1"
  selinux_enforcing || return 0
  case "$dir" in /opt|/opt/*|"") return 0 ;; esac
  [ -d "$dir" ] || return 0
  if command -v semanage >/dev/null 2>&1; then
    _sudo semanage fcontext -a -e /opt "$dir" 2>/dev/null || true
  fi
  command -v restorecon >/dev/null 2>&1 && _sudo restorecon -R "$dir" || true
  return 0
}

# nginx terminates TLS with the CA's own server cert/key, which live under the
# app user's home (/crw/raven, or /opt/raven before) -- not a place httpd_t is granted by default. cert_t
# is, and new files the CA writes into the directory later inherit it.
selinux_fix_certs() {
  local dir="$1"
  selinux_enforcing || return 0
  [ -d "$dir" ] || return 0
  if command -v semanage >/dev/null 2>&1; then
    _sudo semanage fcontext -a -t cert_t "${dir}(/.*)?" 2>/dev/null \
      || _sudo semanage fcontext -m -t cert_t "${dir}(/.*)?" 2>/dev/null \
      || true
  fi
  command -v restorecon >/dev/null 2>&1 && _sudo restorecon -R "$dir" || true
  return 0
}

# systemd itself opens the services' log file (StandardOutput=append:), and its
# policy lets it write var_log_t but not /opt's usr_t: without this every Raven
# service stops with status=209/STDOUT.
# selinux_label_like_opt makes /crw an alias of /opt, and semanage then only
# takes the /opt spelling: hence the second one.
selinux_fix_logs() {
  local dir="$1" spec
  selinux_enforcing || return 0
  case "${RAVEN_SELINUX_FIXUP:-true}" in [Ff][Aa][Ll][Ss][Ee]) return 0 ;; esac
  [ -n "$dir" ] || return 0
  if command -v semanage >/dev/null 2>&1; then
    for spec in "$dir" "/opt/${dir#/*/}"; do
      _sudo semanage fcontext -a -t var_log_t "${spec}(/.*)?" 2>/dev/null && break
      _sudo semanage fcontext -m -t var_log_t "${spec}(/.*)?" 2>/dev/null && break
    done
  fi
  command -v restorecon >/dev/null 2>&1 && _sudo restorecon -R "$dir" || true
  return 0
}

# ---------------------------------------------------------------------------
# Package names
#
# The same component is spelled differently on each family. `stack_packages`
# echoes the full list for this distro; anything genuinely optional (i.e. the
# install still succeeds without it) is returned by `stack_packages_optional`
# instead, so the caller can warn rather than abort.
#
# Deliberately NOT here: pgloader. The old installer pulled it in, but nothing
# in any C4 Raven repo has ever invoked it -- it was a leftover from a
# sqlite-to-postgres migration path this server does not have.
# ---------------------------------------------------------------------------
stack_packages() {
  case "${DISTRO_FAMILY:-}" in
    rhel)
      # gcc/gcc-c++/make plus the three -devel packages are the EL equivalent
      # of build-essential + python3-dev: mutf8 and unishox2-py3 have no wheel
      # for python 3.12/3.13 on any arch, and psycopg/cryptography/cffi want
      # libpq, openssl and libffi headers, so a working toolchain is mandatory
      # here, not a nicety.
      #
      # python3.12*, not python3*: see PYTHON_BIN in detect_distro.
      #
      # rabbitmq-server comes from yum1/yum2.rabbitmq.com (noarch, so one
      # repository serves both arches) -- setup_extra_repos has to have run
      # first. Debian gets it from main.
      #
      # hostname and tar are not in an EL9 minimal install, and install.sh
      # needs both (`hostname -I`, untarring the mediamtx release).
      # curl only when nothing provides it: EL9 minimal/cloud/UBI images ship
      # curl-minimal, which Provides curl but Conflicts with the package
      # named curl, so `dnf install curl` fails there.
      echo "$(rpm -q --whatprovides curl >/dev/null 2>&1 || echo curl) git openssl rsync tar hostname
            python3.12 python3.12-pip python3.12-devel python3.12-pyyaml
            gcc gcc-c++ make libpq-devel libffi-devel openssl-devel
            postgresql-server postgresql-contrib
            rabbitmq-server
            nginx nginx-mod-stream
            certbot python3-certbot-nginx
            policycoreutils-python-utils"
      ;;
    *)
      echo "curl git openssl rsync
            python3 python3-pip python3-venv python3-dev python3-yaml
            build-essential
            postgresql postgresql-postgis
            rabbitmq-server
            nginx libnginx-mod-stream
            certbot python3-certbot-nginx
            ffmpeg"
      ;;
  esac
}

# Packages whose absence costs a feature but not the install.
#
#   ffmpeg-free -- EL has no plain `ffmpeg` in AppStream or EPEL (that is RPM
#              Fusion only); EPEL9's ffmpeg-free covers the one use the server
#              has, a `-c:v copy -f rtsp` remux. Every call site in
#              mediamtx_api.py sits inside try/except that logs and continues,
#              so missing it costs stream thumbnails and recording metadata;
#              the webhook still returns 200.
#   postgis -- in EL AppStream (3.5.3), but nothing in the schema uses it.
#              The backend creates the extension if it can and runs without it.
stack_packages_optional() {
  case "${DISTRO_FAMILY:-}" in
    rhel) echo "ffmpeg-free postgis" ;;
    *)    echo "" ;;
  esac
}

# ---------------------------------------------------------------------------
# Third-party repositories (EL only -- Ubuntu has everything in main/universe)
#
# EPEL 9 carries certbot, erlang and ffmpeg-free (7.1.5, x86_64 AND aarch64 --
# verified against EPEL repodata for both), but NOT rabbitmq-server (postgis is in AppStream).
#
# ffmpeg-free is the package name to install: EPEL has no plain `ffmpeg`, and
# `dnf install ffmpeg` on an EPEL-only box fails. RPM Fusion is the only source
# of the full ffmpeg and is deliberately not used -- the server's single
# ffmpeg call is a `-c:v copy -f rtsp` remux, which needs no patent-encumbered
# codec. (packaging/rpm/c4raven-server.spec says `Recommends: ffmpeg-free` for the same
# reason. Don't "fix" either back to a bare `ffmpeg`.)
#
# packaging/rpm/c4raven-el9-repos.sh is the single source of truth for which repo each
# one comes from and for the aarch64 erlang caveat; reuse it rather than
# duplicating the baseurls here.
# ---------------------------------------------------------------------------
setup_extra_repos() {
  [ "${DISTRO_FAMILY:-}" = rhel ] || return 0
  local script="${1:-}"
  if [ -n "$script" ] && [ -f "$script" ]; then
    _sudo bash "$script"
    return $?
  fi
  # Fallback when the helper isn't on disk (curl|bash install): the two bits
  # install.sh cannot proceed without.
  # dnf-plugins-core first: it is what provides `dnf config-manager`, and it
  # is NOT in an EL9 minimal install. Without it both --set-enabled calls
  # below fail, the `|| true` swallows it, CRB stays disabled and the -devel
  # packages that only live there fail much later with an unrelated message.
  #
  # `|| return 1` (and the && chains in node_install): install.sh runs these
  # under ih_retry, where `set -e` is suspended, so each step has to hand its
  # own failure back or a retry would never be attempted.
  _sudo dnf -y install dnf-plugins-core epel-release || return 1
  _sudo dnf config-manager --set-enabled crb 2>/dev/null \
    || _sudo dnf config-manager --set-enabled powertools 2>/dev/null \
    || echo "distro.sh: could not enable the CRB/PowerTools repo -- some" \
            "-devel packages may be unavailable." >&2

  # EPEL + CRB is not enough on its own. stack_packages lists rabbitmq-server
  # as *mandatory*, and it is in neither BaseOS, nor AppStream, nor EPEL 9 --
  # only rabbitmq.com publishes an EL9 build (verified against the live
  # repodata for both arches). Without this file `pkg_install $(stack_packages)`
  # dies on "No match for argument: rabbitmq-server" with nothing to say why.
  #
  # A mirror of the [rabbitmq-server] stanza in packaging/rpm/c4raven-el9-repos.sh, which
  # stays the source of truth -- keep the two in step. Only the noarch server
  # repo is duplicated: it is the one install.sh cannot proceed without, it is
  # noarch so one URL serves both arches, and erlang comes from EPEL (26.2.5,
  # x86_64 and aarch64), which caps rabbitmq-server at 4.3.2 -- excluded above
  # it, because EL9's dnf (best=True) fails rather than backtrack. Run the
  # helper script instead if you want the x86_64-only erlang repo that lifts
  # the cap.
  #
  # Signed like there: the metadata and the packages, with Cloudsmith's
  # rabbitmq-server key, fetched from Team RabbitMQ's signing-keys release and
  # used only if its fingerprint is the one pinned here.
  if [ ! -f /etc/yum.repos.d/rabbitmq.repo ]; then
    el_rabbitmq_key || return 1
    _sudo tee /etc/yum.repos.d/rabbitmq.repo >/dev/null << EOF
[rabbitmq-server]
name=RabbitMQ server (noarch)
baseurl=https://yum1.rabbitmq.com/rabbitmq/el/9/noarch
        https://yum2.rabbitmq.com/rabbitmq/el/9/noarch
excludepkgs=rabbitmq-server-4.3.[3-9]* rabbitmq-server-4.3.[1-9][0-9]* rabbitmq-server-4.[4-9]* rabbitmq-server-[5-9]*
repo_gpgcheck=1
enabled=1
gpgcheck=1
gpgkey=file://$EL_RPM_GPG_DIR/RPM-GPG-KEY-rabbitmq-server
sslverify=1
metadata_expire=300
EOF
  fi
}

# el_rabbitmq_key -- $EL_RPM_GPG_DIR/RPM-GPG-KEY-rabbitmq-server, the key
# that signs rabbitmq.com's el/9 repository, checked against its fingerprint
# (the same key as packaging/rpm/keys/RPM-GPG-KEY-rabbitmq-server).
EL_RPM_GPG_DIR="${EL_RPM_GPG_DIR:-/etc/pki/rpm-gpg}"
EL_RABBITMQ_KEY_URL="https://github.com/rabbitmq/signing-keys/releases/download/3.0/cloudsmith.rabbitmq-server.9F4587F226208342.key"
EL_RABBITMQ_KEY_FPR=C072C9604725BAA218E1F2479F4587F226208342
# A key file passes only if it holds exactly one key and that key is the
# pinned one (key_is_pinned, with the Node.js section below): a second key
# appended to the file would be imported, and trusted, along with it.
el_rabbitmq_key() {
  local dest="$EL_RPM_GPG_DIR/RPM-GPG-KEY-rabbitmq-server" t got
  if [ -f "$dest" ] && key_is_pinned "$dest" "$EL_RABBITMQ_KEY_FPR"; then
    return 0
  fi
  t=$(mktemp) || return 1
  if ! curl -fsSL "$EL_RABBITMQ_KEY_URL" -o "$t"; then
    rm -f "$t"; echo "distro.sh: could not download RabbitMQ's signing key ($EL_RABBITMQ_KEY_URL)." >&2; return 1
  fi
  if ! key_is_pinned "$t" "$EL_RABBITMQ_KEY_FPR"; then
    got=$(key_primary_fprs "$t" | tr '\n' ' ')
    rm -f "$t"; echo "distro.sh: the RabbitMQ signing key file holds ${got:-no readable key}, not exactly the one key $EL_RABBITMQ_KEY_FPR; not using it." >&2; return 1
  fi
  _sudo install -D -m 644 "$t" "$dest" && _sudo rpm --import "$dest" || { rm -f "$t"; return 1; }
  rm -f "$t"
}

# ---------------------------------------------------------------------------
# PostgreSQL
#
# Debian's packaging initialises a cluster and starts it on install. EL's does
# neither: the data directory is empty until postgresql-setup --initdb runs,
# and the service will not start before that. Both are idempotent here.
#
# EL's generated pg_hba.conf also defaults to `ident` for host connections,
# which rejects the password auth the app's 127.0.0.1 URI relies on. We switch
# the two host lines to md5 and leave local/peer alone, so the
# `sudo -u postgres psql` calls in install.sh keep working untouched.
#
# md5, not scram-sha-256: EL9 AppStream's PostgreSQL is 13, whose
# password_encryption still defaults to md5, so the role's password is stored
# as an MD5 hash and a scram-sha-256 line can never verify it. The md5 method
# accepts both kinds of stored password (it does SCRAM when the stored one is).
# ---------------------------------------------------------------------------
pg_init() {
  if [ "${DISTRO_FAMILY:-}" = rhel ]; then
    # _sudo: /var/lib/pgsql is 0700 postgres, so as install.sh's ordinary user
    # a plain test never sees PG_VERSION and every re-run would initdb again
    # ("Data directory ... is not empty!") and abort.
    if [ -n "$PG_DATA_DIR" ] && ! _sudo test -f "$PG_DATA_DIR/PG_VERSION"; then
      _sudo postgresql-setup --initdb
    fi
    local hba="$PG_DATA_DIR/pg_hba.conf"
    # The "already done?" guard has to look at an *active* host line. Every
    # stock pg_hba.conf carries the header comment
    #     # METHOD can be "trust", "reject", "md5", "password",
    #     # "scram-sha-256", "gss", ..., "ident", "peer", ...
    # so a bare `grep -q scram-sha-256` matches a freshly initdb'd file and
    # the rewrite below never runs -- leaving `ident` in place, which is
    # exactly the failure this function exists to prevent.
    if _sudo test -f "$hba" \
       && ! _sudo grep -qE '^[[:space:]]*host[[:space:]].*[[:space:]](md5|scram-sha-256)([[:space:]]|$)' "$hba"; then
      # Anchor on the address rather than the method: EL's packaging has
      # shipped `ident` for years, but plain initdb's own default is `trust`,
      # and both are wrong for the app's password-authenticated 127.0.0.1
      # URI. Trailing whitespace is tolerated. Re-running is a no-op because
      # the guard above then matches.
      _sudo sed -i -E \
        's/^([[:space:]]*host[[:space:]]+all[[:space:]]+all[[:space:]]+(127\.0\.0\.1\/32|::1\/128)[[:space:]]+)(ident|peer|trust|password)([[:space:]]*)$/\1md5\4/' \
        "$hba"
      # On a re-run postgres is already up, so the `systemctl start` below is
      # a no-op and the rewritten rules would not take effect until reboot.
      if _sudo systemctl is-active --quiet "$PG_SERVICE" 2>/dev/null; then
        _sudo systemctl reload "$PG_SERVICE" || true
      fi
    fi
  fi
  _sudo systemctl enable "$PG_SERVICE"
  _sudo systemctl start "$PG_SERVICE"
}

# ---------------------------------------------------------------------------
# Node.js
#
# The UI build (vite 8) needs Node 20.19+ / 22.12+. Ubuntu 24.04 ships 18.x
# with no corepack, and EL 9's module streams top out below that too, so both
# families need NodeSource unless a new-enough node is already present.
# NodeSource publishes amd64 and arm64 for both.
# ---------------------------------------------------------------------------
node_ok() {
  command -v node >/dev/null 2>&1 && node -e '
    const [a, b] = process.versions.node.split(".").map(Number);
    process.exit((a === 20 && b >= 19) || (a === 22 && b >= 12) || a >= 23 ? 0 : 1);'
}

# NodeSource's repository is set up the way its setup_22.x script sets it up
# (same files, same apt pin, same dnf priority), but without piping that
# script into a root shell: the signing key is downloaded and used only if it
# is exactly one key with the fingerprint pinned here (checked 2026-12-05 with
# `gpg --show-keys`). apt and dnf then check every package against it.
NODESOURCE_MAJOR=22
NODESOURCE_DEB_KEY_URL=https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key
NODESOURCE_DEB_KEY_FPR=6F71F525282841EEDAF851B42F59B5F99B1BE0B4
NODESOURCE_RPM_KEY_URL=https://rpm.nodesource.com/gpgkey/ns-operations-public.key
NODESOURCE_RPM_KEY_FPR=242B813831AF09562B6C46F76B88DA4E3AF28A14
# Where the files go (the unit tests point these into their sandbox).
NODESOURCE_KEYRING="${NODESOURCE_KEYRING:-/usr/share/keyrings/nodesource.gpg}"
APT_SOURCES_DIR="${APT_SOURCES_DIR:-/etc/apt/sources.list.d}"
APT_PREFS_DIR="${APT_PREFS_DIR:-/etc/apt/preferences.d}"
YUM_REPOS_DIR="${YUM_REPOS_DIR:-/etc/yum.repos.d}"

# key_primary_fprs FILE -- the fingerprint of every primary key in FILE, one
# per line (subkeys left out). Reads FILE only; a throwaway GnuPG home.
key_primary_fprs() {
  local h rc=0
  h=$(mktemp -d) || return 1
  gpg --homedir "$h" --batch --show-keys --with-colons "$1" 2>/dev/null \
    | awk -F: '$1 == "pub" {want = 1; next} $1 == "sub" {want = 0} $1 == "fpr" && want {print $10; want = 0}' || rc=$?
  rm -rf "$h"
  return "$rc"
}

# key_is_pinned FILE FPR -- 0 when FILE holds exactly one key, and it is FPR.
# A second key in the file would be trusted too, so that is refused as well.
key_is_pinned() {
  [ "$(key_primary_fprs "$1")" = "$2" ]
}

# nodesource_key URL FPR OUT -- download the key to OUT and check it. Says
# why and returns 1 (OUT removed) if it cannot be fetched or is not FPR.
nodesource_key() {
  local got
  if ! curl -fsSL --retry 5 --retry-delay 3 "$1" -o "$3"; then
    rm -f "$3"; echo "distro.sh: could not download NodeSource's signing key ($1)." >&2; return 1
  fi
  if ! key_is_pinned "$3" "$2"; then
    got=$(key_primary_fprs "$3" | tr '\n' ' ')
    rm -f "$3"
    echo "distro.sh: NodeSource's signing key from $1 is not the expected one (fingerprint ${got:-unreadable}, not $2); Node.js was not installed." >&2
    return 1
  fi
}

node_repo_deb() {
  local arch t k
  arch=$(dpkg --print-architecture 2>/dev/null || true)
  case "$arch" in
    amd64|arm64) ;;
    *) echo "distro.sh: NodeSource publishes Node.js for amd64 and arm64 only, not '${arch:-unknown}'." >&2; return 1 ;;
  esac
  command -v gpg >/dev/null 2>&1 || apt_noninteractive install -y gnupg ca-certificates || return 1
  t=$(mktemp -d) || return 1
  k="$t/nodesource.gpg"
  nodesource_key "$NODESOURCE_DEB_KEY_URL" "$NODESOURCE_DEB_KEY_FPR" "$t/key.asc" \
    && gpg --homedir "$t" --batch --dearmor -o "$k" "$t/key.asc" \
    && printf '%s\n' "Types: deb" "URIs: https://deb.nodesource.com/node_$NODESOURCE_MAJOR.x" \
         "Suites: nodistro" "Components: main" "Architectures: $arch" \
         "Signed-By: $NODESOURCE_KEYRING" > "$t/nodesource.sources" \
    && printf '%s\n' "Package: nodejs" "Pin: origin deb.nodesource.com" "Pin-Priority: 600" > "$t/nodejs.pref" \
    && _sudo install -D -m 644 "$k" "$NODESOURCE_KEYRING" \
    && _sudo rm -f "$APT_SOURCES_DIR/nodesource.list" \
    && _sudo install -D -m 644 "$t/nodesource.sources" "$APT_SOURCES_DIR/nodesource.sources" \
    && _sudo install -D -m 644 "$t/nodejs.pref" "$APT_PREFS_DIR/nodejs" \
    || { rm -rf "$t"; return 1; }
  rm -rf "$t"
}

node_repo_rpm() {
  local t f
  t=$(mktemp -d) || return 1
  # Older NodeSource repositories (another major version, or the setup
  # script's nodesource-nsolid.repo) would compete with this one; remove
  # them, as NodeSource's own setup script does, all but the file below.
  for f in "$YUM_REPOS_DIR"/nodesource*.repo; do
    [ -e "$f" ] && [ "$f" != "$YUM_REPOS_DIR/nodesource-nodejs.repo" ] && { _sudo rm -f "$f" || { rm -rf "$t"; return 1; }; }
  done
  nodesource_key "$NODESOURCE_RPM_KEY_URL" "$NODESOURCE_RPM_KEY_FPR" "$t/key.asc" \
    && printf '%s\n' "[nodesource-nodejs]" \
         "name=Node.js Packages for Linux RPM based distros - \$basearch" \
         "baseurl=https://rpm.nodesource.com/pub_$NODESOURCE_MAJOR.x/nodistro/nodejs/\$basearch" \
         "priority=9" "enabled=1" "gpgcheck=1" \
         "gpgkey=file://$EL_RPM_GPG_DIR/RPM-GPG-KEY-nodesource" \
         "module_hotfixes=1" > "$t/nodesource-nodejs.repo" \
    && _sudo install -D -m 644 "$t/key.asc" "$EL_RPM_GPG_DIR/RPM-GPG-KEY-nodesource" \
    && _sudo rpm --import "$EL_RPM_GPG_DIR/RPM-GPG-KEY-nodesource" \
    && _sudo install -D -m 644 "$t/nodesource-nodejs.repo" "$YUM_REPOS_DIR/nodesource-nodejs.repo" \
    || { rm -rf "$t"; return 1; }
  rm -rf "$t"
}

node_install() {
  node_ok && return 0
  case "${DISTRO_FAMILY:-}" in
    rhel)
      # EL9 ships nodejs as a *module* whose default stream is 18. A modular
      # package outranks a plain one, so without resetting the module first
      # `dnf install nodejs` picks AppStream's 18 and ignores the NodeSource
      # repo entirely -- and 18 has no corepack and cannot build vite 8.
      _sudo dnf -y module reset nodejs 2>/dev/null || true
      node_repo_rpm && _sudo dnf install -y nodejs
      ;;
    *)
      node_repo_deb && apt_noninteractive update && apt_noninteractive install -y nodejs
      ;;
  esac
}
