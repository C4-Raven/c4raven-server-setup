#!/bin/bash
# Unit tests for lib/installer.sh and lib/nginx_clear_ssl_cert.py -- the
# retry, container-detection, resume and migration-check helpers shared by
# install.sh, the .deb postinst and the RPM's configure.sh -- plus static
# checks that the install paths actually use them.
#
# No containers, no root, no network. Container/systemd detection is pointed
# at fixture trees through IH_ROOT; git clones are local file:// repos.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/lib/assert.sh
. "$HERE/../lib/assert.sh"
harness_paths

LIB="$REPO_DIR/lib/installer.sh"
[ -f "$LIB" ] || t_skip_all "lib/installer.sh does not exist"
# shellcheck source=lib/installer.sh
. "$LIB"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# ===========================================================================
echo "== ih_retry"
# ===========================================================================
export IH_RETRY_DELAY=0
COUNT="$TMP/count"
flaky() {  # fails until it has been called $1 times
  local n
  n=$(( $(cat "$COUNT" 2>/dev/null || echo 0) + 1 ))
  echo "$n" > "$COUNT"
  [ "$n" -ge "$1" ]
}
rm -f "$COUNT"
t_true "succeeds once the command does (3rd attempt of 5)" -- ih_retry -n 5 flaky 3
t_eq "$(cat "$COUNT")" 3 "stops retrying after the first success"
rm -f "$COUNT"
t_false "gives up after -n attempts" -- ih_retry -n 2 flaky 3
t_eq "$(cat "$COUNT")" 2 "ran exactly -n times"
rc=0; ih_retry -n 2 sh -c 'exit 7' 2>/dev/null || rc=$?
t_eq "$rc" 7 "returns the command's own exit status"
out=$(ih_retry -n 2 false 2>&1 || true)
t_has "$out" "giving up after 2 attempts" "says it gave up, and after how many"
t_has "$out" "attempt 1/2 failed" "reports each failed attempt"
t_true "a command that succeeds first time is run once" -- ih_retry true
# Under set -e the caller must survive a failing attempt.
t_true "a failing attempt does not trip the caller's set -e" -- \
  bash -c "set -euo pipefail; . '$LIB'; IH_RETRY_DELAY=0; n=0; f() { n=\$((n+1)); [ \$n -ge 2 ]; }; ih_retry -n 3 f; echo ok"

# ===========================================================================
echo "== container / systemd detection"
# ===========================================================================
mkroot() {  # mkroot NAME -> empty fixture root
  local r="$TMP/root-$1"
  mkdir -p "$r/proc/1" "$r/proc/sys/kernel" "$r/run"
  echo "6.8.0-generic" > "$r/proc/sys/kernel/osrelease"
  echo "0::/init.scope" > "$r/proc/1/cgroup"
  printf '%s' "$r"
}

R=$(mkroot vm); echo systemd > "$R/proc/1/comm"; mkdir -p "$R/run/systemd/system"
t_false "a VM is not a container" -- env IH_ROOT="$R" IH_CONTAINER_ENV= bash -c ". '$LIB'; ih_container_kind"
t_true  "systemd PID 1 + /run/systemd/system = booted" -- env IH_ROOT="$R" bash -c ". '$LIB'; ih_systemd_booted"
t_true  "ih_require_systemd passes on a systemd host" -- env IH_ROOT="$R" bash -c ". '$LIB'; ih_require_systemd"

R=$(mkroot docker-bash); echo bash > "$R/proc/1/comm"; touch "$R/.dockerenv"
t_eq "$(IH_ROOT="$R" IH_CONTAINER_ENV='' ih_container_kind)" docker "/.dockerenv means docker"
t_false "plain docker (bash as PID 1) is not systemd-booted" -- env IH_ROOT="$R" bash -c ". '$LIB'; ih_systemd_booted"
out=$(IH_ROOT="$R" IH_CONTAINER_ENV='' ih_require_systemd 2>&1); rc=$?
t_ne "$rc" 0 "ih_require_systemd fails in a container without systemd"
t_has "$out" "PID 1 here is 'bash'" "names what PID 1 actually is"
t_has "$out" "container (docker)" "says it is a docker container"
t_has "$out" "--privileged --cgroupns=host" "gives the systemd container flags"
t_has "$out" "--tmpfs /run --tmpfs /run/lock" "including the tmpfs mounts"
t_has "$out" "/sys/fs/cgroup:/sys/fs/cgroup:rw" "and the cgroup mount"
t_has "$out" "--systemd=always" "and the podman equivalent"
t_has "$out" "Dockerfile.ubuntu-24.04" "points at the ready-made test images"
t_true "RAVEN_SKIP_SYSTEMD_CHECK=1 bypasses it" -- env IH_ROOT="$R" RAVEN_SKIP_SYSTEMD_CHECK=1 bash -c ". '$LIB'; ih_require_systemd"

# Flags in the message must match what the harness itself uses.
for f in --privileged --cgroupns=host "--tmpfs /run" "--tmpfs /run/lock" "/sys/fs/cgroup:/sys/fs/cgroup:rw"; do
  t_has "$(engine_run_flags docker amd64 | tr '\n' ' ')" "$f" "harness engine_run_flags also uses $f"
done

R=$(mkroot docker-stale); echo sh > "$R/proc/1/comm"; mkdir -p "$R/run/systemd/system"; touch "$R/.dockerenv"
t_false "a stale /run/systemd/system in an image layer does not fool it" -- env IH_ROOT="$R" bash -c ". '$LIB'; ih_systemd_booted"

R=$(mkroot docker-systemd); echo systemd > "$R/proc/1/comm"; mkdir -p "$R/run/systemd/system"; touch "$R/.dockerenv"
t_true "a systemd container (the test images) passes" -- env IH_ROOT="$R" bash -c ". '$LIB'; ih_require_systemd"

R=$(mkroot podman); echo catatonit > "$R/proc/1/comm"; touch "$R/run/.containerenv"
t_eq "$(IH_ROOT="$R" IH_CONTAINER_ENV='' ih_container_kind)" podman "/run/.containerenv means podman"

R=$(mkroot cgroup); echo node > "$R/proc/1/comm"; echo "0::/kubepods/besteffort/pod1/abc" > "$R/proc/1/cgroup"
t_eq "$(IH_ROOT="$R" IH_CONTAINER_ENV='' ih_container_kind)" container "a kubepods cgroup means a container"

R=$(mkroot envvar); echo bash > "$R/proc/1/comm"
t_eq "$(IH_ROOT="$R" IH_CONTAINER_ENV=lxc ih_container_kind)" lxc "\$container=lxc is honoured"

R=$(mkroot wsl); echo init > "$R/proc/1/comm"; echo "5.15.0-microsoft-standard-WSL2" > "$R/proc/sys/kernel/osrelease"
t_eq "$(IH_ROOT="$R" IH_CONTAINER_ENV='' ih_container_kind)" wsl "WSL is recognised"
out=$(IH_ROOT="$R" IH_CONTAINER_ENV='' ih_require_systemd 2>&1)
t_has "$out" "systemd=true" "WSL gets the wsl.conf fix, not docker flags"
t_hasnt "$out" "--privileged" "and no docker flags"

R=$(mkroot bare-nosystemd); echo runit > "$R/proc/1/comm"
out=$(IH_ROOT="$R" IH_CONTAINER_ENV='' ih_require_systemd 2>&1); rc=$?
t_ne "$rc" 0 "a non-container without systemd also fails early"
t_has "$out" "systemd does not appear to be running" "with a plain explanation"

# ===========================================================================
echo "== parsers"
# ===========================================================================
URI="postgresql+psycopg://raven:0123abcd@127.0.0.1/raven"
t_eq "$(ih_uri_password "$URI")" 0123abcd "password out of a psycopg URI"
t_eq "$(ih_uri_user "$URI")" raven "user out of a psycopg URI"
t_false "no password in a URI without one" -- ih_uri_password "postgresql://raven@127.0.0.1/raven"
t_false "no password in garbage" -- ih_uri_password "not a uri"
t_false "no password in an empty string" -- ih_uri_password ""
t_eq "$(ih_uri_user "postgresql+psycopg://raven_placeholder:POSTGRESQL_PASSWORD@127.0.0.1/raven")" raven_placeholder \
     "generate-config's placeholder URI has user raven_placeholder (so install.sh will not try it for raven)"

cat > "$TMP/env" <<'EOF'
RAVEN_DATA_FOLDER=/opt/raven/data
RAVEN_FEDHUB_ENABLE=True
QUOTED="with space"
RAVEN_FEDHUB_ENABLE=False
EOF
t_eq "$(ih_env_value "$TMP/env" RAVEN_DATA_FOLDER)" /opt/raven/data "env value"
t_eq "$(ih_env_value "$TMP/env" RAVEN_FEDHUB_ENABLE)" False "the last assignment wins, as in systemd"
t_eq "$(ih_env_value "$TMP/env" QUOTED)" "with space" "quotes stripped"
t_false "missing key" -- ih_env_value "$TMP/env" NOPE
t_false "missing file" -- ih_env_value "$TMP/nope" RAVEN_DATA_FOLDER

# ===========================================================================
echo "== ih_answers_set (install.sh's RAVEN_DOMAIN in .install-answers)"
# ===========================================================================
# IH_ROOT set: written as this user, no sudo.
ANS="$TMP/answers"
printf '%s\n' 'RAVEN_DOMAIN=old.example.org' 'RAVEN_FEDHUB_MODE=docker' 'RAVEN_FEDHUB_HOST=hub.example.org' \
  'RAVEN_FEDHUB_VERSION=5.5-RELEASE-1' 'RAVEN_FEDHUB_DECLINED=0' 'RAVEN_DOMAIN=older.example.org' > "$ANS"
chmod 644 "$ANS"
IH_ROOT="$TMP" ih_answers_set "$ANS" RAVEN_DOMAIN new.example.org
t_eq "$(grep -c '^RAVEN_DOMAIN=' "$ANS")" 1 "one RAVEN_DOMAIN line left"
t_eq "$(ih_env_value "$ANS" RAVEN_DOMAIN)" new.example.org "RAVEN_DOMAIN updated"
t_eq "$(ih_env_value "$ANS" RAVEN_FEDHUB_MODE)" docker "install-fedhub.sh's RAVEN_FEDHUB_MODE kept"
t_eq "$(ih_env_value "$ANS" RAVEN_FEDHUB_HOST)" hub.example.org "RAVEN_FEDHUB_HOST kept"
t_eq "$(ih_env_value "$ANS" RAVEN_FEDHUB_VERSION)" 5.5-RELEASE-1 "RAVEN_FEDHUB_VERSION kept"
t_eq "$(ih_env_value "$ANS" RAVEN_FEDHUB_DECLINED)" 0 "RAVEN_FEDHUB_DECLINED kept"
t_eq "$(stat -c %a "$ANS")" 600 "mode 600"
IH_ROOT="$TMP" ih_answers_set "$ANS" RAVEN_DOMAIN ""
t_true "an empty domain is remembered as RAVEN_DOMAIN= (no domain)" -- grep -qx 'RAVEN_DOMAIN=' "$ANS"
t_eq "$(wc -l < "$ANS" | tr -d ' ')" 5 "and nothing else is added or lost"
rm -f "$TMP/new-answers"
IH_ROOT="$TMP" ih_answers_set "$TMP/new-answers" RAVEN_DOMAIN d.example.org
t_eq "$(cat "$TMP/new-answers")" "RAVEN_DOMAIN=d.example.org" "a missing file is created with just the key"
t_false "a missing directory is an error (install.sh stops, as before)" -- \
  env IH_ROOT="$TMP" bash -c '. "$1"; ih_answers_set "$2" RAVEN_DOMAIN x 2>/dev/null' _ "$LIB" "$TMP/no-such-dir/answers"

# ===========================================================================
echo "== ih_heads_match"
# ===========================================================================
t_true  "same single head" -- ih_heads_match "d3f1a7c95b20" "d3f1a7c95b20"
t_true  "whitespace/newlines and order do not matter" -- ih_heads_match $'b2\na1\n' "a1 b2"
t_false "database behind the code" -- ih_heads_match "b8e4d2a6c913" "d3f1a7c95b20"
t_false "empty database (no alembic_version rows)" -- ih_heads_match "" "d3f1a7c95b20"
t_false "both empty is not 'at head'" -- ih_heads_match "" ""
t_false "a missing branch head" -- ih_heads_match "a1" "a1 b2"

