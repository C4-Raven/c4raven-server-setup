#!/bin/bash
# setup-tak-docker.sh -- prepare "Raven on TAK Server" (docker-compose.tak.yml)
# next to a running TAK Server Docker release. Run on the Docker host, from
# a checkout of this repo, as root or a user with sudo and docker access.
#
# What it does (TAK Server itself is not restarted or reconfigured):
#   * finds the running takserver-<version> container, its tak/ folder and
#     its docker network
#   * makes the raven-admin client certificate with TAK's own makeCert.sh and
#     UserManager.jar certmod -A, inside TAK's container, and copies
#     raven-admin.pem, the decrypted raven-admin.key and tak-ca.pem into
#     RAVEN_DATA_DIR/tak (owner uid 990, the image's raven user)
#   * asks the same questions as install-tak.sh: web UI port (443 if free,
#     else 9443), the first Raven admin account, TAK logins, web map,
#     Meshtastic
#   * writes packaging/docker/.env (0600) for docker compose
#
# Unattended: RAVEN_NONINTERACTIVE=1 plus RAVEN_UI_PORT, RAVEN_ADMIN_CREATE,
# RAVEN_TAK_LOGIN_ENABLE, RAVEN_MAP_ENABLE, RAVEN_ENABLE_MESHTASTIC,
# RAVEN_DOMAIN, RAVEN_DATA_DIR, RAVEN_TAK_CA_PASSWORD, RAVEN_TAK_CERT_PASSWORD,
# RAVEN_TAK_ADMIN_NAME, RAVEN_TAK_FEED_GROUPS. Safe to re-run: the
# certificate, the database password and earlier answers are kept.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
ENV_FILE="$HERE/.env"
RAVEN_UID=990

# shellcheck source=lib/installer.sh
. "$REPO/lib/installer.sh"
# shellcheck source=lib/tak.sh
. "$REPO/lib/tak.sh"

command -v docker >/dev/null 2>&1 || command -v podman >/dev/null 2>&1 \
  || { echo "Neither docker nor podman is installed here." >&2; exit 1; }

# Earlier answers (.env) count as defaults; the environment beats them.
env_get() { [ -f "$ENV_FILE" ] && sed -n "s/^$1=//p" "$ENV_FILE" | tail -n 1 || true; }
for k in RAVEN_UI_PORT RAVEN_ADMIN_CREATE RAVEN_TAK_LOGIN_ENABLE RAVEN_MAP_ENABLE \
         RAVEN_ENABLE_MESHTASTIC RAVEN_DOMAIN RAVEN_DATA_DIR RAVEN_DB_PASSWORD; do
  if [ -z "${!k:-}" ]; then
    v=$(env_get "$k")
    [ -n "$v" ] && printf -v "$k" '%s' "$v"
  fi
done

yes_no() {  # QUESTION DEFAULT(y|n) -> prints True/False
  local q=$1 def=$2 r
  r=$(_tak_prompt "$q [$def]: ")
  r=${r:-$def}
  case "${r,,}" in y|yes|true|1) echo True ;; *) echo False ;; esac
}
as_bool() { case "${1,,}" in y|yes|true|1|on) echo True ;; *) echo False ;; esac; }

# --- TAK Server ---------------------------------------------------------------
if ! tak_detect || [ "$TAK_PKG" != docker ]; then
  echo "No running TAK Server Docker container (takserver-<version>) was found." >&2
  [ "${TAK_PKG:-none}" != none ] && echo "TAK Server is installed as a $TAK_PKG package here: use the c4raven-tak package or install-tak.sh instead." >&2
  echo "Nothing was changed." >&2
  exit 1
fi
echo "TAK Server ${TAK_VERSION:-?} in container $TAK_CONTAINER (tak folder: $TAK_HOME)."
TAK_NETWORK=$(_tak_engine inspect -f '{{range $k, $v := .NetworkSettings.Networks}}{{$k}}{{"\n"}}{{end}}' "$TAK_CONTAINER" \
              | grep -vxE 'bridge|podman|host|none|' | head -n 1 || true)
[ -n "$TAK_NETWORK" ] || { echo "$TAK_CONTAINER is on no user-defined container network (TAK's guide: $TAK_ENGINE network create takserver-<version>)." >&2; exit 1; }
echo "TAK's container network: $TAK_NETWORK"

if existing=$(raven_detect_existing 2>/dev/null); then
  echo "Note: a Raven install exists on this host at $existing. The Docker setup starts with its own"
  echo "database; to convert that install in place instead, use install-tak.sh."
fi

# docker and podman differ in three things here: the compose command, who may
# run it, and the restart policy that counts at boot.
COMPOSE="docker compose" SUDO="" RAVEN_RESTART=unless-stopped
# shellcheck source=packaging/docker/engine.sh
. "$HERE/engine.sh"
if engine_is_podman "$TAK_ENGINE"; then
  COMPOSE="podman-compose" SUDO="sudo " RAVEN_RESTART=always
fi

