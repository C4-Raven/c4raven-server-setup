#!/bin/bash
# Entrypoint of the c4raven-tak image: one role per container, all sharing
# the web role's network namespace (docker-compose.tak.yml), so 127.0.0.1
# means the same thing as on a package install.
#
#   web        Raven web/API on 127.0.0.1:8081 (first start: config.yml, the
#              web UI certificate, mediamtx.yml, the first admin account)
#   cot-parser Raven's CoT parser (RabbitMQ -> database)
#   tak-feed   raven-tak-feed: TLS client of TAK's 8089 with raven-admin
#   mediamtx   video streaming
#   nginx      the web UI on RAVEN_UI_PORT, RTSPS 8322 / RTMPS 1936 (and
#              MQTTS 8883 with Meshtastic)
#   helper     raven-tak-helper: TAK's makeCert.sh / revokeCert.sh on the
#              mounted tak/certs, socket /run/raven-tak-helper/helper.sock
#
# Settings come from the environment (docker-compose.tak.yml / .env). The
# raven-admin certificate must already be in DATA/tak (docker/setup-tak-docker.sh
# makes it with TAK's own tools); this image never makes TAK certificates
# on its own except through the helper, on the web UI's request.
set -euo pipefail

DATA="${RAVEN_DATA_FOLDER:-/opt/raven/data}"
SHARE=/usr/share/c4raven-tak
CONF="$DATA/config.yml"
# The web UI's and mediamtx's TLS pair (lib/tak.sh tak_web_cert; no Raven CA)
CERT="$DATA/tak/web.pem"
KEY="$DATA/tak/web.key"
SRC=/opt/raven/c4raven-server
UI_PORT="${RAVEN_UI_PORT:-443}"

say() { printf 'c4raven-tak: %s\n' "$*" >&2; }

as_raven() {
  if [ "$(id -u)" -eq 0 ]; then
    setpriv --reuid=raven --regid=raven --init-groups -- "$@"
  else
    "$@"
  fi
}

wait_for() {  # DESC CMD... -- up to 10 minutes
  local desc=$1 i; shift
  for i in $(seq 1 300); do
    if "$@" >/dev/null 2>&1; then return 0; fi
    [ "$i" = 1 ] && say "waiting for $desc..."
    sleep 2
  done
  say "gave up waiting for $desc"
  return 1
}

raven_up() { curl -fsS -o /dev/null http://127.0.0.1:8081/api/health; }

# The settings docker-compose passes, written into config.yml (which
# otherwise wins over the environment).
config_sync() {
  local tak="${RAVEN_TAK_HOST:?set RAVEN_TAK_HOST (the TAK Server container name)}"
  local pairs=(
    RAVEN_TAK_SERVER_MODE=True
    "SQLALCHEMY_DATABASE_URI=${SQLALCHEMY_DATABASE_URI:?set SQLALCHEMY_DATABASE_URI}"
    "RAVEN_TAK_HOME=/opt/tak"
    "RAVEN_TAK_API_URL=https://$tak:${RAVEN_TAK_API_PORT:-8443}"
    "RAVEN_TAK_ADMIN_CERT=$DATA/tak/raven-admin.pem"
    "RAVEN_TAK_ADMIN_KEY=$DATA/tak/raven-admin.key"
    "RAVEN_TAK_CA_CERT=$DATA/tak/tak-ca.pem"
    "RAVEN_TAK_PUBLIC_HOST=${RAVEN_PUBLIC_HOST:?set RAVEN_PUBLIC_HOST (address EUDs use for TAK)}"
    "RAVEN_TAK_STREAMING_PORT=${RAVEN_TAK_STREAMING_PORT:-8089}"
    "RAVEN_TAK_ENROLLMENT_PORT=${RAVEN_TAK_ENROLLMENT_PORT:-8446}"
    "RAVEN_TAK_FEED_HOST=$tak"
    "RAVEN_TAK_FEED_PORT=${RAVEN_TAK_STREAMING_PORT:-8089}"
    "RAVEN_TAK_LOGIN_ENABLE=${RAVEN_TAK_LOGIN_ENABLE:-True}"
    "RAVEN_TAK_HELPER_SOCKET=/run/raven-tak-helper/helper.sock"
    "RAVEN_UI_PORT=$UI_PORT"
    "RAVEN_MAP_ENABLE=${RAVEN_MAP_ENABLE:-True}"
    "RAVEN_ENABLE_MESHTASTIC=${RAVEN_ENABLE_MESHTASTIC:-False}"
    RAVEN_FEDHUB_ENABLE=False
  )
  # IH_ROOT: the lib runs its commands directly instead of through sudo.
  IH_ROOT=/ as_raven bash -c '. "$1/lib/installer.sh"; shift; ih_config_set "$@"' _ "$SHARE" "$CONF" "${pairs[@]}"
}

web_init() {
  install -d -o raven -g raven "$DATA" "$DATA/logs" "$DATA/mediamtx" "$DATA/mediamtx/recordings"
  if [ ! -s "$DATA/tak/raven-admin.pem" ] || [ ! -s "$DATA/tak/raven-admin.key" ] || [ ! -s "$DATA/tak/tak-ca.pem" ]; then
    say "$DATA/tak has no raven-admin certificate. Run docker/setup-tak-docker.sh on the host first."
    exit 1
  fi
  cd "$DATA"
  [ -f "$CONF" ] || as_raven flask raven generate-config
  config_sync
  # The web UI's certificate, as install-tak.sh makes it (no Raven CA).
  bash -c '. "$1/lib/installer.sh"; . "$1/lib/tak.sh"; shift; tak_web_cert "$@"' _ "$SHARE" \
    "$DATA/tak" raven "$RAVEN_PUBLIC_HOST" "$DATA/ca/certs/raven/raven.pem" "$DATA/ca/certs/raven/raven.nopass.key"
  local yml="$DATA/mediamtx/mediamtx.yml"
  if [ ! -f "$yml" ]; then
    install -o raven -g raven -m 644 "$SHARE/mediamtx.yml" "$yml"
    IH_ROOT=/ bash -c '. "$1/lib/installer.sh"; shift; ih_mediamtx_fill "$@"' _ "$SHARE" \
      "$yml" "$DATA" "$CERT" "$KEY" "$RAVEN_PUBLIC_HOST" "$CONF"
    chown raven:raven "$yml"
  fi
}

seed_admin_later() {
  # Without a Raven admin the server's default account is switched off, unless
  # nobody at all could sign in then.
  local args=()
  case "${RAVEN_ADMIN_CREATE:-true}:${RAVEN_TAK_LOGIN_ENABLE:-True}" in
    1:*|true:*|True:*|yes:*|on:*) ;;
    *:1|*:true|*:True|*:yes|*:on) args=(--disable-default) ;;
  esac
  (
    wait_for "the Raven API" raven_up || exit 0
    cd "$DATA" && as_raven python "$SHARE/seed_admin.py" "${args[@]}" || true
  ) &
}