# ===========================================================================
echo "== ih_clone_repo (resume over an interrupted clone)"
# ===========================================================================
if command -v git >/dev/null 2>&1; then
  runner() { bash -c "$1"; }
  export GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@e GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@e
  git init -q "$TMP/upstream" && git -C "$TMP/upstream" commit -q --allow-empty -m init
  UP="file://$TMP/upstream"

  t_true "fresh clone" -- ih_clone_repo runner "$UP" "$TMP/w/fresh"
  t_true "result is a real checkout" -- git -C "$TMP/w/fresh" rev-parse --verify HEAD
  t_false "no .partial left behind" -- test -e "$TMP/w/fresh.partial"

  echo local > "$TMP/w/fresh/local-change"
  t_true "existing good checkout: no-op" -- ih_clone_repo runner "$UP" "$TMP/w/fresh"
  t_true "and local files in it are kept (never reset)" -- test -f "$TMP/w/fresh/local-change"

  mkdir -p "$TMP/w/broken" && git init -q "$TMP/w/broken"   # .git but no HEAD commit
  t_true "broken partial clone is replaced" -- ih_clone_repo runner "$UP" "$TMP/w/broken"
  t_true "now a real checkout" -- git -C "$TMP/w/broken" rev-parse --verify HEAD
  t_true "the broken one was moved aside, not deleted" -- bash -c "ls -d '$TMP'/w/broken.broken.* >/dev/null"

  mkdir -p "$TMP/w/plain" && echo x > "$TMP/w/plain/file"
  t_true "a non-git directory in the way is moved aside too" -- ih_clone_repo runner "$UP" "$TMP/w/plain"

  t_false "an unreachable URL fails (after its retries)" -- \
    env IH_RETRY_ATTEMPTS=2 bash -c ". '$LIB'; runner() { bash -c \"\$1\"; }; ih_clone_repo runner 'file://$TMP/nope' '$TMP/w/nope'"
  t_false "and leaves no half-made target" -- test -e "$TMP/w/nope"
else
  t_ok "git not installed -- clone tests skipped"
fi

# ===========================================================================
echo "== the install paths use all this"
# ===========================================================================
INS="$REPO_DIR/install.sh"
POST="$REPO_DIR/packaging/debian/c4raven-server.postinst"
CONFSH="$REPO_DIR/packaging/rpm/configure.sh"

line_of() { grep -n -m1 -- "$2" "$1" | cut -d: -f1; }
t_true "install.sh fetches lib/installer.sh" -- grep -q 'lib/installer.sh' "$INS"
l_check=$(line_of "$INS" '^if ! ih_require_systemd')
l_pkgs=$(line_of "$INS" 'ih_retry pkg_refresh')
t_ne "$l_check" "" "install.sh calls ih_require_systemd"
[ -n "$l_check" ] && [ -n "$l_pkgs" ] && [ "$l_check" -lt "$l_pkgs" ] \
  && t_ok "the systemd check runs before any package is installed" \
  || t_no "the systemd check runs before any package is installed" "check at line $l_check, packages at $l_pkgs"
t_hasnt "$(cat "$INS")" "already exists -- enter its password" "install.sh no longer prompts for the DB password on a re-run"
t_true "install.sh guards issue-server-certificate (it wipes certs/raven/)" -- \
  grep -q 'test -s "$DATA_DIR/ca/certs/raven/raven.pem"' "$INS"
t_true "install.sh retries the network-bound steps" -- \
  bash -c "grep -q 'ih_retry pkg_install' '$INS' && grep -q 'ih_retry node_install' '$INS' && grep -q 'yarn install --immutable' '$INS' && grep -q 'ih_retry run_as_app \"cd .*poetry install' '$INS'"
t_true "install.sh clones through ih_clone_repo (partial-clone safe)" -- \
  bash -c "[ \$(grep -c '^ih_clone_repo run_as_app' '$INS') -eq 2 ]"
t_true "install.sh no longer clones with a bare git clone" -- bash -c "! grep -q 'run_as_app \"git clone' '$INS'"
t_true "install.sh ends with a health check that verifies migrations" -- \
  bash -c "grep -q 'ih_heads_match' '$INS' && grep -q 'alembic_version' '$INS'"
t_true "install.sh's REPO_RAW stays a single ^REPO_RAW= line (tests/methods/install-sh.sh rewrites it)" -- \
  bash -c "[ \$(grep -c '^REPO_RAW=' '$INS') -eq 1 ]"
# Four: Turnstile, the public domain, the web map and port 8088. Federation Hub's questions are
# install-fedhub.sh's own, and the matrix skips that step (RAVEN_FEDHUB_SKIP=1).
t_true "install.sh does not add [y/n] questions the matrix does not answer" -- \
  bash -c "[ \$(grep -v '^[[:space:]]*#' '$INS' | grep -c 'ask_yn \"') -eq 4 ]"

for f in "$INS" "$POST" "$CONFSH" "$REPO_DIR/update.sh"; do
  # A key in config.yml overrides the env var of the same name; the server
  # team asked that existing installs NOT get it written in (2.3.0 notes).
  t_true "$(basename "$f") does not pin RAVEN_CONNECTION_PROFILE_REQUIRE_AUTH into config.yml" -- \
    bash -c "! grep -v '^[[:space:]]*#' '$f' | grep -q 'RAVEN_CONNECTION_PROFILE_REQUIRE_AUTH'"
  t_true "$(basename "$f") pre-creates the service log files owned by the app user (error-log API reads them)" -- \
    grep -q 'raven.log' "$f"
done
for f in "$POST" "$CONFSH"; do
  t_true "$(basename "$f") checks for systemd before configuring" -- grep -q 'ih_require_systemd' "$f"
  t_true "$(basename "$f") verifies migrations reached head" -- grep -q 'ih_heads_match' "$f"
done
t_true "build-deb.sh ships lib/installer.sh" -- grep -qE 'lib/installer.sh" "\$(STAGE|PKGDATA)' "$REPO_DIR/tools/build-deb.sh"
t_true "build-rpm.sh ships lib/installer.sh" -- grep -q 'lib/installer.sh" "$STAGE' "$REPO_DIR/packaging/rpm/build-rpm.sh"

for f in raven_http raven_certificate_enrollment raven_certificate_enrollment_domain; do
  t_true "nginx_configs/$f clears a client-supplied X-Ssl-Cert" -- \
    grep -q 'proxy_set_header X-Ssl-Cert "";' "$REPO_DIR/nginx_configs/$f"
done
n_backend=$(grep -c 'proxy_pass http://127.0.0.1:8081' "$REPO_DIR/nginx_configs/raven_http")
n_clear=$(grep -c 'X-Ssl-Cert ""' "$REPO_DIR/nginx_configs/raven_http")
t_eq "$n_clear" "$n_backend" "raven_http clears X-Ssl-Cert in every location that proxies to the backend"

# ===========================================================================
echo "== nginx_clear_ssl_cert.py (existing installs' nginx files)"
# ===========================================================================
NCS="$REPO_DIR/lib/nginx_clear_ssl_cert.py"
if command -v python3 >/dev/null 2>&1 && command -v git >/dev/null 2>&1 \
   && git -C "$REPO_DIR" cat-file -e 4f27bd8:nginx_configs/raven_http 2>/dev/null; then
  mkdir -p "$TMP/ngx"
  # The templates as they were before the fix = what an existing install has.
  for f in raven_http raven_certificate_enrollment raven_certificate_enrollment_domain; do
    git -C "$REPO_DIR" show "4f27bd8:nginx_configs/$f" > "$TMP/ngx/$f"
  done
  ln -s "$TMP/ngx/raven_http" "$TMP/ngx/enabled_raven_http"
  python3 "$NCS" "$TMP/ngx/enabled_raven_http" "$TMP/ngx/raven_certificate_enrollment" "$TMP/ngx/raven_certificate_enrollment_domain" >/dev/null
  t_true "a sites-enabled symlink stays a symlink" -- test -L "$TMP/ngx/enabled_raven_http"
  for f in raven_http raven_certificate_enrollment raven_certificate_enrollment_domain; do
    t_eq "$(grep -c 'X-Ssl-Cert ""' "$TMP/ngx/$f")" "$(grep -c 'X-Ssl-Cert ""' "$REPO_DIR/nginx_configs/$f")" \
         "patching an old $f clears X-Ssl-Cert in as many locations as the new template"
  done
  before=$(cat "$TMP/ngx/"raven_* | md5sum)
  out=$(python3 "$NCS" "$TMP/ngx/"raven_*)
  t_eq "$(cat "$TMP/ngx/"raven_* | md5sum)" "$before" "second run changes nothing (idempotent)"
  t_has "$out" "in 0 location(s)" "and says so"
  cp "$REPO_DIR/nginx_configs/raven_https" "$TMP/ngx/https"
  python3 "$NCS" "$TMP/ngx/https" >/dev/null
  t_true "mTLS locations that set X-Ssl-Cert from the verified cert are left alone" -- \
    grep -q 'X-Ssl-Cert $ssl_client_escaped_cert' "$TMP/ngx/https"
  rc=0; python3 "$NCS" "$TMP/ngx/does-not-exist" 2>/dev/null || rc=$?
  t_eq "$rc" 2 "unreadable file: exit 2"
  t_true "update.sh applies it with a backup and nginx -t" -- \
    bash -c "grep -q 'nginx_clear_ssl_cert.py' '$REPO_DIR/update.sh' && grep -q 'nginx -t' '$REPO_DIR/update.sh'"
else
  t_ok "no python3/git history -- nginx patcher tests skipped"
fi

# /oauth: TAKX/CloudTAK put the password in the query string, so it must not be logged.
if command -v python3 >/dev/null 2>&1; then
  NCS="$REPO_DIR/lib/nginx_clear_ssl_cert.py"
  mkdir -p "$TMP/ngx-oauth"
  for f in raven_certificate_enrollment raven_certificate_enrollment_domain; do
    t_eq "$(grep -A3 'location /oauth' "$REPO_DIR/nginx_configs/$f" | grep -c 'access_log off')" 1 \
         "the $f template does not log /oauth"
    # An existing install's copy: the template without that line.
    grep -v 'access_log off\|never log it' "$REPO_DIR/nginx_configs/$f" > "$TMP/ngx-oauth/$f"
  done
  out=$(python3 "$NCS" "$TMP/ngx-oauth/"raven_*)
  t_has "$out" "stopped logging /oauth in 1" "the patcher adds access_log off to an existing install's /oauth"
  for f in raven_certificate_enrollment raven_certificate_enrollment_domain; do
    t_eq "$(grep -A3 'location /oauth' "$TMP/ngx-oauth/$f" | grep -c 'access_log off')" 1 "patched $f stops logging /oauth"
  done
  before=$(cat "$TMP/ngx-oauth/"raven_* | md5sum)
  out=$(python3 "$NCS" "$TMP/ngx-oauth/"raven_*)
  t_eq "$(cat "$TMP/ngx-oauth/"raven_* | md5sum)" "$before" "a second /oauth run changes nothing"
  t_has "$out" "stopped logging /oauth in 0" "and says so"
fi

# 8322/1936: nginx must not reach MediaMTX from 127.0.0.1, which Raven lets publish without a password.
if command -v python3 >/dev/null 2>&1; then
  NCS="$REPO_DIR/lib/nginx_clear_ssl_cert.py"
  t_eq "$(grep -c 'proxy_bind 127.0.0.2;' "$REPO_DIR/nginx_configs/mediamtx")" 2 "the mediamtx stream template binds both TLS proxies to 127.0.0.2"
  mkdir -p "$TMP/ngx-bind"
  grep -v 'proxy_bind\|Connect from 127.0.0.2\|ffmpeg) without a password' "$REPO_DIR/nginx_configs/mediamtx" > "$TMP/ngx-bind/mediamtx"
  t_eq "$(grep -c proxy_bind "$TMP/ngx-bind/mediamtx")" 0 "an existing install's stream file has no proxy_bind"
  out=$(python3 "$NCS" "$TMP/ngx-bind/mediamtx")
  t_has "$out" "bound 2 video proxy(ies) to 127.0.0.2" "the patcher binds an existing install's 8322 and 1936 proxies"
  t_eq "$(grep -A1 'proxy_pass 127.0.0.1:8554;' "$TMP/ngx-bind/mediamtx" | grep -c 'proxy_bind 127.0.0.2;')" 1 "8322 is bound"
  t_eq "$(grep -A1 'proxy_pass 127.0.0.1:1935;' "$TMP/ngx-bind/mediamtx" | grep -c 'proxy_bind 127.0.0.2;')" 1 "1936 is bound"
  out=$(python3 "$NCS" "$TMP/ngx-bind/mediamtx")
  t_has "$out" "bound 0 video proxy(ies)" "a second run changes nothing"
fi

