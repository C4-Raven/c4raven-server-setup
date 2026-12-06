# C4 Raven container images. Two targets share everything but the last stage:
#
#   server  the whole Raven server in one container (docs/containers.md)
#   tak     "Raven on TAK Server" (docs/tak-server-mode.md): one image, several
#           roles, run by docker-compose.tak.yml next to TAK's own containers
#
# Built by packaging/docker/build-server-image.sh and packaging/docker/build-tak-image.sh, with
# docker or podman, which put c4raven-server and c4raven-ui (at pinned
# commits) and the setup files into the build context:
#
#   context/c4raven-server/   context/c4raven-ui/   context/setup/
#
# Debian bases on purpose: Debian still targets plain x86-64. Rocky, Alma and
# UBI 9 images need x86-64-v2 and do not even start on a VM whose CPU type is
# kvm64 or qemu64. Image names are fully qualified for podman, and nothing
# here needs BuildKit.

ARG PYTHON_IMAGE=docker.io/library/python:3.12-slim-bookworm
ARG NODE_IMAGE=docker.io/library/node:22-bookworm-slim

# --- web UI -----------------------------------------------------------------
FROM ${NODE_IMAGE} AS ui
WORKDIR /src/c4raven-ui
COPY c4raven-ui/ ./
RUN corepack enable \
 && COREPACK_ENABLE_DOWNLOAD_PROMPT=0 yarn install --immutable \
 && COREPACK_ENABLE_DOWNLOAD_PROMPT=0 yarn build

