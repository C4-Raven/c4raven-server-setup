#!/bin/bash
# build-server-image.sh -- build the c4raven-server image: the whole Raven
# server in one container (docs/containers.md), with docker or podman.
#
#   packaging/docker/build-server-image.sh           # main tips of c4raven-server and c4raven-ui
#   SERVER_SHA=... UI_SHA=... packaging/docker/build-server-image.sh
#   packaging/docker/build-server-image.sh --save    # also write build/container/, the folder to
#                                          # copy to a machine without internet
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
# shellcheck source=packaging/docker/engine.sh
. "$HERE/engine.sh"
case "${1:-}" in ''|--save) ;; *) echo "usage: $0 [--save]" >&2; exit 2 ;; esac

IMAGE=localhost/c4raven-server
# trixie for PostgreSQL 17, so the database does not soon need a conversion.
export PYTHON_IMAGE="${PYTHON_IMAGE:-docker.io/library/python:3.12-slim-trixie}"
TARGET=server TAG="$IMAGE:latest" "$HERE/build-tak-image.sh"

ENGINE=$(container_engine)
version=$(git -C "$REPO/build/docker/context/c4raven-server" describe --tags --always)
"$ENGINE" tag "$IMAGE:latest" "$IMAGE:$version"
echo "Also tagged $IMAGE:$version"

if [ "${1:-}" = --save ]; then
  out="$REPO/build/container"
  rm -rf "$out"; mkdir -p "$out"
  # The docker format: both engines can load it.
  fmt=()
  if engine_is_podman "$ENGINE"; then fmt=(--format docker-archive --multi-image-archive); fi
  "$ENGINE" save "${fmt[@]}" "$IMAGE:latest" "$IMAGE:$version" | gzip > "$out/c4raven-server-image.tar.gz"
  cp "$HERE/run-server.sh" "$HERE/engine.sh" "$REPO/docs/containers.md" "$REPO/LICENSE" "$REPO/NOTICE" "$out/"
  echo "Saved to $out. On the other machine: sudo ./run-server.sh c4raven-server-image.tar.gz"
fi
