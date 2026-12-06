#!/bin/bash
# c4raven-tak: setup of "Raven on TAK Server" for Enterprise Linux 9/10
# (Rocky / AlmaLinux / RHEL), the RPM counterpart of install-tak.sh.
#
# Raven goes beside an existing TAK.gov TAK Server on this machine and works
# through TAK's own interfaces (docs/tak-server-mode.md). This script never
# starts, stops, restarts or reconfigures TAK Server, never edits CoreConfig,
# never touches TAK's database or its SELinux module. It makes two TAK
# certificate with TAK's own makeCert.sh: the raven-admin client cert (it
# stays listed in TAK). The web UI keeps Raven's own self-signed certificate.
#
# Same shape as packaging/rpm/configure.sh (answers from /etc/c4raven-tak/setup.conf or
# the environment, safe to re-run with `c4raven-tak-setup`), with these
# differences:
#   * stops before changing anything if TAK Server is not installed here
#   * no Raven CoT listeners (eud_handler*), no 8080/8088/8089/8443/8446
#   * the database goes into TAK's PostgreSQL cluster (PGDG postgresql-NN):
#     only a 'raven' role and a 'raven' database
#   * the web UI port is asked (443 if free, else 9443)
#   * SELinux: a small module for nginx -> Raven's loopback ports only
#   * firewalld: only the UI port and the video ports, only if it is running
#
# TAK detection, the UI port choice, the TAK certificates, the TAK-mode
# config keys and converting an earlier Raven install come from lib/tak.sh,
# shared with install-tak.sh and the c4raven-tak .deb.
#
# The functions above main() decide things and change nothing, so
# tests/unit/test-tak-packaging.sh can source this file and test them
# (IH_ROOT re-roots /etc/systemd/system for that, as in lib/tak.sh).
set -euo pipefail
# Errors inside $(...) stop the script too (setup_database, decide_ui_port).
shopt -s inherit_errexit

APP_USER="raven"
APP_HOME="/opt/raven"
DATA_DIR="$APP_HOME/data"
DB_NAME="raven"
WEBROOT="/var/www/html/raven"
PKGDATA="/usr/share/c4raven-tak"
OFFLINE_DIR="$PKGDATA/offline"
CONF_FILE="/etc/c4raven-tak/setup.conf"
NGINX_SITE="raven_tak_https"
FLASK_ENV="FLASK_APP=raven.app RAVEN_DATA_FOLDER='$DATA_DIR'"
# The web UI's and mediamtx's TLS pair (tak_web_cert; no Raven CA in TAK mode).
SERVER_CERT="$DATA_DIR/tak/web.pem"
SERVER_KEY="$DATA_DIR/tak/web.key"

# Raven's loopback ports that nginx (httpd_t) connects to: the API, mediamtx
# HLS and WebRTC (http blocks), and RTSP, RTMP, MQTT behind the stream{}
# TLS listeners.
BACKEND_PORTS="8081 8888 8889 8554 1935 1883"
# mediamtx's public ports: RTSP, RTMP, RTSPS and RTMPS (nginx), WebRTC ICE, SRT.
MTX_TCP_PORTS="8554 1935 8322 1936"
MTX_UDP_PORTS="8189 8890"
# Where an earlier script install (install.sh / install-tak.sh) may live.
OTHER_HOMES="/crw/raven"

is_true() {
  case "${1,,}" in 1|true|yes|on) return 0 ;; esac
  return 1
}

# ---------------------------------------------------------------------------
# Answers: environment > setup.conf > default (same as packaging/rpm/configure.sh)
# ---------------------------------------------------------------------------
load_answers() {
  local _env_answers="" _v
  for _v in $(compgen -v RAVEN_ || true); do
    # Plain assignments: `declare` here would make them local to this function.
    _env_answers="$_env_answers$(printf '%s=%q' "$_v" "${!_v}")
"
  done
  if [ -f "$CONF_FILE" ]; then
    # shellcheck source=/dev/null
    . "$CONF_FILE"
  fi
  if [ -n "$_env_answers" ]; then
    eval "$_env_answers"
  fi
  RAVEN_DOMAIN="${RAVEN_DOMAIN:-}"
  RAVEN_CERTBOT_EMAIL="${RAVEN_CERTBOT_EMAIL:-}"
  RAVEN_TURNSTILE_ENABLE="${RAVEN_TURNSTILE_ENABLE:-false}"
  RAVEN_TURNSTILE_SITE_KEY="${RAVEN_TURNSTILE_SITE_KEY:-}"
  RAVEN_TURNSTILE_SECRET_KEY="${RAVEN_TURNSTILE_SECRET_KEY:-}"
  RAVEN_MAP_ENABLE="${RAVEN_MAP_ENABLE:-true}"
  RAVEN_ENABLE_MESHTASTIC="${RAVEN_ENABLE_MESHTASTIC:-false}"
  RAVEN_PYTHON="${RAVEN_PYTHON:-}"
  RAVEN_OPEN_FIREWALL="${RAVEN_OPEN_FIREWALL:-true}"
  RAVEN_SELINUX_FIXUP="${RAVEN_SELINUX_FIXUP:-true}"
  RAVEN_SELINUX_NETWORK_CONNECT="${RAVEN_SELINUX_NETWORK_CONNECT:-true}"
  RAVEN_UI_PORT="${RAVEN_UI_PORT:-}"
  RAVEN_ADMIN_CREATE="${RAVEN_ADMIN_CREATE:-true}"
  RAVEN_TAK_LOGIN_ENABLE="${RAVEN_TAK_LOGIN_ENABLE:-true}"
  RAVEN_TAK_CA_PASSWORD="${RAVEN_TAK_CA_PASSWORD:-}"
  RAVEN_TAK_CERT_PASSWORD="${RAVEN_TAK_CERT_PASSWORD:-}"
  RAVEN_TAK_ADMIN_NAME="${RAVEN_TAK_ADMIN_NAME:-}"
  RAVEN_TAK_FEED_GROUPS="${RAVEN_TAK_FEED_GROUPS:-}"
  RAVEN_DATABASE_URI="${RAVEN_DATABASE_URI:-}"
  RAVEN_TAK_CONVERT_EXISTING="${RAVEN_TAK_CONVERT_EXISTING:-true}"
  # Package setup never prompts: the answers are in setup.conf.
  RAVEN_NONINTERACTIVE=1
  export RAVEN_NONINTERACTIVE RAVEN_TAK_CA_PASSWORD RAVEN_TAK_CERT_PASSWORD \
         RAVEN_TAK_ADMIN_NAME RAVEN_TAK_FEED_GROUPS
}

