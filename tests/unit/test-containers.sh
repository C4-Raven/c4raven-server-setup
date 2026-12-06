#!/bin/bash
# Unit tests for packaging/docker/: engine detection, run-server.sh's engine command
# lines, and static checks on the Dockerfile and compose file. docker and
# podman are stubs on PATH; nothing is built or started.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/lib/assert.sh
. "$HERE/../lib/assert.sh"
harness_paths
D="$REPO_DIR/packaging/docker"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# Folders of stubs: each logs its arguments and reports a running container.
engine_stub() {  # DIR NAME VERSION-TEXT [INFO-EXIT]
  mkdir -p "$TMP/$1"
  cat > "$TMP/$1/$2" << STUB
#!/bin/bash
echo "\$*" >> "$TMP/log"
case "\$*" in
  --version) echo "$3" ;;
  info) exit ${4:-0} ;;
  *State.Running*) echo true ;;
  *PortBindings*) cat "$TMP/ports" 2>/dev/null ;;
esac
exit 0
STUB
  chmod 755 "$TMP/$1/$2"
}
engine_stub both docker "Docker version 29"; engine_stub both podman "podman version 5.4.2"
engine_stub dead docker "Docker version 29" 1; engine_stub dead podman "podman version 5.4.2"
engine_stub podman podman "podman version 5.4.2"
engine_stub shim docker "podman version 5.4.2"
engine_stub docker docker "Docker version 29"

pick() { (PATH="$TMP/$1:/usr/bin:/bin"; . "$D/engine.sh"; container_engine 2>&1); }

echo "== engine detection"
t_eq "$(pick both)" docker "docker first when both work"
t_eq "$(pick dead)" podman "a docker that does not answer is passed over"
t_eq "$(RAVEN_ENGINE=podman pick both)" podman "RAVEN_ENGINE decides"
t_has "$(RAVEN_ENGINE=nosuchengine pick both)" "no working container engine" "nothing usable: says so"
t_true "podman behind a docker command is podman" -- bash -c "PATH='$TMP/shim':\$PATH; . '$D/engine.sh'; engine_is_podman docker"
t_false "docker is not podman" -- bash -c "PATH='$TMP/docker':\$PATH; . '$D/engine.sh'; engine_is_podman docker"

echo "== run-server.sh"
# As root for podman's check: a stub id. systemctl and hostname are stubs too.
for d in podman docker; do
  printf '#!/bin/bash\necho "systemctl $*" >> "%s/log"\n' "$TMP" > "$TMP/$d/systemctl"
  printf '#!/bin/bash\necho "192.0.2.7 10.0.0.1"\n' > "$TMP/$d/hostname"
  chmod 755 "$TMP/$d/systemctl" "$TMP/$d/hostname"
done
run() {  # STUBDIR UID [ARGS] -- prints the output, leaves the log
  local d=$1 uid=$2; shift 2
  : > "$TMP/log"
  printf '#!/bin/bash\necho %s\n' "$uid" > "$TMP/$d/id"; chmod 755 "$TMP/$d/id"
  RAVEN_ENGINE=$d PATH="$TMP/$d:/usr/bin:/bin" "$D/run-server.sh" "$@" 2>&1
}
out=$(run podman 1000)
t_has "$out" "run this as root" "podman without root: says so"
t_hasnt "$(cat "$TMP/log")" "run --detach" "and starts nothing"
out=$(run podman 0 img.tar.gz); log=$(cat "$TMP/log")
t_has "$out" "https://192.0.2.7" "prints the address"
t_has "$out" "username Admin" "the first account is Admin"
t_has "$log" "load -i img.tar.gz" "loads the image file"
t_has "$log" "exec c4raven /usr/local/bin/c4raven-server-entrypoint backup" "backs up the database before replacing the container"
t_has "$log" "--restart always" "podman: restart policy that counts at boot"
t_has "$log" "systemctl enable podman-restart.service" "podman: enables the boot service"
t_has "$log" "c4raven-data:/data" "data is in the volume"
t_has "$log" "--publish 8089:8089" "publishes the device port"
t_has "$log" "--publish 8189:8189/udp" "publishes UDP ports as UDP"
t_hasnt "$log" "8088" "8088 (unencrypted) is not published by default"
t_hasnt "$log" "volume rm" "never removes the volume"
t_hasnt "$log" "--privileged" "not privileged"
echo 'map[8088/tcp:[{ 8088}]]' > "$TMP/ports"
run podman 0 >/dev/null; t_has "$(cat "$TMP/log")" "--publish 8088:8088" "8088 asked for earlier stays published"
rm -f "$TMP/ports"
run docker 1000 >/dev/null; log=$(cat "$TMP/log")
t_has "$log" "--restart unless-stopped" "docker: restart policy"
t_hasnt "$log" "systemctl" "docker: no podman service"

echo "== Dockerfile and compose"
df=$(grep -v '^[[:space:]]*#' "$D/Dockerfile")
t_hasnt "$df" "--mount=" "no BuildKit-only RUN --mount"
t_hasnt "$df" "<<" "no heredocs"
t_hasnt "$df" "TARGETARCH" "no TARGETARCH (empty without BuildKit)"
t_hasnt "$df" "HEALTHCHECK" "no HEALTHCHECK (podman drops it from OCI images)"
t_eq "$(grep -cE '^ARG (PYTHON|NODE)_IMAGE=docker\.io/library/.*(bookworm|trixie)' "$D/Dockerfile")" 2 "base images are fully qualified Debian (plain x86-64)"
t_has "$df" "numpy<2.4" "numpy stays on a release that runs without x86-64-v2"
t_has "$df" "/var/lib/rabbitmq/.erlang.cookie" "the Erlang cookie does not stay in the image"
t_has "$df" "ssl-cert-snakeoil.key" "the packaged TLS key does not stay in the image"
t_false "compose: every image is fully qualified or built here" -- \
  bash -c 'grep -E "^ *image:" "$1" | grep -vE "docker\.io/|c4raven-tak"' _ "$D/docker-compose.tak.yml"
t_false "compose: every host path has an SELinux label" -- \
  bash -c 'grep -E "^ *- (\\$\{(RAVEN_DATA|TAK)_DIR|\.\.?/)" "$1" | grep -vE "[:,]z$"' _ "$D/docker-compose.tak.yml"

t_summary
