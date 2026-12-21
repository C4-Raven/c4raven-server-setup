#!/bin/bash
# Unit tests for the c4raven-tak RPM ("Raven on TAK Server"): the decisions in
# packaging/rpm/configure-tak.sh, the staged package tree (packaging/rpm/stage-tak.sh) and the
# Docker files. Nothing here builds a package, runs rpmbuild, docker, sudo or
# systemctl, or looks at the live machine.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/lib/assert.sh
. "$HERE/../lib/assert.sh"
harness_paths

CONF="$REPO_DIR/packaging/rpm/configure-tak.sh"
[ -f "$CONF" ] || t_skip_all "packaging/rpm/configure-tak.sh does not exist yet"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/c4raven-takpkg.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

# A systemctl that knows nothing is running.
mkdir -p "$WORK/bin"
printf '#!/bin/sh\nexit 3\n' > "$WORK/bin/systemctl"
chmod +x "$WORK/bin/systemctl"
PATH="$WORK/bin:$PATH"

# shellcheck source=packaging/rpm/configure-tak.sh
. "$CONF"
set +e +u
export IH_ROOT="$WORK/root"
mkdir -p "$IH_ROOT/etc/systemd/system"
APP_USER="nobody-c4raven-test-$$"
APP_HOME="$WORK/opt/raven"
DATA_DIR="$APP_HOME/data"
OTHER_HOMES="$WORK/crw/raven"
CONF_FILE="$WORK/setup.conf"

# ===========================================================================
echo "== answers"
# ===========================================================================
cp "$REPO_DIR/packaging/rpm/setup-tak.conf" "$CONF_FILE"
( RAVEN_UI_PORT=9443; load_answers; echo "$RAVEN_UI_PORT $RAVEN_ADMIN_CREATE $RAVEN_SELINUX_NETWORK_CONNECT $RAVEN_NONINTERACTIVE" ) > "$WORK/a"
t_eq "$(cat "$WORK/a")" "9443 true true 1" "environment beats setup.conf; defaults filled; never prompts"
remember_answer RAVEN_UI_PORT 9443
t_true "remember_answer writes the chosen UI port back" -- grep -qx 'RAVEN_UI_PORT=9443' "$CONF_FILE"
t_eq "$(grep -c '^RAVEN_UI_PORT=' "$CONF_FILE")" 1 "remember_answer replaces, does not append"
for k in RAVEN_UI_PORT RAVEN_ADMIN_CREATE RAVEN_TAK_LOGIN_ENABLE RAVEN_TAK_CA_PASSWORD RAVEN_TAK_CONVERT_EXISTING \
         RAVEN_DOMAIN RAVEN_MAP_ENABLE RAVEN_TURNSTILE_ENABLE; do
  t_true "setup-tak.conf asks $k" -- grep -q "^$k=" "$REPO_DIR/packaging/rpm/setup-tak.conf"
done

# ===========================================================================
echo "== existing install decision"
# ===========================================================================
t_eq "$(existing_decision 2>/dev/null)" fresh "no Raven anywhere: fresh"
mkdir -p "$DATA_DIR"
printf 'RAVEN_TAK_SERVER_MODE: true\n' > "$DATA_DIR/config.yml"
t_eq "$(existing_decision 2>/dev/null)" upgrade "TAK-mode config.yml: upgrade"
printf 'RAVEN_TAK_SERVER_MODE: false\n' > "$DATA_DIR/config.yml"
t_eq "$(RAVEN_TAK_CONVERT_EXISTING=true existing_decision 2>/dev/null)" convert "plain c4raven-server data: convert"
t_eq "$(RAVEN_TAK_CONVERT_EXISTING=false existing_decision 2>/dev/null)" refuse "conversion switched off: refuse"
rm -rf "$DATA_DIR"
mkdir -p "$OTHER_HOMES/c4raven-server"
t_eq "$(existing_decision 2>/dev/null)" refuse "a script install elsewhere: refuse (install-tak.sh converts it)"
rm -rf "$OTHER_HOMES"
printf '[Service]\nWorkingDirectory=/home/someone/raven/c4raven-server\n' > "$IH_ROOT/etc/systemd/system/raven.service"
t_eq "$(existing_decision 2>/dev/null)" refuse "a hand-written raven.service elsewhere: refuse"
rm -f "$IH_ROOT/etc/systemd/system/raven.service"