# The lib functions this script calls. A package built without them is a
# packaging error; say so instead of failing halfway.
LIB_FUNCS="tak_detect tak_pick_ui_port tak_check_raven_ports tak_cert_password
  tak_make_raven_admin_cert tak_raven_admin_groups tak_pg_hba_ensure
  tak_write_mode_config tak_helper_install tak_helper_from_package tak_helper_env tak_revoke_help
  raven_convert_existing_to_tak_mode
  ih_config_set ih_db_ensure_role ih_ensure_db ih_db_password_works
  ih_mediamtx_fill ih_rabbitmq_setup ih_mediamtx_sha256 ih_require_systemd ih_python_ok ih_poetry_install
  ih_remote_tip ih_verified_checkout_file ih_wheel_file
  ih_own_logs ih_heads_py ih_heads_match ih_print_recovery ih_app_account"
lib_missing() {
  local f missing=""
  for f in $LIB_FUNCS; do
    declare -F "$f" >/dev/null || missing="$missing $f"
  done
  printf '%s' "${missing# }"
}

# Python for the backend venv: RAVEN_PYTHON, else python3.12 (EL9 AppStream),
# else python3 when it is 3.11.5..3.14 (EL10). Each is checked with
# ih_python_ok: an older one is refused, even when named by RAVEN_PYTHON.
pick_python() {
  local p
  if [ -n "$RAVEN_PYTHON" ]; then
    ih_python_ok "$RAVEN_PYTHON" || return 1
    echo "$RAVEN_PYTHON"
    return 0
  fi
  for p in python3.12 python3; do
    if ih_python_ok "$p"; then
      echo "$p"
      return 0
    fi
  done
  return 1
}

# The UI port an earlier run gave nginx (our own nginx holds it now, so it
# counts as free), from the site file.
previous_ui_port() {
  local site="${NGINX_SITES_DIR:-/etc/nginx/conf.d}/$NGINX_SITE.conf"
  [ -f "$site" ] || return 0
  sed -nE 's/^[[:space:]]*listen[[:space:]]+([0-9]+)[[:space:]]+ssl.*/\1/p' "$site" | head -n 1
}

# Prints the UI port to use, or explains on stderr and returns 1.
# tak_pick_ui_port refuses TAK's ports, Raven's own and ports in use.
decide_ui_port() {
  tak_pick_ui_port "$(previous_ui_port)"
}

# A Raven script install somewhere this package does not manage, if any.
foreign_raven_home() {
  local d h unit wd
  h=$(getent passwd "$APP_USER" 2>/dev/null | cut -d: -f6 || true)
  for d in $OTHER_HOMES $h; do
    [ "$d" = "$APP_HOME" ] && continue
    if [ -d "$d/c4raven-server" ] || [ -f "$d/data/config.yml" ] || [ -f "$d/.raven-secrets.env" ]; then
      echo "$d"
      return 0
    fi
  done
  # install.sh writes its units to /etc/systemd/system; packages do not.
  unit="${IH_ROOT:-}/etc/systemd/system/raven.service"
  if [ -f "$unit" ]; then
    wd=$(sed -n 's/^WorkingDirectory=//p' "$unit" | head -n 1)
    d=$(dirname "${wd:-$APP_HOME/c4raven-server}")
    [ "$d" = "$APP_HOME/data" ] && d=$APP_HOME
    if [ "$d" != "$APP_HOME" ]; then
      echo "$d"
      return 0
    fi
  fi
  return 1
}

# fresh | upgrade | convert, or "refuse" with the reason on stderr.
# Our own rpm being installed says nothing (it is, while this runs), so the
# data folder decides.
existing_decision() {
  local other
  if other=$(foreign_raven_home); then
    echo "A Raven install already exists at $other. This package only manages $APP_HOME;" >&2
    echo "convert that install with install-tak.sh instead, or remove it first." >&2
    echo refuse
    return 0
  fi
  if [ -f "$DATA_DIR/config.yml" ]; then
    if grep -qiE '^RAVEN_TAK_SERVER_MODE:[[:space:]]*(true|yes)' "$DATA_DIR/config.yml"; then
      echo upgrade
    elif is_true "$RAVEN_TAK_CONVERT_EXISTING"; then
      echo convert
    else
      echo "A Raven install exists at $APP_HOME and RAVEN_TAK_CONVERT_EXISTING is off." >&2
      echo refuse
    fi
    return 0
  fi
  echo fresh
}

# PGDG installs TAK uses: /usr/pgsql-NN/bin + postgresql-NN.service. Prefers
# the running one, then the newest. Sets PG_BIN_DIR and PG_SERVICE.
pg_find() {
  local base="${1:-/usr}" d v best="" bestv=0 act="" actv=0
  for d in "$base"/pgsql-*/bin; do
    [ -x "$d/psql" ] || continue
    v="${d%/bin}"; v="${v##*/pgsql-}"
    case "$v" in ''|*[!0-9]*) continue ;; esac
    if [ "$v" -gt "$bestv" ]; then best="$d"; bestv="$v"; fi
    if systemctl is-active --quiet "postgresql-$v" 2>/dev/null && [ "$v" -gt "$actv" ]; then
      act="$d"; actv="$v"
    fi
  done
  if [ -n "$act" ]; then
    PG_BIN_DIR="$act"; PG_SERVICE="postgresql-$actv"
  elif [ -n "$best" ]; then
    PG_BIN_DIR="$best"; PG_SERVICE="postgresql-$bestv"
  elif [ -x "$base/bin/psql" ]; then
    PG_BIN_DIR="$base/bin"; PG_SERVICE="postgresql"
  else
    return 1
  fi
}

# firewalld openings: the UI port and mediamtx, 8883 only with Meshtastic,
# 80 only with a domain (Let's Encrypt HTTP challenge). Nothing of TAK's.
firewall_plan() {
  local ui="$1" p out
  out="$ui/tcp"
  for p in $MTX_TCP_PORTS; do out="$out $p/tcp"; done
  for p in $MTX_UDP_PORTS; do out="$out $p/udp"; done
  is_true "$RAVEN_ENABLE_MESHTASTIC" && out="$out 8883/tcp"
  [ -n "$RAVEN_DOMAIN" ] && out="$out 80/tcp"
  echo "$out"
}

