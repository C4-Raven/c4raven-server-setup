#!/bin/bash
# Unit tests for lib/tak.sh -- the TAK Server mode helpers shared by
# install-tak.sh, uninstall-tak.sh and the c4raven-tak .deb -- plus static
# checks on those install paths.
#
# No containers, no root, no network, no TAK Server. A fake TAK tree (TAK's
# own CoreConfig.example.xml, a stand-in makeCert.sh that makes real
# certificates with openssl) goes under IH_ROOT; dpkg-query, rpm, docker,
# systemctl, ss, java and psql are stubs on PATH.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/lib/assert.sh
. "$HERE/../lib/assert.sh"
harness_paths

LIB="$REPO_DIR/lib/tak.sh"
[ -f "$LIB" ] || t_skip_all "lib/tak.sh does not exist"
command -v openssl >/dev/null 2>&1 || t_skip_all "openssl is not installed"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# --- stubs ----------------------------------------------------------------
STUBS="$TMP/stubs"
mkdir -p "$STUBS"
stub() {  # stub NAME BODY
  printf '#!/bin/bash\n%s\n' "$2" > "$STUBS/$1"
  chmod 755 "$STUBS/$1"
}
stub dpkg-query 'exit 1'
stub rpm 'exit 1'
stub docker 'exit 0'
stub podman 'exit 0'
stub systemctl 'exit 3'
# ss: a port is "listening" when it is listed in $TMP/listening.
stub ss 'p=$(printf "%s" "$*" | grep -oE ":[0-9]+" | tr -d :); grep -qx "$p" "'"$TMP"'/listening" 2>/dev/null && echo "LISTEN 0 0 *:$p *:*"; exit 0'
stub java 'printf "%s\n" "$*" >> "'"$TMP"'/java.log"'
export PATH="$STUBS:$PATH"
: > "$TMP/listening"

export IH_ROOT="$TMP/root"
mkdir -p "$IH_ROOT/etc"
: > "$IH_ROOT/etc/passwd"
export HOME="$TMP/home"
mkdir -p "$HOME"
unset SUDO_USER RAVEN_HOME RAVEN_UI_PORT RAVEN_TAK_HOME RAVEN_TAK_ADMIN_NAME RAVEN_TAK_CA_PASSWORD RAVEN_TAK_CERT_PASSWORD
export RAVEN_NONINTERACTIVE=1

# shellcheck source=lib/installer.sh
. "$REPO_DIR/lib/installer.sh"
# shellcheck source=lib/tak.sh
. "$LIB"

# ===========================================================================
echo "== tak_detect"
# ===========================================================================
t_false "no TAK Server: returns 1" -- tak_detect
tak_detect || true
t_eq "$TAK_PKG" none "no TAK Server: TAK_PKG=none"

TAKH="$IH_ROOT/opt/tak"
mkdir -p "$TAKH/certs/files" "$TAKH/utils"
# A trimmed copy of TAK 5.8's CoreConfig.example.xml: the parts read here.
cat > "$TAKH/CoreConfig.xml" << 'XML'
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Configuration xmlns="http://bbn.com/marti/xml/config">
    <network multicastTTL="5">
        <input _name="stdssl" protocol="tls" port="8089" coreVersion="2"/>
        <input _name="quic" protocol="quic" port="8090" />
        <!-- <input _name="streamtcp" protocol="stcp" port="8088" auth="anonymous"/> -->
        <connector port="8443" _name="https"/>
        <connector port="8444" useFederationTruststore="true" _name="fed_https"/>
        <connector port="8446" clientAuth="false" _name="cert_https"/>
    </network>
    <auth>
        <File location="UserAuthenticationFile.xml"/>
    </auth>
    <federation>
        <federation-server port="9000" v1Port="9001" v2Port="9001"/>
    </federation>
