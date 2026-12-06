#!/bin/bash
# C4 Raven on TAK Server -- one-command installer.
#
#   curl -fsSL https://raw.githubusercontent.com/C4-Raven/c4raven-server-setup/master/install-tak.sh | bash
#
# For a machine that already runs a TAK.gov TAK Server (5.x, .deb or .rpm
# install). Installs the Raven web UI and Raven's extra functions beside it
# and works through TAK's own interfaces (docs/tak-server-mode.md): TAK's
# users, groups, certificates, CoreConfig, missions and data packages stay
# TAK's. TAK Server itself is never stopped, restarted or reconfigured, and
# its database (martidb) is never touched.
#
# What it does, in the same style and with the same questions as install.sh:
#   * stops before changing anything if there is no TAK Server here
#   * finds an earlier Raven install and offers to convert it in place
#     (database, uploads and settings kept; eud_handler* stopped, TAK serves
#     the devices)
#   * web UI on HTTPS port 443 if free, else 9443 (asked); checks every port
#     Raven uses and never takes one of TAK's
#   * Raven's own 'raven' role and database in TAK's PostgreSQL (one pg_hba
#     line for it only if TAK's rules would refuse it)
#   * a 'raven-admin' client certificate made with TAK's own makeCert.sh and
#     made a TAK admin with UserManager.jar, as user tak
#   * the raven-tak-feed (CoT bridge) and raven-tak-helper (certificate
#     helper, runs as tak) units; no eud_handler units
#
# Run as your own sudo-capable user, NOT as root and NOT as `raven`.
# Remove it again with uninstall-tak.sh (Raven only).
#
# Safe to re-run: every step checks for existing state before creating it.
set -euo pipefail

APP_USER="raven"
DB_NAME="raven"
WEBROOT="/var/www/html/raven"

# Fresh temp dir (see install.sh: the libs fetched here are sourced into this
# sudo-capable shell, so the directory must not be predictable).
INSTALLER_DIR=$(mktemp -d -t raven_installer.XXXXXXXX)
cd "$INSTALLER_DIR"

REPO_RAW="${REPO_RAW:-https://raw.githubusercontent.com/C4-Raven/c4raven-server-setup/master}"
CURL_RETRY="--retry 5 --retry-delay 3 --retry-connrefused"
fetch() {
  # shellcheck disable=SC2086
  curl -fsSL $CURL_RETRY "$@"
}

fetch "$REPO_RAW/lib/colors.sh" -o "$INSTALLER_DIR/colors.sh"
# shellcheck source=/dev/null
. "$INSTALLER_DIR/colors.sh"
fetch "$REPO_RAW/lib/distro.sh" -o "$INSTALLER_DIR/distro.sh"
# shellcheck source=lib/distro.sh
. "$INSTALLER_DIR/distro.sh"
fetch "$REPO_RAW/lib/installer.sh" -o "$INSTALLER_DIR/installer.sh"
# shellcheck source=lib/installer.sh
. "$INSTALLER_DIR/installer.sh"
# Poetry and its dependencies, each wheel pinned by sha256 (ih_poetry_install).
fetch "$REPO_RAW/lib/poetry-requirements.txt" -o "$INSTALLER_DIR/poetry-requirements.txt"
fetch "$REPO_RAW/lib/tak.sh" -o "$INSTALLER_DIR/tak.sh"
# Reads raven_tak_helper.py from the checkout's commit, checked against GitHub.
fetch "$REPO_RAW/lib/git_verified_blob.py" -o "$INSTALLER_DIR/git_verified_blob.py"
# shellcheck source=lib/tak.sh
. "$INSTALLER_DIR/tak.sh"

# A captive portal answering 200 with HTML would leave us half-defined; check
# the whole surface before touching anything (as install.sh does).
for _fn in detect_distro distro_supported pkg_refresh pkg_install pkg_install_optional \
           stack_packages stack_packages_optional setup_extra_repos pg_init node_install node_ok \
           firewall_open firewall_record_start selinux_fixup selinux_label_like_opt selinux_fix_webroot selinux_fix_certs selinux_fix_logs \
           nginx_site_file nginx_stream_file nginx_stream_include nginx_enable_site nginx_enable_stream \
           nginx_remove_site nginx_disable_default_site \
           ih_retry ih_require_systemd ih_clone_repo ih_remote_tip ih_verified_checkout_file ih_poetry_install ih_python_check ih_uri_password ih_uri_user ih_answers_set \
           ih_heads_match ih_heads_py ih_own_logs ih_print_recovery ih_ensure_db \
           ih_config_set ih_db_ensure_role ih_mediamtx_sha256 ih_mediamtx_fill ih_rabbitmq_setup \
           tak_detect raven_detect_existing tak_pick_ui_port tak_check_raven_ports tak_is_tak_port \
           tak_port_listening tak_cert_password tak_make_raven_admin_cert tak_raven_admin_groups \
           tak_pg_detect tak_pg_hba_ensure tak_write_mode_config tak_render_unit tak_helper_install \
           tak_helper_env tak_selinux_fixup raven_convert_existing_to_tak_mode tak_revoke_help; do
  command -v "$_fn" >/dev/null 2>&1 || {
    echo "${RED}The installer's libraries did not load correctly ($_fn is missing) -- aborting before anything on this system is changed.${NC}"
    exit 1
  }
done
unset _fn

detect_distro
if ! distro_supported; then
  read -rp "${YELLOW}This installer is written for Ubuntu/Debian and Rocky/Alma/RHEL 9, but this system is $DISTRO_NAME ${DISTRO_VERSION_ID}. Continue anyway? [y/N] ${NC}" confirm < /dev/tty
  [[ "$confirm" =~ ^[yY]([eE][sS])?$ ]] || exit 1
fi
# The backend needs Python 3.11.5+; stop here, before anything is installed.
ih_python_check "$PYTHON_BIN" || exit 1

EL_REPOS_SCRIPT=""
if [ "$DISTRO_FAMILY" = rhel ]; then
  if curl -fsSL "$REPO_RAW/packaging/rpm/c4raven-el9-repos.sh" -o "$INSTALLER_DIR/c4raven-el9-repos.sh"; then
    EL_REPOS_SCRIPT="$INSTALLER_DIR/c4raven-el9-repos.sh"
  else
    echo "${RED}Could not fetch packaging/rpm/c4raven-el9-repos.sh.${NC}"
    echo "${YELLOW}Falling back to lib/distro.sh's built-in repository setup (EPEL, CRB, RabbitMQ).${NC}"
  fi
fi