# Ports nginx binds that need http_port_t. 80 and 443 already are.
selinux_http_ports() {
  local ui="$1" out=""
  [ "$ui" != 443 ] && out="$ui"
  out="$out 8322 1936"
  is_true "$RAVEN_ENABLE_MESHTASTIC" && out="$out 8883"
  echo "${out# }"
}

# The TAK-mode site file with the UI port and server name filled in.
render_ui_site() {
  local src="$1" port="$2" name="$3" dst="$4"
  sed -e "s~RAVEN_UI_PORT~$port~g" -e "s~RAVEN_SERVER_NAME~$name~g" "$src" > "$dst"
}

# Set or replace KEY=VALUE in an env file.
ensure_env() {
  local file="$1" key="$2" value="$3"
  if grep -q "^$key=" "$file" 2>/dev/null; then
    sed -i "s~^$key=.*~$key=$value~" "$file"
  else
    printf '%s=%s\n' "$key" "$value" >> "$file"
  fi
}

# Set KEY=VALUE in setup.conf (the answer an earlier run chose).
remember_answer() {
  local key="$1" value="$2"
  [ -f "$CONF_FILE" ] || return 0
  if grep -qE "^[[:space:]]*$key=" "$CONF_FILE"; then
    sed -i "s~^[[:space:]]*$key=.*~$key=$value~" "$CONF_FILE"
  else
    printf '%s=%s\n' "$key" "$value" >> "$CONF_FILE"
  fi
}