</Configuration>
XML
echo "5.8-RELEASE-69" > "$TAKH/version.txt"
t_true "a TAK tree: found" -- tak_detect
tak_detect
t_eq "$TAK_HOME" "$TAKH" "TAK_HOME is the tree"
t_eq "$TAK_VERSION" "5.8-RELEASE-69" "version from version.txt"
t_eq "$TAK_AUTH" file "file authentication"
t_eq "$TAK_SERVICE_ACTIVE" no "takserver not active (systemctl says no)"

# ===========================================================================
echo "== ports"
# ===========================================================================
for p in 8089 8443 8444 8446 9000 9001 9100 9101 9102 8090; do
  t_true "port $p is TAK's" -- tak_is_tak_port "$p"
done
t_false "commented-out 8088 is not TAK's" -- tak_is_tak_port 8088
t_false "443 is not TAK's" -- tak_is_tak_port 443
t_eq "$(tak_core_port api 1)" 8443 "api port from CoreConfig"
t_eq "$(tak_core_port enroll 1)" 8446 "enrollment port from CoreConfig"
t_eq "$(tak_core_port streaming 1)" 8089 "streaming port from CoreConfig"

t_eq "$(tak_pick_ui_port 2>/dev/null)" 443 "UI port: 443 when free"
echo 443 > "$TMP/listening"
t_eq "$(tak_pick_ui_port 2>/dev/null)" 9443 "UI port: 9443 when 443 is taken"
t_eq "$(tak_pick_ui_port 443 2>/dev/null)" 443 "UI port: the previous run's port counts as ours"
t_false "RAVEN_UI_PORT=8443 (TAK's) is refused" -- env RAVEN_UI_PORT=8443 bash -c ". '$REPO_DIR/lib/installer.sh'; . '$LIB'; tak_pick_ui_port"
t_false "RAVEN_UI_PORT=8081 (Raven's backend) is refused" -- env RAVEN_UI_PORT=8081 bash -c ". '$REPO_DIR/lib/installer.sh'; . '$LIB'; tak_pick_ui_port"
t_eq "$(RAVEN_UI_PORT=10443 tak_pick_ui_port 2>/dev/null)" 10443 "RAVEN_UI_PORT answers the question"
: > "$TMP/listening"

t_true "Raven's ports clear of TAK's" -- tak_check_raven_ports
echo 8081 > "$TMP/listening"
t_false "a busy 8081 is fatal" -- tak_check_raven_ports
t_true "... unless an existing Raven holds it (own)" -- tak_check_raven_ports own
: > "$TMP/listening"
cp "$TAKH/CoreConfig.xml" "$TMP/cc.bak"
sed -i 's|<connector port="8443" _name="https"/>|<connector port="8443" _name="https"/><connector port="1935" _name="https2"/>|' "$TAKH/CoreConfig.xml"
t_false "a TAK connector on a Raven video port is fatal" -- tak_check_raven_ports own
cp "$TMP/cc.bak" "$TAKH/CoreConfig.xml"

# ===========================================================================
echo "== raven_detect_existing"
# ===========================================================================
t_false "nothing installed: returns 1" -- raven_detect_existing
mkdir -p "$IH_ROOT/crw/raven/data"
echo "RAVEN_MAP_ENABLE: true" > "$IH_ROOT/crw/raven/data/config.yml"
out=$(raven_detect_existing)
t_eq "$out" "$IH_ROOT/crw/raven" "finds a script install in /crw/raven"
raven_detect_existing >/dev/null
t_eq "$RAVEN_EXISTING_KIND" script "kind: script"
t_eq "$RAVEN_EXISTING_TAK_MODE" no "a standalone Raven is not in TAK mode"
echo "RAVEN_TAK_SERVER_MODE: true" >> "$IH_ROOT/crw/raven/data/config.yml"
raven_detect_existing >/dev/null
t_eq "$RAVEN_EXISTING_TAK_MODE" yes "RAVEN_TAK_SERVER_MODE in config.yml: TAK mode"
rm -rf "$IH_ROOT/crw"

