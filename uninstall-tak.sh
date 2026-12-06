#!/bin/bash
# C4 Raven on TAK Server -- remove Raven, leave TAK Server as it is.
#
#   curl -fsSL https://raw.githubusercontent.com/C4-Raven/c4raven-server-setup/master/uninstall-tak.sh | bash
#
# Undoes install-tak.sh: stops and removes Raven's units (raven, cot_parser,
# raven-tak-feed, raven-tak-helper, mediamtx), its nginx sites and the
# helper's root-owned copy. Asks before dropping Raven's database (the
# 'raven' role and database only, and the one pg_hba line install-tak.sh may
# have added) and before deleting Raven's files and the raven account.
# TAK Server, its database, its certificates and its configuration are never
# touched; the raven-admin certificate stays listed in TAK, and the end of
# the run prints how to revoke it.
#
# A c4raven-tak package install is removed with the package manager instead
# (apt remove c4raven-tak / dnf remove c4raven-tak).
#
# Unattended: RAVEN_UNINSTALL_YES=1, RAVEN_UNINSTALL_DROP_DB=true|false,
# RAVEN_UNINSTALL_PURGE=true|false.
set -euo pipefail

APP_USER="raven"
DB_NAME="raven"
WEBROOT="/var/www/html/raven"

INSTALLER_DIR=$(mktemp -d -t raven_uninstaller.XXXXXXXX)
trap 'rm -rf "$INSTALLER_DIR"' EXIT
cd "$INSTALLER_DIR"
REPO_RAW="${REPO_RAW:-https://raw.githubusercontent.com/C4-Raven/c4raven-server-setup/master}"
fetch() { curl -fsSL --retry 5 --retry-delay 3 --retry-connrefused "$@"; }
fetch "$REPO_RAW/lib/colors.sh" -o colors.sh
# shellcheck source=/dev/null
. ./colors.sh
for f in distro installer tak; do fetch "$REPO_RAW/lib/$f.sh" -o "$f.sh"; done
# shellcheck source=lib/distro.sh
. ./distro.sh
# shellcheck source=lib/installer.sh
. ./installer.sh
# shellcheck source=lib/tak.sh
. ./tak.sh
for _fn in detect_distro nginx_remove_site nginx_stream_file firewall_record_file tak_detect raven_detect_existing \
           tak_pg_detect tak_revoke_help; do
  command -v "$_fn" >/dev/null 2>&1 || { echo "${RED}The libraries did not load ($_fn is missing). Nothing has been changed.${NC}"; exit 1; }
done
unset _fn
detect_distro

if [ "$(whoami)" == "$APP_USER" ]; then
  echo "${RED}Run this as your own sudo-capable user, not as '$APP_USER'.${NC}"
  exit 1
fi

ask_yn() {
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

if ! raven_detect_existing >/dev/null; then
  echo "${YELLOW}No Raven install found on this machine. Nothing to do.${NC}"
  exit 0
fi
case "$RAVEN_EXISTING_KIND" in
  deb|rpm)
    echo "${RED}Raven was installed here from the $RAVEN_EXISTING_PKG package; remove it with the package manager (apt remove $RAVEN_EXISTING_PKG, or dnf remove $RAVEN_EXISTING_PKG). Nothing has been changed.${NC}"
    exit 1 ;;
esac
if [ "$RAVEN_EXISTING_TAK_MODE" != yes ]; then
  echo "${RED}The Raven install in $RAVEN_EXISTING_HOME is a standalone Raven server, not Raven on TAK Server. This script only removes the latter. Nothing has been changed.${NC}"
  exit 1
fi
APP_HOME="$RAVEN_EXISTING_HOME"
DATA_DIR="$APP_HOME/data"
tak_detect || true
CERT_NAME=$(sudo cat "$DATA_DIR/tak/admin-cert-name" 2>/dev/null || echo raven-admin)