# ---------------------------------------------------------------------------
main() {
  load_answers

  if [ "$(id -u)" -ne 0 ]; then
    echo "c4raven-tak-setup must run as root." >&2
    exit 1
  fi

  # shellcheck source=lib/installer.sh
  . "$PKGDATA/lib/installer.sh"
  if [ -r "$PKGDATA/lib/distro.sh" ]; then
    # shellcheck source=/dev/null
    . "$PKGDATA/lib/distro.sh"
    detect_distro 2>/dev/null || true
  fi
  # shellcheck source=/dev/null
  . "$PKGDATA/lib/tak.sh"
  local missing
  missing=$(lib_missing)
  if [ -n "$missing" ]; then
    echo "This package is broken: $PKGDATA/lib lacks: $missing" >&2
    exit 1
  fi
  : "${NGINX_CONF:=/etc/nginx/nginx.conf}"
  : "${NGINX_SITES_DIR:=/etc/nginx/conf.d}"
  : "${NGINX_STREAMS_DIR:=/etc/nginx/stream.d}"
  : "${RABBIT_SERVICE:=rabbitmq-server}"
  export TAK_RAVEN_USER="$APP_USER"

  # --- 1. TAK Server must be here. Nothing has been changed yet. ----------
  if ! tak_detect; then
    cat >&2 << 'EOF'
TAK Server was not found on this machine (no /opt/tak, no takserver package).
c4raven-tak installs Raven ON TOP OF an existing TAK.gov TAK Server: install
and configure TAK Server first, then run:  sudo c4raven-tak-setup
For Raven without TAK Server, install the c4raven-server package instead.
Nothing was changed.
EOF
    exit 1
  fi
  if [ "$TAK_PKG" = docker ]; then
    echo "TAK Server runs in Docker here ($TAK_CONTAINER). Use docker-compose.tak.yml instead of this package." >&2
    echo "Nothing was changed." >&2
    exit 1
  fi
  echo "TAK Server ${TAK_VERSION:-(version unknown)} found at $TAK_HOME (auth: ${TAK_AUTH:-file})."
  [ "$TAK_SERVICE_ACTIVE" = yes ] \
    || echo "Note: takserver is not running. Raven is set up anyway and connects once TAK is up."

  # No config.yml yet: a first install, whose firewall ports all get opened.
  FW_FRESH=0
  [ -e "$DATA_DIR/config.yml" ] || FW_FRESH=1

  local mode
  mode=$(existing_decision)
  if [ "$mode" = refuse ]; then
    echo "Nothing was changed." >&2
    exit 1
  fi

  local py
  if ! py=$(pick_python); then
    echo "No Python 3.11.5 or newer (below 3.15) found${RAVEN_PYTHON:+ (RAVEN_PYTHON=$RAVEN_PYTHON is missing or outside that range)}. On EL9: dnf install python3.12 python3.12-pyyaml python3.12-devel" >&2
    exit 1
  fi
  RAVEN_PYTHON="$py"

  # A first run starts the record of the firewall ports Raven opened (lib/
  # distro.sh), here and not in firewall_apply: that returns early when
  # firewalld is not running, and config.yml (what FW_FRESH looks at) is
  # written before it, so a record not started now would never be. With the
  # record, a later run (firewalld started since, or each upgrade) opens what
  # was never opened and leaves alone what an admin closed.
  if [ "$FW_FRESH" = 1 ] && is_true "$RAVEN_OPEN_FIREWALL" && declare -F firewall_record_start >/dev/null; then
    firewall_record_start
  fi

  local ui_port
  ui_port=$(decide_ui_port) || { echo "Nothing was changed." >&2; exit 1; }
  # Keep the choice: on the next run 443 is taken by our own nginx.
  remember_answer RAVEN_UI_PORT "$ui_port"
  echo "Raven web UI port: $ui_port"

  local local_db=1 saved
  # A converted install keeps the database it already has, wherever it is.
  if [ -z "$RAVEN_DATABASE_URI" ] && [ "$mode" = convert ]; then
    saved=$(saved_db_uris | head -n 1)
    pg_find /usr || true
    if [ -n "$saved" ] && db_uri_works "$saved"; then
      echo "Keeping the existing Raven database (from config.yml)."
      RAVEN_DATABASE_URI="$saved"
    fi
  fi
  if [ -n "$RAVEN_DATABASE_URI" ]; then
    local_db=0
  elif ! pg_find /usr; then
    echo "TAK's PostgreSQL was not found (/usr/pgsql-NN). Set RAVEN_DATABASE_URI if TAK's database is on another machine." >&2
    exit 1
  elif ! systemctl is-active --quiet "$PG_SERVICE"; then
    echo "TAK's PostgreSQL ($PG_SERVICE) is not running. Start it first; this setup does not." >&2
    exit 1
  fi

  if ! ih_require_systemd; then
    echo "c4raven-tak is installed but NOT configured. Once systemd is running: sudo c4raven-tak-setup" >&2
    exit 1
  fi

  # Raven's own ports: a TAK port is fatal; busy video ports only a warning.
  # An existing install holds them itself, so then only TAK overlaps count.
  local own=""
  [ "$mode" = fresh ] || own=own
  tak_check_raven_ports $own || { echo "Nothing was changed." >&2; exit 1; }

  systemd-tmpfiles --create >/dev/null 2>&1 || true

  # --- 2. Convert an earlier Raven install (keeps its DB and data) --------
  if [ "$mode" = convert ]; then
    raven_convert_existing_to_tak_mode "$APP_HOME" "$DATA_DIR"
  fi

  echo "Setting up the '$APP_USER' account..."
  ih_app_account "$APP_USER" "$APP_HOME" || { echo "Could not set up the '$APP_USER' account and its folder $APP_HOME." >&2; exit 1; }
  run_as_app "mkdir -p '$DATA_DIR/logs'"

  # --- 3. Backend (same as packaging/rpm/configure.sh) -----------------------------
  echo "Installing the Raven backend..."
  install_backend
  raven_exec "flask raven generate-config"

  # raven-tak-helper runs as tak: a root-owned copy, taken from the package's
  # wheel or the checkout's checked commit, never from the raven-writable
  # venv or working tree (nor from a path the app's Python names).
  local helper_src off=0
  offline && off=1
  helper_src=$(mktemp)
  if ! tak_helper_from_package "$APP_USER" "$APP_HOME" "$PKGDATA" "$off" "$helper_src" || ! [ -s "$helper_src" ]; then
    rm -f "$helper_src"
    echo "Could not take raven_tak_helper.py from the package's Raven build (above); is this Raven build too old for TAK Server mode?" >&2
    exit 1
  fi
  tak_helper_install "$helper_src" \
    || { rm -f "$helper_src"; echo "This Raven build is too old for TAK Server mode." >&2; exit 1; }
  rm -f "$helper_src"

  # --- 4. Database: a raven role + database in TAK's cluster ---------------
  local db_uri
  if [ "$local_db" = 1 ]; then
    echo "Setting up the Raven database in TAK's PostgreSQL ($PG_SERVICE)..."
    db_uri=$(setup_database)
  else
    db_uri="$RAVEN_DATABASE_URI"
  fi
  ih_config_set "$DATA_DIR/config.yml" "SQLALCHEMY_DATABASE_URI=$db_uri"

  # --- 5. Answers and TAK mode into config.yml ---------------------------
  apply_answers

  local host_ip public_host
  host_ip=$(hostname -I 2>/dev/null | awk '{print $1}')
  [ -n "$host_ip" ] || host_ip=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{print $7; exit}')
  public_host="${RAVEN_DOMAIN:-$host_ip}"
  if is_true "$RAVEN_TAK_LOGIN_ENABLE"; then RAVEN_TAK_LOGIN_ENABLE=True; else RAVEN_TAK_LOGIN_ENABLE=False; fi
  export RAVEN_TAK_LOGIN_ENABLE
  tak_write_mode_config "$DATA_DIR/config.yml" "$DATA_DIR" "$public_host"
  ih_config_set "$DATA_DIR/config.yml" "RAVEN_UI_PORT=$ui_port"

  # --- 6. Certificates: raven-admin (API + CoT feed), the web UI's own -----
  setup_tak_certs

  # --- 7. mediamtx --------------------------------------------------------
  install_mediamtx "$public_host"

  # --- 8. nginx ----------------------------------------------------------
  echo "Configuring nginx..."
  configure_nginx "$ui_port"

  if is_true "$RAVEN_SELINUX_FIXUP" && command -v selinuxenabled >/dev/null 2>&1 && selinuxenabled; then
    echo "Applying SELinux settings..."
    selinux_apply "$ui_port"
  fi
  if is_true "$RAVEN_OPEN_FIREWALL"; then
    echo "Opening firewall ports..."
    # shellcheck disable=SC2046
    firewall_apply $(firewall_plan "$ui_port")
  fi

  if ! nginx -t >/dev/null 2>&1; then
    nginx -t || true
    echo "nginx rejected the configuration above; fix it and re-run c4raven-tak-setup." >&2
    exit 1
  fi
  systemctl enable nginx
  systemctl restart nginx

  if [ -n "$RAVEN_DOMAIN" ]; then
    run_certbot "$ui_port"
  fi

  # --- 9. Frontend -------------------------------------------------------
  install_frontend
  restorecon -RF "$WEBROOT" 2>/dev/null || true

  # --- 10. RabbitMQ ------------------------------------------------------
  echo "Configuring RabbitMQ..."
  ih_rabbitmq_setup "$PKGDATA/rabbitmq.conf"
  systemctl enable "$RABBIT_SERVICE"
  systemctl restart "$RABBIT_SERVICE"

  # --- 11. Services ------------------------------------------------------
  echo "Starting services..."
  write_env_file "$db_uri"
  write_unit_dropins "$local_db"

  systemctl daemon-reload
  systemctl enable raven-tak-helper.socket mediamtx raven cot_parser raven-tak-feed
  ih_own_logs "$DATA_DIR/logs" "$APP_USER"
  systemctl restart raven-tak-helper.socket
  # A running helper keeps the old code and passwords; the socket starts it again.
  systemctl stop raven-tak-helper.service 2>/dev/null || true
  systemctl restart mediamtx raven cot_parser raven-tak-feed

  echo "Waiting for the Raven server to come up..."
  local i
  for i in $(seq 1 150); do
    if curl -fsS -o /dev/null http://127.0.0.1:8081/api/health 2>/dev/null; then break; fi
    if [ "$i" -eq 150 ]; then
      echo "raven did not answer on 127.0.0.1:8081 after 5 minutes -- check $DATA_DIR/logs/raven.log"
    fi
    sleep 2
  done

  if [ "$local_db" = 1 ]; then
    check_migrations
  fi

  # --- 12. First web admin account ---------------------------------------
  # The server makes its default account either way; without a Raven admin it
  # is switched off, unless nobody at all could sign in then.
  local seeded=0 seed_out first_login seed_args=--disable-default
  if is_true "$RAVEN_ADMIN_CREATE" || ! is_true "$RAVEN_TAK_LOGIN_ENABLE"; then seed_args=""; fi
  seed_out=$(raven_exec "python '$PKGDATA/seed_admin.py' $seed_args") || seeded=$?
  printf '%s\n' "$seed_out"
  first_login=$(ih_first_login "$seed_out")
  if [ "$seeded" = 0 ] && [ -z "$first_login" ]; then seeded=skip; fi

  print_summary "$ui_port" "$public_host" "$seeded" "$first_login"
}