# ===========================================================================
echo "== ports, firewall, SELinux"
# ===========================================================================
RAVEN_DOMAIN=""
plan=$(firewall_plan 9443)
t_has " $plan " " 9443/tcp " "firewall opens the UI port"
for p in 8089 8443 8444 8446 9000 9001 8081 5672; do
  t_hasnt " $plan " " $p/tcp " "firewall never opens $p"
done
t_hasnt " $plan " " 80/tcp " "no port 80 without a domain"
t_has " $(RAVEN_DOMAIN=x.example firewall_plan 443) " " 80/tcp " "port 80 with a domain"
t_hasnt " $(firewall_plan 443) " " 8883/tcp " "8883 (Meshtastic, removed in 2.5.29) is never opened"
t_false "setup-tak.conf no longer asks about Meshtastic" -- grep -q '^RAVEN_ENABLE_MESHTASTIC=' "$REPO_DIR/packaging/rpm/setup-tak.conf"
t_eq "$(selinux_http_ports 443)" "8322 1936" "443 is already http_port_t"
# firewall_apply keeps lib/distro.sh's record: the first run opens the ports,
# later runs (every dnf upgrade) never reopen one an admin closed. A running
# firewalld, a sudo that only runs the command, all in $WORK.
mkdir -p "$WORK/fwbin"
printf '#!/bin/sh\n[ -z "$FW_DOWN" ]\n' > "$WORK/fwbin/systemctl"
printf '#!/bin/sh\nexec "$@"\n' > "$WORK/fwbin/sudo"
cat > "$WORK/fwbin/firewall-cmd" << 'EOF'
#!/bin/sh
echo "firewall-cmd $*" >> "$FW_LOG"
for a in "$@"; do
  case "$a" in
    --query-port=*) grep -qxF "${a#--query-port=}" "$FW_PORTS" 2>/dev/null; exit $? ;;
    --add-port=*) echo "${a#--add-port=}" >> "$FW_PORTS" ;;
  esac
done
exit 0
EOF
chmod +x "$WORK/fwbin/"*
fw_run() {  # fw_run FRESH PORT...  (FW_DOWN=1: firewalld not running)
  local fresh=$1; shift
  : > "$WORK/fw.log"
  ( PATH="$WORK/fwbin:$PATH" FW_LOG="$WORK/fw.log" FW_PORTS="$WORK/fw-ports" \
      RAVEN_FIREWALL_RECORD="$WORK/fw-record" FW_FRESH=$fresh FW_DOWN=${FW_DOWN:-}
    export FW_LOG FW_PORTS RAVEN_FIREWALL_RECORD FW_DOWN
    # shellcheck source=lib/distro.sh
    . "$REPO_DIR/lib/distro.sh"
    # What main() does on a first run, before anything else changes.
    eval "$(sed -n '/^  if \[ "\$FW_FRESH" = 1 \] && is_true "\$RAVEN_OPEN_FIREWALL"/,/^  fi$/p' "$CONF")"
    firewall_apply "$@" ) >/dev/null 2>&1
}
t_true "main() starts the firewall record on a first run, before firewall_apply can return early" -- \
  bash -c "sed -n '/^main() {/,/^}/p' '$CONF' | grep -A1 'if \[ \"\$FW_FRESH\" = 1 \] && is_true \"\$RAVEN_OPEN_FIREWALL\"' | grep -q firewall_record_start"
t_false "firewall_apply no longer starts the record itself" -- \
  bash -c "sed -n '/^firewall_apply() {/,/^}/p' '$CONF' | grep -q firewall_record_start"