# ===========================================================================
echo "== Federation Hub step (ih_fedhub_step -> c4raven-updater's install-fedhub.sh)"
# ===========================================================================
# A local stand-in for c4raven-updater whose install-fedhub.sh records its
# arguments, the RAVEN_* environment and its stdin, and exits $FH_RC. Nothing
# here touches the network or the system.
if command -v git >/dev/null 2>&1; then
  export GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@e GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@e
  FH="$TMP/fh"
  mkdir -p "$FH/updater" "$FH/home" "$FH/out" "$FH/root-tty/dev" "$FH/root-notty"
  printf '%s\n' '#!/bin/bash' \
    'printf "%s\n" "$@" > "$FH_OUT/args"' \
    'env | grep "^RAVEN_" | sort > "$FH_OUT/env"' \
    'cat > "$FH_OUT/stdin"' \
    'pwd > "$FH_OUT/pwd"' \
    'echo "fake install-fedhub.sh ran"' \
    'exit "${FH_RC:-0}"' > "$FH/updater/install-fedhub.sh"
  git -C "$FH/updater" init -q && git -C "$FH/updater" add . && git -C "$FH/updater" commit -q -m init
  echo "typed-answer" > "$FH/root-tty/dev/tty"
  export FH_OUT="$FH/out"

  # fh_run [VAR=VAL ...] -- one call in a clean subshell: none of the
  # caller's RAVEN_FEDHUB_* leak in, HOME has no ~/c4raven-updater, stdin
  # carries text the step must not consume. Sets FH_GOT (exit), FH_LOG
  # (output) and FH_REST (what was left of stdin afterwards).
  fh_run() {
    local dest="$FH/w/$RANDOM$RANDOM"
    rm -f "$FH/out/"*
    FH_LOG=$(printf 'REST-OF-INSTALL-SH\n' | env -u RAVEN_FEDHUB_SKIP -u RAVEN_FEDHUB_DEB -u RAVEN_FEDHUB_ARTIFACT \
      HOME="$FH/home" UPDATER_REPO="file://$FH/updater" IH_ROOT="$FH/root-notty" IH_RETRY_DELAY=0 "$@" \
      bash -c '. "$1"; rc=0; ih_fedhub_step raven /opt/raven /opt/raven/data "$2" "$3" || rc=$?; echo "RC=$rc"; echo "LEFT=$(cat)"' \
      _ "$LIB" "${FH_DOMAIN-tak.example.org}" "$dest" 2>&1)
    FH_GOT=$(printf '%s\n' "$FH_LOG" | sed -n 's/^RC=//p')
    FH_REST=$(printf '%s\n' "$FH_LOG" | sed -n 's/^LEFT=//p')
    FH_DEST="$dest"
  }
  fh_args() { tr '\n' ' ' < "$FH/out/args" 2>/dev/null; }

  # --- skipping without asking (unattended / CI) ---
  fh_run RAVEN_FEDHUB_SKIP=1
  t_eq "$FH_GOT" 2 "RAVEN_FEDHUB_SKIP=1: skipped (2)"
  t_false "RAVEN_FEDHUB_SKIP=1: c4raven-updater is not even cloned" -- test -e "$FH_DEST"
  t_has "$FH_LOG" "install-fedhub.sh --artifact" "a skip prints the add-it-later guide"
  fh_run RAVEN_FEDHUB_DEB=
  t_eq "$FH_GOT" 2 "legacy RAVEN_FEDHUB_DEB= (set but empty) still means skip"
  t_false "RAVEN_FEDHUB_DEB=: nothing is cloned" -- test -e "$FH_DEST"
  t_false "RAVEN_FEDHUB_DEB=: install-fedhub.sh is not run" -- test -e "$FH/out/args"
  fh_run RAVEN_FEDHUB_ARTIFACT=
  t_eq "$FH_GOT" 2 "RAVEN_FEDHUB_ARTIFACT= (set but empty) means skip too"
  fh_run RAVEN_FEDHUB_DEB= RAVEN_FEDHUB_ARTIFACT=/srv/fh.zip
  t_eq "$FH_GOT" 0 "an artifact path wins over a legacy empty RAVEN_FEDHUB_DEB"

  # --- the call itself ---
  fh_run
  t_eq "$FH_GOT" 0 "install-fedhub.sh exit 0: the step reports installed (0)"
  t_true "c4raven-updater was cloned into the given directory" -- test -f "$FH_DEST/install-fedhub.sh"
  t_eq "$(cat "$FH/out/pwd" 2>/dev/null)" "$FH_DEST" "it runs from its own checkout (not install.sh's private temp dir)"
  t_eq "$(cat "$FH/out/env" 2>/dev/null | tr '\n' ' ')" \
       "RAVEN_DATA_DIR=/opt/raven/data RAVEN_DOMAIN=tak.example.org RAVEN_HOME=/opt/raven RAVEN_USER=raven " \
       "it gets RAVEN_USER/RAVEN_HOME/RAVEN_DATA_DIR/RAVEN_DOMAIN from install.sh's layout"
  t_eq "$(fh_args)" " " "with a domain and no artifact: no arguments (the domain goes in as RAVEN_DOMAIN)"
  t_hasnt "$(fh_args)" "--host" "never --host: a remembered hub host must win over install.sh's domain"
  t_eq "$FH_REST" "REST-OF-INSTALL-SH" "it does not read the inherited stdin (curl | bash: the rest of install.sh)"
  t_eq "$(cat "$FH/out/stdin")" "" "with no terminal its stdin is /dev/null (it skips non-interactively)"
  fh_run IH_ROOT="$FH/root-tty"
  t_eq "$(cat "$FH/out/stdin")" "typed-answer" "with a terminal its stdin is /dev/tty, so it can prompt"
  FH_DOMAIN="" fh_run
  t_hasnt "$(fh_args)" "--host" "no domain: no --host"
  t_true "no domain: RAVEN_DOMAIN is passed empty" -- grep -qx 'RAVEN_DOMAIN=' "$FH/out/env"
  fh_run RAVEN_FEDHUB_DEB=/srv/takserver-fed-hub_5.5_all.deb
  t_eq "$(fh_args)" "--artifact /srv/takserver-fed-hub_5.5_all.deb " \
       "legacy RAVEN_FEDHUB_DEB=PATH becomes --artifact PATH"
  fh_run RAVEN_FEDHUB_ARTIFACT=/srv/fedhub-docker.zip RAVEN_FEDHUB_DEB=/srv/old.deb
  t_eq "$(fh_args)" "--artifact /srv/fedhub-docker.zip " \
       "RAVEN_FEDHUB_ARTIFACT wins over RAVEN_FEDHUB_DEB"

  # --- its exit codes never fail the install ---
  fh_run FH_RC=2
  t_eq "$FH_GOT" 2 "install-fedhub.sh exit 2: skipped (2)"
  t_has "$FH_LOG" "Federation Hub skipped" "and says so"
  t_has "$FH_LOG" "git clone https://github.com/C4-Raven/c4raven-updater.git ~/c4raven-updater" "with the add-it-later guide"
  fh_run FH_RC=1
  t_eq "$FH_GOT" 1 "install-fedhub.sh exit 1: failed (1)"
  t_has "$FH_LOG" "Federation Hub setup failed (install-fedhub.sh exit 1)" "and says so"
  t_has "$FH_LOG" "./finish-install.sh also check for it" "with the guide"
  fh_run FH_RC=7
  t_eq "$FH_GOT" 1 "any other non-zero exit is a failure (1)"
  out=$(env -u RAVEN_FEDHUB_SKIP -u RAVEN_FEDHUB_DEB -u RAVEN_FEDHUB_ARTIFACT HOME="$FH/home" \
    UPDATER_REPO="file://$FH/updater" IH_ROOT="$FH/root-notty" FH_RC=1 \
    bash -c 'set -euo pipefail; trap "echo ERR-TRAP" ERR; . "$1"; FEDHUB_RC=0; ih_fedhub_step raven /opt/raven /opt/raven/data d "$2" < /dev/null || FEDHUB_RC=$?; echo "carried on with $FEDHUB_RC"' \
    _ "$LIB" "$FH/w/sete" 2>&1)
  t_has "$out" "carried on with 1" "under set -euo pipefail, install.sh's '|| FEDHUB_RC=\$?' call carries on"
  t_hasnt "$out" "ERR-TRAP" "and does not trip install.sh's ERR trap"

  # --- getting the installer ---
  fh_run UPDATER_REPO="file://$FH/no-such-repo"
  t_eq "$FH_GOT" 1 "clone fails and no other copy: failed (1), not fatal"
  t_has "$FH_LOG" "Could not download c4raven-updater" "says the download failed"
  t_has "$FH_LOG" "install-fedhub.sh --artifact" "and prints the guide"
  mkdir -p "$FH/home/c4raven-updater" && cp "$FH/updater/install-fedhub.sh" "$FH/home/c4raven-updater/"
  fh_run UPDATER_REPO="file://$FH/no-such-repo"
  t_eq "$FH_GOT" 0 "clone fails (offline): an existing ~/c4raven-updater copy is used instead"
  rm -rf "$FH/home/c4raven-updater"
  git clone -q "file://$FH/updater" "$FH/w/existing"
  rm -f "$FH/w/existing/install-fedhub.sh" && git -C "$FH/w/existing" commit -qam gone
  git -C "$FH/w/existing" remote set-url origin "file://$FH/no-such-repo"
  fh_run_existing() {
    printf '' | env -u RAVEN_FEDHUB_SKIP -u RAVEN_FEDHUB_DEB -u RAVEN_FEDHUB_ARTIFACT HOME="$FH/home" \
      UPDATER_REPO="file://$FH/no-such-repo" IH_ROOT="$FH/root-notty" \
      bash -c '. "$1"; rc=0; ih_fedhub_step raven /opt/raven /opt/raven/data "" "$2" || rc=$?; echo "RC=$rc"' _ "$LIB" "$FH/w/existing" 2>&1
  }
  out=$(fh_run_existing)
  t_has "$out" "RC=1" "an existing checkout without install-fedhub.sh (an old updater, diverged): failed, not fatal"
  t_has "$out" "Could not update $FH/w/existing, and the copy there has no install-fedhub.sh" "says the update failed and the copy is unusable"
  t_has "$out" "mv $FH/w/existing $FH/w/existing.old." "and gives the exact fix (move it aside, nothing deleted)"
  t_has "$out" "git clone file://$FH/no-such-repo $FH/w/existing" "  ... then re-clone"
  t_true "the existing checkout is left untouched" -- test -d "$FH/w/existing/.git"
  git -C "$FH/w/existing" reset -q --hard HEAD~1
  git -C "$FH/w/existing" remote set-url origin "file://$FH/updater"
  printf '%s\n' '#!/bin/bash' 'echo "updated installer"; exit 0' > "$FH/updater/install-fedhub.sh"
  git -C "$FH/updater" commit -qam update
  out=$(printf '' | env -u RAVEN_FEDHUB_SKIP -u RAVEN_FEDHUB_DEB -u RAVEN_FEDHUB_ARTIFACT HOME="$FH/home" \
      IH_ROOT="$FH/root-notty" bash -c '. "$1"; ih_fedhub_step raven /opt/raven /opt/raven/data "" "$2"; echo "RC=$?"' _ "$LIB" "$FH/w/existing" 2>&1)
  t_has "$out" "updated installer" "an existing checkout is fast-forwarded (git pull --ff-only) before use"
  t_has "$out" "RC=0" "and its result is reported"

  # A checkout that has install-fedhub.sh but cannot be fast-forwarded (local
  # commit = diverged) is used, with a visible warning on stdout.
  printf '%s\n' '#!/bin/bash' 'echo "local installer"; exit 0' > "$FH/w/existing/install-fedhub.sh"
  git -C "$FH/w/existing" commit -qam local
  printf '%s\n' '#!/bin/bash' 'echo "newer upstream"; exit 0' > "$FH/updater/install-fedhub.sh"
  git -C "$FH/updater" commit -qam newer
  out=$(printf '' | env -u RAVEN_FEDHUB_SKIP -u RAVEN_FEDHUB_DEB -u RAVEN_FEDHUB_ARTIFACT HOME="$FH/home" \
      IH_ROOT="$FH/root-notty" bash -c '. "$1"; ih_fedhub_step raven /opt/raven /opt/raven/data "" "$2"; echo "RC=$?"' _ "$LIB" "$FH/w/existing" 2>/dev/null)
  t_has "$out" "WARNING: could not update $FH/w/existing (it is 1 commit(s) behind its remote)" "diverged checkout: a visible warning (stdout) saying how far behind"
  t_has "$out" "local installer" "  ... and its own install-fedhub.sh is used, local changes kept"
  t_has "$out" "git pull --ff-only" "  ... with how to update it"

  # Something that is not a git checkout at the target is never cloned over.
  mkdir -p "$FH/w/plain" && echo keep > "$FH/w/plain/file"
  out=$(env HOME="$FH/home" UPDATER_REPO="file://$FH/updater" IH_RETRY_DELAY=0 \
      bash -c '. "$1"; ih_updater_checkout "$2"; echo "RC=$?"' _ "$LIB" "$FH/w/plain" 2>&1)
  t_has "$out" "RC=1" "a non-checkout directory at the target: not usable (1)"
  t_eq "$(ls "$FH/w/plain")" "file" "  ... and left exactly as it was"

  # Ctrl-C at install-fedhub.sh's prompt ends only that step. Its own process
  # group (setsid), so `kill -INT 0` reaches just this test's shells, as a
  # terminal's Ctrl-C reaches install.sh and its children.
  if command -v setsid >/dev/null 2>&1; then
    printf '%s\n' '#!/bin/bash' 'kill -INT 0; sleep 1; exit 130' > "$FH/w/existing/install-fedhub.sh"
    git -C "$FH/w/existing" commit -qam ctrl-c
    out=$(printf '' | env -u RAVEN_FEDHUB_SKIP -u RAVEN_FEDHUB_DEB -u RAVEN_FEDHUB_ARTIFACT HOME="$FH/home" \
        IH_ROOT="$FH/root-notty" setsid bash -c '. "$1"; trap "echo OLD-TRAP" USR1; trap -- "echo ORIG-INT" INT; rc=0; ih_fedhub_step raven /opt/raven /opt/raven/data "" "$2" || rc=$?; echo "RC=$rc"; echo "carried on"; trap -p INT' _ "$LIB" "$FH/w/existing" 2>&1)
    t_has "$out" "carried on" "Ctrl-C during install-fedhub.sh does not end install.sh"
    t_has "$out" "RC=2" "  ... the step is reported as skipped (2)"
    t_has "$out" "interrupted (Ctrl-C)" "  ... and says so"
    t_has "$out" "ORIG-INT" "  ... and the caller's own INT trap is restored afterwards"
  else
    t_ok "setsid not installed -- Ctrl-C test skipped"
  fi