# ---------------------------------------------------------------------------
# Steps (only called from main)
# ---------------------------------------------------------------------------
run_as_app() {
  runuser -u "$APP_USER" -- bash -lc "$1"
}

psql_super() {
  ( cd /tmp && runuser -u postgres -- "$PG_BIN_DIR/psql" "$@" )
}

offline() {
  [ -d "$OFFLINE_DIR" ]
}

raven_exec() {
  if offline; then
    run_as_app "cd '$DATA_DIR' && $FLASK_ENV '$APP_HOME/venv/bin/'$1"
  else
    run_as_app "cd '$APP_HOME/c4raven-server' && $FLASK_ENV poetry run $1"
  fi
}

# KEEP IN STEP with the backend step of packaging/rpm/configure.sh.
install_backend() {
  if offline; then
    local pytag wheels new_venv pip
    pytag=$("$RAVEN_PYTHON" -c 'import sys; print("cp%d%d" % sys.version_info[:2])')
    wheels="$OFFLINE_DIR/wheelhouse"
    if [ ! -d "$wheels/$pytag" ]; then
      echo "This package bundles wheels for: $(cd "$wheels" && ls -d cp* | tr '\n' ' ') but $RAVEN_PYTHON is $pytag." >&2
      exit 1
    fi
    new_venv="$APP_HOME/venvs/$(cat "$OFFLINE_DIR/VERSION")-$(date +%Y%m%d%H%M%S)"
    run_as_app "mkdir -p '$APP_HOME/venvs' && '$RAVEN_PYTHON' -m venv '$new_venv'"
    pip="PIP_CONFIG_FILE=/dev/null PIP_DISABLE_PIP_VERSION_CHECK=1 '$new_venv/bin/pip' install --quiet --no-index"
    run_as_app "$pip --find-links '$wheels/$pytag' --find-links '$wheels/common' -r '$OFFLINE_DIR/requirements.txt'"
    run_as_app "$pip --no-deps '$wheels'/common/raven-*.whl"
    ln -sfn "$new_venv" "$APP_HOME/venv.new"
    chown -h "$APP_USER:$APP_USER" "$APP_HOME/venv.new"
    mv -T "$APP_HOME/venv.new" "$APP_HOME/venv"
    return 0
  fi
  cd /   # poetry fails in a folder the app user can't read (/root, a 0700 home)
  if [ ! -d "$APP_HOME/c4raven-server" ]; then
    run_as_app "git clone https://github.com/C4-Raven/c4raven-server.git '$APP_HOME/c4raven-server'"
  fi
  if [ -f "$PKGDATA/SERVER_SHA" ]; then
    local sha
    sha=$(cat "$PKGDATA/SERVER_SHA")
    run_as_app "cd '$APP_HOME/c4raven-server' && git checkout -- raven/__init__.py 2>/dev/null; git fetch origin && git checkout '$sha'"
  fi
  if ! run_as_app "test -x '$APP_HOME/.local/bin/poetry'"; then
    ih_retry ih_poetry_install run_as_app "$(command -v "$RAVEN_PYTHON")" "$PKGDATA/lib/poetry-requirements.txt"
  fi
  run_as_app "poetry config virtualenvs.in-project true"
  run_as_app "cd '$APP_HOME/c4raven-server' && poetry env use '$(command -v "$RAVEN_PYTHON")'"
  run_as_app "cd '$APP_HOME/c4raven-server' && poetry install"
}

# The saved database URI from an earlier run (config.yml, then the env file).
saved_db_uris() {
  sed -n 's/^SQLALCHEMY_DATABASE_URI: *//p' "$DATA_DIR/config.yml" 2>/dev/null | tr -d "'\"" || true
  sed -n 's/^SQLALCHEMY_DATABASE_URI=//p' "$APP_HOME/.raven-secrets.env" 2>/dev/null || true
}

# 0 when an SQLAlchemy URI logs in (psql understands it without the driver).
db_uri_works() {
  local u="${1/postgresql+psycopg:/postgresql:}" psql=psql
  [ -n "${PG_BIN_DIR:-}" ] && psql="$PG_BIN_DIR/psql"
  command -v "$psql" >/dev/null 2>&1 || return 1
  PGCONNECT_TIMEOUT=5 "$psql" "$u" -XtAc 'SELECT 1' >/dev/null 2>&1
}

# Prints the SQLAlchemy URI. Creates only the raven role and database; TAK's
# pg_hba.conf gets one 'raven' line (tak_pg_hba_ensure) only if a password
# login over 127.0.0.1 does not already work.
setup_database() {
  local pw port
  local -a uris=()
  mapfile -t uris < <(saved_db_uris)
  # The lib's psql calls are plain `psql`; PGDG's is not on PATH.
  PATH="$PG_BIN_DIR:$PATH"
  port=$(psql_super -XtAc 'SHOW port' | tr -d '[:space:]')
  case "$port" in ''|*[!0-9]*) echo "Could not read TAK's PostgreSQL port." >&2; return 1 ;; esac
  export RAVEN_PG_PORT="$port" IH_DB_PORT="$port"
  pw=$(ih_db_ensure_role psql_super "$DB_NAME" ${uris[@]+"${uris[@]}"})
  [ -n "$pw" ] || { echo "Could not create the '$DB_NAME' database role." >&2; return 1; }
  ih_ensure_db psql_super "$DB_NAME" >&2
  psql_super -qc "GRANT ALL PRIVILEGES ON DATABASE \"$DB_NAME\" TO $DB_NAME;" >&2
  psql_super -d "$DB_NAME" -qc "ALTER DATABASE \"$DB_NAME\" OWNER TO $DB_NAME;" >&2 || true
  psql_super -d "$DB_NAME" -qc "GRANT ALL ON SCHEMA public TO $DB_NAME;" >&2
  tak_pg_hba_ensure "$DB_NAME" "$pw" "$port" >&2 \
    || { echo "The '$DB_NAME' role cannot log in over 127.0.0.1 (check TAK's pg_hba.conf)." >&2; return 1; }
  printf '%s' "postgresql+psycopg://$DB_NAME:$pw@127.0.0.1:$port/$DB_NAME"
}