# ===========================================================================
echo "== units"
# ===========================================================================
mkdir -p "$TMP/units"
tak_render_unit "$REPO_DIR/packaging/debian/raven.service" "$TMP/units/raven.service" /crw/raven
u=$(cat "$TMP/units/raven.service")
t_has "$u" "Requires=cot_parser.service" "raven.service requires cot_parser only"
t_hasnt "$u" "eud_handler" "raven.service has no eud_handler"
t_has "$u" "Wants=raven-tak-feed.service" "raven.service brings up the CoT feed"
t_has "$u" "ExecStart=/crw/raven/c4raven-server/.venv/bin/raven" "paths moved to the install home"
tak_render_unit "$REPO_DIR/packaging/debian/raven-tak-helper.service" "$TMP/units/h.service" /crw/raven
u=$(cat "$TMP/units/h.service")
t_has "$u" "User=tak" "the helper runs as tak"
t_has "$u" "ReadWritePaths=$TAKH/certs" "the helper may write TAK's certs folder only"
t_has "$(cat "$REPO_DIR/packaging/debian/raven-tak-helper.socket")" "SocketGroup=raven" "only raven (and tak) reach the helper socket"

# ===========================================================================
echo "== raven-admin certificate"
# ===========================================================================
# TAK's CA, with TAK's default password.
openssl req -x509 -newkey rsa:2048 -keyout "$TAKH/certs/files/ca-do-not-share.key" \
  -passout pass:atakatak -out "$TAKH/certs/files/ca.pem" -days 2 \
  -subj "/C=US/ST=VA/L=Here/O=TAK/OU=Ops/CN=tak-ca" >/dev/null 2>&1
# makeCert.sh stand-in: client NAME -> files/NAME.pem + NAME.key (encrypted
# with $PASS), as TAK's does; it records the environment it was given.
cat > "$TAKH/certs/makeCert.sh" << 'SH'
#!/bin/bash
[ -n "$STATE" ] && [ -n "$CITY" ] && [ -n "$ORGANIZATIONAL_UNIT" ] || { echo "metadata unset" >&2; exit 1; }
echo "$1 $2 CAPASS=$CAPASS PASS=$PASS" >> files/makecert.log
openssl req -x509 -newkey rsa:2048 -keyout "files/$2.key" -passout "pass:$PASS" \
  -out "files/$2.pem" -days 2 -subj "/CN=$2" >/dev/null 2>&1
SH
chmod 755 "$TAKH/certs/makeCert.sh"
: > "$TAKH/UserAuthenticationFile.xml"

t_true "default CA password opens the CA key" -- tak_cert_password
tak_cert_password
t_eq "$TAK_CA_PASS" atakatak "TAK_CA_PASS defaults to atakatak"
DEST="$TMP/data/tak"
t_true "tak_make_raven_admin_cert succeeds" -- tak_make_raven_admin_cert "$DEST" raven
t_has "$(cat "$TAKH/certs/files/makecert.log")" "client raven-admin CAPASS=atakatak PASS=atakatak" "makeCert.sh client raven-admin, passwords on stdin->env"
t_has "$(cat "$TMP/java.log")" "--offline certmod -A $TAKH/certs/files/raven-admin.pem" "UserManager certmod -A (offline while TAK is down)"
t_true "raven-admin.pem copied" -- test -s "$DEST/raven-admin.pem"
t_true "raven-admin.key decrypted (opens with no password)" -- openssl pkey -in "$DEST/raven-admin.key" -noout -passin pass:
t_eq "$(stat -c %a "$DEST/raven-admin.key")" 600 "key is 0600"
t_true "tak-ca.pem copied" -- cmp -s "$DEST/tak-ca.pem" "$TAKH/certs/files/ca.pem"
n=$(wc -l < "$TAKH/certs/files/makecert.log")
tak_make_raven_admin_cert "$DEST" raven >/dev/null 2>&1
t_eq "$(wc -l < "$TAKH/certs/files/makecert.log")" "$n" "re-run: no second certificate"

