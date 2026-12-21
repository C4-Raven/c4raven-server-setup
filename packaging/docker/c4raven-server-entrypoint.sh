#!/bin/bash
# Entrypoint of the c4raven-server image: the whole Raven server in one
# container (docs/containers.md). Everything that has to survive a new image
# is in the /data volume:
#
#   /data/raven              Raven's data folder: config.yml, the CA, uploads
#   /data/postgres/<major>   the database
#   /data/backup             the database as it was before the last upgrade
#
# Passwords, the CA and all keys are made here on the first start; the image
# holds none. A service that exits is started again, as systemd does it on a
# package install.
set -euo pipefail

VOL="${RAVEN_VOLUME:-/data}"
DATA="${RAVEN_DATA_FOLDER:-$VOL/raven}"
SHARE="${RAVEN_SHARE:-/usr/share/c4raven-setup}"
CONF="$DATA/config.yml"
CERT="$DATA/ca/certs/raven/raven.pem"
KEY="$DATA/ca/certs/raven/raven.nopass.key"
PGBIN=$(echo /usr/lib/postgresql/*/bin)
PGMAJOR=$(basename "$(dirname "$PGBIN")")
PGDATA="$VOL/postgres/$PGMAJOR"
export RAVEN_DATA_FOLDER="$DATA"
# RabbitMQ: a fixed node name, so the container's hostname does not matter,
# and nothing but its loopback.
export RABBITMQ_NODENAME=rabbit@localhost RABBITMQ_LOGS=- ERL_EPMD_ADDRESS=127.0.0.1
export RABBITMQ_SERVER_ADDITIONAL_ERL_ARGS="-kernel inet_dist_use_interface {127,0,0,1}"

# shellcheck source=packaging/docker/entrypoint-common.sh
. "$SHARE/packaging/docker/entrypoint-common.sh"
# shellcheck source=lib/installer.sh
. "$SHARE/lib/installer.sh"

# after-api CMD...: run CMD once the Raven API answers (the migrations are done).
if [ "${1:-}" = after-api ]; then
  shift
  wait_for "the Raven API" raven_up
  exec "$@"
# backup: dump the database into the volume (run-server.sh, before an upgrade).
elif [ "${1:-}" = backup ]; then
  install -d -m 700 "$VOL/backup"
  (cd / && as_user postgres pg_dump -U postgres -Fc raven) > "$VOL/backup/raven.dump.new"
  mv "$VOL/backup/raven.dump.new" "$VOL/backup/raven.dump"
  exit 0
elif [ $# -gt 0 ]; then
  exec "$@"
fi

# --- services -----------------------------------------------------------------
declare -A PIDS=()

exec_as() {  # USER CMD...
  local user=$1; shift
  if [ "$(id -u)" -eq 0 ]; then
    exec setpriv --reuid="$user" --regid="$user" --init-groups -- "$@"
  fi
  exec "$@"
}

service() {  # NAME -- becomes that service
  cd "$DATA"
  case "$1" in
    postgres)        exec_as postgres "$PGBIN/postgres" -D "$PGDATA" -c listen_addresses=127.0.0.1 ;;
    rabbitmq)        export HOME=/var/lib/rabbitmq; cd "$HOME"; exec_as rabbitmq /usr/lib/rabbitmq/bin/rabbitmq-server ;;
    raven)           exec_as raven raven ;;
    cot_parser)      exec_as raven "$0" after-api cot_parser ;;
    eud_handler)     exec_as raven "$0" after-api eud_handler ;;
    eud_handler_ssl) exec_as raven "$0" after-api eud_handler --ssl ;;
    mediamtx)        exec_as raven /opt/raven/mediamtx/mediamtx "$DATA/mediamtx/mediamtx.yml" ;;
    nginx)           exec nginx -g 'daemon off;' ;;
  esac
}

launch() {  # NAME [DELAY]
  ( trap - TERM INT; sleep "${2:-0}"; service "$1" ) &
  PIDS[$1]=$!
}

stop_all() {
  local n i
  trap '' TERM INT
  say "stopping"
  for n in "${!PIDS[@]}"; do
    [ "$n" = postgres ] || kill -TERM "${PIDS[$n]}" 2>/dev/null || true
  done
  for i in $(seq 1 20); do
    for n in "${!PIDS[@]}"; do
      [ "$n" = postgres ] || ! kill -0 "${PIDS[$n]}" 2>/dev/null || { sleep 1; continue 2; }
    done
    break
  done
  # INT: PostgreSQL's fast shutdown, which does not wait for clients.
  if [ -n "${PIDS[postgres]:-}" ]; then
    kill -INT "${PIDS[postgres]}" 2>/dev/null || true
    wait "${PIDS[postgres]}" || true
  fi
  exit 0
}
trap stop_all TERM INT

# --- database -------------------------------------------------------------------
psql_super() { (cd / && as_user postgres psql -U postgres "$@"); }
db_up() { as_user postgres "$PGBIN/pg_isready" -q -U postgres; }

database() {
  local other uri pw
  if [ ! -s "$PGDATA/PG_VERSION" ]; then
    other=$(cd "$VOL/postgres" 2>/dev/null && ls -d [0-9]* 2>/dev/null | head -n 1 || true)
    if [ -n "$other" ] && [ "$other" != "$PGMAJOR" ]; then
      say "the database in this volume was made by PostgreSQL $other and this image has $PGMAJOR."
      say "Nothing was changed. Start the previous image again, and see \"PostgreSQL versions\" in docs/containers.md."
      exit 1
    fi
    install -d -m 755 "$VOL/postgres"
    [ "$(id -u)" -ne 0 ] || chown postgres:postgres "$VOL/postgres"
    as_user postgres "$PGBIN/initdb" -D "$PGDATA" -U postgres -E UTF8 --locale=C.UTF-8 \
      --auth-local=peer --auth-host=scram-sha-256 >/dev/null
  fi
  install -d -m 2775 /run/postgresql
  [ "$(id -u)" -ne 0 ] || chown postgres:postgres /run/postgresql
  launch postgres
  wait_for "PostgreSQL" db_up
  uri=$(sed -n 's/^SQLALCHEMY_DATABASE_URI: *//p' "$CONF" 2>/dev/null || true)
  pw=$(ih_db_ensure_role psql_super raven "$uri")
  ih_ensure_db psql_super raven
  psql_super -qc 'ALTER DATABASE raven OWNER TO raven' -c 'GRANT ALL ON DATABASE raven TO raven'
  DB_URI="postgresql+psycopg://raven:$pw@127.0.0.1/raven"
}

