#!/bin/bash
# C4 Raven server @VERSION@: online installer for Rocky / AlmaLinux / RHEL 9.
#
#   sudo ./install.sh          asks a few questions, then installs everything
#   sudo ./install.sh --yes    no questions: environment answers and defaults
#
# Answers for an unattended install, as environment variables:
#   RAVEN_DOMAIN             public domain name, empty for none
#   RAVEN_CERTBOT_EMAIL      address for Let's Encrypt (admin@RAVEN_DOMAIN)
#   RAVEN_MAP_ENABLE         true (default) or false
#   RAVEN_ENABLE_MESHTASTIC  true or false (default)
#   RAVEN_ENABLE_TCP_STREAMING_PORT  true or false (default): the unencrypted
#                            device port 8088/tcp, opened in the firewall too
#   RAVEN_TURNSTILE_ENABLE, RAVEN_TURNSTILE_SITE_KEY, RAVEN_TURNSTILE_SECRET_KEY
#   RAVEN_OPEN_FIREWALL      true (default) or false
#   RAVEN_FEDHUB_ARTIFACT    the TAK.gov Federation Hub .rpm (or Docker .zip) to
#                            install; empty: no Federation Hub. Unset: asked, or
#                            with --yes, installed only if one is in ~/Downloads
#   RAVEN_FEDHUB_SKIP        1: no Federation Hub, no question
#
#   sudo RAVEN_DOMAIN=tak.example.org ./install.sh --yes
#
# Adds the package repositories, installs the c4raven-server package, runs its
# setup, installs the updater, checks that the server works and, if wanted,
# installs Federation Hub. Safe to re-run: it picks up where it stopped, and a
# newer download upgrades in place.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONF="${RAVEN_SETUP_CONF:-/etc/c4raven-server/setup.conf}"
UPDATER_DIR="${RAVEN_UPDATER_DIR:-/usr/local/lib/c4raven-updater}"
UPDATER_CMD="${RAVEN_UPDATER_CMD:-/usr/local/sbin/c4raven-update}"
# install-fedhub.sh remembers "never ask again" here (RAVEN_FEDHUB_DECLINED=1).
FEDHUB_ANSWERS="${RAVEN_FEDHUB_ANSWERS:-/opt/raven/.install-answers}"
ANSWERS="RAVEN_DOMAIN RAVEN_CERTBOT_EMAIL RAVEN_MAP_ENABLE RAVEN_ENABLE_MESHTASTIC
         RAVEN_ENABLE_TCP_STREAMING_PORT
         RAVEN_TURNSTILE_ENABLE RAVEN_TURNSTILE_SITE_KEY RAVEN_TURNSTILE_SECRET_KEY
         RAVEN_OPEN_FIREWALL"
ASK=1
TTY=/dev/tty
STEP="checking this machine"
CHANGED=0
# Federation Hub: FEDHUB is yes or no once decided; FEDHUB_RESULT says what
# happened, for the summary.
FEDHUB=no
FEDHUB_RESULT=""
# STATE_DIR/install-incomplete exists from the first change until the server
# passes its checks, so the one-liner re-runs this installer (not just the
# updater) after a stop. STATE_DIR/fedhub-choice remembers the Federation Hub
# answer (yes or no), so upgrades don't ask again.
STATE_DIR="${RAVEN_STATE_DIR:-/var/lib/c4raven-server}"

step() { STEP="$1"; printf '\n==> %s\n' "$1"; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }
refuse() { printf '\nERROR: %s\n' "$1" >&2; exit 1; }

on_exit() {
  local rc=$?
  [ "$rc" != 0 ] || return 0
  echo >&2
  if [ "$CHANGED" = 0 ]; then
    echo "Nothing on this machine was changed." >&2
  else
    echo "The install stopped while: $STEP (exit $rc). The cause is above." >&2
    echo "Everything done so far is kept. Fix the cause, then run this again:" >&2
    echo "    ${RAVEN_RERUN_HINT:-sudo $HERE/install.sh}" >&2
    echo "Help: https://discord.gg/CxwzMQChP3" >&2
  fi
}