if [ "$(whoami)" == "root" ]; then
  echo "${RED}Don't run this as root -- run it as your own sudo-capable user. It creates and uses a dedicated '$APP_USER' account itself.${NC}"
  exit 1
fi
if [ "$(whoami)" == "$APP_USER" ]; then
  echo "${RED}Don't run this as '$APP_USER' directly -- run it as your own sudo-capable user instead.${NC}"
  exit 1
fi
if ! ih_require_systemd; then
  echo "${RED}Nothing on this system has been changed.${NC}"
  exit 1
fi

# ---------------------------------------------------------------------------
# Progress + failure reporting (as install.sh)
# ---------------------------------------------------------------------------
CURRENT_STEP="preflight"
FAIL_LINE=""
step() {
  CURRENT_STEP="$1"
  echo "${GREEN}$1...${NC}"
}
on_exit() {
  local rc=$?
  if [ "$rc" -ne 0 ]; then
    echo
    echo "${RED}The install stopped while: ${CURRENT_STEP} (exit $rc${FAIL_LINE:+, install-tak.sh line $FAIL_LINE}).${NC}"
    echo "${YELLOW}TAK Server itself was not changed.${NC}"
    case "$REPO_RAW" in
      file://*) ih_print_recovery "cd ~ && REPO_RAW=$REPO_RAW bash ${REPO_RAW#file://}/install-tak.sh" ;;
      *)        ih_print_recovery "curl -fsSL $REPO_RAW/install-tak.sh | bash" ;;
    esac
  fi
  rm -rf "$INSTALLER_DIR"
}
trap 'FAIL_LINE=$LINENO' ERR
trap on_exit EXIT

ask_yn() {
  # ask_yn "question" [ENV_VAR] -> 0 yes, 1 no; ENV_VAR (if set) answers it.
  local reply var="${2:-}"
  if [ -n "$var" ] && [ -n "${!var+x}" ]; then
    case "${!var}" in
      [yY]|[yY][eE][sS]|[tT][rR][uU][eE]|1) return 0 ;;
      *) return 1 ;;
    esac
  fi
  while true; do
    # `if ask_yn` turns set -e off in here: without the exit, a terminal that
    # has gone away would make this loop forever.
    read -rp "${GREEN}$1${NC} [y/n] " reply < /dev/tty \
      || { echo "${RED}No answer: the terminal closed. Run this again.${NC}" >&2; exit 1; }
    case "$reply" in
      [yY]|[yY][eE][sS]) return 0 ;;
      [nN]|[nN][oO]) return 1 ;;
      *) echo "${RED}Please answer y or n.${NC}" ;;
    esac
  done
}

run_as_app() {
  sudo -u "$APP_USER" -H bash -lc "cd ~ && $1"
}
run_as_pg() {
  sudo su postgres -c "cd ~ && $1"
}

# answer KEY -- KEY's value from a previous run's .install-answers (or empty)
answer() {
  sudo test -f "$ANSWERS_FILE" || return 0
  sudo sed -n "s/^$1=//p" "$ANSWERS_FILE" | tail -n 1
}
has_answer() {
  sudo test -f "$ANSWERS_FILE" && sudo grep -q "^$1=" "$ANSWERS_FILE"
}

# ---------------------------------------------------------------------------
# TAK Server
# ---------------------------------------------------------------------------
step "Looking for TAK Server"
if ! tak_detect; then
  echo "${RED}No TAK Server was found on this machine (no takserver package and no ${RAVEN_TAK_HOME:-/opt/tak}/CoreConfig.xml).${NC}"
  echo "${YELLOW}This installer puts Raven on top of an existing TAK.gov TAK Server. Install TAK Server first, or use install.sh for Raven on its own. Nothing has been changed.${NC}"
  exit 1
fi
if [ "$TAK_PKG" = docker ]; then
  echo "${RED}TAK Server runs here as the Docker release (container $TAK_CONTAINER).${NC}"
  echo "${YELLOW}Use the c4raven-tak Docker image (docker-compose.tak.yml) next to it instead of this script. Nothing has been changed.${NC}"
  exit 1
fi
if ! id "$TAK_USER" &>/dev/null; then
  echo "${RED}TAK Server is in $TAK_HOME but there is no '$TAK_USER' user; Raven runs TAK's certificate tools as that user. Set TAK_USER=... and re-run. Nothing has been changed.${NC}"
  exit 1
fi
echo "${GREEN}TAK Server ${TAK_VERSION:-(version unknown)} in $TAK_HOME (${TAK_PKG} install, authentication: ${TAK_AUTH}).${NC}"
if [ "$TAK_SERVICE_ACTIVE" != yes ]; then
  echo "${YELLOW}takserver is not running right now. That's fine: Raven installs anyway and connects once TAK Server is up. This installer never starts it.${NC}"
fi

# ---------------------------------------------------------------------------
# An earlier Raven install
# ---------------------------------------------------------------------------
step "Looking for an existing Raven install"
CONVERT=0
EXISTING=0
if raven_detect_existing >/dev/null; then
  EXISTING=1
  case "$RAVEN_EXISTING_KIND" in
    deb|rpm)
      if [ "$RAVEN_EXISTING_PKG" = c4raven-tak ]; then
        echo "${RED}Raven on TAK Server is already installed here from the c4raven-tak package. Update it with the package, not this script. Nothing has been changed.${NC}"
      else
        echo "${RED}Raven was installed here from the $RAVEN_EXISTING_PKG package ($RAVEN_EXISTING_HOME).${NC}"
        echo "${YELLOW}Install the c4raven-tak package over it instead (it replaces $RAVEN_EXISTING_PKG and converts the install in place, keeping its database). Nothing has been changed.${NC}"
      fi
      exit 1
      ;;
  esac
  APP_HOME="$RAVEN_EXISTING_HOME"
  if [ "$RAVEN_EXISTING_TAK_MODE" = yes ]; then
    echo "${GREEN}Raven on TAK Server is already installed in $APP_HOME; updating that install.${NC}"
  else
    echo "${YELLOW}A Raven server is installed in $APP_HOME. It runs its own device ports (8089, 8443, 8446, ...), which belong to TAK Server here.${NC}"
    echo "Converting it keeps its database, uploads, video streams and settings, stops and disables eud_handler and eud_handler_ssl, and moves the web UI to its own port. Raven's own device users and certificates are no longer used: TAK Server's are."
    if ask_yn "Convert this Raven install to run on top of TAK Server?" RAVEN_TAK_CONVERT; then
      CONVERT=1
    else
      echo "${YELLOW}Leaving it as it is. Nothing has been changed.${NC}"
      exit 0
    fi
  fi