else
  t_ok "git not installed -- Federation Hub step tests skipped"
fi

# --- install.sh's side of it (static: install.sh is never run here) ---
t_true "install.sh calls ih_fedhub_step with the Raven layout and the domain" -- \
  grep -q '^ih_fedhub_step "$APP_USER" "$APP_HOME" "$DATA_DIR" "$DOMAIN" "$UPDATER_DIR" || FEDHUB_RC=\$?$' "$INS"
t_true "install.sh keeps the updater in ~/c4raven-updater unless that path is not a checkout" -- \
  grep -q '^UPDATER_DIR="$HOME/c4raven-updater"$' "$INS"
t_false "install.sh never puts the updater in its temp dir (deleted at exit)" -- \
  grep -q 'UPDATER_DIR="$INSTALLER_DIR' "$INS"
t_true "install.sh's fallback is a kept directory beside ~/c4raven-updater" -- \
  grep -q '^  UPDATER_DIR="$HOME/c4raven-updater.clone"$' "$INS"
t_true "install.sh updates only RAVEN_DOMAIN in .install-answers (keeps install-fedhub.sh's answers)" -- \
  grep -q '^ih_answers_set "$ANSWERS_FILE" RAVEN_DOMAIN "$DOMAIN"$' "$INS"
t_false "install.sh no longer overwrites .install-answers with tee" -- \
  grep -q 'tee "$ANSWERS_FILE"' "$INS"
t_true "c4raven-updater is fetched with low-speed and timeout limits" -- \
  bash -c "grep -q 'http.lowSpeedLimit=1000' '$LIB' && grep -q 'http.lowSpeedTime=20' '$LIB' && grep -q 'timeout \"\\\${IH_GIT_TIMEOUT' '$LIB'"
t_true "the clone is retried at most twice" -- grep -q 'ih_retry -n 2 _ih_shallow_clone' "$LIB"
guide=$(ih_fedhub_guide)
t_has "$guide" "normal sudo-capable user (not" "the guide says to run it as the normal sudo user (scriptlets run as root)"
t_has "$guide" "No internet on this server" "the guide covers offline servers (copy a checkout over)"
l_fh=$(line_of "$INS" '^ih_fedhub_step ')
l_up=$(line_of "$INS" 'api/health 2>/dev/null; then break')
l_admin=$(line_of "$INS" '^step "Hardening the first administrator account"')
[ -n "$l_fh" ] && [ -n "$l_up" ] && [ -n "$l_admin" ] && [ "$l_up" -lt "$l_fh" ] && [ "$l_fh" -lt "$l_admin" ] \
  && t_ok "the Federation Hub step runs after the services are up and before the admin-account step" \
  || t_no "the Federation Hub step runs after the services are up and before the admin-account step" "up $l_up, fedhub $l_fh, admin $l_admin"
t_false "install.sh no longer installs MongoDB or the .deb itself" -- \
  grep -Eq 'mongodb-org|pkg_install "\$FEDHUB|ask_yn "Do you already have a takserver' "$INS"
t_true "install.sh's health check only warns about Federation Hub" -- \
  bash -c "grep -q 'hc_warn \"Federation Hub setup failed' '$INS' && ! grep -q 'hc_fail \"Federation Hub' '$INS'"
t_true "install.sh repeats the add-it-later guide near the end when it was skipped or failed" -- \
  bash -c "tail -n 40 '$INS' | grep -q 'ih_fedhub_guide'"
l_guide=$(grep -n 'ih_fedhub_guide$' "$INS" | tail -n 1 | cut -d: -f1)
l_signin=$(grep -n 'ih_sign_in_block' "$INS" | tail -n 1 | cut -d: -f1)
[ -n "$l_guide" ] && [ -n "$l_signin" ] && [ "$l_guide" -lt "$l_signin" ] \
  && t_ok "install.sh prints the sign-in after the Federation Hub guide, so it is last on screen" \
  || t_no "install.sh prints the sign-in after the Federation Hub guide, so it is last on screen" "guide $l_guide, sign-in $l_signin"
t_true "install.sh keeps RAVEN_FEDHUB_ENABLE's default in .raven-secrets.env" -- \
  grep -q 'RAVEN_FEDHUB_ENABLE=$(secret_or RAVEN_FEDHUB_ENABLE False)' "$INS"
t_true "the install-sh matrix method skips Federation Hub (no TAK.gov artifact in CI)" -- \
  grep -q 'RAVEN_FEDHUB_SKIP=1 bash install.sh' "$REPO_DIR/tests/methods/install-sh.sh"

DETAILS="$REPO_DIR/docs/install-details.md"
t_true "the install details' backup guide matches ih_fedhub_guide" -- \
  bash -c "grep -qF './install-fedhub.sh --artifact \"/path/to/takserver-fed-hub_X_all.deb\"' '$DETAILS'"
t_true "the install details document RAVEN_FEDHUB_SKIP and RAVEN_FEDHUB_ARTIFACT" -- \
  bash -c "grep -q 'RAVEN_FEDHUB_SKIP' '$DETAILS' && grep -q 'RAVEN_FEDHUB_ARTIFACT' '$DETAILS'"

for f in "$POST" "$CONFSH"; do
  t_true "$(basename "$f") prints the Federation Hub add-it-later guide (it cannot prompt)" -- \
    grep -q '^[[:space:]]*ih_fedhub_guide$' "$f"
done

# ---------------------------------------------------------------- ih_ensure_db
# A fake psql: FAKE_DB_EXISTS / FAKE_DB_ENC / FAKE_TABLES / FAKE_T1_ENC describe
# the cluster; every statement it is asked to run is appended to $FAKE_LOG.
FAKE_PSQL='fake_psql() {
  local sql="${*: -1}"; printf "%s\n" "$sql" >> "$FAKE_LOG"
  case "$sql" in
    "SELECT 1 FROM pg_database"*) [ "$FAKE_DB_EXISTS" = 1 ] && echo 1 ;;
    *"FROM pg_database WHERE datname='"'"'template1'"'"'") echo "$FAKE_T1_ENC" ;;
    "SELECT pg_encoding_to_char"*) echo "$FAKE_DB_ENC" ;;
    "SELECT count(*)"*) echo "$FAKE_TABLES" ;;
    "DROP DATABASE raven WITH (FORCE);") [ "${FAKE_OLD_PG:-0}" = 1 ] && return 1 ;;
  esac
  return 0
}'
ensure_db() {  # EXISTS ENC TABLES T1_ENC [OLD_PG] -> prints "rc=N" then the SQL log
  local log; log=$(mktemp)
  FAKE_LOG=$log FAKE_DB_EXISTS=$1 FAKE_DB_ENC=$2 FAKE_TABLES=$3 FAKE_T1_ENC=$4 FAKE_OLD_PG=${5:-0} \
    bash -c "set -euo pipefail; . '$LIB'; $FAKE_PSQL; rc=0; ih_ensure_db fake_psql raven >/dev/null 2>&1 || rc=\$?; echo rc=\$rc; cat \"\$FAKE_LOG\"" 2>&1
  rm -f "$log"
}
out=$(ensure_db 0 "" "" UTF8)
t_has "$out" "rc=0" "ih_ensure_db: a missing database is created"
t_has "$out" "CREATE DATABASE raven;" "ih_ensure_db: from template1 when the cluster is UTF8"
out=$(ensure_db 0 "" "" SQL_ASCII)
t_has "$out" "ENCODING 'UTF8' LC_COLLATE 'C.UTF-8' LC_CTYPE 'C.UTF-8' TEMPLATE template0" \
  "ih_ensure_db: from template0 as UTF8 when the cluster is SQL_ASCII"
out=$(ensure_db 1 UTF8 5 UTF8)
t_has "$out" "rc=0" "ih_ensure_db: an existing UTF8 database is fine"
t_hasnt "$out" "DROP DATABASE" "ih_ensure_db: an existing UTF8 database is never dropped"
t_hasnt "$out" "CREATE DATABASE" "ih_ensure_db: nor recreated"
out=$(ensure_db 1 SQL_ASCII 0 SQL_ASCII)
t_has "$out" "DROP DATABASE raven WITH (FORCE);" "ih_ensure_db: an empty SQL_ASCII database is dropped"
t_has "$out" "ENCODING 'UTF8'" "ih_ensure_db: and recreated as UTF8"
t_has "$out" "rc=0" "ih_ensure_db: and succeeds"
out=$(ensure_db 1 SQL_ASCII 0 SQL_ASCII 1)
t_has "$out" "DROP DATABASE raven;" "ih_ensure_db: PostgreSQL < 13 falls back to a plain DROP DATABASE"
out=$(ensure_db 1 SQL_ASCII 12 SQL_ASCII)
t_has "$out" "rc=1" "ih_ensure_db: a SQL_ASCII database holding data is refused"
t_hasnt "$out" "DROP DATABASE" "ih_ensure_db: and never dropped"
for f in "$REPO_DIR/install.sh" "$POST" "$CONFSH"; do
  t_true "$(basename "$f") creates the database through ih_ensure_db" -- \
    grep -q 'ih_ensure_db ' "$f"
done

# ===========================================================================
echo "== ih_ensure_hostname_resolves"
# ===========================================================================
HROOT="$TMP/hroot"; mkdir -p "$HROOT/etc"
fake_getent_yes() { return 0; }
fake_getent_no() { return 2; }
printf '127.0.0.1\tlocalhost\n127.0.1.1\tubuntu-26.04-Template\n' > "$HROOT/etc/hosts"
out=$(IH_ROOT="$HROOT" IH_HOSTNAME=ubuntu-26.04-Template IH_GETENT=fake_getent_yes ih_ensure_hostname_resolves; echo "rc=$?")
t_has "$out" "rc=0" "hostname: a resolving short name is left alone"
t_eq "$(grep -c . "$HROOT/etc/hosts")" 2 "hostname: and /etc/hosts is not touched"
out=$(IH_ROOT="$HROOT" IH_HOSTNAME=ubuntu-26.04-Template IH_GETENT=fake_getent_no ih_ensure_hostname_resolves; echo "rc=$?")
t_has "$out" "rc=0" "hostname: an unresolvable short name is fixed"
t_true "hostname: '127.0.1.1 ubuntu-26' (the part before the first dot) is added" -- \
  grep -qP '^127\.0\.1\.1\tubuntu-26\t' "$HROOT/etc/hosts"
t_true "hostname: the original lines are kept" -- grep -qP '^127\.0\.1\.1\tubuntu-26\.04-Template$' "$HROOT/etc/hosts"
t_true "hostname: a backup is kept" -- compgen -G "$HROOT/etc/hosts.bak-*"
t_has "$out" "added '127.0.1.1 ubuntu-26' to /etc/hosts" "hostname: and it says so"
out=$(IH_ROOT="$HROOT" IH_HOSTNAME='bad_name' IH_GETENT=fake_getent_no ih_ensure_hostname_resolves 2>&1; echo "rc=$?")
t_has "$out" "rc=1" "hostname: a name that is not a plain hostname is not written"
t_hasnt "$(cat "$HROOT/etc/hosts")" "bad_name" "hostname: and /etc/hosts does not get it"
t_true "packaging/offline/install.sh fixes the hostname before apt installs anything" -- \
  awk '/^ensure_hostname_resolves$/ { f = 1 } /"\$\{APT\[@\]\}" update/ { exit !f }' "$REPO_DIR/packaging/offline/install.sh"