apply_answers() {
  local conf="$DATA_DIR/config.yml" b
  if is_true "$RAVEN_TURNSTILE_ENABLE"; then
    if [ -z "$RAVEN_TURNSTILE_SITE_KEY" ] || [ -z "$RAVEN_TURNSTILE_SECRET_KEY" ]; then
      echo "Turnstile is enabled but its keys are empty -- skipping." >&2
    else
      ih_config_set "$conf" RAVEN_TURNSTILE_ENABLE=True \
        "RAVEN_TURNSTILE_SITE_KEY=$RAVEN_TURNSTILE_SITE_KEY" \
        "RAVEN_TURNSTILE_SECRET_KEY=$RAVEN_TURNSTILE_SECRET_KEY"
      if [ -f "$CONF_FILE" ]; then
        sed -i 's/^[[:space:]]*RAVEN_TURNSTILE_SECRET_KEY=.*/RAVEN_TURNSTILE_SECRET_KEY=   # consumed; now stored in config.yml/' "$CONF_FILE"
      fi
    fi
  fi
  if is_true "$RAVEN_MAP_ENABLE"; then b=True; else b=False; fi
  ih_config_set "$conf" "RAVEN_MAP_ENABLE=$b"
  if is_true "$RAVEN_ENABLE_MESHTASTIC"; then b=True; else b=False; fi
  ih_config_set "$conf" "RAVEN_ENABLE_MESHTASTIC=$b"
}

# raven-admin (made once, then kept), its TAK groups, and the passwords file
# raven-tak-helper needs to make and revoke EUD certificates later. The web
# UI and mediamtx use Raven's own self-signed certificate (as install-tak.sh).
setup_tak_certs() {
  local first=0
  if ! tak_cert_password; then
    echo "Raven needs TAK's CA password to make its certificate (and, later, device certificates)." >&2
    echo "Set RAVEN_TAK_CA_PASSWORD (and RAVEN_TAK_CERT_PASSWORD if different) in $CONF_FILE and re-run c4raven-tak-setup." >&2
    exit 1
  fi
  [ -s "$DATA_DIR/tak/raven-admin.pem" ] || first=1
  tak_make_raven_admin_cert "$DATA_DIR/tak" "$APP_USER" \
    || { echo "Could not set up the raven-admin certificate (see above). Set RAVEN_TAK_ADMIN_NAME in $CONF_FILE to use an existing TAK admin certificate." >&2; exit 1; }
  if [ "$first" = 1 ]; then
    tak_raven_admin_groups \
      || echo "  (could not set raven-admin's TAK groups; the CoT feed may see less. Re-run with RAVEN_TAK_FEED_GROUPS.)" >&2
  fi
  tak_helper_env \
    || echo "WARNING: raven-tak-helper has no passwords file; making EUD certificates from the web UI will fail." >&2

  tak_web_cert "$DATA_DIR/tak" "$APP_USER" "${RAVEN_DOMAIN:-}" \
    "$DATA_DIR/ca/certs/raven/raven.pem" "$DATA_DIR/ca/certs/raven/raven.nopass.key" \
    || { echo "Could not create the web UI's certificate (see above)." >&2; exit 1; }
}

# KEEP IN STEP with the mediamtx step of packaging/rpm/configure.sh.
install_mediamtx() {
  local public_host="$1" arch tarball yml="$DATA_DIR/mediamtx/mediamtx.yml"
  echo "Installing mediamtx..."
  run_as_app "mkdir -p '$DATA_DIR/mediamtx/recordings'"
  case "$(uname -m)" in
    x86_64) arch=amd64 ;;
    aarch64|arm64) arch=arm64 ;;
    *) echo "Unsupported architecture $(uname -m)." >&2; exit 1 ;;
  esac
  if offline; then
    tarball=$(ls "$OFFLINE_DIR"/mediamtx/mediamtx_*_linux_"$arch".tar.gz 2>/dev/null | head -1 || true)
    [ -n "$tarball" ] || { echo "The offline payload has no mediamtx for linux_$arch." >&2; exit 1; }
    run_as_app "tar -xzf '$tarball' -C '$DATA_DIR/mediamtx' mediamtx LICENSE"
  elif [ ! -f "$DATA_DIR/mediamtx/mediamtx" ]; then
    ih_retry run_as_app "curl -fsSL 'https://github.com/bluenviron/mediamtx/releases/download/v1.13.0/mediamtx_v1.13.0_linux_$arch.tar.gz' -o '$DATA_DIR/mediamtx/mediamtx.tar.gz'"
    local want
    want=$(ih_mediamtx_sha256 "$arch" 2>/dev/null || true)
    if [ -n "$want" ] && ! echo "$want  $DATA_DIR/mediamtx/mediamtx.tar.gz" | sha256sum -c --quiet - >/dev/null 2>&1; then
      rm -f "$DATA_DIR/mediamtx/mediamtx.tar.gz"
      echo "The downloaded mediamtx does not match its pinned checksum; refusing it." >&2
      exit 1
    fi
    run_as_app "cd '$DATA_DIR/mediamtx' && tar -xf mediamtx.tar.gz && rm -f mediamtx.tar.gz"
  fi
  # The template has its paths filled in at build time; the public host and
  # the webhook token are this machine's.
  install -o "$APP_USER" -g "$APP_USER" -m 644 "$PKGDATA/mediamtx.yml" "$yml"
  ih_mediamtx_fill "$yml" "$DATA_DIR" "$SERVER_CERT" "$SERVER_KEY" \
    "$public_host" "$DATA_DIR/config.yml"
}