# retry CMD...: 5 tries, waiting 5s, 10s, 20s, 40s. For network steps.
retry() {
  local n=1 delay="${RETRY_DELAY:-5}"
  until "$@"; do
    [ "$n" -lt 5 ] || return 1
    echo "That failed (try $n of 5); trying again in ${delay}s." >&2
    sleep "$delay"
    n=$((n + 1)); delay=$((delay * 2))
  done
}

# --- checks before anything changes ------------------------------------------
check_machine() {
  local home arch mem free
  [ "$(id -u)" = 0 ] || refuse "Run this as root: sudo $HERE/install.sh"
  # shellcheck source=/dev/null
  . "${OS_RELEASE:-/etc/os-release}"
  case "${ID:-}:${VERSION_ID:-}" in
    rocky:9*|almalinux:9*|rhel:9*|centos:9*) ;;
    *) refuse "This download is for Rocky Linux, AlmaLinux or RHEL 9; this is ${PRETTY_NAME:-unknown}." ;;
  esac
  case "$(uname -m)" in
    x86_64|aarch64) ;;
    *) refuse "C4 Raven runs on x86_64 and aarch64; this machine is $(uname -m)." ;;
  esac
  [ -d "${SYSTEMD_RUN:-/run/systemd/system}" ] \
    || refuse "systemd is not running here (a plain container?). C4 Raven needs a machine or container started with systemd."
  (cd "$HERE" && sha256sum --quiet -c SHA256SUMS) \
    || refuse "This download is damaged (see above). Download and unpack it again."

  # Another kind of install already on this machine: the package would fight it.
  home=$(getent passwd raven | cut -d: -f6 || true)
  arch=$(rpm -q --qf '%{ARCH}' c4raven-server 2>/dev/null) || arch=""
  if [ -n "$arch" ] && [ "$arch" != noarch ]; then
    refuse "This server was installed from the offline download. Update it with a newer offline download instead."
  fi
  if [ -z "$arch" ] \
     && { { [ -n "$home" ] && [ "$home" != /opt/raven ]; } || [ -f "${UNIT_DIR:-/etc/systemd/system}/raven.service" ]; }; then
    refuse "C4 Raven is already installed here (in ${home:-an unknown folder}, not from this package). Update it with c4raven-updater instead."
  fi

  mem=$(awk '/^(MemTotal|SwapTotal):/ { kb += $2 } END { print int(kb / 1024) }' /proc/meminfo)
  [ "$mem" -ge 2800 ] \
    || warn "only ${mem} MB of memory and swap. Building the web UI needs about 3 GB; if it is killed, add swap and run this again."
  free=$(df -Pm /opt | awk 'NR == 2 { print $4 }')
  [ "$free" -ge 5000 ] || refuse "Only ${free} MB free on the disk that holds /opt. C4 Raven needs at least 5 GB to install."
  if [ "$(cat /proc/sys/crypto/fips_enabled 2>/dev/null || echo 0)" = 1 ]; then
    warn "FIPS mode is on. ATAK devices cannot enrol with a FIPS server; use one without FIPS."
  fi
}

# The source code comes from GitHub during setup (the repositories are public,
# no account needed); find out now, not ten minutes in.
github_ok() {
  curl -fsS --connect-timeout 15 -o /dev/null \
    "${GITHUB_URL:-https://github.com/C4-Raven}/$1.git/info/refs?service=git-upload-pack"
}
check_network() {
  local repo
  for repo in c4raven-server c4raven-ui; do
    retry github_ok "$repo" \
      || refuse "Can't read https://github.com/C4-Raven/$repo. Check this server's internet access, DNS and proxy. No internet here? Use the offline download."
  done
}