# ===========================================================================
echo "== offline bundle install.sh: Federation Hub"
# ===========================================================================
OFFINST="$REPO_DIR/packaging/offline/install.sh"
# shellcheck source=tests/lib/offline-fedhub.sh
. "$REPO_DIR/tests/lib/offline-fedhub.sh"
offline_fedhub_tests "$OFFINST" noble amd64 install.sh takserver-fed-hub_5.6-RELEASE-10_all.deb takserver-fed-hub_5.5-RELEASE-58_all.deb
t_true "Federation Hub is asked about before anything changes (before /etc/hosts and apt)" -- \
  awk '/fh_decide$/ { f = 1 } /^ensure_hostname_resolves$/ { exit !f }' "$OFFINST"
t_true "and installed after the package" -- \
  awk '/install -y --no-install-recommends "\$\{REINSTALL/ { f = 1 } /^  fh_step$/ { exit !f }' "$OFFINST"
t_true "only for c4raven-server (not in TAK Server mode)" -- \
  grep -q '^\[ "\$PKG" != c4raven-server \] || fh_decide$' "$OFFINST"
t_true "the package's setup is told this script handles Federation Hub" -- grep -q 'export RAVEN_FEDHUB_HANDLED=1' "$OFFINST"
t_true "and then the postinst says nothing about it" -- grep -q 'RAVEN_FEDHUB_HANDLED:-0' "$POST"

for f in "$REPO_DIR/install.sh" "$POST" "$CONFSH"; do
  t_true "$(basename "$f") runs ih_ensure_hostname_resolves" -- grep -q 'ih_ensure_hostname_resolves' "$f"
done
t_true "ih_rabbitmq_setup (TAK Server mode) runs it too" -- \
  bash -c "sed -n '/^ih_rabbitmq_setup() {/,/^}/p' '$LIB' | grep -q ih_ensure_hostname_resolves"

# ===========================================================================
echo "== first administrator"
# ===========================================================================
t_eq "$(ih_first_login "$(printf 'noise\nFirst login: username '"'Admin'"', x\n')")" \
  "First login: username 'Admin', x" "ih_first_login picks seed_admin.py's line"
t_eq "$(ih_first_login 'Nothing to do'; echo "rc=$?")" "rc=0" "ih_first_login: nothing, and no failure, when there is none"
t_eq "$(ih_sign_in_block "First login: username 'Admin', password 'password' -- you'll be required to set a real password immediately.")" \
  "$(printf 'Sign in with:\n  Username: Admin\n  Password: password   (you set your own at the first sign-in)')" \
  "ih_sign_in_block lays out the username and password on their own lines"
t_eq "$(ih_sign_in_block 'something else')" "something else" "ih_sign_in_block prints a line it can't read as it is"
t_eq "$(ih_sign_in_block ''; echo "rc=$?")" "rc=0" "ih_sign_in_block: nothing for an empty line"
t_true "the default sign-in hint names Admin and password" -- bash -c '. "$1"; ih_default_login_hint | grep -q "Admin.*password"' _ "$REPO_DIR/lib/installer.sh"
for f in install.sh install-tak.sh packaging/rpm/configure.sh packaging/rpm/configure-tak.sh packaging/debian/c4raven-server.postinst packaging/debian/c4raven-tak.postinst; do
  t_true "$f repeats seed_admin.py's First login line" -- grep -qF 'ih_first_login "$' "$REPO_DIR/$f"
done
t_false "no installer names the first account 'administrator' itself" -- \
  grep -rnE "['\"]administrator['\"]" "$REPO_DIR"/install.sh "$REPO_DIR"/install-tak.sh "$REPO_DIR"/packaging

# ===========================================================================
echo "== ih_poetry_install (pinned, hashed Poetry)"
# ===========================================================================
# A stand-in python: `-m venv DIR` makes DIR/bin/{python,poetry}; the venv's
# python records its pip arguments. RUN runs as "the app user" with HOME in
# the sandbox.
PH="$TMP/poetry-home"; mkdir -p "$PH" "$TMP/pybin"
cat > "$TMP/pybin/fakepy" <<'EOF'
#!/bin/bash
[ "$1 $2" = "-m venv" ] || exit 9
mkdir -p "$3/bin"
printf '#!/bin/bash\necho "pip $*" >> "%s/pip.log"\n' "$POETRY_TEST_LOG" > "$3/bin/python"
printf '#!/bin/bash\necho "Poetry (version 2.2.1)"\n' > "$3/bin/poetry"
chmod +x "$3/bin/python" "$3/bin/poetry"
EOF
chmod +x "$TMP/pybin/fakepy"
export POETRY_TEST_LOG="$TMP"
as_fake_app() { HOME="$PH" bash -c "$1"; }
REQ="$TMP/reqs.txt"
printf 'poetry==2.2.1 \\\n    --hash=sha256:%064d\n' 0 > "$REQ"
rm -f "$TMP/pip.log"
t_true "ih_poetry_install installs from the hashed requirements" -- \
  ih_poetry_install as_fake_app "$TMP/pybin/fakepy" "$REQ"
t_true "  ... copies them where the app user can read them" -- cmp -s "$REQ" "$PH/.local/share/pypoetry/requirements.txt"
pipargs=$(cat "$TMP/pip.log" 2>/dev/null)
for a in "-m pip install" --require-hashes --only-binary=:all: --no-deps "-r $PH/.local/share/pypoetry/requirements.txt"; do
  t_has "$pipargs" "$a" "  ... pip runs with $a"
done
t_eq "$(readlink "$PH/.local/bin/poetry")" "$PH/.local/share/pypoetry/venv/bin/poetry" \
  "  ... ~/.local/bin/poetry points into ~/.local/share/pypoetry/venv (install.python-poetry.org's layout)"
rm -f "$TMP/pip.log"
printf 'poetry==2.2.1\n' > "$TMP/nohash.txt"
t_false "ih_poetry_install refuses requirements without hashes" -- \
  ih_poetry_install as_fake_app "$TMP/pybin/fakepy" "$TMP/nohash.txt"
t_false "  ... and refuses a missing file" -- ih_poetry_install as_fake_app "$TMP/pybin/fakepy" "$TMP/nope.txt"
t_false "  ... running no pip" -- test -e "$TMP/pip.log"

PR="$REPO_DIR/lib/poetry-requirements.txt"
t_true "lib/poetry-requirements.txt pins poetry 2.3.4" -- grep -q '^poetry==2\.3\.4 ' "$PR"
t_eq "$(grep -cE '^[A-Za-z0-9_.-]+==' "$PR")" "$(grep -cE '^[A-Za-z0-9_.-]+==[^ ]+( ; [^\\]+)? \\$' "$PR")" \
  "  ... every requirement is name==version (one version, no ranges)"
t_eq "$(awk '/^[A-Za-z0-9_.-]+==/ {if (p && !h) bad++; p=1; h=0} /--hash=sha256:[0-9a-f]{64}/ {h=1} END {if (p && !h) bad++; print bad+0}' "$PR")" 0 \
  "  ... and every one has at least one sha256"
for f in install.sh install-tak.sh packaging/rpm/configure.sh packaging/rpm/configure-tak.sh packaging/debian/c4raven-server.postinst packaging/debian/c4raven-tak.postinst; do
  t_false "$f does not pipe install.python-poetry.org into python" -- grep -q 'install.python-poetry.org' "$REPO_DIR/$f"
  t_true "$f installs Poetry through ih_poetry_install" -- grep -q 'ih_poetry_install run_as_app' "$REPO_DIR/$f"
done
t_true "install.sh fetches lib/poetry-requirements.txt" -- grep -q 'REPO_RAW/lib/poetry-requirements.txt' "$REPO_DIR/install.sh"
t_true "install-tak.sh fetches lib/poetry-requirements.txt" -- grep -q 'REPO_RAW/lib/poetry-requirements.txt' "$REPO_DIR/install-tak.sh"
t_true "build-deb.sh ships lib/poetry-requirements.txt" -- grep -q 'lib/poetry-requirements.txt" "$PKGDATA' "$REPO_DIR/tools/build-deb.sh"
t_true "build-rpm.sh ships lib/poetry-requirements.txt" -- grep -q 'lib/poetry-requirements.txt" "$STAGE' "$REPO_DIR/packaging/rpm/build-rpm.sh"
t_true "stage-tak.sh ships lib/poetry-requirements.txt" -- grep -q 'lib/poetry-requirements.txt" "$pkgdata' "$REPO_DIR/packaging/rpm/stage-tak.sh"

# ===========================================================================
echo "== mediamtx checksums"
# ===========================================================================
for a in amd64 arm64 armv7; do
  sum=$(ih_mediamtx_sha256 "$a")
  t_true "ih_mediamtx_sha256 pins $a" -- bash -c '[[ "$1" =~ ^[0-9a-f]{64}$ ]]' _ "$sum"
  for f in install.sh packaging/rpm/configure.sh; do
    t_true "  ... $f has the same $a sum" -- grep -qE "^ +$a\) MTX_SHA256=$sum ;;" "$REPO_DIR/$f"
  done
done
t_eq "$(ih_mediamtx_sha256 armv6)" "" "ih_mediamtx_sha256: nothing for an arch the installers never map"
for a in amd64 arm64; do
  t_true "build-offline.sh has the same $a sum" -- grep -q "MEDIAMTX_SHA256=$(ih_mediamtx_sha256 "$a")" "$REPO_DIR/tools/build-offline.sh"
done

# ===========================================================================
echo "== Python floor (3.11.5)"
# ===========================================================================
mkdir -p "$TMP/pyv"
# fakepyv NAME X.Y.Z ok|no -- a stand-in python that answers the two
# questions ih_python_ok asks: its version, and whether it is in range.
fakepyv() {
  cat > "$TMP/pyv/$1" <<EOF
#!/bin/bash
case "\$2" in
  *print*) echo "$2" ;;
  *) [ "$3" = ok ] ;;
esac
EOF
  chmod +x "$TMP/pyv/$1"
}
if type -P python3 >/dev/null; then
  t_true "ih_python_ok: the real python3 is judged by its real version" -- \
    bash -c '. "$1"; ih_python_ok python3; rc=$?; v=$(python3 -c "import sys; print(int((3,11,5) <= sys.version_info[:3] < (3,15)))"); [ "$rc" = $((1 - v)) ]' _ "$LIB"
fi
PATH_SAVE=$PATH
PATH="$TMP/pyv:$PATH"
fakepyv py3105 3.10.12 no; fakepyv py3112 3.11.2 no; fakepyv py3115 3.11.5 ok; fakepyv py3123 3.12.3 ok
rc=0; ih_python_ok py3112 || rc=$?
t_eq "$rc/$IH_PYTHON_VERSION" "1/3.11.2" "ih_python_ok: Debian 12's 3.11.2 is too old (1), and says which it is"
rc=0; ih_python_ok py3115 || rc=$?
t_eq "$rc" "0" "ih_python_ok: 3.11.5 is enough"
rc=0; ih_python_ok no-such-python || rc=$?
t_eq "$rc" "2" "ih_python_ok: no such interpreter is 2"
out=$(ih_python_check py3105 2>&1); rc=$?
t_eq "$rc" "1" "ih_python_check stops on Ubuntu 22.04's 3.10"
t_has "$out" "needs Python 3.11.5 or newer" "  ... says what it needs"
t_has "$out" "py3105 is 3.10.12" "  ... and what it found"
t_has "$out" "Nothing was changed" "  ... and that nothing was changed"
t_true "ih_python_check passes 3.12.3" -- ih_python_check py3123
t_true "ih_python_check passes a Python not installed yet (EL9's python3.12, installed with the packages)" -- ih_python_check no-such-python
PATH=$PATH_SAVE
# The real interpreter check, against real Pythons where this machine has them.
for v in 3.10 3.11 3.12 3.13 3.14; do
  p=$(type -P "python$v" 2>/dev/null) || continue
  want=$("$p" -c 'import sys; print(0 if (3,11,5) <= sys.version_info[:3] < (3,15) else 1)')
  rc=0; ih_python_ok "$p" || rc=$?
  t_eq "$rc" "$want" "ih_python_ok on this machine's real python$v ($IH_PYTHON_VERSION)"
done

for f in install.sh install-tak.sh; do
  l_chk=$(grep -n '^ih_python_check "$PYTHON_BIN" || exit 1' "$REPO_DIR/$f" | head -1 | cut -d: -f1)
  l_dist=$(grep -n '^detect_distro$' "$REPO_DIR/$f" | head -1 | cut -d: -f1)
  l_pkg=$(grep -nE '^(ih_retry )?(setup_extra_repos|pkg_refresh|pkg_install)' "$REPO_DIR/$f" | head -1 | cut -d: -f1)
  if [ -n "$l_chk" ] && [ -n "$l_dist" ] && [ -n "$l_pkg" ] && [ "$l_dist" -lt "$l_chk" ] && [ "$l_chk" -lt "$l_pkg" ]; then
    t_ok "$f checks the Python floor after detect_distro and before any package step"
  else
    t_no "$f checks the Python floor after detect_distro and before any package step" "detect_distro $l_dist, check $l_chk, first package step $l_pkg"
  fi