elif [ -n "${RAVEN_HOME:-}" ]; then
  APP_HOME="$RAVEN_HOME"
elif RAVEN_USER_HOME=$(getent passwd "$APP_USER" | cut -d: -f6) && [ -n "$RAVEN_USER_HOME" ]; then
  APP_HOME="$RAVEN_USER_HOME"
else
  APP_HOME="/crw/raven"
fi
DATA_DIR="$APP_HOME/data"
ANSWERS_FILE="$APP_HOME/.install-answers"
# No answers yet: a fresh install, so the firewall ports get opened (see
# firewall_open in lib/distro.sh), also by a finish-install.sh run if this
# one stops halfway. A re-run never reopens a port an admin closed.
sudo test -f "$ANSWERS_FILE" || firewall_record_start

# ---------------------------------------------------------------------------
# Ports: never one of TAK's
# ---------------------------------------------------------------------------
step "Checking ports"
PREV_UI_PORT=$(answer RAVEN_UI_PORT)
# A converted install's own nginx holds 443 until its sites are dropped.
[ "$CONVERT" = 1 ] && [ -z "$PREV_UI_PORT" ] && PREV_UI_PORT=443
UI_PORT=$(tak_pick_ui_port "$PREV_UI_PORT") || { echo "${RED}No usable port for the web UI (see above). Set RAVEN_UI_PORT=... and re-run. Nothing has been changed.${NC}"; exit 1; }
if [ "$EXISTING" = 1 ]; then
  tak_check_raven_ports own || exit 1
else
  tak_check_raven_ports || { echo "${RED}Nothing has been changed.${NC}"; exit 1; }
fi
# Port 80 only redirects to the UI port and answers Let's Encrypt; taken
# only when nothing else has it (a converted install's own nginx is ours).
HTTP_REDIRECT=0
if tak_is_tak_port 80; then
  :
elif [ "$EXISTING" = 1 ] || [ "$(answer RAVEN_HTTP_REDIRECT)" = 1 ] || ! tak_port_listening 80; then
  HTTP_REDIRECT=1
fi
echo "${GREEN}Web UI port: $UI_PORT.${NC}"
[ "$HTTP_REDIRECT" = 1 ] || echo "${YELLOW}Port 80 is in use by another program, so plain http:// is not redirected and Let's Encrypt cannot be used.${NC}"

# PostgreSQL: TAK's own cluster when it is here (always, for a .deb/.rpm TAK).
NEED_PG_PACKAGES=1
if tak_pg_detect; then
  NEED_PG_PACKAGES=0
  echo "${GREEN}Using the running PostgreSQL (port $RAVEN_PG_PORT) for Raven's own database; TAK's database is not touched.${NC}"
fi

# ---------------------------------------------------------------------------
# Packages
# ---------------------------------------------------------------------------
step "Installing system packages via ${PKG_MGR} (you may be prompted for your sudo password)"
ih_retry setup_extra_repos "$EL_REPOS_SCRIPT"
ih_retry pkg_refresh
PACKAGES=""
for pkg in $(stack_packages); do
  # TAK brought its own PostgreSQL (PGDG); a distro postgresql package next
  # to it would make a second cluster.
  case "$pkg" in
    postgresql|postgresql-postgis|postgresql-server|postgresql-contrib)
      [ "$NEED_PG_PACKAGES" = 1 ] || continue ;;
  esac
  PACKAGES="$PACKAGES $pkg"
done
# shellcheck disable=SC2086
ih_retry pkg_install $PACKAGES
for pkg in $(stack_packages_optional); do
  [ "$pkg" = postgis ] && [ "$NEED_PG_PACKAGES" = 0 ] && continue
  ih_retry -n 2 pkg_install_optional "$pkg" || \
    echo "${YELLOW}Could not install '$pkg' -- continuing without it.${NC}"
done
if ! node_ok; then
  step "Installing Node.js 22 (NodeSource)"
fi
ih_retry node_install
COREPACK=$(command -v corepack 2>/dev/null || true)
if [ -z "$COREPACK" ]; then
  command -v npm >/dev/null 2>&1 || ih_retry pkg_install npm
  ih_retry sudo npm install -g corepack
  COREPACK="$(sudo npm prefix -g)/bin/corepack"
fi

step "Setting up the dedicated '$APP_USER' account"
if ! id "$APP_USER" &>/dev/null; then
  sudo install -d -m 755 "$(dirname "$APP_HOME")"
  sudo useradd --system --create-home --home-dir "$APP_HOME" --shell /bin/bash "$APP_USER"
  sudo chmod 750 "$APP_HOME"
fi
run_as_app "mkdir -p '$DATA_DIR/logs'"

# ---------------------------------------------------------------------------
# Backend
# ---------------------------------------------------------------------------
step "Cloning and installing the Raven backend"
ih_clone_repo run_as_app https://github.com/C4-Raven/c4raven-server.git "$APP_HOME/c4raven-server"
if ! sudo test -x "$APP_HOME/.local/bin/poetry"; then
  ih_retry ih_poetry_install run_as_app "$PYTHON_BIN" "$INSTALLER_DIR/poetry-requirements.txt"
fi
run_as_app "poetry config virtualenvs.in-project true"
backend_venv_install() {
  if [ "$DISTRO_FAMILY" = rhel ]; then
    run_as_app "cd '$APP_HOME/c4raven-server' && poetry env use \$(command -v $PYTHON_BIN)"
  fi
  ih_retry run_as_app "cd '$APP_HOME/c4raven-server' && PYTHON_KEYRING_BACKEND=keyring.backends.null.Keyring poetry install"
}
backend_venv_install
FLASK_ENV="FLASK_APP=raven.app RAVEN_DATA_FOLDER='$DATA_DIR'"
if ! run_as_app "cd '$APP_HOME/c4raven-server' && $FLASK_ENV poetry run flask raven generate-config"; then
  echo "${YELLOW}The backend's Python environment does not load (an earlier install was probably interrupted); rebuilding it.${NC}"
  run_as_app "rm -rf '$APP_HOME/c4raven-server/.venv'"
  backend_venv_install
  run_as_app "cd '$APP_HOME/c4raven-server' && $FLASK_ENV poetry run flask raven generate-config"
fi
# raven-tak-helper runs as tak, from a root-owned copy: take it from the
# checkout's commit (checked against GitHub's main), never its working tree,
# which the raven account can change.
if ! sudo test -f "$APP_HOME/c4raven-server/raven/tak/helper/raven_tak_helper.py"; then
  echo "${RED}This Raven backend has no TAK Server support (raven/tak/helper/raven_tak_helper.py is missing); it is too old for this installer.${NC}"
  exit 1