RAVEN_OPEN_FIREWALL=true
fw_run 1 9443/tcp 8554/tcp
t_has "$(cat "$WORK/fw.log")" "--add-port=9443/tcp" "first run: the UI port is opened"
sed -i '/^9443\/tcp$/d' "$WORK/fw-ports"
fw_run 0 9443/tcp 8554/tcp 8322/tcp
t_hasnt "$(cat "$WORK/fw.log")" "--add-port=9443/tcp" "an upgrade does not reopen a port the admin closed"
t_has "$(cat "$WORK/fw.log")" "--add-port=8322/tcp" "  ... but opens a new one"
rm -f "$WORK/fw-record" "$WORK/fw-ports"
fw_run 0 9443/tcp
t_hasnt "$(cat "$WORK/fw.log")" "--add-port=" "an install from before the record: nothing is reopened"
rm -f "$WORK/fw-record" "$WORK/fw-ports"
FW_DOWN=1 fw_run 1 9443/tcp 8554/tcp
t_hasnt "$(cat "$WORK/fw.log")" "--add-port=" "first run with firewalld stopped: nothing opened"
t_true "  ... but the record is started" -- test -e "$WORK/fw-record"
fw_run 0 9443/tcp 8554/tcp
t_has "$(cat "$WORK/fw.log")" "--add-port=9443/tcp" "firewalld started later: the next run opens the ports"
rm -f "$WORK/fw-record" "$WORK/fw-ports"
RAVEN_OPEN_FIREWALL=false FW_DOWN=1 fw_run 1 9443/tcp
t_false "RAVEN_OPEN_FIREWALL=false on the first run: no record" -- test -e "$WORK/fw-record"

t_eq "$(selinux_http_ports 9443)" "9443 8322 1936" "9443 gets http_port_t"
for p in 8089 8443 8444 8446 9000 9001; do
  t_hasnt " $BACKEND_PORTS $(selinux_http_ports 9443) " " $p " "SELinux never relabels TAK's $p"
done

mkdir -p "$WORK/conf.d"
printf 'server {\n    listen 9443 ssl;\n}\n' > "$WORK/conf.d/raven_tak_https.conf"
t_eq "$(NGINX_SITES_DIR=$WORK/conf.d previous_ui_port)" 9443 "the UI port an earlier run chose is read back"

# ===========================================================================
echo "== TAK's PostgreSQL"
# ===========================================================================
mkdir -p "$WORK/usr/pgsql-15/bin" "$WORK/usr/pgsql-16/bin"
printf '#!/bin/sh\n' > "$WORK/usr/pgsql-15/bin/psql"; printf '#!/bin/sh\n' > "$WORK/usr/pgsql-16/bin/psql"
chmod +x "$WORK"/usr/pgsql-*/bin/psql
pg_find "$WORK/usr"
t_eq "$PG_SERVICE" postgresql-16 "PGDG: the newest postgresql-NN when none runs"
t_eq "$PG_BIN_DIR" "$WORK/usr/pgsql-16/bin" "PGDG bin dir"
t_false "no PostgreSQL at all" -- pg_find "$WORK/none"

# ===========================================================================
echo "== the rest of the package"
# ===========================================================================
t_true "spec conflicts with c4raven-server" -- grep -qE '^Conflicts:[[:space:]]+c4raven-server' "$REPO_DIR/packaging/rpm/c4raven-tak.spec"
t_false "spec never stops or restarts takserver" -- grep -qE 'systemctl[^#]*(stop|restart|disable)[^#]*takserver' "$REPO_DIR/packaging/rpm/c4raven-tak.spec"
t_false "configure-tak.sh never stops or restarts takserver" -- grep -qE 'systemctl[^#]*(stop|restart|disable)[^#]*takserver' "$CONF"
t_false "configure-tak.sh never touches martidb" -- grep -q 'martidb' "$CONF"
cil="$REPO_DIR/packaging/rpm/raven-tak.cil"
t_eq "$(grep -v '^;' "$cil" | tr -cd '(' | wc -c)" "$(grep -v '^;' "$cil" | tr -cd ')' | wc -c)" "raven-tak.cil parentheses balance"
t_false "raven-tak.cil does not touch TAK's types" -- grep -v '^;' "$cil" | grep -q 'takserver'