# --- questions ---------------------------------------------------------------
# ask VARIABLE "prompt" [READ-OPTION]: a terminal that has gone away (a dropped
# SSH session) ends the install, it is never asked again.
ask() {
  read -r ${3:+"$3"} -p "$2" "$1" < "$TTY" \
    || refuse "The terminal closed before every question was answered. Run this again, or use --yes."
}
ask_yn() {  # ask_yn VARIABLE "question" y|n  (default)
  local reply
  [ -z "${!1+x}" ] || return 0
  while :; do
    ask reply "$2 [$([ "$3" = y ] && echo Y/n || echo y/N)] "
    case "${reply:-$3}" in
      [yY]|[yY][eE][sS]) export "$1=true"; return 0 ;;
      [nN]|[nN][oO]) export "$1=false"; return 0 ;;
    esac
  done
}
ask_questions() {
  if [ -z "${RAVEN_DOMAIN+x}" ]; then
    echo "If a public domain name already points at this server, type it to get a"
    echo "trusted certificate from Let's Encrypt. Press Enter for none."
    while :; do
      ask RAVEN_DOMAIN "Domain name: "
      domain_ok "$RAVEN_DOMAIN" && break
      echo "That is not a domain name (example: tak.example.org)."
    done
    export RAVEN_DOMAIN
  fi
  ask_yn RAVEN_MAP_ENABLE "Enable the web map? Browsers load its tiles from public servers." y
  ask_yn RAVEN_ENABLE_MESHTASTIC "Enable Meshtastic radio support?" n
  ask_yn RAVEN_ENABLE_TCP_STREAMING_PORT "Turn on the unencrypted device port 8088/tcp? Only some radios and gateways that can't use certificates need it. Anything that can reach it can send to every map, so say n unless you need it." n
  ask_yn RAVEN_TURNSTILE_ENABLE "Add Cloudflare Turnstile (a human check) to the login page? You need its keys." n
  if [ "$RAVEN_TURNSTILE_ENABLE" = true ]; then
    [ -n "${RAVEN_TURNSTILE_SITE_KEY:-}" ] || ask RAVEN_TURNSTILE_SITE_KEY "Turnstile site key: "
    [ -n "${RAVEN_TURNSTILE_SECRET_KEY:-}" ] || { ask RAVEN_TURNSTILE_SECRET_KEY "Turnstile secret key: " -s; echo; }
    export RAVEN_TURNSTILE_SITE_KEY RAVEN_TURNSTILE_SECRET_KEY
  fi
}
# --- Federation Hub ----------------------------------------------------------
# Optional, and licensed: the TAK.gov file has to be on this machine already.
# The updater's install-fedhub.sh finds it in ~/Downloads (also SUDO_USER's)
# and does the work; here we only ask, run it at the end, and report.
fedhub_installed() {
  [ -f "$UPDATER_DIR/install-fedhub.sh" ] \
    && bash "$UPDATER_DIR/install-fedhub.sh" --check >/dev/null 2>&1 < /dev/null
}
decide_fedhub() {
  if [ "${RAVEN_FEDHUB_SKIP:-}" = 1 ] || { [ -n "${RAVEN_FEDHUB_ARTIFACT+x}" ] && [ -z "$RAVEN_FEDHUB_ARTIFACT" ]; }; then
    FEDHUB=no; FEDHUB_RESULT="skipped (RAVEN_FEDHUB_SKIP or an empty RAVEN_FEDHUB_ARTIFACT)"
  elif fedhub_installed; then
    FEDHUB=no; FEDHUB_RESULT="installed"
  elif [ -z "${RAVEN_FEDHUB_ARTIFACT:-}" ] \
       && [ "$(sed -n 's/^RAVEN_FEDHUB_DECLINED=//p' "$FEDHUB_ANSWERS" 2>/dev/null | tail -n 1)" = 1 ]; then
    FEDHUB=no; FEDHUB_RESULT="skipped (you chose 'never' earlier)"
  elif [ -z "${RAVEN_FEDHUB_ARTIFACT:-}" ] && [ "$(fedhub_choice)" = no ]; then
    FEDHUB=no; FEDHUB_RESULT="skipped (you said no when C4 Raven was installed)"
  elif [ -z "${RAVEN_FEDHUB_ARTIFACT:-}" ] && [ "$(fedhub_choice)" = yes ]; then
    FEDHUB=yes   # said yes before, but it is not installed yet: try again
  elif [ -n "${RAVEN_FEDHUB_ARTIFACT:-}" ] || [ "$ASK" = 0 ]; then
    FEDHUB=yes   # --yes: install-fedhub.sh --yes uses a release in ~/Downloads, or skips
  elif ! { : < "$TTY"; } 2>/dev/null; then
    FEDHUB=no; FEDHUB_RESULT="skipped (no terminal to ask on)"
  else
    echo
    echo "Federation Hub links this server to other TAK servers. It is licensed"
    echo "software from TAK.gov, so this installer can't download it for you."
    unset _FEDHUB_WANT
    ask_yn _FEDHUB_WANT "Install Federation Hub too? It needs the TAK.gov Federation Hub .rpm (or Docker .zip) in ~/Downloads." n
    if [ "$_FEDHUB_WANT" = true ]; then FEDHUB=yes; else FEDHUB=no; FEDHUB_RESULT="skipped"; fi
    FEDHUB_ASKED=1
  fi
  # A relative path would be looked up from the updater's folder.
  if [ -n "${RAVEN_FEDHUB_ARTIFACT:-}" ]; then
    RAVEN_FEDHUB_ARTIFACT=$(readlink -f -- "$RAVEN_FEDHUB_ARTIFACT" || echo "$RAVEN_FEDHUB_ARTIFACT")
    export RAVEN_FEDHUB_ARTIFACT
  fi
}
FEDHUB_ASKED=0
fedhub_choice() { sed -n '1{s/[^a-z]//g;p}' "$STATE_DIR/fedhub-choice" 2>/dev/null || true; }
# save_fedhub_choice: only an answer typed at the question is remembered.
save_fedhub_choice() {
  [ "$FEDHUB_ASKED" = 1 ] || return 0
  mkdir -p "$STATE_DIR" && echo "$FEDHUB" > "$STATE_DIR/fedhub-choice" || true
}
fedhub_guide() {
  echo "To add Federation Hub later, put the TAK.gov Federation Hub .rpm (or the"
  echo "Docker .zip) in ~/Downloads, then run as your normal user:"
  echo "    bash $UPDATER_DIR/install-fedhub.sh"
  echo "or name the file:"
  echo "    bash $UPDATER_DIR/install-fedhub.sh --artifact /path/to/the/file"
}
# fedhub_step DOMAIN: never fatal. Ctrl-C in it ends only this step.
fedhub_step() {
  local rc=0 old_int args=()
  [ "$FEDHUB" = yes ] || return 0
  step "Installing Federation Hub"
  [ "$ASK" = 1 ] || args+=(--yes)
  old_int=$(trap -p INT)
  trap ':' INT   # not '': an ignored signal would be ignored by the child too
  local -a cmd=(env RAVEN_USER=raven RAVEN_HOME=/opt/raven RAVEN_DATA_DIR=/opt/raven/data
                "RAVEN_DOMAIN=$1" bash ./install-fedhub.sh ${args[@]+"${args[@]}"})
  if [ "$ASK" = 1 ] && { : < "$TTY"; } 2>/dev/null; then
    (cd "$UPDATER_DIR" && "${cmd[@]}") < "$TTY" || rc=$?
  else
    (cd "$UPDATER_DIR" && "${cmd[@]}") < /dev/null || rc=$?
  fi
  if [ -n "$old_int" ]; then eval "$old_int"; else trap - INT; fi
  case "$rc" in
    0) echo "  PASS  Federation Hub installed and connected to Raven"; FEDHUB_RESULT=installed ;;
    2|130) echo "Federation Hub skipped."; FEDHUB_RESULT=skipped ;;
    *) warn "Federation Hub was not installed (exit $rc; the cause is above). The C4 Raven server is not affected."
       fedhub_guide
       FEDHUB_RESULT=failed ;;
  esac
}