# --- backend venv -------------------------------------------------------------
FROM ${PYTHON_IMAGE} AS backend
RUN apt-get update \
 && apt-get install -y --no-install-recommends build-essential libpq-dev libffi-dev libssl-dev git \
 && rm -rf /var/lib/apt/lists/*
# Poetry 2.2.1 and its dependencies, each wheel pinned by SHA-256, as the
# installers and build-offline.sh install it.
COPY setup/lib/poetry-requirements.txt /tmp/poetry-requirements.txt
RUN pip install --no-cache-dir --disable-pip-version-check --require-hashes --only-binary=:all: --no-deps \
      -r /tmp/poetry-requirements.txt \
 && poetry --version
# Same path as on a package install, so the venv's absolute paths hold. The
# checkout keeps its .git: the version comes from its tag (dynamic versioning).
# numpy 2.4 and later wheels need x86-64-v2 (illegal instruction without it);
# numpy is only a transitive dependency here, so the last 2.3 will do.
WORKDIR /opt/raven/c4raven-server
COPY c4raven-server/ ./
RUN poetry config virtualenvs.in-project true \
 && poetry install --only main --no-interaction --no-ansi \
 && pip --python .venv/bin/python install --no-cache-dir 'numpy<2.4' \
 && test -x .venv/bin/raven && test -x .venv/bin/cot_parser && test -x .venv/bin/raven_tak_feed \
 && test -f raven/tak/helper/raven_tak_helper.py

# --- mediamtx -----------------------------------------------------------------
FROM ${PYTHON_IMAGE} AS mediamtx
ARG MEDIAMTX_VERSION=1.13.0
ARG MEDIAMTX_SHA256_AMD64
ARG MEDIAMTX_SHA256_ARM64
RUN apt-get update && apt-get install -y --no-install-recommends curl ca-certificates && rm -rf /var/lib/apt/lists/*
RUN set -eu; \
    arch=$(dpkg --print-architecture); \
    case "$arch" in \
      amd64) sum="$MEDIAMTX_SHA256_AMD64" ;; \
      arm64) sum="$MEDIAMTX_SHA256_ARM64" ;; \
      *) echo "unsupported arch $arch" >&2; exit 1 ;; \
    esac; \
    test -n "$sum" || { echo "MEDIAMTX_SHA256_* build args are required" >&2; exit 1; }; \
    curl -fsSL -o /tmp/mtx.tar.gz \
      "https://github.com/bluenviron/mediamtx/releases/download/v${MEDIAMTX_VERSION}/mediamtx_v${MEDIAMTX_VERSION}_linux_${arch}.tar.gz"; \
    echo "$sum  /tmp/mtx.tar.gz" | sha256sum -c -; \
    mkdir -p /opt/mediamtx; tar -xzf /tmp/mtx.tar.gz -C /opt/mediamtx mediamtx LICENSE

# --- runtime, common to both images --------------------------------------------
FROM ${PYTHON_IMAGE} AS runtime
ARG RAVEN_UID=990
# nginx (+stream) for the web UI and the RTSPS/RTMPS/MQTTS listeners; ffmpeg
# for Raven's web copies of video streams.
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      nginx libnginx-mod-stream libpq5 openssl curl ca-certificates ffmpeg util-linux \
 && rm -rf /var/lib/apt/lists/* \
 && rm -f /etc/nginx/sites-enabled/default \
 && groupadd --system --gid "$RAVEN_UID" raven \
 && useradd --system --uid "$RAVEN_UID" --gid raven --home-dir /opt/raven --shell /usr/sbin/nologin raven \
 && mkdir -p /opt/raven/data /var/www/html/raven \
 && chown raven:raven /opt/raven /opt/raven/data

COPY --from=backend /opt/raven/c4raven-server /opt/raven/c4raven-server
COPY --from=ui /src/c4raven-ui/dist/ /var/www/html/raven/
# GPLv3: the web UI's source, LICENSE and NOTICE go with the built files
COPY c4raven-ui/ /usr/share/c4raven-ui-source/
COPY --from=mediamtx /opt/mediamtx /opt/raven/mediamtx
COPY setup/ /usr/share/c4raven-setup/
COPY setup/packaging/docker/nginx.conf /etc/nginx/nginx.conf
RUN cp /usr/share/c4raven-setup/packaging/rpm/proxy_params /etc/nginx/proxy_params

ENV RAVEN_FEDHUB_ENABLE=False \
    RAVEN_MEDIAMTX_ENABLE=True \
    FLASK_APP=raven.app \
    PATH=/opt/raven/c4raven-server/.venv/bin:$PATH

# --- the whole Raven server ------------------------------------------------------
FROM runtime AS server
# Fixed uids: the database files in the volume must still belong to postgres
# in the next image. The packages make a database cluster, an Erlang cookie
# and a TLS key when they are installed; none may be shared by every install
# of the image, so the cluster is not made and the two secrets are deleted in
# the same layer. The deprecated_features line is for RabbitMQ 4 (see
# ih_rabbitmq_setup in lib/installer.sh).
RUN groupadd --system --gid 991 postgres \
 && useradd --system --uid 991 --gid postgres --home-dir /var/lib/postgresql --shell /bin/bash postgres \
 && mkdir -p /etc/postgresql-common/createcluster.d \
 && echo 'create_main_cluster = false' > /etc/postgresql-common/createcluster.d/raven.conf \
 && apt-get update \
 && apt-get install -y --no-install-recommends postgresql rabbitmq-server \
 && rm -rf /var/lib/apt/lists/* /var/lib/rabbitmq/.erlang.cookie /var/lib/rabbitmq/mnesia \
      /etc/ssl/private/ssl-cert-snakeoil.key /etc/ssl/certs/ssl-cert-snakeoil.pem \
 && cp /usr/share/c4raven-setup/packaging/docker/rabbitmq_enabled_plugins /etc/rabbitmq/enabled_plugins \
 && cp /usr/share/c4raven-setup/lib/rabbitmq.conf /etc/rabbitmq/rabbitmq.conf \
 && echo 'deprecated_features.permit.transient_nonexcl_queues = true' >> /etc/rabbitmq/rabbitmq.conf \
 && install -m 755 /usr/share/c4raven-setup/packaging/docker/c4raven-server-entrypoint.sh /usr/local/bin/c4raven-server-entrypoint
ENV RAVEN_DATA_FOLDER=/data/raven
VOLUME ["/data"]
ENTRYPOINT ["/usr/local/bin/c4raven-server-entrypoint"]

# --- Raven on TAK Server ---------------------------------------------------------
FROM runtime AS tak
# openjdk for TAK's makeCert.sh (keytool) in the helper role
RUN apt-get update \
 && apt-get install -y --no-install-recommends openjdk-17-jre-headless \
 && rm -rf /var/lib/apt/lists/* \
 && mkdir -p /run/raven-tak-helper /var/lib/raven-tak-helper \
 && install -m 755 /usr/share/c4raven-setup/packaging/docker/c4raven-tak-entrypoint.sh /usr/local/bin/c4raven-tak-entrypoint
ENV RAVEN_DATA_FOLDER=/opt/raven/data \
    RAVEN_TAK_SERVER_MODE=True
VOLUME ["/opt/raven/data"]
ENTRYPOINT ["/usr/local/bin/c4raven-tak-entrypoint"]
CMD ["web"]