echo '<User identifier="alice" passwordHashed="true"><groupList>Blue</groupList><groupListIN>Red</groupListIN></User>' > "$TAKH/UserAuthenticationFile.xml"
: > "$TMP/java.log"
tak_raven_admin_groups >/dev/null 2>&1
t_has "$(cat "$TMP/java.log")" "certmod -a -g Blue -g Red -g __ANON__" "the feed cert joins every file group and __ANON__"

t_has "$(tak_revoke_help raven-admin)" "revokeCert.sh files/raven-admin" "uninstall says how to revoke the cert"

# ===========================================================================
echo "== web UI certificate (no Raven CA)"
# ===========================================================================
stub hostname 'case "$1" in -f) echo raven-box.example.lan ;; -s) echo raven-box ;; -I) echo "192.0.2.10 10.8.0.1 fe80::1" ;; *) echo raven-box ;; esac'
WEB="$TMP/data/tak"
t_true "tak_web_cert makes a certificate" -- tak_web_cert "$WEB" raven 203.0.113.7
t_true "web.pem and web.key exist" -- test -s "$WEB/web.pem" -a -s "$WEB/web.key"
san=$(openssl x509 -in "$WEB/web.pem" -noout -ext subjectAltName 2>/dev/null)
for want in "IP Address:203.0.113.7" "DNS:raven-box.example.lan" "DNS:raven-box" "IP Address:192.0.2.10" "IP Address:10.8.0.1" "IP Address:127.0.0.1"; do
  t_has "$san" "$want" "SAN has $want"
done
t_true "self-signed (no CA of Raven's)" -- test "$(openssl x509 -in "$WEB/web.pem" -noout -subject -nameopt compat)" = "$(openssl x509 -in "$WEB/web.pem" -noout -issuer -nameopt compat | sed 's/^issuer/subject/')"
t_hasnt "$(openssl x509 -in "$WEB/web.pem" -noout -ext basicConstraints 2>/dev/null)" "CA:TRUE" "not a CA certificate"
t_true "key matches the certificate" -- test "$(openssl x509 -in "$WEB/web.pem" -noout -pubkey)" = "$(openssl pkey -in "$WEB/web.key" -pubout)"
t_eq "$(stat -c %a "$WEB/web.key")" 600 "key is 0600"
before=$(sha256sum < "$WEB/web.pem")
tak_web_cert "$WEB" raven 203.0.113.7 >/dev/null 2>&1
t_eq "$(sha256sum < "$WEB/web.pem")" "$before" "re-run keeps the same certificate"
OLD="$TMP/oldca"; mkdir -p "$OLD"
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$OLD/raven.nopass.key" -out "$OLD/raven.pem" -subj /CN=old -days 2 >/dev/null 2>&1
t_true "a converted install keeps its server certificate" -- tak_web_cert "$TMP/data2/tak" raven "" "$OLD/raven.pem" "$OLD/raven.nopass.key"
t_true "... copied as web.pem" -- cmp -s "$OLD/raven.pem" "$TMP/data2/tak/web.pem"
rm -f "$STUBS/hostname"

# ===========================================================================
echo "== PostgreSQL: one pg_hba line, nothing else"
# ===========================================================================
HBA="$TMP/pg_hba.conf"
printf '# TYPE DATABASE USER ADDRESS METHOD\nlocal   all   postgres   peer\nhost    all   all   127.0.0.1/32   scram-sha-256\n' > "$HBA"
cp "$HBA" "$TMP/hba.orig"
# psql stub: SHOW answers, and a TCP login works only once Raven's line is there.
stub psql 'case "$*" in
  *"SHOW hba_file"*) echo "'"$HBA"'" ;;
  *"SHOW password_encryption"*) echo scram-sha-256 ;;
  *pg_reload_conf*) echo t ;;
  *"-h 127.0.0.1"*) grep -q "# C4 Raven" "'"$HBA"'" ;;
  *) exit 0 ;;
