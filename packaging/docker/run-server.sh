#!/bin/bash
# run-server.sh -- start the Raven server container, or move it to a new
# image (docs/containers.md). Works with podman (as root) and docker.
#
#   sudo ./run-server.sh                  # the image that is already here
#   sudo ./run-server.sh IMAGE.tar.gz     # load this image file first (no internet needed)
#
# Run it again for every upgrade: the container is replaced, its data (config,
# CA, database, recordings) is in the c4raven-data volume and stays.
#
# Optional settings; left out, they keep the value they had:
#   RAVEN_DOMAIN                          this server's DNS name
#   RAVEN_PUBLIC_HOST                     address for WebRTC video (first start only)
#   RAVEN_MAP_ENABLE                      True or False
#   RAVEN_ENABLE_MESHTASTIC               True or False
#   RAVEN_ENABLE_TCP_STREAMING_PORT       True: unencrypted devices on 8088
# Where it runs:
#   RAVEN_ENGINE=docker|podman  RAVEN_IMAGE  RAVEN_CONTAINER  RAVEN_DATA_VOLUME
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=packaging/docker/engine.sh
. "$HERE/engine.sh"
IMAGE="${RAVEN_IMAGE:-localhost/c4raven-server:latest}"
NAME="${RAVEN_CONTAINER:-c4raven}"
VOLUME="${RAVEN_DATA_VOLUME:-c4raven-data}"

case "${1:-}" in -*) sed -n '2,/^set -e/{/^set -e/d;s/^# \{0,1\}//p}' "$0"; exit 2 ;; esac

ENGINE=$(container_engine)
restart=unless-stopped
extra=()
if engine_is_podman "$ENGINE"; then
  if [ "$(id -u)" -ne 0 ]; then
    echo "error: run this as root (sudo): Raven's ports 80 and 443 need it, and so does starting at boot." >&2
    exit 1
  fi
  restart=always   # what podman-restart.service looks for at boot
else
  extra+=(--log-opt max-size=50m --log-opt max-file=3)
fi

if [ -n "${1:-}" ]; then
  echo "Loading $1..."
  "$ENGINE" load -i "$1"
fi
if ! "$ENGINE" image inspect "$IMAGE" >/dev/null 2>&1; then
  echo "error: no image $IMAGE here. Build it with packaging/docker/build-server-image.sh, or give the image file: $0 IMAGE.tar.gz" >&2
  exit 1
fi

if "$ENGINE" container inspect "$NAME" >/dev/null 2>&1; then
  # 8088 was asked for earlier: publish it on the new container too.
  if [ -z "${RAVEN_ENABLE_TCP_STREAMING_PORT:-}" ] \
     && "$ENGINE" container inspect -f '{{.HostConfig.PortBindings}}' "$NAME" | grep -q 8088; then
    RAVEN_ENABLE_TCP_STREAMING_PORT=True
  fi
  if [ "$("$ENGINE" container inspect -f '{{.State.Running}}' "$NAME")" = true ]; then
    echo "Backing up the database (/data/backup in the volume)..."
    "$ENGINE" exec "$NAME" /usr/local/bin/c4raven-server-entrypoint backup
  fi
  "$ENGINE" stop -t 60 "$NAME" >/dev/null
  "$ENGINE" rm "$NAME" >/dev/null
fi

RAVEN_PUBLIC_HOST="${RAVEN_PUBLIC_HOST:-${RAVEN_DOMAIN:-$(hostname -I 2>/dev/null | awk '{print $1}')}}"
export RAVEN_PUBLIC_HOST
for k in RAVEN_PUBLIC_HOST RAVEN_DOMAIN RAVEN_MAP_ENABLE RAVEN_ENABLE_MESHTASTIC RAVEN_ENABLE_TCP_STREAMING_PORT; do
  if [ -n "${!k:-}" ]; then extra+=(--env "$k=${!k}"); fi
done
# The ports install.sh opens in the firewall; 8088 only when asked for.
for p in 80 443 8080 8443 8446 8089 8322 1936 8883 8554 1935 8189/udp 8890/udp; do
  extra+=(--publish "${p%/*}:$p")
done
case "${RAVEN_ENABLE_TCP_STREAMING_PORT:-}" in [Tt]rue) extra+=(--publish 8088:8088) ;; esac

"$ENGINE" run --detach --name "$NAME" --restart "$restart" --stop-timeout 60 \
  --security-opt no-new-privileges --shm-size 256m \
  --health-cmd 'curl -fsS -o /dev/null http://127.0.0.1:8081/api/health' \
  --health-interval 30s --health-start-period 300s \
  --volume "$VOLUME:/data" "${extra[@]}" "$IMAGE" >/dev/null

if [ "$restart" = always ]; then
  systemctl enable podman-restart.service \
    || echo "warning: could not enable podman-restart.service; Raven will not start by itself after a reboot." >&2
fi

echo "Waiting for Raven to come up (a minute or two the first time)..."
for _ in $(seq 1 150); do
  if "$ENGINE" exec "$NAME" curl -fsS -o /dev/null http://127.0.0.1:8081/api/health 2>/dev/null; then
    echo "Raven is running: https://$RAVEN_PUBLIC_HOST"
    echo "First login on a new install: username Admin, password 'password'; you then set your own."
    exit 0
  fi
  sleep 2
done
echo "Raven did not answer within 5 minutes. Look at: $ENGINE logs $NAME" >&2
exit 1