render_nginx() {
  local name="${RAVEN_DOMAIN:-_}"
  mkdir -p /etc/nginx/conf.d /etc/nginx/stream.d
  fill() {
    sed -e "s~SERVER_CERT_FILE~$CERT~g" -e "s~SERVER_KEY_FILE~$KEY~g" \
        -e "s~RAVEN_DATA_PLACEHOLDER~$DATA~g" \
        -e "s~RAVEN_UI_PORT~$UI_PORT~g" -e "s~RAVEN_SERVER_NAME~$name~g" "$1" > "$2"
  }
  fill "$SHARE/nginx_configs/raven_tak_https" /etc/nginx/conf.d/raven_tak_https.conf
  fill "$SHARE/nginx_configs/mediamtx" /etc/nginx/stream.d/mediamtx.conf
  rm -f /etc/nginx/stream.d/rabbitmq.conf
  case "${RAVEN_ENABLE_MESHTASTIC:-False}" in
    1|true|True|yes|on) fill "$SHARE/nginx_configs/rabbitmq" /etc/nginx/stream.d/rabbitmq.conf ;;
  esac
}

role="${1:-web}"
case "$role" in
  web)
    web_init
    seed_admin_later
    cd "$DATA"
    exec setpriv --reuid=raven --regid=raven --init-groups -- raven
    ;;
  cot-parser)
    wait_for "the Raven API" raven_up
    cd "$DATA"
    exec setpriv --reuid=raven --regid=raven --init-groups -- cot_parser
    ;;
  tak-feed)
    wait_for "the Raven API" raven_up
    cd "$DATA"
    exec setpriv --reuid=raven --regid=raven --init-groups -- raven_tak_feed
    ;;
  mediamtx)
    wait_for "mediamtx.yml" test -s "$DATA/mediamtx/mediamtx.yml"
    cd "$DATA/mediamtx"
    exec setpriv --reuid=raven --regid=raven --init-groups -- /opt/raven/mediamtx/mediamtx "$DATA/mediamtx/mediamtx.yml"
    ;;
  nginx)
    wait_for "the web UI certificate" test -s "$KEY"
    render_nginx
    nginx -t
    exec nginx -g 'daemon off;'
    ;;
  helper)
    # Root inside this container: the mounted tak/certs belongs to whoever
    # unzipped TAK's Docker release. No network (network_mode: none).
    test -x /opt/tak/certs/makeCert.sh || { say "TAK's certs folder is not mounted at /opt/tak/certs."; exit 1; }
    exec /usr/local/bin/python3 -I "$SRC/raven/tak/helper/raven_tak_helper.py" \
      --tak-home /opt/tak --group raven --socket /run/raven-tak-helper/helper.sock
    ;;
  *)
    exec "$@"
    ;;
esac