fi
HELPER_SRC="$INSTALLER_DIR/raven_tak_helper.py"
if ! ih_verified_checkout_file "$APP_USER" "$APP_HOME/c4raven-server" "$(ih_remote_tip https://github.com/C4-Raven/c4raven-server.git main)" \
     raven/tak/helper/raven_tak_helper.py "$HELPER_SRC" "$INSTALLER_DIR/git_verified_blob.py"; then
  echo "${RED}Could not take raven_tak_helper.py from a commit of c4raven-server's main branch (see above). Bring $APP_HOME/c4raven-server up to date (git pull --ff-only as $APP_USER) and re-run.${NC}"
  exit 1
fi
CONFIG="$DATA_DIR/config.yml"
echo "${GREEN}Raven backend installed.${NC}"

if [ "$CONVERT" = 1 ]; then
  step "Converting the existing Raven install to TAK Server mode"
  raven_convert_existing_to_tak_mode "$APP_HOME" "$DATA_DIR"
fi

# ---------------------------------------------------------------------------
# PostgreSQL: a 'raven' role and database, nothing else
# ---------------------------------------------------------------------------
step "Setting up Raven's database"
if [ "$NEED_PG_PACKAGES" = 1 ]; then
  pg_init
  for _ in $(seq 30); do
    run_as_pg "pg_isready -q" 2>/dev/null && break
    sleep 1
  done
  tak_pg_detect || { echo "${RED}PostgreSQL did not come up.${NC}"; exit 1; }
fi
export IH_DB_PORT="$RAVEN_PG_PORT" IH_DB_TEST_DB="$DB_NAME"
pg_psql() { run_as_pg "psql -p $RAVEN_PG_PORT $(printf '%q ' "$@")"; }
OLD_URIS=(
  "$(sudo sed -n 's/^SQLALCHEMY_DATABASE_URI: *//p' "$CONFIG" 2>/dev/null | tr -d "'\"" || true)"
  "$(sudo cat "$APP_HOME/.raven-secrets.env" 2>/dev/null | sed -n 's/^SQLALCHEMY_DATABASE_URI=//p' | tr -d "'\"" || true)"
)
POSTGRESQL_PASSWORD=$(ih_db_ensure_role pg_psql "$DB_NAME" "${OLD_URIS[@]}")
[ -n "$POSTGRESQL_PASSWORD" ] || { echo "${RED}Could not create or recover the PostgreSQL role '$DB_NAME'.${NC}"; exit 1; }
ih_ensure_db pg_psql "$DB_NAME" || { echo "${RED}Could not create the '$DB_NAME' database as UTF8 (see above).${NC}"; exit 1; }
pg_psql -c "GRANT ALL PRIVILEGES ON DATABASE \"$DB_NAME\" TO $DB_NAME;" >/dev/null
pg_psql -d "$DB_NAME" -c "GRANT ALL ON SCHEMA public TO $DB_NAME;" >/dev/null
pg_psql -d "$DB_NAME" -c 'CREATE EXTENSION IF NOT EXISTS postgis' >/dev/null 2>&1 || \
  echo "${YELLOW}No postgis extension for this PostgreSQL -- continuing without it (nothing in Raven's schema needs it).${NC}"
if ! tak_pg_hba_ensure "$DB_NAME" "$POSTGRESQL_PASSWORD" "$RAVEN_PG_PORT"; then
  echo "${RED}Raven's role cannot log in to PostgreSQL on 127.0.0.1:$RAVEN_PG_PORT, even with its own pg_hba line. Check pg_hba.conf.${NC}"
  exit 1
fi
DB_URI="postgresql+psycopg://$DB_NAME:${POSTGRESQL_PASSWORD}@127.0.0.1:$RAVEN_PG_PORT/$DB_NAME"
ih_config_set "$CONFIG" "SQLALCHEMY_DATABASE_URI=$DB_URI"
echo "${GREEN}Database ready.${NC}"

# ---------------------------------------------------------------------------
# The usual Raven questions (as install.sh): Turnstile, domain, map, Meshtastic
# ---------------------------------------------------------------------------
TURNSTILE_ALREADY=$(sudo sed -n 's/^RAVEN_TURNSTILE_ENABLE: *//p' "$CONFIG" 2>/dev/null || true)
if [ -z "${RAVEN_TURNSTILE_ENABLE+x}" ] && [ "$TURNSTILE_ALREADY" = true ]; then
  echo "${GREEN}Cloudflare Turnstile is already enabled in config.yml; keeping its keys.${NC}"
elif ask_yn "Enable Cloudflare Turnstile (the human-verification checkbox) on the login page?" RAVEN_TURNSTILE_ENABLE; then
  TURNSTILE_SITE_KEY="${RAVEN_TURNSTILE_SITE_KEY:-}"
  TURNSTILE_SECRET_KEY="${RAVEN_TURNSTILE_SECRET_KEY:-}"
  if [ -z "$TURNSTILE_SITE_KEY" ] || [ -z "$TURNSTILE_SECRET_KEY" ]; then
    echo "Get a site key + secret key from the Cloudflare dashboard -> Turnstile first, if you haven't already."
  fi
  [ -n "$TURNSTILE_SITE_KEY" ] || read -rp "${GREEN}Turnstile site key: ${NC}" TURNSTILE_SITE_KEY < /dev/tty
  [ -n "$TURNSTILE_SECRET_KEY" ] || read -rp "${GREEN}Turnstile secret key: ${NC}" TURNSTILE_SECRET_KEY < /dev/tty
  ih_config_set "$CONFIG" RAVEN_TURNSTILE_ENABLE=True \
    "RAVEN_TURNSTILE_SITE_KEY=$TURNSTILE_SITE_KEY" "RAVEN_TURNSTILE_SECRET_KEY=$TURNSTILE_SECRET_KEY"
  echo "${GREEN}Turnstile configured.${NC}"
fi

# Domain: a Let's Encrypt certificate for the web UI (needs port 80).
DOMAIN="${RAVEN_DOMAIN:-}"
if [ -z "${RAVEN_DOMAIN+x}" ] && has_answer RAVEN_DOMAIN; then
  DOMAIN=$(answer RAVEN_DOMAIN)
  echo "${GREEN}Using the domain from the previous run: ${DOMAIN:-(none)}. Set RAVEN_DOMAIN=... (or RAVEN_DOMAIN= for none) to change it.${NC}"