done
t_true "packaging/rpm/configure.sh refuses a RAVEN_PYTHON below the floor" -- grep -q 'if ! ih_python_ok "$RAVEN_PYTHON"; then' "$REPO_DIR/packaging/rpm/configure.sh"
t_true "packaging/rpm/configure-tak.sh picks only a Python in range (RAVEN_PYTHON included)" -- \
  bash -c "sed -n '/^pick_python() {/,/^}/p' '$REPO_DIR/packaging/rpm/configure-tak.sh' | grep -c 'ih_python_ok' | grep -qx 2"
t_false "packaging/rpm/configure-tak.sh no longer accepts 3.10" -- grep -q '(3, 10)' "$REPO_DIR/packaging/rpm/configure-tak.sh"
for f in packaging/debian/control packaging/debian/c4raven-tak.control; do
  t_true "$f depends on python3 (>= 3.11.5)" -- grep -q '^ python3 (>= 3.11.5),$' "$REPO_DIR/$f"
done
t_true "c4raven-tak.spec requires python3 >= 3.11.5" -- grep -q '^Requires: *python3 >= 3.11.5$' "$REPO_DIR/packaging/rpm/c4raven-tak.spec"

# ===========================================================================
echo "== the firewall record goes with the package"
# ===========================================================================
for f in packaging/debian/c4raven-server.postrm packaging/debian/c4raven-tak.postrm; do
  t_true "$f purge removes the firewall record" -- \
    bash -c "sed -n '/^  purge)/,/;;/p' '$REPO_DIR/$f' | grep -q 'rm -f /var/lib/c4raven-server/firewall-opened'"
done
t_true "uninstall-tak.sh removes the firewall record" -- grep -q 'sudo rm -f "$(firewall_record_file)"' "$REPO_DIR/uninstall-tak.sh"
t_eq "$(bash -c '. "$1/lib/distro.sh"; unset RAVEN_FIREWALL_RECORD; firewall_record_file' _ "$REPO_DIR")" /var/lib/c4raven-server/firewall-opened \
  "  ... the path the postrms remove is distro.sh's default"

# ===========================================================================
echo "== files root installs from the raven-owned checkout (git_verified_blob.py)"
# ===========================================================================
VB="$REPO_DIR/lib/git_verified_blob.py"
mkdir -p "$TMP/vb/shims"
# sudo -u USER -H CMD...: run CMD as this user (the test never escalates).
printf '#!/bin/bash\n[ "$1" = -u ] && shift 2\n[ "$1" = -H ] && shift\nexec "$@"\n' > "$TMP/vb/shims/sudo"
chmod +x "$TMP/vb/shims/sudo"
VBG=(env GIT_CONFIG_NOSYSTEM=1 HOME="$TMP/vb" git -c user.email=t@example.invalid -c user.name=t -c init.defaultBranch=main)
CO="$TMP/vb/checkout"
"${VBG[@]}" init -q "$CO"
mkdir -p "$CO/raven/tak/helper"
echo 'print("v1")' > "$CO/raven/tak/helper/raven_tak_helper.py"
"${VBG[@]}" -C "$CO" add -A && "${VBG[@]}" -C "$CO" commit -qm one
VB_C1=$("${VBG[@]}" -C "$CO" rev-parse HEAD)
echo 'print("v2")' > "$CO/raven/tak/helper/raven_tak_helper.py"
"${VBG[@]}" -C "$CO" commit -qam two
VB_TIP=$("${VBG[@]}" -C "$CO" rev-parse HEAD)
vcf() {  # vcf TIP OUT -> ih_verified_checkout_file as this user
  PATH="$TMP/vb/shims:$PATH" HOME="$TMP/vb" ih_verified_checkout_file "$(id -un)" "$CO" "$1" raven/tak/helper/raven_tak_helper.py "$2" "$VB"
}
t_true "HEAD is the tip: the file from that commit" -- vcf "$VB_TIP" "$TMP/vb/out1"
t_eq "$(cat "$TMP/vb/out1" 2>/dev/null)" 'print("v2")' "  ... its content"
echo 'print("planted")' > "$CO/raven/tak/helper/raven_tak_helper.py"
vcf "$VB_TIP" "$TMP/vb/out2" 2>/dev/null
t_eq "$(cat "$TMP/vb/out2" 2>/dev/null)" 'print("v2")' "a changed working tree is not what gets installed"
"${VBG[@]}" -C "$CO" checkout -q -f "$VB_C1"
vcf "$VB_TIP" "$TMP/vb/out3" 2>/dev/null
t_eq "$(cat "$TMP/vb/out3" 2>/dev/null)" 'print("v1")' "HEAD an ancestor of the tip: the file from HEAD's commit"
"${VBG[@]}" -C "$CO" checkout -q --orphan evil
echo 'print("evil")' > "$CO/raven/tak/helper/raven_tak_helper.py"
"${VBG[@]}" -C "$CO" add -A && "${VBG[@]}" -C "$CO" commit -qm evil
out=$(vcf "$VB_TIP" "$TMP/vb/out4" 2>&1); rc=$?
t_eq "$rc" 1 "HEAD not the tip nor an ancestor of it: refused"
t_has "$out" "is not $VB_TIP or one of its ancestors" "  ... and says so"
t_false "  ... nothing written" -- test -e "$TMP/vb/out4"
"${VBG[@]}" -C "$CO" checkout -q -f main
VB_BLOB=$("${VBG[@]}" -C "$CO" rev-parse "$VB_TIP:raven/tak/helper/raven_tak_helper.py")
VB_EVIL=$(echo 'print("swapped")' | "${VBG[@]}" -C "$CO" hash-object -w --stdin)
"${VBG[@]}" -C "$CO" replace "$VB_BLOB" "$VB_EVIL"
t_false "an object swapped in the checkout (git replace) is refused" -- vcf "$VB_TIP" "$TMP/vb/out5"
t_false "  ... nothing written" -- test -e "$TMP/vb/out5"
"${VBG[@]}" -C "$CO" replace -d "$VB_BLOB" >/dev/null
t_false "no known-good commit: refused" -- vcf "" "$TMP/vb/out6"
t_false "a path that leaves the tree is a usage error" -- \
  python3 -I "$VB" --tip "$VB_TIP" --commit "$VB_TIP" --path ../x --out "$TMP/vb/out7" -- git -C "$CO" cat-file --batch
t_false "a folder where a file is expected: refused" -- \
  python3 -I "$VB" --tip "$VB_TIP" --commit "$VB_TIP" --path raven/tak --out "$TMP/vb/out8" -- git -C "$CO" cat-file --batch

python3 -I -c 'import sys, zipfile; z = zipfile.ZipFile(sys.argv[1], "w"); z.writestr("raven/tak/helper/raven_tak_helper.py", "print(\"wheel\")\n"); z.close()' "$TMP/vb/raven-2.5.25-py3-none-any.whl"
t_true "ih_wheel_file reads the file out of the wheel" -- ih_wheel_file "$TMP/vb/raven-2.5.25-py3-none-any.whl" raven/tak/helper/raven_tak_helper.py "$TMP/vb/w.py"
t_eq "$(cat "$TMP/vb/w.py" 2>/dev/null)" 'print("wheel")' "  ... its content"
t_false "  ... a wheel without it: fails" -- ih_wheel_file "$TMP/vb/raven-2.5.25-py3-none-any.whl" raven/nope.py "$TMP/vb/w2.py"

# No root-run install straight from the checkout or the venv.
t_false "update.sh does not install the helper from the working tree" -- \
  grep -qE 'install .*\$APP_HOME/c4raven-server/raven/tak/helper|HELPER_SRC="\$APP_HOME' "$REPO_DIR/update.sh"
t_true "update.sh takes it from the checked commit" -- grep -q 'helper_from_commit "$TMP/raven_tak_helper.py"' "$REPO_DIR/update.sh"
t_true "install-tak.sh takes it from the checked commit" -- grep -q 'ih_verified_checkout_file "$APP_USER" "$APP_HOME/c4raven-server"' "$REPO_DIR/install-tak.sh"
t_false "install-tak.sh does not install it from the working tree" -- grep -q '^HELPER_SRC="$APP_HOME' "$REPO_DIR/install-tak.sh"
for f in packaging/rpm/configure-tak.sh packaging/debian/c4raven-tak.postinst; do
  t_true "$f takes it from the wheel or the checked commit" -- grep -q 'tak_helper_from_package "$APP_USER" "$APP_HOME" "$PKGDATA"' "$REPO_DIR/$f"
  t_false "$f does not ask the app's Python or the venv for it" -- grep -qE "site-packages/raven/tak/helper|import os, raven" "$REPO_DIR/$f"
done
t_true "the .deb ships git_verified_blob.py" -- grep -q 'lib/git_verified_blob.py" "$PKGDATA/lib/git_verified_blob.py"' "$REPO_DIR/tools/build-deb.sh"
t_true "the .rpm (tak) ships git_verified_blob.py" -- grep -q 'lib/git_verified_blob.py" "$pkgdata/lib/git_verified_blob.py"' "$REPO_DIR/packaging/rpm/stage-tak.sh"

# ===========================================================================
echo "== update.sh: setup files from the release's commit (setup_raw_for_release)"
# ===========================================================================
mkdir -p "$TMP/srr/bin"
{ sed -n '/^SETUP_PIN_FLOOR=/p' "$REPO_DIR/update.sh"; sed -n '/^setup_raw_for_release() {/,/^}/p' "$REPO_DIR/update.sh"; } > "$TMP/srr/fn.sh"
# git: ls-remote answers with a commit for whatever tag it is asked about.
printf '#!/bin/bash\necho "git $*" >> "%s/srr/calls"\nfor a; do case "$a" in refs/tags/*) printf "%%s\\t%%s\\n" 1111111111111111111111111111111111111111 "$a" ;; esac; done\n' "$TMP" > "$TMP/srr/bin/git"
chmod +x "$TMP/srr/bin/git"
srr() {  # srr TAG [VAR=VAL...] -> REPO_RAW after setup_raw_for_release
  local tag=$1; shift
  rm -f "$TMP/srr/calls"
  env "$@" PATH="$TMP/srr/bin:$PATH" TAG="$tag" bash -c '
    run_as_app() { printf "%s\n" "$TAG"; }
    REPO_RAW_BASE=B; REPO_RAW=B/master; . "$1"; setup_raw_for_release; echo "RAW=$REPO_RAW"' _ "$TMP/srr/fn.sh" 2>&1
}
out=$(srr v2.5.25)
t_has "$out" "RAW=B/1111111111111111111111111111111111111111" "v2.5.25: its commit"
t_has "$(cat "$TMP/srr/calls" 2>/dev/null)" "http.lowSpeedTime=10" "  ... asked with a stall limit"
out=$(srr v2.5.26-3-gabc)
t_has "$out" "RAW=B/1111111111111111111111111111111111111111" "a later release (describe output): its tag's commit"
out=$(srr v2.5.24)
t_has "$out" "RAW=B/master" "a release older than v2.5.25: master, never its old tag"
t_has "$out" "older than v2.5.25" "  ... with a warning"
t_false "  ... GitHub not even asked" -- test -e "$TMP/srr/calls"
out=$(srr v2.5.25 RAVEN_OFFLINE_INSTALL=1)
t_has "$out" "RAW=B/master" "RAVEN_OFFLINE_INSTALL=1: master"
t_false "  ... without asking GitHub" -- test -e "$TMP/srr/calls"
t_true "update.sh asks with a 15 s timeout, not 60" -- grep -q 'timeout 15 git -c http.lowSpeedLimit' "$REPO_DIR/update.sh"