if [ -f "$REPO_DIR/lib/tak.sh" ] && [ -f "$REPO_DIR/packaging/debian/raven-tak-feed.service" ] && [ -f "$REPO_DIR/nginx_configs/raven_tak_https" ]; then
  for f in $LIB_FUNCS; do
    t_true "lib provides $f" -- bash -c '. "$1/lib/installer.sh"; . "$1/lib/tak.sh"; declare -F "$2" >/dev/null' _ "$REPO_DIR" "$f"
  done
  STAGE="$WORK/stage"
  out=$( HERE="$REPO_DIR/packaging/rpm" REPO="$REPO_DIR" OFFLINE_PAYLOAD="" PKG_VERSION=0.0.0 SERVER_SHA=a UI_SHA=b \
         bash -c 'set -euo pipefail; . "$HERE/stage-tak.sh"; stage_tak "$1"' _ "$STAGE" 2>&1 )
  t_eq "$?" 0 "stage_tak stages the tree ($out)"
  u="$STAGE/usr/lib/systemd/system"
  for f in raven.service cot_parser.service mediamtx.service raven-tak-feed.service raven-tak-helper.service raven-tak-helper.socket; do
    t_true "staged $f" -- test -s "$u/$f"
  done
  t_false "no eud_handler units staged" -- compgen -G "$u/eud_handler*"
  t_false "staged raven.service does not need eud_handler" -- grep -q eud_handler "$u/raven.service"
  t_true "staged raven.service wants raven-tak-feed" -- grep -qx 'Wants=raven-tak-feed.service' "$u/raven.service"
  t_true "staged helper runs as tak" -- grep -qx 'User=tak' "$u/raven-tak-helper.service"
  site="$STAGE/usr/share/c4raven-tak/nginx_configs/raven_tak_https"
  t_true "staged UI site keeps RAVEN_UI_PORT for setup time" -- grep -q 'listen RAVEN_UI_PORT ssl' "$site"
  render_ui_site "$site" 9443 _ "$WORK/site"
  t_true "rendered UI site listens on 9443" -- grep -q 'listen 9443 ssl' "$WORK/site"
  t_false "rendered UI site has no placeholder left" -- grep -qE 'RAVEN_UI_PORT|RAVEN_SERVER_NAME|SERVER_(CERT|KEY)_FILE' "$WORK/site"
  for p in 8089 8443 8444 8446; do
    t_false "no staged nginx file listens on TAK's $p" -- grep -rqE "listen[[:space:]]+([^;]*:)?$p([^0-9]|$)" "$STAGE/usr/share/c4raven-tak/nginx_configs"
  done
else
  t_ok "staging SKIPPED -- the installer's lib/tak.sh / packaging/debian/raven-tak-* / nginx_configs/raven_tak_* are not in this checkout yet"
fi

if [ -f "$REPO_DIR/packaging/docker/docker-compose.tak.yml" ]; then
  dc="$REPO_DIR/packaging/docker/docker-compose.tak.yml"
  t_true "compose joins TAK's network as external" -- grep -q 'external: true' "$dc"
  t_true "compose mounts TAK's certs/files read-only" -- grep -qE 'certs/files:[^ ]*:ro' "$dc"
  t_true "compose has its own postgres" -- grep -qE 'image:.*postgres:' "$dc"
  t_true "compose's postgres is Raven's own database" -- grep -qE 'POSTGRES_DB:[[:space:]]*raven' "$dc"
  t_false "compose never uses TAK's martidb" -- bash -c 'grep -v "^[[:space:]]*#" "$1" | grep -q martidb' _ "$dc"
  t_true "compose is valid YAML" -- python3 -c 'import sys, yaml; yaml.safe_load(open(sys.argv[1]))' "$dc"
  for p in 8089 8443 8444 8446; do
    t_false "compose publishes no TAK port $p" -- grep -qE "^[[:space:]]*-[[:space:]]*\"?([0-9.]+:)?$p:" "$dc"
  done
  t_true "entrypoint is valid bash" -- bash -n "$REPO_DIR/packaging/docker/c4raven-tak-entrypoint.sh"
fi

t_summary