# --- Raven's own files ------------------------------------------------------------
# config.yml beats the environment, so what this container was started with
# goes into it. Anything not given keeps its value.
configure() {
  local k yml="$DATA/mediamtx/mediamtx.yml"
  # RAVEN_ENABLE_MESHTASTIC: off for a data volume from before 2.5.29, which
  # dropped Meshtastic.
  local pairs=("SQLALCHEMY_DATABASE_URI=$DB_URI" RAVEN_ENABLE_MESHTASTIC=False)
  for k in RAVEN_DOMAIN RAVEN_MAP_ENABLE RAVEN_ENABLE_TCP_STREAMING_PORT; do
    [ -z "${!k:-}" ] || pairs+=("$k=${!k}")
  done
  cd "$DATA"
  export SQLALCHEMY_DATABASE_URI="$DB_URI"
  [ -f "$CONF" ] || as_raven flask raven generate-config
  IH_ROOT=/ as_raven bash -c '. "$1/lib/installer.sh"; shift; ih_config_set "$@"' _ "$SHARE" "$CONF" "${pairs[@]}"
  as_raven flask raven create-ca
  # Not idempotent: it would replace the certificate devices already know.
  [ -s "$CERT" ] || as_raven flask raven issue-server-certificate
  if [ ! -f "$yml" ]; then
    as_raven cp "$SHARE/mediamtx.yml" "$yml"
    IH_ROOT=/ as_raven bash -c '. "$1/lib/installer.sh"; shift; ih_mediamtx_fill "$@"' _ "$SHARE" \
      "$yml" "$DATA" "$CERT" "$KEY" "${RAVEN_PUBLIC_HOST:-${RAVEN_DOMAIN:-127.0.0.1}}" "$CONF"
  fi
}

render_nginx() {
  local f out
  mkdir -p /etc/nginx/conf.d /etc/nginx/stream.d
  for f in raven_http raven_https raven_certificate_enrollment mediamtx; do
    case "$f" in mediamtx) out=/etc/nginx/stream.d/$f.conf ;; *) out=/etc/nginx/conf.d/$f.conf ;; esac
    sed -e "s~SERVER_CERT_FILE~$CERT~g" -e "s~SERVER_KEY_FILE~$KEY~g" \
        -e "s~CA_CERT_FILE~$DATA/ca/ca.pem~g" -e "s~CA_CRL_FILE~$DATA/ca/ca.crl~g" \
        "$SHARE/nginx_configs/$f" > "$out"
    # A kernel without IPv6 refuses to listen on [::].
    [ -e /proc/net/if_inet6 ] || sed -i '/listen \[::\]/d' "$out"
  done
}

# nginx reads the revocation list only when it (re)loads; the packages use
# raven-crl-reload.path for this.
watch_crl() {
  local seen now
  seen=$(stat -c %Y "$DATA/ca/ca.crl" 2>/dev/null || true)
  while sleep 5; do
    now=$(stat -c %Y "$DATA/ca/ca.crl" 2>/dev/null || true)
    [ "$now" != "$seen" ] || continue
    seen=$now
    nginx -t -q && nginx -s reload || true
  done
}

install -d -m 755 "$VOL" "$DATA" "$DATA/logs" "$DATA/mediamtx" "$DATA/mediamtx/recordings"
[ "$(id -u)" -ne 0 ] || chown raven:raven "$DATA" "$DATA/logs" "$DATA/mediamtx" "$DATA/mediamtx/recordings"
database
configure
render_nginx
for s in rabbitmq mediamtx nginx; do launch "$s"; done
wait_for "RabbitMQ" bash -c 'exec 3<>/dev/tcp/127.0.0.1/5672'
for s in raven cot_parser eud_handler eud_handler_ssl; do launch "$s"; done
watch_crl &
# Makes sure the first admin account has to set its own password.
( cd "$DATA" && as_raven "$0" after-api python "$SHARE/seed_admin.py" || true ) &

while :; do
  rc=0 pid=""
  wait -n -p pid || rc=$?
  for s in "${!PIDS[@]}"; do
    if [ "${PIDS[$s]}" = "$pid" ]; then
      say "$s exited ($rc); starting it again in 5 seconds"
      launch "$s" 5
    fi
  done
done