elif [ -z "${RAVEN_DOMAIN+x}" ] && ask_yn "Do you want to configure a public domain name for the Raven web UI?"; then
  read -rp "${GREEN}Domain (e.g. tak.example.com, must already point at this server's IP): ${NC}" DOMAIN < /dev/tty
fi
ih_answers_set "$ANSWERS_FILE" RAVEN_DOMAIN "$DOMAIN"

MAP_ENABLE=""
if [ -z "${RAVEN_MAP_ENABLE+x}" ] && has_answer RAVEN_MAP_ENABLE; then
  MAP_ENABLE=$(answer RAVEN_MAP_ENABLE)
  echo "${GREEN}Web map from the previous run: ${MAP_ENABLE}. Set RAVEN_MAP_ENABLE=true or false to change it.${NC}"
elif ask_yn "Enable the web map? It loads map tiles from public servers (OpenStreetMap, Google, Esri, CARTO); say n if this server's users must not contact outside servers." RAVEN_MAP_ENABLE; then
  MAP_ENABLE=true
else
  MAP_ENABLE=false
fi
case "$MAP_ENABLE" in true) ;; *) MAP_ENABLE=false ;; esac
ih_config_set "$CONFIG" "RAVEN_MAP_ENABLE=$MAP_ENABLE"
ih_answers_set "$ANSWERS_FILE" RAVEN_MAP_ENABLE "$MAP_ENABLE"

MESHTASTIC_ENABLE=""
if [ -z "${RAVEN_ENABLE_MESHTASTIC+x}" ] && has_answer RAVEN_ENABLE_MESHTASTIC; then
  MESHTASTIC_ENABLE=$(answer RAVEN_ENABLE_MESHTASTIC)
  echo "${GREEN}Meshtastic from the previous run: ${MESHTASTIC_ENABLE}. Set RAVEN_ENABLE_MESHTASTIC=true or false to change it.${NC}"
elif ask_yn "Enable Meshtastic radio integration? This adds a Meshtastic admin page and links Meshtastic mesh radios to TAK through Raven's MQTT broker. Say n if you don't use Meshtastic radios." RAVEN_ENABLE_MESHTASTIC; then
  MESHTASTIC_ENABLE=true
else
  MESHTASTIC_ENABLE=false
fi
case "$MESHTASTIC_ENABLE" in true) ;; *) MESHTASTIC_ENABLE=false ;; esac
ih_config_set "$CONFIG" "RAVEN_ENABLE_MESHTASTIC=$MESHTASTIC_ENABLE"
ih_answers_set "$ANSWERS_FILE" RAVEN_ENABLE_MESHTASTIC "$MESHTASTIC_ENABLE"

# ---------------------------------------------------------------------------
# Web sign-in: TAK accounts and/or a Raven admin account
# ---------------------------------------------------------------------------
TAK_LOGIN=""
if [ -z "${RAVEN_TAK_LOGIN_ENABLE+x}" ] && has_answer RAVEN_TAK_LOGIN_ENABLE; then
  TAK_LOGIN=$(answer RAVEN_TAK_LOGIN_ENABLE)
  echo "${GREEN}TAK account sign-in from the previous run: ${TAK_LOGIN}.${NC}"
elif ask_yn "Let TAK Server accounts sign in to the Raven web UI? TAK administrators become Raven administrators; other TAK users get in only once a Raven admin allows it." RAVEN_TAK_LOGIN_ENABLE; then
  TAK_LOGIN=true
else
  TAK_LOGIN=false
fi
case "$TAK_LOGIN" in true|True) TAK_LOGIN=true ;; *) TAK_LOGIN=false ;; esac
ih_answers_set "$ANSWERS_FILE" RAVEN_TAK_LOGIN_ENABLE "$TAK_LOGIN"

CREATE_ADMIN=""
if [ -z "${RAVEN_CREATE_ADMIN+x}" ] && has_answer RAVEN_CREATE_ADMIN; then
  CREATE_ADMIN=$(answer RAVEN_CREATE_ADMIN)
elif ask_yn "Create a new Raven admin account for the web UI ('Admin'; you set its password at the first sign-in)?" RAVEN_CREATE_ADMIN; then
  CREATE_ADMIN=true
else
  CREATE_ADMIN=false
fi
case "$CREATE_ADMIN" in true) ;; *) CREATE_ADMIN=false ;; esac
if [ "$CREATE_ADMIN" = false ] && [ "$TAK_LOGIN" = false ]; then
  echo "${YELLOW}With neither a Raven admin account nor TAK sign-in nobody could sign in; creating the Raven admin account.${NC}"
  CREATE_ADMIN=true
fi
ih_answers_set "$ANSWERS_FILE" RAVEN_CREATE_ADMIN "$CREATE_ADMIN"

# ---------------------------------------------------------------------------
# The web UI's and mediamtx's TLS certificate. No Raven CA in TAK mode: TAK
# Server issues every device certificate.
# ---------------------------------------------------------------------------
step "Creating the web UI's certificate"
tak_web_cert "$DATA_DIR/tak" "$APP_USER" "${DOMAIN:-}" \
  "$DATA_DIR/ca/certs/raven/raven.pem" "$DATA_DIR/ca/certs/raven/raven.nopass.key" \
  || { echo "${RED}Could not create the web UI's certificate (see above).${NC}"; exit 1; }
SERVER_CERT="$DATA_DIR/tak/web.pem"
SERVER_KEY="$DATA_DIR/tak/web.key"

# ---------------------------------------------------------------------------
# TAK Server: the raven-admin client certificate (TAK's own tools, as tak)
# ---------------------------------------------------------------------------
step "Creating Raven's TAK Server certificate (raven-admin)"
tak_cert_password || { echo "${RED}Raven needs TAK's CA password to make its certificate (and, later, device certificates). Set RAVEN_TAK_CA_PASSWORD=... and re-run.${NC}"; exit 1; }
tak_make_raven_admin_cert "$DATA_DIR/tak" "$APP_USER"
tak_raven_admin_groups || echo "${YELLOW}Could not add raven-admin to TAK's groups (output above); the live map shows only what its groups allow. Re-run to retry.${NC}"
tak_write_mode_config "$CONFIG" "$DATA_DIR" "$DOMAIN"
ih_config_set "$CONFIG" "RAVEN_TAK_LOGIN_ENABLE=$TAK_LOGIN" "RAVEN_UI_PORT=$UI_PORT"
ih_answers_set "$ANSWERS_FILE" RAVEN_UI_PORT "$UI_PORT"
ih_answers_set "$ANSWERS_FILE" RAVEN_HTTP_REDIRECT "$HTTP_REDIRECT"

