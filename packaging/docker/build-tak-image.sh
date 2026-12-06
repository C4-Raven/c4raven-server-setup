#!/bin/bash
# build-tak-image.sh -- build the c4raven-tak image ("Raven on TAK Server",
# the tak target of packaging/docker/Dockerfile) from pinned commits of c4raven-server
# and c4raven-ui plus this checkout's setup files, with docker or podman.
# build-server-image.sh uses it for the server target.
#
#   packaging/docker/build-tak-image.sh                      # main tips, tag c4raven-tak:latest
#   SERVER_SHA=... UI_SHA=... TAG=c4raven-tak:2.5.23 packaging/docker/build-tak-image.sh
#
# The sources are cloned here, on the host (which has the GitHub access), into
# build/docker/context; the image build itself needs no credentials.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
TARGET="${TARGET:-tak}"
TAG="${TAG:-c4raven-$TARGET:latest}"
CTX="$REPO/build/docker/context"
SERVER_URL="${SERVER_URL:-https://github.com/C4-Raven/c4raven-server.git}"
UI_URL="${UI_URL:-https://github.com/C4-Raven/c4raven-ui.git}"

# shellcheck source=packaging/docker/engine.sh
. "$HERE/engine.sh"
ENGINE=$(container_engine)
for f in lib/installer.sh lib/tak.sh nginx_configs/raven_tak_https nginx_configs/mediamtx \
         mediamtx.yml lib/rabbitmq.conf seed_admin.py packaging/rpm/proxy_params packaging/docker/nginx.conf \
         packaging/docker/c4raven-tak-entrypoint.sh packaging/docker/c4raven-server-entrypoint.sh packaging/docker/entrypoint-common.sh; do
  [ -f "$REPO/$f" ] || { echo "error: $f is missing from this checkout" >&2; exit 1; }
done

SERVER_SHA="${SERVER_SHA:-$(git ls-remote "$SERVER_URL" refs/heads/main | cut -f1)}"
UI_SHA="${UI_SHA:-$(git ls-remote "$UI_URL" refs/heads/main | cut -f1)}"
[ -n "$SERVER_SHA" ] && [ -n "$UI_SHA" ] || { echo "error: could not resolve SERVER_SHA / UI_SHA" >&2; exit 1; }

# shellcheck source=lib/installer.sh
. "$REPO/lib/installer.sh"
SUM_AMD64=$(ih_mediamtx_sha256 amd64)
SUM_ARM64=$(ih_mediamtx_sha256 arm64)

fetch() {  # URL SHA DIR -- a full clone (tags too: the version comes from them)
  if [ ! -d "$3/.git" ]; then
    git clone --quiet "$1" "$3"
  fi
  git -C "$3" fetch --quiet --tags origin
  git -C "$3" checkout --quiet --force "$2"
  git -C "$3" clean -fdxq
}

mkdir -p "$CTX"
fetch "$SERVER_URL" "$SERVER_SHA" "$CTX/c4raven-server"
fetch "$UI_URL" "$UI_SHA" "$CTX/c4raven-ui"
rm -rf "$CTX/setup"
mkdir -p "$CTX/setup"
tar -C "$REPO" --exclude=./build --exclude=./.git --exclude=./tests \
    --exclude=./packaging/docker/.env --exclude=./packaging/docker/raven-data -cf - . | tar -C "$CTX/setup" -xf -
printf '%s' "$SERVER_SHA" > "$CTX/setup/SERVER_SHA"
printf '%s' "$UI_SHA" > "$CTX/setup/UI_SHA"

# No secrets into an image layer.
python3 -I "$REPO/lib/check_no_secrets.py" "$CTX/setup" \
  || { echo "error: refusing to build the image (see above)" >&2; exit 1; }

"$ENGINE" build -f "$HERE/Dockerfile" --target "$TARGET" \
  ${PYTHON_IMAGE:+--build-arg "PYTHON_IMAGE=$PYTHON_IMAGE"} \
  --build-arg MEDIAMTX_SHA256_AMD64="$SUM_AMD64" \
  --build-arg MEDIAMTX_SHA256_ARM64="$SUM_ARM64" \
  --label "net.c4raven.server-sha=$SERVER_SHA" \
  --label "net.c4raven.ui-sha=$UI_SHA" \
  -t "$TAG" "$CTX"

echo
echo "Built $TAG"
echo "  c4raven-server @ $SERVER_SHA"
echo "  c4raven-ui     @ $UI_SHA"