# ===========================================================================
echo "== ih_app_account"
# ===========================================================================
# Stubs: useradd records its arguments and "creates" the account (a marker
# file id then finds); chown records; restorecon is absent.
AA="$TMP/aa"; mkdir -p "$AA/bin" "$AA/skel"
echo 'export PATH="$HOME/.local/bin:$PATH"' > "$AA/skel/.bash_profile"
printf '%s\n' '#!/bin/bash' 'echo "$*" >> "$AA/useradd.calls"; : > "$AA/exists"' > "$AA/bin/useradd"
printf '%s\n' '#!/bin/bash' 'if [ "$1" = -gn ]; then echo raven; exit 0; fi' '[ -e "$AA/exists" ]' > "$AA/bin/id"
printf '%s\n' '#!/bin/bash' 'echo "$*" >> "$AA/chown.calls"' > "$AA/bin/chown"
chmod +x "$AA/bin/"*
aa() { env AA="$AA" IH_SKEL="$AA/skel" PATH="$AA/bin:/usr/bin:/bin" bash -c ". '$LIB'; ih_app_account raven '$1'"; }
t_true "a new account: succeeds" -- aa "$AA/home/raven"
t_has "$(cat "$AA/useradd.calls")" "--no-create-home --home-dir $AA/home/raven" "  ... useradd does not make the folder (SELinux useradd_t may not write /opt)"
t_true "  ... the folder is made, with /etc/skel's profile" -- test -f "$AA/home/raven/.bash_profile"
t_eq "$(stat -c %a "$AA/home/raven")" 750 "  ... mode 750"
t_has "$(cat "$AA/chown.calls")" "-R raven:raven $AA/home/raven" "  ... owned by the account"
rm -rf "${AA:?}/home" "$AA/useradd.calls" "$AA/chown.calls"
t_true "an account an earlier run left without its folder: succeeds" -- aa "$AA/home/raven"
t_false "  ... no second useradd" -- test -e "$AA/useradd.calls"
t_true "  ... the folder is made" -- test -f "$AA/home/raven/.bash_profile"
rm -f "$AA/chown.calls"; echo changed > "$AA/home/raven/.bash_profile"
t_true "account and folder there: succeeds" -- aa "$AA/home/raven"
t_eq "$(cat "$AA/home/raven/.bash_profile")" changed "  ... the folder is left as it is"
t_false "  ... nothing chowned" -- test -e "$AA/chown.calls"
for f in packaging/rpm/configure.sh packaging/rpm/configure-tak.sh; do
  t_false "$f: no useradd --create-home (the folder comes from ih_app_account)" -- grep -q 'useradd .*--create-home' "$REPO_DIR/$f"
done

# ---- ih_count_install: one-line installs in the README's download count ----
CI_DIR=$(mktemp -d)
mkdir -p "$CI_DIR/bin"
printf '#!/bin/sh\necho "$*" >> "%s/curl.calls"\n' "$CI_DIR" > "$CI_DIR/bin/curl"
chmod +x "$CI_DIR/bin/curl"
GH_RAW=https://raw.githubusercontent.com/C4-Raven/c4raven-server-setup/master
cnt() { rm -f "$CI_DIR/curl.calls"; env -u GITHUB_ACTIONS PATH="$CI_DIR/bin:$PATH" "$@" bash -c '. "$1"; ih_count_install "$2" "$3"' _ "$LIB" "$CNT_FIRST" "$CNT_RAW"; }
CNT_FIRST=1 CNT_RAW=$GH_RAW
t_true "ih_count_install: a new server from GitHub succeeds" -- cnt
t_has "$(cat "$CI_DIR/curl.calls")" "releases/latest/download/online-install.txt" "  ... downloads the latest release's counter file"
t_has "$(cat "$CI_DIR/curl.calls")" "--max-time 10" "  ... with a time limit"
cnt RAVEN_INSTALL_COUNT=0
t_false "  ... not with RAVEN_INSTALL_COUNT=0" -- test -e "$CI_DIR/curl.calls"
cnt GITHUB_ACTIONS=true
t_false "  ... not on GitHub Actions" -- test -e "$CI_DIR/curl.calls"
CNT_FIRST=0; cnt
t_false "  ... not on a re-run" -- test -e "$CI_DIR/curl.calls"
CNT_FIRST=1 CNT_RAW=file:///home/me/c4raven-server-setup; cnt
t_false "  ... not from a local checkout" -- test -e "$CI_DIR/curl.calls"
printf '#!/bin/sh\nexit 22\n' > "$CI_DIR/bin/curl"
CNT_RAW=$GH_RAW
t_true "  ... a failed download is not an error" -- cnt
rm -rf "${CI_DIR:?}"
for f in install.sh install-tak.sh; do
  t_true "$f marks a new server for counting" -- grep -qF '[ -n "$SECRETS_OLD" ] || sudo touch "$APP_HOME/.install-count-pending"' "$REPO_DIR/$f"
  t_true "$f counts it when the install finishes" -- grep -qF 'ih_count_install 1 "$REPO_RAW"' "$REPO_DIR/$f"
done
t_true "the release workflow attaches online-install.txt" -- grep -q 'build/online-install.txt' "$REPO_DIR/.github/workflows/release.yml"
t_true "CI installs are not counted" -- grep -q 'RAVEN_INSTALL_COUNT=0' "$REPO_DIR/tests/run-matrix.sh"

# ===========================================================================
echo "== the unencrypted device port 8088/tcp question"
# ===========================================================================
# install.sh's block, run for real: sudo and run_as_app run here as this
# user, the answers file and config.yml are in $TMP.
P8=$TMP/p8088
mkdir -p "$P8"
P8_BLOCK=$(sed -n '/^# Unencrypted device port 8088\/tcp$/,/^# Certificate authority$/p' "$INS")
P8_ASK=$(sed -n '/^ask_yn()/,/^}/p' "$INS" | sed "s#/dev/tty#$P8/tty#")
t_has "$P8_BLOCK" 'ask_yn "Turn on the unencrypted device port 8088/tcp? Only some radios and gateways' \
  "install.sh asks the 8088 question"
t_true "  ... right after the web map question" -- \
  bash -c "[ \$(grep -n -m1 'ask_yn \"Turn on the unencrypted' '$INS' | cut -d: -f1) -gt \$(grep -n -m1 'ask_yn \"Enable the web map' '$INS' | cut -d: -f1) ]"
# p8 [ENV=VALUE...]: run the block; prints config.yml's value and the
# remembered answer.
p8() {
  env "$@" bash -c '
    set -euo pipefail
    . "$1"
    GREEN= YELLOW= RED= NC=
    sudo() { "$@"; }
    run_as_app() { bash -c "$1"; }
    ANSWERS_FILE=$2/answers DATA_DIR=$2 PYTHON_BIN=python3
    export IH_ROOT=$2
    eval "$3"
    eval "$4" >/dev/null
    python3 -c "import sys, yaml; print(yaml.safe_load(open(sys.argv[1]))[\"RAVEN_ENABLE_TCP_STREAMING_PORT\"])" "$2/config.yml"
    ih_env_value "$2/answers" RAVEN_ENABLE_TCP_STREAMING_PORT
  ' _ "$LIB" "$P8" "$P8_ASK" "$P8_BLOCK" 2>&1 | tr '\n' ' '
}
p8_reset() { rm -f "$P8/answers"; printf '%s\n' "${1:-SOME_KEY: 1}" > "$P8/config.yml"; : > "$P8/answers"; }
p8_reset; echo y > "$P8/tty"
t_eq "$(p8)" "True true" "answered y: on in config.yml and remembered"
p8_reset; echo n > "$P8/tty"
t_eq "$(p8)" "False false" "answered n: off"
p8_reset; : > "$P8/tty"
t_eq "$(p8 RAVEN_ENABLE_TCP_STREAMING_PORT=true)" "True true" "unattended RAVEN_ENABLE_TCP_STREAMING_PORT=true: on, nothing asked"
t_eq "$(p8 RAVEN_ENABLE_TCP_STREAMING_PORT=false)" "False false" "  ... =false: off"
: > "$P8/tty"
t_eq "$(p8)" "False false" "a re-run keeps the remembered answer without asking"
t_eq "$(p8 RAVEN_ENABLE_TCP_STREAMING_PORT=yes)" "True true" "  ... the environment wins over it"
p8_reset 'RAVEN_ENABLE_TCP_STREAMING_PORT: true'; : > "$P8/tty"
t_eq "$(p8)" "True true" "no remembered answer, turned on by hand in config.yml: kept on, not asked"
p8_reset 'RAVEN_ENABLE_TCP_STREAMING_PORT: true'
t_eq "$(p8 RAVEN_ENABLE_TCP_STREAMING_PORT=false)" "False false" "  ... unless the environment says false"

fw=$(grep -B4 -A3 'firewall_open 80/tcp' "$INS")
t_has "$fw" 'if [ "$TCP_STREAMING_ENABLE" = true ]; then FW_PLAIN=(8088/tcp); fi' "install.sh: 8088/tcp joins the firewall list only when on"
t_has "$fw" 'FW_ASKED_PORTS="${FW_PLAIN[*]}"' "  ... and is passed as asked for (opened even with no firewall record)"
t_has "$fw" '8089/tcp "${FW_PLAIN[@]}"' "  ... at the end of the firewall_open call"

# The .deb: debconf template, question, postinst.
TPL="$REPO_DIR/packaging/debian/c4raven-server.templates"
t_true "templates: c4raven-server/tcp-streaming-enable is a boolean, default false" -- \
  bash -c "sed -n '/^Template: c4raven-server\/tcp-streaming-enable$/,/^\$/p' '$TPL' | tr '\n' ' ' | grep -q 'Type: boolean Default: false'"
t_true "config asks it (db_input high) after the web map" -- \
  bash -c "[ \$(grep -n 'db_input high c4raven-server/tcp-streaming-enable' '$REPO_DIR/packaging/debian/c4raven-server.config' | cut -d: -f1) -gt \$(grep -n 'db_input high c4raven-server/map-enable' '$REPO_DIR/packaging/debian/c4raven-server.config' | cut -d: -f1) ]"
t_true "  ... starting from config.yml until the question has been seen" -- \
  bash -c "grep -q 'db_fget c4raven-server/tcp-streaming-enable seen' '$REPO_DIR/packaging/debian/c4raven-server.config' && grep -q 'db_set c4raven-server/tcp-streaming-enable true' '$REPO_DIR/packaging/debian/c4raven-server.config'"
t_true "postinst reads the answer into config.yml" -- \
  bash -c "grep -q 'db_get c4raven-server/tcp-streaming-enable' '$POST' && grep -q \"conf\\['RAVEN_ENABLE_TCP_STREAMING_PORT'\\] = sys.argv\\[1\\] == 'true'\" '$POST'"
t_true "postinst adds 8088/tcp to the firewall list only when on" -- \
  bash -c "grep -A3 'if \[ \"\$TCP_STREAMING_ENABLE\" = \"true\" \]; then' '$POST' | grep -q 'RAVEN_PORTS+=(8088/tcp)'"
for f in packaging/debian/c4raven-tak.templates packaging/debian/c4raven-tak.config packaging/debian/c4raven-tak.postinst packaging/rpm/configure-tak.sh packaging/rpm/setup-tak.conf install-tak.sh; do
  t_false "$f does not ask about 8088 (TAK Server owns its streaming ports)" -- \
    grep -qE 'tcp-streaming-enable|RAVEN_ENABLE_TCP_STREAMING_PORT' "$REPO_DIR/$f"
done

# The .rpm: setup.conf and configure.sh, the block run for real.
t_true "setup.conf: RAVEN_ENABLE_TCP_STREAMING_PORT=false" -- grep -qx 'RAVEN_ENABLE_TCP_STREAMING_PORT=false' "$REPO_DIR/packaging/rpm/setup.conf"
t_true "packaging/online/install-el9.sh asks it and saves it in setup.conf" -- \
  bash -c "grep -q 'ask_yn RAVEN_ENABLE_TCP_STREAMING_PORT \"Turn on the unencrypted device port 8088/tcp?' '$REPO_DIR/packaging/online/install-el9.sh' && sed -n '/^ANSWERS=/,/\"\$/p' '$REPO_DIR/packaging/online/install-el9.sh' | grep -q RAVEN_ENABLE_TCP_STREAMING_PORT"
RPM_BLOCK=$(sed -n '/^if \[ -z "\$RAVEN_ENABLE_TCP_STREAMING_PORT" \]; then$/,/^esac$/p' "$CONFSH")
t_ne "$RPM_BLOCK" "" "configure.sh has the 8088 block"
# rp VALUE [CONFIG.YML LINE]: what configure.sh writes, and the value the
# firewall step then sees.
rp() {
  printf '%s\n' "${2:-SOME_KEY: 1}" > "$P8/config.yml"
  RAVEN_ENABLE_TCP_STREAMING_PORT=$1 DATA_DIR=$P8 bash -c '
    set_config() { printf "%s=%s " "$1" "$2" >&3; }
    eval "$1" 3>&1 >/dev/null
    echo "fw=$RAVEN_ENABLE_TCP_STREAMING_PORT"' _ "$RPM_BLOCK"
}
t_eq "$(rp true)" "RAVEN_ENABLE_TCP_STREAMING_PORT=true fw=true" "configure.sh: true turns it on"
t_eq "$(rp YES)" "RAVEN_ENABLE_TCP_STREAMING_PORT=true fw=true" "  ... yes too"
t_eq "$(rp false 'RAVEN_ENABLE_TCP_STREAMING_PORT: true')" "RAVEN_ENABLE_TCP_STREAMING_PORT=false fw=false" "  ... false turns it off"
t_eq "$(rp '')" "RAVEN_ENABLE_TCP_STREAMING_PORT=false fw=false" "  ... unset (setup.conf from before 2.5.26): config.yml's value, off"
t_eq "$(rp '' 'RAVEN_ENABLE_TCP_STREAMING_PORT: true')" "RAVEN_ENABLE_TCP_STREAMING_PORT=true fw=true" "  ... unset, on by hand in config.yml: kept on"
fw=$(grep -B4 -A3 'firewall_open 80/tcp' "$CONFSH")
t_has "$fw" 'if [ "$RAVEN_ENABLE_TCP_STREAMING_PORT" = true ]; then FW_PLAIN=(8088/tcp); fi' "configure.sh: 8088/tcp joins the firewall list only when on"
t_has "$fw" '8189/udp 8890/udp "${FW_PLAIN[@]}"' "  ... in the firewall_open call"
t_false "the updater's update.sh never sets it" -- grep -q RAVEN_ENABLE_TCP_STREAMING_PORT "$REPO_DIR/update.sh"