echo "This removes Raven from this machine ($APP_HOME). TAK Server is not touched."
ask_yn "Remove Raven's services, web UI and nginx sites now?" RAVEN_UNINSTALL_YES || { echo "Nothing has been changed."; exit 0; }

echo "${GREEN}Stopping and removing Raven's services...${NC}"
UNITS="raven raven-tak-feed cot_parser mediamtx raven-tak-helper.socket raven-tak-helper"
# shellcheck disable=SC2086
sudo systemctl stop $UNITS 2>/dev/null || true
# shellcheck disable=SC2086
sudo systemctl disable $UNITS 2>/dev/null || true
for u in raven.service raven-tak-feed.service cot_parser.service mediamtx.service \
         raven-tak-helper.service raven-tak-helper.socket; do
  sudo rm -f "/etc/systemd/system/$u"
done
sudo systemctl daemon-reload
sudo rm -rf "$TAK_HELPER_DIR" "$(dirname "$TAK_HELPER_ENV")" /var/lib/raven-tak-helper

echo "${GREEN}Removing Raven's nginx sites...${NC}"
for s in raven_tak_https raven_tak_http; do nginx_remove_site "$s"; done
for s in rabbitmq mediamtx; do
  sudo rm -f "$(nginx_stream_file "$s")"
  [ -n "${NGINX_STREAMS_ENABLED_DIR:-}" ] && sudo rm -f "$NGINX_STREAMS_ENABLED_DIR/$s"
done
if sudo nginx -t >/dev/null 2>&1; then
  sudo systemctl reload nginx 2>/dev/null || true
else
  echo "${YELLOW}nginx -t fails now (run it to see why); not reloading nginx.${NC}"
fi
sudo rm -rf "$WEBROOT"
# The record of the firewall ports Raven opened (lib/distro.sh). The ports
# themselves stay as they are; a later install starts a new record.
sudo rm -f "$(firewall_record_file)"
sudo rmdir "$(dirname "$(firewall_record_file)")" 2>/dev/null || true

if ask_yn "Also drop Raven's database (the '$DB_NAME' role and database in PostgreSQL; TAK's database is not touched)? Video stream settings, uploads metadata and Raven accounts are lost." RAVEN_UNINSTALL_DROP_DB; then
  if tak_pg_detect; then
    sudo -u postgres psql -p "$RAVEN_PG_PORT" -XqAc "DROP DATABASE IF EXISTS $DB_NAME;" -c "DROP ROLE IF EXISTS $DB_NAME;" \
      || echo "${YELLOW}Could not drop the database (output above).${NC}"
    HBA=$(sudo -u postgres psql -p "$RAVEN_PG_PORT" -XtAc 'SHOW hba_file' 2>/dev/null | tr -d '[:space:]' || true)
    if [ -n "$HBA" ] && sudo grep -qF '# C4 Raven' "$HBA"; then
      sudo sed -i '/# C4 Raven$/d' "$HBA"
      sudo -u postgres psql -p "$RAVEN_PG_PORT" -XtAc 'SELECT pg_reload_conf()' >/dev/null || true
      echo "Removed Raven's line from $HBA."
    fi
  else
    echo "${YELLOW}PostgreSQL is not running; the '$DB_NAME' database was left in place.${NC}"
  fi
fi

if ask_yn "Also delete Raven's files in $APP_HOME (config, certificates, recordings, logs) and the '$APP_USER' account?" RAVEN_UNINSTALL_PURGE; then
  sudo rm -rf "$APP_HOME"
  sudo userdel "$APP_USER" 2>/dev/null || true
  echo "Deleted $APP_HOME and the '$APP_USER' account."
else
  echo "Kept $APP_HOME (config, certificates, recordings, logs)."
fi

echo
echo "${GREEN}Raven has been removed. TAK Server was not changed.${NC}"
echo "RabbitMQ, nginx and the other system packages Raven used are still installed; remove them with your package manager if nothing else needs them."
echo
TAK_HOME="${TAK_HOME:-/opt/tak}" tak_revoke_help "$CERT_NAME"