configure_nginx() {
  local ui_port="$1" name="${RAVEN_DOMAIN:-_}"
  mkdir -p "$NGINX_SITES_DIR" "$NGINX_STREAMS_DIR"
  [ -f /etc/nginx/proxy_params ] || install -m 644 "$PKGDATA/proxy_params" /etc/nginx/proxy_params
  if ! grep -qE '^[[:space:]]*stream[[:space:]]*\{' "$NGINX_CONF"; then
    printf '\n# Added by c4raven-tak\nstream {\n        include %s/*.conf;\n}\n' "$NGINX_STREAMS_DIR" >> "$NGINX_CONF"
  elif ! grep -qF "$NGINX_STREAMS_DIR/" "$NGINX_CONF"; then
    echo "WARNING: $NGINX_CONF has a stream{} block without $NGINX_STREAMS_DIR/*.conf; RTSPS/RTMPS will not be served." >&2
  fi
  # EL's stock port-80 default server (see packaging/rpm/configure.sh).
  local rc=0
  "$RAVEN_PYTHON" "$PKGDATA/nginx_default_server.py" --disable "$NGINX_CONF" --backup-suffix .c4raven.bak || rc=$?
  if [ "$rc" = 0 ] && ! nginx -t >/dev/null 2>&1; then
    cp -a "$NGINX_CONF.c4raven.bak" "$NGINX_CONF"
    rm -f "$NGINX_CONF.c4raven.bak"
  fi

  local dst="$NGINX_SITES_DIR/$NGINX_SITE.conf"
  if [ -f "$dst" ] && grep -q "managed by Certbot" "$dst"; then
    echo "Leaving $dst alone (modified by certbot); the new template is $PKGDATA/nginx_configs/$NGINX_SITE"
  else
    render_ui_site "$PKGDATA/nginx_configs/$NGINX_SITE" "$ui_port" "$name" "$dst"
    chmod 644 "$dst"
  fi
  # Port 80 only for a domain: Let's Encrypt's challenge and the redirect.
  if [ -n "$RAVEN_DOMAIN" ]; then
    if [ ! -f "$NGINX_SITES_DIR/raven_tak_http.conf" ] || ! grep -q "managed by Certbot" "$NGINX_SITES_DIR/raven_tak_http.conf"; then
      render_ui_site "$PKGDATA/nginx_configs/raven_tak_http" "$ui_port" "$name" "$NGINX_SITES_DIR/raven_tak_http.conf"
      chmod 644 "$NGINX_SITES_DIR/raven_tak_http.conf"
    fi
  else
    rm -f "$NGINX_SITES_DIR/raven_tak_http.conf"
  fi
  install -m 644 "$PKGDATA/nginx_configs/mediamtx" "$NGINX_STREAMS_DIR/mediamtx.conf"
  if is_true "$RAVEN_ENABLE_MESHTASTIC"; then
    install -m 644 "$PKGDATA/nginx_configs/rabbitmq" "$NGINX_STREAMS_DIR/rabbitmq.conf"
  else
    rm -f "$NGINX_STREAMS_DIR/rabbitmq.conf"
  fi
  install -d -m 755 /var/www /var/www/html
  install -d -o "$APP_USER" -g "$APP_USER" -m 755 "$WEBROOT"
}

firewall_apply() {
  if ! command -v firewall-cmd >/dev/null 2>&1 || ! systemctl is-active --quiet firewalld 2>/dev/null; then
    echo "  firewalld is not running; nothing opened. If you run a firewall, open: $*"
    return 0
  fi
  local p failed="" fw_want=("$@") ok_ports=()
  # lib/distro.sh's record: a port opened before and closed since by an admin
  # is not reopened. main() starts the record on the first run.
  if declare -F firewall_select >/dev/null; then
    mapfile -t fw_want < <(firewall_select _fw_firewalld_open "$@")
  fi
  for p in "${fw_want[@]}"; do
    firewall-cmd --permanent --add-port="$p" >/dev/null 2>&1 || failed="$failed $p"
  done
  [ "${#fw_want[@]}" = 0 ] || firewall-cmd --reload >/dev/null 2>&1 || true
  [ -z "$failed" ] || echo "  could not open:$failed -- open them by hand." >&2
  if declare -F firewall_record >/dev/null; then
    for p in "$@"; do
      case " $failed " in *" $p "*) ;; *) ok_ports+=("$p") ;; esac
    done
    firewall_record "${ok_ports[@]}"
  fi
}

semanage_port() {
  local type="$1" p="$2"
  semanage port -a -t "$type" -p tcp "$p" 2>/dev/null \
    || semanage port -m -t "$type" -p tcp "$p" 2>/dev/null \
    || echo "  (could not label tcp/$p as $type -- check 'semanage port -l | grep -w $p')"
}

# nginx (httpd_t) must reach Raven's loopback services. Default: the
# httpd_can_network_connect boolean (docs/tak-server-mode.md). With
# RAVEN_SELINUX_NETWORK_CONNECT=false, the raven-tak module instead, which
# allows that for Raven's own ports only (falls back to the boolean if it
# does not load). TAK's takserver-policy module is never touched and TAK's
# ports keep their labels.
selinux_apply() {
  local ui="$1" p
  command -v semanage >/dev/null 2>&1 || { echo "  semanage not found (policycoreutils-python-utils); SELinux left alone." >&2; return 0; }
  if ! is_true "$RAVEN_SELINUX_NETWORK_CONNECT" && semodule -i "$PKGDATA/selinux/raven-tak.cil" 2>/dev/null; then
    for p in $BACKEND_PORTS; do semanage_port raven_tak_port_t "$p"; done
  else
    is_true "$RAVEN_SELINUX_NETWORK_CONNECT" \
      || echo "  could not load the raven-tak SELinux module; using httpd_can_network_connect instead." >&2
    setsebool -P httpd_can_network_connect 1 || true
  fi
  for p in $(selinux_http_ports "$ui"); do semanage_port http_port_t "$p"; done
  # nginx and mediamtx read the web UI's TLS pair from Raven's own CA folder.
  semanage fcontext -a -t cert_t "$DATA_DIR/ca(/.*)?" 2>/dev/null \
    || semanage fcontext -m -t cert_t "$DATA_DIR/ca(/.*)?" 2>/dev/null || true
  semanage fcontext -a -t httpd_sys_content_t "$WEBROOT(/.*)?" 2>/dev/null \
    || semanage fcontext -m -t httpd_sys_content_t "$WEBROOT(/.*)?" 2>/dev/null || true
  # systemd opens the services' log file and may not write /opt's usr_t.
  semanage fcontext -a -t var_log_t "$DATA_DIR/logs(/.*)?" 2>/dev/null \
    || semanage fcontext -m -t var_log_t "$DATA_DIR/logs(/.*)?" 2>/dev/null || true
  restorecon -RF "$DATA_DIR/ca" "$DATA_DIR/logs" "$WEBROOT" 2>/dev/null || true
}

run_certbot() {
  local ui_port="$1" redirect=""
  # The HTTP->HTTPS redirect only makes sense when the UI is on 443.
  [ "$ui_port" = 443 ] && redirect="--redirect"
  if ! command -v certbot >/dev/null 2>&1; then
    echo "certbot is not installed (EPEL: dnf install certbot python3-certbot-nginx); the web UI keeps its TAK-signed certificate." >&2
    return 0
  fi
  echo "Requesting a Let's Encrypt certificate for ${RAVEN_DOMAIN}..."
  # shellcheck disable=SC2086
  certbot --nginx -d "$RAVEN_DOMAIN" --non-interactive --agree-tos \
    -m "${RAVEN_CERTBOT_EMAIL:-admin@${RAVEN_DOMAIN}}" $redirect \
    || echo "certbot failed -- check that ${RAVEN_DOMAIN} resolves to this server and port 80 is open, then run: sudo c4raven-tak-setup"
  systemctl enable --now certbot-renew.timer || true
}