domain_ok() {
  [ -z "$1" ] || [[ "$1" =~ ^([A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?\.)+[A-Za-z][A-Za-z0-9-]*$ ]]
}

# Write the answers we have into setup.conf, where a later `c4raven-setup`
# finds them. Its other lines and comments stay as they are.
save_answers() {
  local var line tmp
  tmp=$(mktemp)
  while IFS= read -r line || [ -n "$line" ]; do
    var=${line%%=*}
    case " $(echo $ANSWERS) " in
      *" $var "*) [ -z "${!var+x}" ] || line="$var=$(printf '%q' "${!var}")" ;;
    esac
    printf '%s\n' "$line"
  done < "$CONF" > "$tmp"
  cat "$tmp" > "$CONF"   # keeps the file's owner, mode and SELinux label
  rm -f "$tmp"
}

# --- install -----------------------------------------------------------------
install_package() {
  local rpm have want newest
  rpm=$(ls "$HERE"/c4raven-server-*.noarch.rpm)
  want=$(rpm -qp --nosignature --qf '%{VERSION}' "$rpm")
  have=$(rpm -q --qf '%{VERSION}' c4raven-server 2>/dev/null) || have=""
  newest=$(printf '%s\n%s\n' "$have" "$want" | sort -V | tail -n 1)
  if [ -n "$have" ] && [ "$have" != "$want" ] && [ "$newest" = "$have" ]; then
    refuse "c4raven-server $have is installed, which is newer than this download ($want)."
  fi
  # proj-data-*: 760 MB of map-projection grids that come along with PostGIS
  # and that nothing here uses.
  # RAVEN_SETUP_DEFER: setup runs next, from here, where its output is visible.
  # rabbitmq-server by name: if only it fails to install, dnf has still put our
  # package on, and the next try would find "nothing to do".
  retry env RAVEN_SETUP_DEFER=1 dnf -y install -x 'proj-data-*' "$rpm" rabbitmq-server
}