# --- questions ------------------------------------------------------------------
# Raven's loopback ports live inside its containers; only TAK overlaps and
# the published ports matter here. On a re-run Raven itself holds them.
own=""
[ -f "$ENV_FILE" ] && own=own
tak_check_raven_ports $own || { echo "Nothing was changed." >&2; exit 1; }
RAVEN_UI_PORT=$(tak_pick_ui_port "${RAVEN_UI_PORT:-}") || { echo "Nothing was changed." >&2; exit 1; }
if [ -n "${RAVEN_ADMIN_CREATE:-}" ]; then RAVEN_ADMIN_CREATE=$(as_bool "$RAVEN_ADMIN_CREATE")
else RAVEN_ADMIN_CREATE=$(yes_no "Create the first Raven web admin account ('Admin')?" y); fi
if [ -n "${RAVEN_TAK_LOGIN_ENABLE:-}" ]; then RAVEN_TAK_LOGIN_ENABLE=$(as_bool "$RAVEN_TAK_LOGIN_ENABLE")
else RAVEN_TAK_LOGIN_ENABLE=$(yes_no "Let TAK accounts sign in to the web UI (TAK admins become Raven admins)?" y); fi
if [ -n "${RAVEN_MAP_ENABLE:-}" ]; then RAVEN_MAP_ENABLE=$(as_bool "$RAVEN_MAP_ENABLE")
else RAVEN_MAP_ENABLE=$(yes_no "Enable the web map (tiles from public servers)?" y); fi
if [ -n "${RAVEN_ENABLE_MESHTASTIC:-}" ]; then RAVEN_ENABLE_MESHTASTIC=$(as_bool "$RAVEN_ENABLE_MESHTASTIC")
else RAVEN_ENABLE_MESHTASTIC=$(yes_no "Enable Meshtastic (MQTTS on 8883)?" n); fi
RAVEN_DOMAIN=${RAVEN_DOMAIN:-}
RAVEN_DATA_DIR=${RAVEN_DATA_DIR:-$HERE/raven-data}
host_ip=$(hostname -I 2>/dev/null | awk '{print $1}')
RAVEN_PUBLIC_HOST=${RAVEN_DOMAIN:-$host_ip}
[ -n "$RAVEN_PUBLIC_HOST" ] || { echo "Could not work out this host's address; set RAVEN_DOMAIN." >&2; exit 1; }
RAVEN_DB_PASSWORD=${RAVEN_DB_PASSWORD:-$(openssl rand -hex 24)}

# --- raven-admin, with TAK's own tools inside TAK's container ------------------
tak_cert_password || { echo "Raven needs TAK's CA password. Set RAVEN_TAK_CA_PASSWORD=... and re-run." >&2; exit 1; }
_tak_priv install -d -m 755 -o "$RAVEN_UID" -g "$RAVEN_UID" "$RAVEN_DATA_DIR"
first=0
_tak_priv test -s "$RAVEN_DATA_DIR/tak/raven-admin.pem" || first=1
tak_make_raven_admin_cert "$RAVEN_DATA_DIR/tak" "$RAVEN_UID"
if [ "$first" = 1 ]; then
  tak_raven_admin_groups || echo "Could not add raven-admin to TAK's groups (output above); the live map shows only what its groups allow. Re-run to retry." >&2
fi

# --- .env -------------------------------------------------------------------------
tmp=$(mktemp)
{
  echo "# Written by packaging/docker/setup-tak-docker.sh; re-run it rather than editing by hand."
  echo "TAK_CONTAINER=$TAK_CONTAINER"
  echo "TAK_NETWORK=$TAK_NETWORK"
  echo "TAK_DIR=$TAK_HOME"
  echo "RAVEN_RESTART=$RAVEN_RESTART"
  echo "RAVEN_DATA_DIR=$RAVEN_DATA_DIR"
  echo "RAVEN_UI_PORT=$RAVEN_UI_PORT"
  echo "RAVEN_PUBLIC_HOST=$RAVEN_PUBLIC_HOST"
  echo "RAVEN_DOMAIN=$RAVEN_DOMAIN"
  echo "RAVEN_ADMIN_CREATE=$RAVEN_ADMIN_CREATE"
  echo "RAVEN_TAK_LOGIN_ENABLE=$RAVEN_TAK_LOGIN_ENABLE"
  echo "RAVEN_MAP_ENABLE=$RAVEN_MAP_ENABLE"
  echo "RAVEN_ENABLE_MESHTASTIC=$RAVEN_ENABLE_MESHTASTIC"
  echo "RAVEN_TAK_STREAMING_PORT=$(tak_core_port streaming 8089)"
  echo "RAVEN_TAK_ENROLLMENT_PORT=$(tak_core_port enroll 8446)"
  echo "RAVEN_TAK_API_PORT=$(tak_core_port api 8443)"
  echo "RAVEN_DB_PASSWORD=$RAVEN_DB_PASSWORD"
  # The helper's passwords for makeCert.sh / revokeCert.sh, when not TAK's default.
  if [ "$TAK_CA_PASS" != atakatak ] || [ "$TAK_CERT_PASS" != atakatak ]; then
    echo "TAK_CA_PASS=$TAK_CA_PASS"
    echo "TAK_CERT_PASS=$TAK_CERT_PASS"
  fi
} > "$tmp"
install -m 600 "$tmp" "$ENV_FILE"
rm -f "$tmp"

url="https://$RAVEN_PUBLIC_HOST"
[ "$RAVEN_UI_PORT" = 443 ] || url="$url:$RAVEN_UI_PORT"
cat << EOF

Ready. Build the image (once per version) and start Raven:

    ${SUDO}RAVEN_ENGINE=$(engine_is_podman "$TAK_ENGINE" && echo podman || echo docker) packaging/docker/build-tak-image.sh
    ${SUDO}$COMPOSE -f packaging/docker/docker-compose.tak.yml --env-file packaging/docker/.env up -d
$([ -z "$SUDO" ] || echo "    sudo systemctl enable podman-restart.service   # start again after a reboot")

Web UI: $url
TAK Server was not restarted or reconfigured. raven-admin stays listed in TAK;
to take Raven's access away later:

EOF
tak_revoke_help "${RAVEN_TAK_ADMIN_NAME:-raven-admin}"