# KEEP IN STEP with the frontend step of packaging/rpm/configure.sh.
install_frontend() {
  if offline; then
    echo "Deploying the bundled C4 Raven UI..."
    rsync -a --no-perms --no-owner --no-group --omit-dir-times --delete "$OFFLINE_DIR/ui/" "$WEBROOT/"
    chown -R "$APP_USER:$APP_USER" "$WEBROOT"
    return 0
  fi
  echo "Building and deploying the C4 Raven UI..."
  if [ ! -d "$APP_HOME/c4raven-ui" ]; then
    run_as_app "git clone https://github.com/C4-Raven/c4raven-ui.git '$APP_HOME/c4raven-ui'"
  fi
  if [ -f "$PKGDATA/UI_SHA" ]; then
    local sha
    sha=$(cat "$PKGDATA/UI_SHA")
    run_as_app "cd '$APP_HOME/c4raven-ui' && git checkout -- src/_versions.ts 2>/dev/null; git fetch origin && git checkout '$sha'"
  fi
  if ! command -v node >/dev/null 2>&1 || ! node -e '
      const [a, b] = process.versions.node.split(".").map(Number);
      process.exit((a === 20 && b >= 19) || (a === 22 && b >= 12) || a >= 23 ? 0 : 1);'; then
    echo "Node.js 20.19+ is needed to build the UI. EL9: dnf module reset nodejs && dnf module enable nodejs:22 && dnf install nodejs npm; then c4raven-tak-setup" >&2
    exit 1
  fi
  local corepack
  corepack=$(command -v corepack 2>/dev/null || true)
  if [ -z "$corepack" ]; then
    command -v npm >/dev/null 2>&1 || { echo "npm is needed to install corepack: dnf install npm, then c4raven-tak-setup" >&2; exit 1; }
    npm install -g corepack
    corepack="$(npm prefix -g)/bin/corepack"
  fi
  run_as_app "cd '$APP_HOME/c4raven-ui' && COREPACK_ENABLE_DOWNLOAD_PROMPT=0 '$corepack' yarn install --immutable"
  run_as_app "cd '$APP_HOME/c4raven-ui' && COREPACK_ENABLE_DOWNLOAD_PROMPT=0 '$corepack' yarn build"
  rsync -a --no-perms --no-owner --no-group --omit-dir-times --delete "$APP_HOME/c4raven-ui/dist/" "$WEBROOT/"
  chown -R "$APP_USER:$APP_USER" "$WEBROOT"
}

write_env_file() {
  local db_uri="$1" envf="$APP_HOME/.raven-secrets.env"
  [ -f "$envf" ] || install -o "$APP_USER" -g "$APP_USER" -m 600 /dev/null "$envf"
  ensure_env "$envf" RAVEN_DATA_FOLDER "$DATA_DIR"
  ensure_env "$envf" SQLALCHEMY_DATABASE_URI "$db_uri"
  grep -q '^RAVEN_RABBITMQ_USERNAME=' "$envf" || ensure_env "$envf" RAVEN_RABBITMQ_USERNAME guest
  grep -q '^RAVEN_RABBITMQ_PASSWORD=' "$envf" || ensure_env "$envf" RAVEN_RABBITMQ_PASSWORD guest
  ensure_env "$envf" RAVEN_FEDHUB_ENABLE False
  ensure_env "$envf" RAVEN_MEDIAMTX_ENABLE True
  ensure_env "$envf" RAVEN_TAK_SERVER_MODE True
  chown "$APP_USER:$APP_USER" "$envf"
  chmod 600 "$envf"
}

write_unit_dropins() {
  local local_db="$1" d=/etc/systemd/system/raven.service.d
  # Start after TAK's PostgreSQL on boot (its unit is postgresql-NN).
  if [ "$local_db" = 1 ]; then
    install -d -m 755 "$d"
    printf '[Unit]\nWants=%s.service\nAfter=%s.service\n' "$PG_SERVICE" "$PG_SERVICE" > "$d/10-tak-postgres.conf"
  else
    rm -f "$d/10-tak-postgres.conf"
  fi
  # TAK somewhere other than /opt/tak: point the helper there.
  d=/etc/systemd/system/raven-tak-helper.service.d
  if [ "$TAK_HOME" != /opt/tak ]; then
    install -d -m 755 "$d"
    printf '[Service]\nEnvironment=RAVEN_TAK_HOME=%s\nWorkingDirectory=%s/certs\nReadWritePaths=%s/certs\n' \
      "$TAK_HOME" "$TAK_HOME" "$TAK_HOME" > "$d/20-tak-home.conf"
  else
    rm -f "$d/20-tak-home.conf"
  fi
}

check_migrations() {
  local db_revs code_heads
  db_revs=$(psql_super -d "$DB_NAME" -XtAc 'SELECT version_num FROM alembic_version' 2>/dev/null || true)
  code_heads=$(ih_heads_py | raven_exec "python -" 2>/dev/null || true)
  if [ -z "$code_heads" ]; then
    echo "warning: could not read the code's migration heads; database is at: ${db_revs:-nothing}" >&2
  elif ih_heads_match "$db_revs" "$code_heads"; then
    echo "Database migrations are at head."
  else
    echo "ERROR: the database did not migrate to the current schema; see $DATA_DIR/logs/raven.log." >&2
    ih_print_recovery "sudo c4raven-tak-setup"
    exit 1
  fi
}

print_summary() {
  local ui_port="$1" host="$2" seeded="$3" first_login="$4" url
  url="https://$host"
  [ "$ui_port" = 443 ] || url="$url:$ui_port"
  echo
  echo "Setup complete. Raven is running on top of TAK Server ${TAK_VERSION:-}."
  echo "Web UI: $url"
  case "$seeded" in
    0) echo "$first_login" ;;
    3) echo "Existing Raven accounts were left untouched." ;;
    skip) echo "The default Raven admin account is switched off. TAK admins sign in with their TAK accounts." ;;
    *) echo "Could not check the administrator account (seed_admin.py exit $seeded); re-run c4raven-tak-setup once raven is up." ;;
  esac
  echo "TAK Server was not restarted or reconfigured. EUDs keep connecting to TAK."
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