esac'
t_true "tak_pg_hba_ensure makes the login work" -- tak_pg_hba_ensure raven pw 5432
t_eq "$(grep -c '# C4 Raven' "$HBA")" 1 "exactly one Raven line"
t_eq "$(grep -n '# C4 Raven' "$HBA" | cut -d: -f1)" 2 "placed before the first rule (first match wins)"
t_eq "$(grep -v '# C4 Raven' "$HBA")" "$(cat "$TMP/hba.orig")" "TAK's own lines unchanged"
t_true "a copy of the original is kept" -- cmp -s "$HBA.raven-bak" "$TMP/hba.orig"
tak_pg_hba_ensure raven pw 5432 >/dev/null 2>&1
t_eq "$(grep -c '# C4 Raven' "$HBA")" 1 "re-run: still one line"

# ===========================================================================
echo "== TAK Server in podman"
# ===========================================================================
PODTAK="$TMP/podtak"; mkdir -p "$PODTAK/certs"; : > "$PODTAK/certs/makeCert.sh"
stub podman 'case "$1" in ps) echo "takserver-db-5.8 localhost/takserver-db:5.8"; echo "takserver-5.8 localhost/takserver:5.8" ;; inspect) echo "'"$PODTAK"'" ;; exec) echo "podman $*" ;; esac'
tak_detect
t_eq "$TAK_PKG/$TAK_ENGINE/$TAK_CONTAINER" "docker/podman/takserver-5.8" "finds TAK's container on podman"
t_eq "$TAK_HOME" "$PODTAK" "and its tak folder"
t_eq "$(_tak_as_tak ls)" "podman exec -i takserver-5.8 ls" "runs TAK's tools through podman"
stub podman 'exit 0'

# ===========================================================================
echo "== static checks on the install paths"
# ===========================================================================
for f in install-tak.sh uninstall-tak.sh packaging/debian/c4raven-tak.postinst packaging/debian/c4raven-tak.prerm packaging/debian/c4raven-tak.postrm lib/tak.sh; do
  body=$(grep -v '^[[:space:]]*#' "$REPO_DIR/$f")
  t_hasnt "$body" "restart takserver" "$f never restarts takserver"
  t_hasnt "$body" "stop takserver" "$f never stops takserver"
  t_hasnt "$body" "martidb" "$f never names martidb"
done
for f in install-tak.sh packaging/debian/c4raven-tak.postinst; do
  body=$(grep -v '^[[:space:]]*#' "$REPO_DIR/$f")
  t_hasnt "$body" "enable mediamtx raven cot_parser eud_handler" "$f does not enable eud_handler"
  t_has "$body" "raven-tak-feed" "$f starts raven-tak-feed"
  t_has "$body" "raven-tak-helper.socket" "$f enables raven-tak-helper.socket"
done
t_has "$(cat "$REPO_DIR/packaging/debian/c4raven-tak.control")" "Conflicts: c4raven-server" "c4raven-tak conflicts with c4raven-server"
t_hasnt "$(grep -v '^#' "$REPO_DIR/packaging/debian/c4raven-tak.control")" " postgresql," "c4raven-tak does not pull in a second PostgreSQL"

for f in install-tak.sh packaging/debian/c4raven-tak.postinst packaging/rpm/configure-tak.sh packaging/docker/c4raven-tak-entrypoint.sh; do
  body=$(grep -v '^[[:space:]]*#' "$REPO_DIR/$f")
  t_hasnt "$body" "create-ca" "$f makes no Raven CA"
  t_hasnt "$body" "issue-server-certificate" "$f issues nothing from a Raven CA"
  t_has "$body" "tak_web_cert" "$f makes the web UI certificate with tak_web_cert"
done
t_has "$(sed -n '/location ^~ \/api\/onboard\//,/}/p' "$REPO_DIR/nginx_configs/raven_tak_https")" "return 404" "the TAK web port does not serve Raven's device onboarding"
t_has "$(sed -n '/location ~ ^\/Marti/,/}/p' "$REPO_DIR/nginx_configs/raven_tak_https")" "return 404" "the TAK web port does not serve a Marti API"

t_summary