# Newer copies win: the updater on this server may have updated itself since.
snapshot_time() {
  local t=0
  [ ! -f "$1/SNAPSHOT" ] || read -r t _ < "$1/SNAPSHOT" || true
  case "$t" in ''|*[!0-9]*) t=0 ;; esac
  echo "$t"
}
install_updater() {
  if [ ! -d "$UPDATER_DIR" ] || [ "$(snapshot_time "$HERE/updater")" -ge "$(snapshot_time "$UPDATER_DIR")" ]; then
    rm -rf "$UPDATER_DIR.new"
    mkdir -p "$(dirname "$UPDATER_DIR")" "$(dirname "$UPDATER_CMD")"
    cp -r "$HERE/updater" "$UPDATER_DIR.new"
    chmod -R u=rwX,go=rX "$UPDATER_DIR.new"
    rm -rf "$UPDATER_DIR"
    mv "$UPDATER_DIR.new" "$UPDATER_DIR"
  fi
  printf '#!/bin/sh\n# C4 Raven updater\nexec bash %s/update.sh "$@"\n' "$UPDATER_DIR" > "$UPDATER_CMD"
  chmod 755 "$UPDATER_CMD"
}

# --- does it work? -----------------------------------------------------------
wait_for() {  # wait_for TRIES CMD...  (2 seconds apart)
  local n=$1; shift
  until "$@"; do n=$((n - 1)); [ "$n" -gt 0 ] || return 1; sleep "${WAIT_DELAY:-2}"; done
}
answers_200() { [ "$(curl -sk -o /dev/null -m 10 -w '%{http_code}' -H 'Accept: application/json' "$1" 2>/dev/null)" = 200 ]; }
health_check() {
  local failed=0 s
  check() {  # check "name" "what to look at" TRIES CMD...
    local name=$1 hint=$2; shift 2
    if wait_for "$@"; then echo "  PASS  $name"; else echo "  FAIL  $name ($hint)"; failed=$((failed + 1)); fi
  }
  for s in postgresql rabbitmq-server nginx mediamtx raven cot_parser eud_handler eud_handler_ssl; do
    check "service $s" "sudo journalctl -u $s -n 50" 10 systemctl is-active --quiet "$s"
  done
  check "nginx configuration" "sudo nginx -t" 1 nginx -t -q
  check "server answers" "sudo tail -n 50 /opt/raven/data/logs/raven.log" 30 answers_200 http://127.0.0.1:8081/api/health
  check "login through nginx" "sudo tail /var/log/nginx/error.log; sudo ausearch -m AVC -ts recent" 5 answers_200 https://127.0.0.1/api/login
  check "web UI through nginx" "ls -Z /var/www/html/raven" 5 answers_200 https://127.0.0.1/
  [ "$failed" = 0 ]
}