step "Installing raven-tak-helper (runs TAK's certificate scripts as $TAK_USER)"
tak_helper_install "$HELPER_SRC"
tak_helper_env

# ---------------------------------------------------------------------------
# mediamtx
# ---------------------------------------------------------------------------
step "Installing mediamtx"
MEDIAMTX_VERSION=1.13.0
run_as_app "mkdir -p '$DATA_DIR/mediamtx/recordings'"
if ! sudo test -x "$DATA_DIR/mediamtx/mediamtx"; then
  MTX_TGZ="$DATA_DIR/mediamtx/mediamtx.tar.gz.part"
  MTX_URL="https://github.com/bluenviron/mediamtx/releases/download/v${MEDIAMTX_VERSION}/mediamtx_v${MEDIAMTX_VERSION}_linux_${ARCH_MTX}.tar.gz"
  ih_retry run_as_app "curl -fsSL $CURL_RETRY '$MTX_URL' -o '$MTX_TGZ' && tar -tzf '$MTX_TGZ' >/dev/null"
  MTX_SHA256=$(ih_mediamtx_sha256 "$ARCH_MTX")
  if [ -n "$MTX_SHA256" ]; then
    if ! echo "$MTX_SHA256  $MTX_TGZ" | sudo sha256sum -c --quiet -; then
      sudo rm -f "$MTX_TGZ"
      echo "${RED}mediamtx download does not match its pinned SHA-256; refusing to install it.${NC}"
      exit 1
    fi
  else
    echo "${YELLOW}No pinned SHA-256 for mediamtx on $ARCH_MTX; installed unverified.${NC}"
  fi
  run_as_app "cd '$DATA_DIR/mediamtx' && tar -xzf '$MTX_TGZ' mediamtx LICENSE && rm -f '$MTX_TGZ'"
fi
if ! sudo test -s "$DATA_DIR/mediamtx/mediamtx.yml"; then
  run_as_app "curl -fsSL $CURL_RETRY '$REPO_RAW/mediamtx.yml' -o '$DATA_DIR/mediamtx/mediamtx.yml.part' && mv '$DATA_DIR/mediamtx/mediamtx.yml.part' '$DATA_DIR/mediamtx/mediamtx.yml'"
fi
PUBLIC_HOST="${DOMAIN:-$(hostname -I | awk '{print $1}')}"
ih_mediamtx_fill "$DATA_DIR/mediamtx/mediamtx.yml" "$DATA_DIR" "$SERVER_CERT" "$SERVER_KEY" "$PUBLIC_HOST" "$CONFIG"

# ---------------------------------------------------------------------------
# nginx: the web UI on UI_PORT, nothing on TAK's ports
# ---------------------------------------------------------------------------
step "Configuring nginx"
sudo mkdir -p "$NGINX_SITES_DIR" "$NGINX_STREAMS_DIR"
[ -n "$NGINX_SITES_ENABLED_DIR" ] && sudo mkdir -p "$NGINX_SITES_ENABLED_DIR"
[ -n "$NGINX_STREAMS_ENABLED_DIR" ] && sudo mkdir -p "$NGINX_STREAMS_ENABLED_DIR"
if ! grep -q "stream {" "$NGINX_CONF"; then
  echo "
stream {
        include $(nginx_stream_include);
}" | sudo tee -a "$NGINX_CONF" > /dev/null
fi
if [ "$HTTP_REDIRECT" = 1 ]; then
  nginx_disable_default_site || true
fi
if [ ! -f /etc/nginx/proxy_params ]; then
  fetch "$REPO_RAW/packaging/rpm/proxy_params" -o "$INSTALLER_DIR/proxy_params"
  sudo install -m 644 "$INSTALLER_DIR/proxy_params" /etc/nginx/proxy_params
fi
for f in raven_tak_http raven_tak_https rabbitmq mediamtx; do
  fetch "$REPO_RAW/nginx_configs/$f" -o "$INSTALLER_DIR/nginx_$f"
  sed -i \
    -e "s~SERVER_CERT_FILE~$SERVER_CERT~g" \
    -e "s~SERVER_KEY_FILE~$SERVER_KEY~g" \
    -e "s~RAVEN_UI_PORT~$UI_PORT~g" \
    -e "s~RAVEN_SERVER_NAME~${DOMAIN:-_}~g" \
    "$INSTALLER_DIR/nginx_$f"
done
sudo install -m 644 "$INSTALLER_DIR/nginx_raven_tak_https" "$(nginx_site_file raven_tak_https)"
nginx_enable_site raven_tak_https
if [ "$HTTP_REDIRECT" = 1 ]; then
  sudo install -m 644 "$INSTALLER_DIR/nginx_raven_tak_http" "$(nginx_site_file raven_tak_http)"
  nginx_enable_site raven_tak_http
else
  nginx_remove_site raven_tak_http
fi
for f in rabbitmq mediamtx; do
  sudo install -m 644 "$INSTALLER_DIR/nginx_$f" "$(nginx_stream_file "$f")"
  nginx_enable_stream "$f"
done
sudo install -d -o "$APP_USER" -g "$APP_USER" -m 755 "$WEBROOT"

tak_selinux_fixup "$UI_PORT"
selinux_label_like_opt "$(dirname "$APP_HOME")"
selinux_fix_webroot "$WEBROOT"
selinux_fix_certs "$DATA_DIR/ca"
selinux_fix_logs "$DATA_DIR/logs"

# Only Raven's own ports, and only when a firewall is already running:
# the web UI, the http redirect, MQTTS (Meshtastic) and the video ports.
FW_PORTS=("$UI_PORT/tcp" 8883/tcp 8322/tcp 1936/tcp 8554/tcp 1935/tcp 8189/udp 8890/udp)
[ "$HTTP_REDIRECT" = 1 ] && FW_PORTS+=(80/tcp)
firewall_open "${FW_PORTS[@]}"

sudo systemctl enable nginx
if ! NGINX_T=$(sudo nginx -t 2>&1); then
  printf '%s\n' "$NGINX_T"
  echo "${RED}nginx rejected its configuration (above). A leftover or hand-edited file in $NGINX_SITES_DIR is the usual cause.${NC}"
  exit 1
fi
if ! sudo systemctl restart nginx; then
  sudo journalctl -u nginx -n 20 --no-pager || true
  echo "${RED}nginx would not start (log above). 'Address already in use' means another program holds port $UI_PORT or 80 -- see: sudo ss -ltnp${NC}"
  exit 1