# ===========================================================================
echo "== Meshtastic removed (2.5.29)"
# ===========================================================================
for f in "$INS" "$POST" "$CONFSH" "$REPO_DIR/install-tak.sh" "$REPO_DIR/packaging/debian/c4raven-tak.postinst" \
         "$REPO_DIR/packaging/rpm/configure-tak.sh" "$REPO_DIR/lib/rabbitmq.conf" "$REPO_DIR/packaging/docker/rabbitmq_enabled_plugins"; do
  t_false "$(basename "$f") enables no rabbitmq_mqtt and no mqtt.* setting" -- \
    bash -c "grep -v '^[[:space:]]*#' '$f' | grep -E 'plugins enable.*rabbitmq_mqtt|^[[:space:]]*mqtt\\.|rabbitmq_mqtt[],]'"
done
t_false "install.sh asks nothing about Meshtastic" -- grep -q 'ask_yn "Enable Meshtastic' "$INS"
t_false "the .deb asks nothing about Meshtastic" -- grep -q meshtastic-enable "$REPO_DIR/packaging/debian/c4raven-server.config"
t_false "no nginx MQTTS stream template is shipped" -- test -e "$REPO_DIR/nginx_configs/rabbitmq"
for f in "$INS" "$POST" "$CONFSH" "$REPO_DIR/install-tak.sh" "$REPO_DIR/packaging/debian/c4raven-tak.postinst"; do
  t_true "$(basename "$f") closes 8883/tcp only through firewall_close_retired" -- \
    bash -c "grep -q 'firewall_close_retired 8883/tcp' '$f' && ! grep -v '^[[:space:]]*#' '$f' | grep -E 'firewall_open|PORTS=' | grep -v firewall_close_retired | grep -q 8883"
done

M=$TMP/mesh
mkdir -p "$M/root/etc/rabbitmq" "$M/bin" "$M/sa" "$M/se"
printf '#!/bin/sh\necho "$RABBITMQ_PLUGINS_DIR $*" >> "%s/plugins.log"\n[ ! -e "%s/fail" ]\n' "$M" "$M" > "$M/bin/rabbitmq-plugins"
chmod +x "$M/bin/rabbitmq-plugins"
mesh() { env PATH="$M/bin:$PATH" IH_ROOT="$M/root" bash -c '. "$1"; shift; "$@"' _ "$LIB" "$@"; }

echo '[rabbitmq_mqtt,rabbitmq_auth_backend_http].' > "$M/root/etc/rabbitmq/enabled_plugins"
: > "$M/plugins.log"
t_true "ih_rabbitmq_drop_mqtt: an enabled rabbitmq_mqtt is switched off" -- mesh ih_rabbitmq_drop_mqtt /p/dir
t_eq "$(cat "$M/plugins.log")" "/p/dir disable --offline rabbitmq_mqtt" "  ... offline, with the plugins dir"
echo '[rabbitmq_auth_backend_http].' > "$M/root/etc/rabbitmq/enabled_plugins"
: > "$M/plugins.log"
t_true "  ... off already: nothing to do" -- mesh ih_rabbitmq_drop_mqtt /p/dir
t_eq "$(cat "$M/plugins.log")" "" "  ... and rabbitmq-plugins is not run"
rm -f "$M/root/etc/rabbitmq/enabled_plugins"
t_true "  ... no enabled_plugins file: nothing to do" -- mesh ih_rabbitmq_drop_mqtt
echo '[rabbitmq_mqtt].' > "$M/root/etc/rabbitmq/enabled_plugins"
touch "$M/fail"
t_false "  ... a failing rabbitmq-plugins is an error" -- mesh ih_rabbitmq_drop_mqtt
rm -f "$M/fail"
t_true "ih_rabbitmq_setup switches it off" -- \
  bash -c "sed -n '/^ih_rabbitmq_setup() {/,/^}/p' '$LIB' | grep -q 'ih_rabbitmq_drop_mqtt \"\$dir\"'"

printf 'A: 1\nRAVEN_ENABLE_MESHTASTIC: true\n' > "$M/config.yml"
mesh ih_meshtastic_off "$M/config.yml" >/dev/null
t_eq "$(python3 -c 'import sys, yaml; c = yaml.safe_load(open(sys.argv[1])); print(c["RAVEN_ENABLE_MESHTASTIC"], c["A"])' "$M/config.yml")" "False 1" \
  "ih_meshtastic_off: on in config.yml -> off, the rest kept"
printf 'A: 1\n' > "$M/config.yml"; cp "$M/config.yml" "$M/config.before"
mesh ih_meshtastic_off "$M/config.yml" >/dev/null
t_true "  ... no key: config.yml untouched (no key added)" -- cmp -s "$M/config.yml" "$M/config.before"
t_true "  ... no config.yml: fine" -- mesh ih_meshtastic_off "$M/nothing.yml"

printf 'server {\n    listen     8883 ssl;\n    proxy_pass 127.0.0.1:1883;\n}\n' > "$M/sa/rabbitmq"
ln -s "$M/sa/rabbitmq" "$M/se/rabbitmq"
echo 'server { listen 8322 ssl; proxy_pass 127.0.0.1:8554; }' > "$M/sa/mediamtx"
mesh ih_nginx_drop_mqtt_stream "$M/sa" "$M/se" >/dev/null
t_false "ih_nginx_drop_mqtt_stream: the MQTTS stream file is removed" -- test -e "$M/sa/rabbitmq"
t_false "  ... and its link" -- test -L "$M/se/rabbitmq"
t_true "  ... other streams stay" -- test -f "$M/sa/mediamtx"
echo 'server { listen 9999; proxy_pass 10.0.0.5:1883; }' > "$M/sa/rabbitmq.conf"
mesh ih_nginx_drop_mqtt_stream "$M/sa" >/dev/null
t_true "  ... a file that is not Raven's (no 127.0.0.1:1883) stays" -- test -f "$M/sa/rabbitmq.conf"
rm -f "$M/sa/rabbitmq.conf"
ln -s "$M/sa/gone" "$M/se/rabbitmq"
mesh ih_nginx_drop_mqtt_stream "$M/sa" "$M/se" >/dev/null
t_false "  ... a dangling rabbitmq link is removed" -- test -L "$M/se/rabbitmq"
t_true "  ... nothing there: fine" -- mesh ih_nginx_drop_mqtt_stream "$M/none" "$M/none2"


# ih_meshtastic_retire: what setup's update.sh runs on an existing install.
R2=$TMP/retire
mkdir -p "$R2/bin"
for c in rabbitmq-plugins nginx systemctl; do
  printf '#!/bin/sh\necho "%s $*" >> "%s/calls.log"\n[ ! -e "%s/fail-%s" ]\n' "$c" "$R2" "$R2" "$c" > "$R2/bin/$c"
done
chmod +x "$R2/bin/"*
retire_reset() {
  rm -rf "$R2/root" "$R2"/fail-*; : > "$R2/calls.log"
  mkdir -p "$R2/root/etc/rabbitmq" "$R2/root/etc/nginx/streams-available" "$R2/root/etc/nginx/streams-enabled"
  echo '[rabbitmq_mqtt,rabbitmq_auth_backend_http].' > "$R2/root/etc/rabbitmq/enabled_plugins"
  printf 'listeners.tcp.default = 127.0.0.1:5672\nmqtt.listeners.tcp.default = 127.0.0.1:1883\nauth_backends.2 = http\n' > "$R2/root/etc/rabbitmq/rabbitmq.conf"
  printf 'server {\n    listen     8883 ssl;\n    proxy_pass 127.0.0.1:1883;\n}\n' > "$R2/root/etc/nginx/streams-available/rabbitmq"
  ln -s "$R2/root/etc/nginx/streams-available/rabbitmq" "$R2/root/etc/nginx/streams-enabled/rabbitmq"
  printf 'A: 1\nRAVEN_ENABLE_MESHTASTIC: true\n' > "$R2/config.yml"
}
retire() { env PATH="$R2/bin:$PATH" IH_ROOT="$R2/root" bash -c '. "$1"; ih_meshtastic_retire "$2"' _ "$LIB" "$R2/config.yml"; }

retire_reset
t_true "ih_meshtastic_retire on an install from before 2.5.29 succeeds" -- retire
t_eq "$(python3 -c 'import sys, yaml; print(yaml.safe_load(open(sys.argv[1]))["RAVEN_ENABLE_MESHTASTIC"])' "$R2/config.yml")" "False" "  ... Meshtastic off in config.yml"
t_hasnt "$(cat "$R2/root/etc/rabbitmq/rabbitmq.conf")" "mqtt." "  ... rabbitmq.conf has no mqtt.* line"
t_has "$(cat "$R2/root/etc/rabbitmq/rabbitmq.conf")" "auth_backends.2 = http" "  ... and keeps the rest"
t_true "  ... a copy of rabbitmq.conf is kept" -- bash -c "ls '$R2/root/etc/rabbitmq/' | grep -q '^rabbitmq.conf.bak-'"
t_has "$(cat "$R2/calls.log")" "rabbitmq-plugins disable rabbitmq_mqtt" "  ... the plugin is switched off in the running broker"
t_false "  ... the MQTTS stream is gone" -- test -e "$R2/root/etc/nginx/streams-available/rabbitmq"
t_false "  ... and its link" -- test -L "$R2/root/etc/nginx/streams-enabled/rabbitmq"
t_true "  ... a copy of it is kept under raven-backups" -- bash -c "ls '$R2/root/etc/nginx/raven-backups/'*/rabbitmq"
t_has "$(cat "$R2/calls.log")" "nginx -t" "  ... nginx is tested"
t_has "$(cat "$R2/calls.log")" "systemctl reload nginx" "  ... and reloaded"

# Second run: everything is gone already, nothing is touched.
echo '[rabbitmq_auth_backend_http].' > "$R2/root/etc/rabbitmq/enabled_plugins"
: > "$R2/calls.log"
cp "$R2/config.yml" "$R2/config.before"
t_true "a second run succeeds" -- retire
t_eq "$(cat "$R2/calls.log")" "" "  ... and runs nothing (no rabbitmq-plugins, no nginx)"
t_true "  ... config.yml unchanged" -- cmp -s "$R2/config.yml" "$R2/config.before"

# The broker is down: --offline instead.
retire_reset
cat > "$R2/bin/rabbitmq-plugins" << EOF
#!/bin/sh
echo "rabbitmq-plugins \$*" >> "$R2/calls.log"
case " \$* " in *" --offline "*) exit 0 ;; *) exit 1 ;; esac
EOF
t_true "broker down: ih_meshtastic_retire still succeeds" -- retire
t_has "$(cat "$R2/calls.log")" "rabbitmq-plugins disable --offline rabbitmq_mqtt" "  ... switching the plugin off --offline"
# rabbitmq-plugins fails both ways: rabbitmq.conf is put back.
retire_reset
printf '#!/bin/sh\nexit 1\n' > "$R2/bin/rabbitmq-plugins"
t_false "rabbitmq-plugins fails: ih_meshtastic_retire reports it" -- retire
t_has "$(cat "$R2/root/etc/rabbitmq/rabbitmq.conf")" "mqtt.listeners.tcp.default = 127.0.0.1:1883" \
  "  ... and rabbitmq.conf keeps its mqtt.* line (the plugin is still on)"
printf '#!/bin/sh\necho "rabbitmq-plugins $*" >> "%s/calls.log"\nexit 0\n' "$R2" > "$R2/bin/rabbitmq-plugins"
# nginx rejects the result: the stream is put back.
retire_reset
touch "$R2/fail-nginx"
t_false "nginx -t fails: ih_meshtastic_retire reports it" -- retire
t_true "  ... the MQTTS stream is put back" -- test -f "$R2/root/etc/nginx/streams-available/rabbitmq"
t_true "  ... with its link" -- test -L "$R2/root/etc/nginx/streams-enabled/rabbitmq"
t_hasnt "$(cat "$R2/calls.log")" "systemctl reload nginx" "  ... and nginx is not reloaded"
t_true "setup's update.sh runs ih_meshtastic_retire" -- grep -q 'ih_meshtastic_retire "$APP_HOME/data/config.yml"' "$REPO_DIR/update.sh"

t_summary