main() {
  local arg domain ip log first
  for arg in "$@"; do
    case "$arg" in
      -y|--yes) ASK=0 ;;
      -h|--help) sed -n '2,/^set -/{/^set -/d;s/^# \{0,1\}//;p}' "${BASH_SOURCE[0]}"; exit 0 ;;
      *) refuse "Unknown option: $arg (try --help)" ;;
    esac
  done
  trap on_exit EXIT

  step "Checking this machine"
  check_machine
  check_network
  domain_ok "${RAVEN_DOMAIN:-}" || refuse "RAVEN_DOMAIN is not a domain name: $RAVEN_DOMAIN"
  echo "This machine can run C4 Raven."

  if [ -f "$CONF" ]; then
    echo "Using the answers already in $CONF (an environment variable overrides one)."
  elif [ "$ASK" = 1 ]; then
    { : < "$TTY"; } 2>/dev/null || refuse "No terminal to ask questions on. Use --yes, with answers as environment variables (--help lists them)."
    step "A few questions"
    ask_questions
  fi
  decide_fedhub

  CHANGED=1
  mkdir -p "$STATE_DIR" && : > "$STATE_DIR/install-incomplete"
  save_fedhub_choice
  step "Adding the package repositories (EPEL, CRB, RabbitMQ, Node.js 22)"
  retry env RAVEN_SETUP_DEFER=1 bash "$HERE/c4raven-el9-repos.sh"
  step "Installing the C4 Raven package and what it needs"
  install_package
  save_answers
  step "Setting up the server (about 10 minutes: it builds the backend and the web UI)"
  # What was asked or set is in setup.conf now; the environment would keep
  # winning over it either way.
  # RAVEN_FEDHUB_HANDLED: Federation Hub is this installer's last step, so
  # setup does not print its "add it later" note.
  log=$(mktemp)
  RAVEN_FEDHUB_HANDLED=1 c4raven-setup 2>&1 | tee "$log"
  first=$(sed -n 's/^ *First login: *//p' "$log" | tail -n 1)
  rm -f "$log"
  step "Installing the updater"
  install_updater
  echo "Installed in $UPDATER_DIR."
  step "Checking that the server works"
  if ! health_check; then
    echo "Some checks failed. Full diagnosis: sudo bash $UPDATER_DIR/diagnose-login.sh" >&2
    exit 1
  fi
  rm -f "$STATE_DIR/install-incomplete"

  # shellcheck source=/dev/null
  domain=$(. "$CONF"; echo "${RAVEN_DOMAIN:-}")
  fedhub_step "$domain"
  ip=$(hostname -I | awk '{ print $1 }')
  echo
  echo "C4 Raven @VERSION@ is running."
  echo "  Web UI:          https://${domain:-$ip}"
  [ -z "$first" ] || echo "  First login:     $first"
  echo "  Update later:    c4raven-update   (as your normal user; it asks for sudo)"
  echo "  Change answers:  sudo c4raven-setup --edit"
  case "$FEDHUB_RESULT" in
    installed) echo "  Federation Hub:  installed" ;;
    failed) echo "  Federation Hub:  not installed (see above): bash $UPDATER_DIR/install-fedhub.sh" ;;
    *) echo "  Federation Hub:  ${FEDHUB_RESULT:-skipped}; add it later: bash $UPDATER_DIR/install-fedhub.sh" ;;
  esac
}

# Sourced by the unit tests, which call the functions above one by one.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then main "$@"; fi