fi

if [ -n "$DOMAIN" ] && [ "$HTTP_REDIRECT" = 1 ]; then
  echo "${GREEN}Requesting a Let's Encrypt certificate for ${DOMAIN}...${NC}"
  # --no-redirect: raven_tak_http already sends port 80 to the UI port.
  sudo certbot --nginx -d "$DOMAIN" --non-interactive --agree-tos -m "admin@${DOMAIN}" --no-redirect || \
    echo "${YELLOW}certbot failed -- check that ${DOMAIN} already resolves to this server's public IP, then re-run this installer.${NC}"
elif [ -n "$DOMAIN" ]; then
  echo "${YELLOW}Not requesting a Let's Encrypt certificate: port 80 is not available to Raven. The web UI uses Raven's own certificate.${NC}"
fi

# ---------------------------------------------------------------------------
# Frontend
# ---------------------------------------------------------------------------
step "Building and deploying the C4 Raven UI frontend"
ih_clone_repo run_as_app https://github.com/C4-Raven/c4raven-ui.git "$APP_HOME/c4raven-ui"
ih_retry run_as_app "cd '$APP_HOME/c4raven-ui' && COREPACK_ENABLE_DOWNLOAD_PROMPT=0 '$COREPACK' yarn install --immutable"
if ! run_as_app "cd '$APP_HOME/c4raven-ui' && COREPACK_ENABLE_DOWNLOAD_PROMPT=0 '$COREPACK' yarn build"; then
  echo "${RED}The UI build failed. If the log above ends in 'Killed' or 'heap out of memory', this machine needs about 2 GB of free memory (add swap) for the build.${NC}"
  exit 1
fi
sudo rsync -a --no-links --no-perms --no-owner --no-group --omit-dir-times --delete "$APP_HOME/c4raven-ui/dist/" "$WEBROOT/"
sudo chown -R "$APP_USER:$APP_USER" "$WEBROOT"
selinux_fix_webroot "$WEBROOT"

# ---------------------------------------------------------------------------
# RabbitMQ (Raven's own broker; TAK Server does not use one)
# ---------------------------------------------------------------------------
step "Configuring RabbitMQ"
fetch "$REPO_RAW/lib/rabbitmq.conf" -o "$INSTALLER_DIR/rabbitmq.conf"
ih_rabbitmq_setup "$INSTALLER_DIR/rabbitmq.conf" || exit 1
sudo systemctl enable "$RABBIT_SERVICE"
if ! sudo systemctl restart "$RABBIT_SERVICE"; then
  sudo journalctl -u "$RABBIT_SERVICE" -n 40 --no-pager
  echo "${RED}RabbitMQ would not start (log above). Fix that, then re-run this installer.${NC}"
  exit 1
fi

# ---------------------------------------------------------------------------
# Secrets env file + systemd units
# ---------------------------------------------------------------------------
step "Installing systemd services"
SECRETS_OLD=$(sudo cat "$APP_HOME/.raven-secrets.env" 2>/dev/null || true)
# A new server (no secrets file from an earlier run) is counted once, when an
# install run finishes (ih_count_install); the mark survives a failed run.
[ -n "$SECRETS_OLD" ] || sudo touch "$APP_HOME/.install-count-pending"
secret_or() {
  local v
  v=$(printf '%s\n' "$SECRETS_OLD" | sed -n "s/^$1=//p" | tail -n 1)
  printf '%s' "${v:-$2}"
}
{
  echo "RAVEN_DATA_FOLDER=$DATA_DIR"
  echo "SQLALCHEMY_DATABASE_URI=$DB_URI"
  echo "RAVEN_RABBITMQ_USERNAME=$(secret_or RAVEN_RABBITMQ_USERNAME guest)"
  echo "RAVEN_RABBITMQ_PASSWORD=$(secret_or RAVEN_RABBITMQ_PASSWORD guest)"
  echo "RAVEN_FEDHUB_ENABLE=$(secret_or RAVEN_FEDHUB_ENABLE False)"
  echo "RAVEN_MEDIAMTX_ENABLE=$(secret_or RAVEN_MEDIAMTX_ENABLE True)"
  echo "RAVEN_TAK_SERVER_MODE=True"
  printf '%s\n' "$SECRETS_OLD" | grep -vE '^(RAVEN_DATA_FOLDER|SQLALCHEMY_DATABASE_URI|RAVEN_RABBITMQ_USERNAME|RAVEN_RABBITMQ_PASSWORD|RAVEN_FEDHUB_ENABLE|RAVEN_MEDIAMTX_ENABLE|RAVEN_TAK_SERVER_MODE)=' | sed '/^$/d' || true
} | sudo tee "$APP_HOME/.raven-secrets.env" >/dev/null
unset SECRETS_OLD
sudo chown "$APP_USER:$APP_USER" "$APP_HOME/.raven-secrets.env"
sudo chmod 600 "$APP_HOME/.raven-secrets.env"

# The same unit files the .deb ships (packaging/debian/), with this install's paths.
for u in raven.service cot_parser.service mediamtx.service raven-tak-feed.service \
         raven-tak-helper.service raven-tak-helper.socket; do
  fetch "$REPO_RAW/packaging/debian/$u" -o "$INSTALLER_DIR/$u"
  tak_render_unit "$INSTALLER_DIR/$u" "/etc/systemd/system/$u" "$APP_HOME"
done
sudo systemctl daemon-reload
sudo systemctl enable mediamtx raven cot_parser raven-tak-feed raven-tak-helper.socket
ih_own_logs "$DATA_DIR/logs" "$APP_USER"
sudo systemctl restart raven-tak-helper.socket
# A running helper keeps its old code until it is restarted.
sudo systemctl try-restart raven-tak-helper.service || true
sudo systemctl restart mediamtx raven cot_parser raven-tak-feed

step "Waiting for the Raven server to come up (runs database migrations)"
for i in $(seq 1 150); do
  if curl -fsS -o /dev/null http://127.0.0.1:8081/api/health 2>/dev/null; then break; fi
  if [ "$i" -eq 150 ]; then
    echo "${YELLOW}raven did not answer on 127.0.0.1:8081 after 5 minutes. Last lines of $DATA_DIR/logs/raven.log:${NC}"
    sudo tail -n 30 "$DATA_DIR/logs/raven.log" 2>/dev/null || true
  fi
  sleep 2
done

# ---------------------------------------------------------------------------
# Raven admin account (or not: TAK admins sign in with their TAK accounts)
# ---------------------------------------------------------------------------
step "Checking the Raven administrator account"
run_as_app "curl -fsSL $CURL_RETRY '$REPO_RAW/seed_admin.py' -o '$APP_HOME/seed_admin.py'"
SEED_ARGS=""
[ "$CREATE_ADMIN" = true ] || SEED_ARGS="--disable-default"
SEEDED=0
SEED_OUT=$(run_as_app "cd '$APP_HOME/c4raven-server' && $FLASK_ENV poetry run python '$APP_HOME/seed_admin.py' $SEED_ARGS") || SEEDED=$?
printf '%s\n' "$SEED_OUT"

# ---------------------------------------------------------------------------
# Final health check
# ---------------------------------------------------------------------------
step "Final health check"
HC_FAILED=()
hc_pass() { printf '  %sPASS%s  %s\n' "$GREEN" "$NC" "$1"; }
hc_fail() { printf '  %sFAIL%s  %s\n' "$RED" "$NC" "$1"; HC_FAILED+=("$1"); }
hc_warn() { printf '  %sWARN%s  %s\n' "$YELLOW" "$NC" "$1"; }

for svc in "$RABBIT_SERVICE" nginx mediamtx raven cot_parser raven-tak-feed raven-tak-helper.socket; do
  ok=""
  for _ in $(seq 10); do
    if sudo systemctl is-active --quiet "$svc"; then ok=1; break; fi
    sleep 2
  done
  if [ -n "$ok" ]; then hc_pass "service $svc is active"; else hc_fail "service $svc is active (see: sudo journalctl -u $svc -n 50)"; fi
done
if sudo nginx -t >/dev/null 2>&1; then hc_pass "nginx -t"; else hc_fail "nginx -t (run it to see why)"; fi

http_code() { curl -sk -o /dev/null -m 10 -w '%{http_code}' "$@" 2>/dev/null || true; }
code=$(http_code http://127.0.0.1:8081/api/health)
if [ "$code" = 200 ]; then hc_pass "backend /api/health answers 200"; else hc_fail "backend /api/health answers 200 (got ${code:-nothing}; see $DATA_DIR/logs/raven.log)"; fi
code=$(http_code -H 'Accept: application/json' "https://127.0.0.1:$UI_PORT/api/login")
if [ "$code" = 200 ]; then hc_pass "login endpoint via nginx (port $UI_PORT) answers 200"; else hc_fail "login endpoint via nginx (https://127.0.0.1:$UI_PORT/api/login) answers 200 (got ${code:-nothing})"; fi
code=$(http_code "https://127.0.0.1:$UI_PORT/")
if [ "$code" = 200 ]; then hc_pass "web UI via nginx answers 200"; else hc_fail "web UI via nginx answers 200 (got ${code:-nothing}; is $WEBROOT/index.html there?)"; fi

DB_REVS=$(run_as_pg "psql -p $RAVEN_PG_PORT -d $DB_NAME -XtAc 'SELECT version_num FROM alembic_version'" 2>/dev/null || true)
CODE_HEADS=$(ih_heads_py | run_as_app "cd '$APP_HOME/c4raven-server' && .venv/bin/python -" 2>/dev/null || true)
if [ -z "$CODE_HEADS" ]; then
  hc_warn "could not read the code's migration heads; database is at: ${DB_REVS:-nothing}"
elif ih_heads_match "$DB_REVS" "$CODE_HEADS"; then
  hc_pass "database migrations at head ($(echo $CODE_HEADS))"
else
  hc_fail "database migrations at head (database: $(echo ${DB_REVS:-none}), code: $(echo $CODE_HEADS); the upgrade's error is in $DATA_DIR/logs/raven.log)"
fi
if [ "$SEEDED" = 0 ] || [ "$SEEDED" = 3 ]; then hc_pass "administrator account checked"; else hc_fail "administrator account checked (seed_admin.py exit $SEEDED)"; fi
if sudo test -s "$DATA_DIR/tak/raven-admin.pem" && sudo test -s "$DATA_DIR/tak/raven-admin.key"; then
  hc_pass "raven-admin certificate in $DATA_DIR/tak"
else
  hc_fail "raven-admin certificate in $DATA_DIR/tak"
fi
if [ "$TAK_SERVICE_ACTIVE" = yes ]; then
  if sudo systemctl is-active --quiet takserver; then hc_pass "takserver still running (untouched)"; else hc_warn "takserver is no longer active (this installer did not stop it; see: sudo journalctl -u takserver)"; fi
fi

echo
if [ "${#HC_FAILED[@]}" -gt 0 ]; then
  CURRENT_STEP="the final health check (${#HC_FAILED[@]} check(s) failed: ${HC_FAILED[*]})"
  echo "${RED}The install ran to the end, but ${#HC_FAILED[@]} health check(s) failed (above).${NC}"
  exit 1
fi

UI_HOST="${DOMAIN:-$(hostname -I | awk '{print $1}')}"
UI_URL="https://$UI_HOST"
[ "$UI_PORT" = 443 ] || UI_URL="$UI_URL:$UI_PORT"
echo "${GREEN}Setup complete. Raven is running on top of TAK Server ${TAK_VERSION}.${NC}"
# Counted like install.sh (RAVEN_INSTALL_COUNT=0 skips it).
if sudo test -f "$APP_HOME/.install-count-pending"; then
  declare -F ih_count_install >/dev/null && ih_count_install 1 "$REPO_RAW"
  sudo rm -f "$APP_HOME/.install-count-pending"
fi
echo "${GREEN}Web UI: $UI_URL${NC}"
if [ "$CREATE_ADMIN" = true ]; then
  case "$SEEDED" in
    0) echo "${GREEN}$(ih_first_login "$SEED_OUT")${NC}" ;;
    3) echo "${YELLOW}Existing accounts were left untouched -- log in with your usual administrator credentials.${NC}" ;;
  esac
fi
if [ "$TAK_LOGIN" = true ]; then
  echo "${GREEN}TAK Server accounts can sign in too; TAK administrators get Raven's administrator role.${NC}"
fi
echo "Devices keep connecting to TAK Server (8089 / 8443 / 8446) as before; Raven listens on none of those."
echo "Raven reaches TAK with the client certificate '$(sudo cat "$DATA_DIR/tak/admin-cert-name" 2>/dev/null || echo raven-admin)'. To remove Raven again: uninstall-tak.sh (TAK Server is left as it is)."
echo "Federation: TAK Server federates on its own (its Federation pages, read-only in Raven); Raven's Federation Hub installer is not used here."
