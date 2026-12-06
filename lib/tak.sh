# shellcheck shell=bash
# Sourced, never executed. Source lib/installer.sh first (ih_config_set,
# ih_db_password_works).
#
# C4 Raven -- "TAK Server mode" helpers: Raven installed on top of an
# existing TAK.gov TAK Server on the same box (docs/tak-server-mode.md).
# Shared by install-tak.sh, uninstall-tak.sh, the c4raven-tak .deb's
# maintainer scripts and the RPM's configure-tak.sh.
#
#   tak_detect              find TAK Server. Sets TAK_HOME, TAK_VERSION,
#                           TAK_PKG (deb|rpm|docker|none), TAK_SERVICE_ACTIVE
#                           (yes|no), TAK_AUTH (file|ldap|file+ldap),
#                           TAK_CONTAINER (docker only) and TAK_EXEC_HOME (TAK's
#                           home as seen by its own tools: /opt/tak inside a
#                           container). Returns 1 when there is no TAK Server.
#   raven_detect_existing   find a Raven install; prints its home. Sets
#                           RAVEN_EXISTING_HOME, RAVEN_EXISTING_KIND
#                           (script|deb|rpm|none), RAVEN_EXISTING_PKG and
#                           RAVEN_EXISTING_TAK_MODE (yes|no). Returns 1 if none.
#   tak_ports_in_use [PORT...]
#                           no arguments: every TCP port TAK Server owns (the
#                           contract's list plus every port in CoreConfig.xml).
#                           With ports: prints those of them that are TAK's or
#                           already have a listener.
#   tak_is_tak_port PORT    0 when PORT is one of TAK Server's
#   tak_core_port KIND DEF  one port from CoreConfig.xml: api (8443),
#                           enroll (8446) or streaming (8089)
#   tak_port_listening PORT [tcp|udp]  is something listening there now
#   tak_pick_ui_port [PREV] choose the web UI's HTTPS port and print it: PREV,
#                           else 443 if free, else 9443; asks when there is a
#                           terminal; never a TAK port. RAVEN_UI_PORT answers it.
#   tak_check_raven_ports [own]
#                           check the ports Raven itself listens on: a TAK port
#                           is fatal, a busy 8081/5672/1883 too; busy video
#                           ports are a warning. "own": an existing Raven
#                           install holds them, only TAK overlaps count.
#   tak_cert_password       find and check TAK's CA / certificate passwords
#                           (cert-metadata.sh, default atakatak; asks when
#                           they do not open ca-do-not-share.key). Sets
#                           TAK_CA_PASS and TAK_CERT_PASS.
#   tak_make_raven_admin_cert DIR [OWNER] [CERT_PASS]
#                           as user tak: makeCert.sh client raven-admin,
#                           UserManager.jar certmod -A, then raven-admin.pem,
#                           the decrypted raven-admin.key and tak-ca.pem into
#                           DIR (owner OWNER, default raven; key 0600).
#                           Idempotent. RAVEN_TAK_ADMIN_NAME reuses an existing
#                           TAK admin cert instead.
#   tak_web_cert DIR [OWNER] [HOST] [OLD_CERT OLD_KEY]
#                           the web UI / mediamtx certificate DIR/web.pem and
#                           DIR/web.key: kept if there, else the converted
#                           install's, else self-signed for HOST, this host's
#                           names and IPv4 addresses. No CA of Raven's own.
#   tak_raven_admin_groups [NAME]
#                           put the admin cert's user in the groups the CoT
#                           feed must see (RAVEN_TAK_FEED_GROUPS, else every
#                           group in UserAuthenticationFile.xml + __ANON__)
#   tak_pg_detect           is there a running local PostgreSQL (TAK's)? Sets
#                           RAVEN_PG_PORT and RAVEN_PG_SERVICE. Returns 1 if not.
#   tak_pg_hba_ensure ROLE PASSWORD PORT
#                           when ROLE cannot log in over 127.0.0.1, add ONE
#                           pg_hba line for it (database raven, role raven,
#                           127.0.0.1/32) and reload PostgreSQL. Nothing else.
#   tak_write_mode_config CONFIG_YML DATA_DIR PUBLIC_HOST
#                           RAVEN_TAK_SERVER_MODE=True and the RAVEN_TAK_* keys
#   tak_render_unit SRC DEST APP_HOME [VENV_BIN]
#                           a packaging/debian/*.service file with this install's paths
#                           (and raven.service without eud_handler)
#   tak_raven_unit_filter   sed program: raven.service for TAK mode (stdin->stdout)
#   tak_helper_install SRC  install raven_tak_helper.py root-owned in
#                           TAK_HELPER_DIR, where raven-tak-helper.service runs it
#   tak_helper_env          the helper's passwords file, only when TAK's are
#                           not the default (root-only, read by systemd)
#   tak_selinux_fixup UI_PORT  EL/SELinux: let nginx proxy and bind Raven's
#                           ports (never relabels TAK's)
#   raven_convert_existing_to_tak_mode APP_HOME [DATA_DIR]
#                           stop and disable eud_handler*, drop the Raven sites
#                           that bind TAK's ports, set TAK mode; DB and data kept
#   tak_revoke_help [NAME]  how to revoke the raven-admin certificate in TAK
#
# Nothing here changes the system when sourced, and nothing here ever
# starts, stops, restarts or reconfigures takserver, or touches martidb.
# Privileged steps go through sudo unless already root; steps on TAK's files
# run as the TAK user (TAK_USER, default tak) or, for the Docker release,
# inside its container.
#
# Unattended answers: RAVEN_UI_PORT, RAVEN_TAK_CA_PASSWORD,
# RAVEN_TAK_CERT_PASSWORD, RAVEN_TAK_ADMIN_NAME, RAVEN_TAK_FEED_GROUPS,
# RAVEN_TAK_HOME, RAVEN_NONINTERACTIVE=1 (never ask).
#
# Tests: IH_ROOT (as in lib/installer.sh) re-roots the fixed paths and turns
# off sudo/runuser; RAVEN_TAK_HOME points at a fake TAK tree; stub commands
# (dpkg-query, rpm, docker, systemctl, ss, java, openssl, psql ...) go on PATH.

TAK_USER="${TAK_USER:-tak}"
TAK_HELPER_DIR="${TAK_HELPER_DIR:-/usr/libexec/raven-tak-helper}"
TAK_HELPER_ENV="${TAK_HELPER_ENV:-/etc/raven-tak-helper/helper.env}"
# The ports TAK Server uses whatever CoreConfig.xml says: streaming, web API,
# federation, enrollment, federation v1/v2 and Federation Hub.
TAK_DEFAULT_PORTS="8089 8443 8444 8446 9000 9001 9100 9101 9102"
# What Raven listens on in TAK mode besides the web UI port. 8081 is the
# backend (loopback), 5672/1883 RabbitMQ (loopback), 8883 MQTTS for
# Meshtastic (nginx), the rest mediamtx (mediamtx.yml) and its TLS proxies.
RAVEN_TAK_CORE_TCP="8081 5672 1883"
RAVEN_TAK_MEDIA_TCP="8883 8554 8322 1935 1936 8888 8889 9996 9997"
RAVEN_TAK_MEDIA_UDP="8000 8001 8189 8890"

# ---------------------------------------------------------------------------
# Small internals
# ---------------------------------------------------------------------------

# Run as root: directly when already root or under IH_ROOT (tests).
_tak_priv() {
  if [ -n "${IH_ROOT:-}" ] || [ "$(id -u)" -eq 0 ]; then
    "$@"
  else
    sudo "$@"
  fi
}

# The engine TAK's container runs on (TAK_ENGINE, set by tak_detect). Podman
# shows a root container only to root.
_tak_engine() {
  if [ "${TAK_ENGINE:-docker}" = podman ]; then _tak_priv podman "$@"; else docker "$@"; fi
}

# Run as the TAK user, or inside TAK's container for the Docker release.
_tak_as_tak() {
  if [ "${TAK_PKG:-}" = docker ] && [ -n "${TAK_CONTAINER:-}" ]; then
    _tak_engine exec -i "$TAK_CONTAINER" "$@"
  elif [ -n "${IH_ROOT:-}" ] || [ "${TAK_RUNAS:-}" = self ]; then
    "$@"
  elif [ "$(id -u)" -eq 0 ]; then
    runuser -u "$TAK_USER" -- "$@"
  else
    sudo -u "$TAK_USER" -- "$@"
  fi
}

# Run as the postgres superuser account (peer auth on the local socket).
# From /: the caller's cwd may be a directory postgres cannot enter.
_tak_as_pg() {
  if [ -n "${IH_ROOT:-}" ]; then
    "$@"
  elif [ "$(id -u)" -eq 0 ]; then
    (cd / && runuser -u postgres -- "$@")
  else
    (cd / && sudo -u postgres -- "$@")
  fi
}

_tak_say()  { printf '%s\n' "$*" >&2; }

# _tak_prompt QUESTION [silent] -- one line from the terminal on stdout.
# Prints nothing (and succeeds) when there is no terminal or
# RAVEN_NONINTERACTIVE=1, so callers fall back to their default.
_tak_prompt() {
  local reply=""
  [ "${RAVEN_NONINTERACTIVE:-0}" = 1 ] && return 0
  if [ "${2:-}" = silent ]; then
    { IFS= read -rsp "$1" reply < /dev/tty; } 2>/dev/null || return 0
    echo >&2
  else
    { IFS= read -rp "$1" reply < /dev/tty; } 2>/dev/null || return 0
  fi
  printf '%s' "$reply"
}

# Home directory of USER (IH_ROOT/etc/passwd under the tests).
_tak_user_home() {
  if [ -n "${IH_ROOT:-}" ]; then
    awk -F: -v u="$1" '$1 == u { print $6; exit }' "$IH_ROOT/etc/passwd" 2>/dev/null
  else
    getent passwd "$1" 2>/dev/null | cut -d: -f6
  fi
}

# 0 when Debian package PKG is installed ("ii").
_tak_deb_installed() {
  command -v dpkg-query >/dev/null 2>&1 || return 1
  case "$(dpkg-query -W -f='${db:Status-Abbrev}' "$1" 2>/dev/null)" in
    ii*) return 0 ;;
    *)   return 1 ;;
  esac
}

_tak_rpm_installed() {
  command -v rpm >/dev/null 2>&1 && rpm -q "$1" >/dev/null 2>&1
}

# CoreConfig.xml with the XML comments taken out (TAK ships most of its
# examples commented), on stdout. Nothing when there is no CoreConfig.
_tak_coreconfig() {
  local f="${TAK_HOME:-}/CoreConfig.xml"
  _tak_priv test -r "$f" || return 0
  if command -v python3 >/dev/null 2>&1; then
    _tak_priv cat "$f" | python3 -I -c 'import re, sys; sys.stdout.write(re.sub(r"<!--.*?-->", "", sys.stdin.read(), flags=re.S))'
  else
    _tak_priv cat "$f" | sed -e ':a' -e '/<!--/{/-->/!{N;ba' -e '};s/<!--.*-->//}'
  fi
}

# ---------------------------------------------------------------------------
# tak_detect
# ---------------------------------------------------------------------------
tak_detect() {
  TAK_HOME="" TAK_VERSION="" TAK_PKG=none TAK_SERVICE_ACTIVE=no TAK_AUTH="" TAK_CONTAINER=""
  TAK_EXEC_HOME=""
  local home="${RAVEN_TAK_HOME:-${IH_ROOT:-}/opt/tak}" p pkgver="" line

  for p in takserver takserver-core; do
    if _tak_deb_installed "$p"; then
      TAK_PKG=deb
      pkgver=$(dpkg-query -W -f='${Version}' "$p" 2>/dev/null || true)
      break
    fi
    if _tak_rpm_installed "$p"; then
      TAK_PKG=rpm
      pkgver=$(rpm -q --qf '%{VERSION}-%{RELEASE}' "$p" 2>/dev/null || true)
      break
    fi
  done

  # The Docker release: a running takserver-<version> container (not the
  # takserver-db one). Its /opt/tak is a bind mount of the unzipped release.
  for TAK_ENGINE in docker podman; do
    { [ "$TAK_PKG" = none ] && command -v "$TAK_ENGINE" >/dev/null 2>&1; } || continue
    line=$(_tak_engine ps --format '{{.Names}} {{.Image}}' 2>/dev/null \
           | awk '{ i = $2; sub(/^.*\//, "", i) } $1 !~ /-db/ && i !~ /^takserver-db/ && (i ~ /^takserver(:|$)/ || $1 ~ /^takserver(-[0-9].*)?$/) { print; exit }' || true)
    if [ -n "$line" ]; then
      TAK_PKG=docker
      TAK_CONTAINER=${line%% *}
      TAK_SERVICE_ACTIVE=yes
      TAK_EXEC_HOME=/opt/tak
      p=$(_tak_engine inspect -f '{{range .Mounts}}{{if eq .Destination "/opt/tak"}}{{.Source}}{{end}}{{end}}' "$TAK_CONTAINER" 2>/dev/null || true)
      [ -n "$p" ] && [ -z "${RAVEN_TAK_HOME:-}" ] && home=$p
      pkgver=${line##*:}
      [ "$pkgver" = "$line" ] && pkgver=""
      break
    fi
  done

  if _tak_priv test -f "$home/CoreConfig.xml" || _tak_priv test -f "$home/CoreConfig.example.xml" \
     || _tak_priv test -f "$home/certs/makeCert.sh"; then
    TAK_HOME=$home
  fi
  [ -n "$TAK_HOME" ] || { TAK_PKG=none; return 1; }
  [ -n "$TAK_EXEC_HOME" ] || TAK_EXEC_HOME=$TAK_HOME

  # Version: version.txt (docker release and newer packages), else the
  # version in TAK's own jar names (5.8-RELEASE-69), else the package's.
  if _tak_priv test -s "$TAK_HOME/version.txt"; then
    TAK_VERSION=$(_tak_priv head -n 1 "$TAK_HOME/version.txt" | tr -d '[:space:]')
  fi
  if [ -z "$TAK_VERSION" ]; then
    p=$(_tak_priv find "$TAK_HOME" -maxdepth 1 -name 'ignite-extensions-*.jar' 2>/dev/null | head -n 1 || true)
    if [ -n "$p" ]; then
      p=${p##*/ignite-extensions-}; TAK_VERSION=${p%.jar}
    fi
  fi
  [ -n "$TAK_VERSION" ] || TAK_VERSION=$pkgver

  if [ "$TAK_PKG" != docker ] && command -v systemctl >/dev/null 2>&1 \
     && systemctl is-active --quiet takserver 2>/dev/null; then
    TAK_SERVICE_ACTIVE=yes
  fi

  # Authentication back ends inside <auth>: a <File> entry and/or <ldap>.
  local auth file=0 ldap=0
  auth=$(_tak_coreconfig | tr '\n' ' ' | sed -n 's/.*<auth[ >]\(.*\)<\/auth>.*/\1/p')
  case "$auth" in *"<File"*) file=1 ;; esac
  case "$auth" in *"<ldap"*) ldap=1 ;; esac
  if [ "$file" = 1 ] && [ "$ldap" = 1 ]; then TAK_AUTH="file+ldap"
  elif [ "$ldap" = 1 ]; then TAK_AUTH="ldap"
  else TAK_AUTH="file"
  fi
  return 0
}

# ---------------------------------------------------------------------------
# raven_detect_existing
# ---------------------------------------------------------------------------
raven_detect_existing() {
  # shellcheck disable=SC2034  # RAVEN_EXISTING_* are read by the callers
  RAVEN_EXISTING_HOME="" RAVEN_EXISTING_KIND=none RAVEN_EXISTING_TAK_MODE=no RAVEN_EXISTING_PKG=""
  local r="${IH_ROOT:-}" d p cands=() unit wd

  for p in c4raven-tak c4raven-server; do
    if _tak_deb_installed "$p"; then
      RAVEN_EXISTING_KIND=deb
    elif _tak_rpm_installed "$p"; then
      RAVEN_EXISTING_KIND=rpm
    else
      continue
    fi
    # shellcheck disable=SC2034
    RAVEN_EXISTING_PKG=$p
    RAVEN_EXISTING_HOME="$r/opt/raven"
    [ "$p" = c4raven-tak ] && RAVEN_EXISTING_TAK_MODE=yes
    break
  done

  if [ "$RAVEN_EXISTING_KIND" = none ]; then
    [ -n "${RAVEN_HOME:-}" ] && cands+=("$RAVEN_HOME")
    d=$(_tak_user_home raven || true)
    [ -n "$d" ] && cands+=("$r$d")
    cands+=("$r/crw/raven" "$r/opt/raven")
    [ -n "${HOME:-}" ] && cands+=("$HOME/raven")
    if [ -n "${SUDO_USER:-}" ]; then
      d=$(_tak_user_home "$SUDO_USER" || true)
      [ -n "$d" ] && cands+=("$r$d/raven")
    fi
    for d in "${cands[@]}"; do
      if _tak_priv test -d "$d/c4raven-server" || _tak_priv test -f "$d/data/config.yml" \
         || _tak_priv test -f "$d/.raven-secrets.env"; then
        RAVEN_EXISTING_HOME=$d
        RAVEN_EXISTING_KIND=script
        break
      fi
    done
  fi
  # A unit with no install folder we recognise still means "Raven was here".
  unit="$r/etc/systemd/system/raven.service"
  if [ "$RAVEN_EXISTING_KIND" = none ] && _tak_priv test -f "$unit"; then
    wd=$(_tak_priv sed -n 's/^WorkingDirectory=//p' "$unit" | head -n 1)
    RAVEN_EXISTING_KIND=script
    RAVEN_EXISTING_HOME=$(dirname "${wd:-/opt/raven/c4raven-server}")
  fi
  [ "$RAVEN_EXISTING_KIND" != none ] || return 1

  d=$RAVEN_EXISTING_HOME
  if _tak_priv grep -qiE '^RAVEN_TAK_SERVER_MODE:[[:space:]]*(true|yes|1)' "$d/data/config.yml" 2>/dev/null \
     || _tak_priv grep -qiE '^RAVEN_TAK_SERVER_MODE=(true|yes|1)' "$d/.raven-secrets.env" 2>/dev/null; then
    # shellcheck disable=SC2034
    RAVEN_EXISTING_TAK_MODE=yes
  fi
  printf '%s\n' "$RAVEN_EXISTING_HOME"
  return 0
}

# ---------------------------------------------------------------------------
# Ports
# ---------------------------------------------------------------------------
_tak_own_ports() {
  {
    printf '%s\n' $TAK_DEFAULT_PORTS
    # Every port attribute in CoreConfig: inputs, connectors, federation
    # (port, v1Port, v2Port, ...).
    _tak_coreconfig | grep -oE '[A-Za-z0-9_]*[pP]ort="[0-9]+"' | grep -oE '[0-9]+' || true
  } | sort -un
}

tak_is_tak_port() {
  _tak_own_ports | grep -qx "$1"
}

tak_ports_in_use() {
  local taken p
  taken=$(_tak_own_ports)
  if [ $# -eq 0 ]; then
    printf '%s\n' "$taken"
    return 0
  fi
  for p in "$@"; do
    if printf '%s\n' "$taken" | grep -qx "$p" || tak_port_listening "$p"; then
      printf '%s\n' "$p"
    fi
  done
  return 0
}

# tak_core_port api|enroll|streaming DEFAULT
tak_core_port() {
  local kind=$1 def=$2 cc tag p=""
  cc=$(_tak_coreconfig | tr '\n' ' ')
  case "$kind" in
    api)       tag=$(printf '%s' "$cc" | grep -oE '<connector [^>]*_name="https"[^>]*>' | head -n 1 || true) ;;
    enroll)    tag=$(printf '%s' "$cc" | grep -oE '<connector [^>]*_name="cert_https"[^>]*>' | head -n 1 || true) ;;
    streaming) tag=$(printf '%s' "$cc" | grep -oE '<input [^>]*protocol="tls"[^>]*>' | head -n 1 || true) ;;
    *)         tag="" ;;
  esac
  [ -n "$tag" ] && p=$(printf '%s' "$tag" | grep -oE ' port="[0-9]+"' | grep -oE '[0-9]+' | head -n 1 || true)
  printf '%s' "${p:-$def}"
}

# tak_port_listening PORT [tcp|udp] -- 0 when a socket is listening on PORT.
tak_port_listening() {
  local port=$1 proto="${2:-tcp}" out
  command -v ss >/dev/null 2>&1 || return 1
  if [ "$proto" = udp ]; then
    out=$(ss -Hlun "sport = :$port" 2>/dev/null || true)
  else
    out=$(ss -Hltn "sport = :$port" 2>/dev/null || true)
  fi
  [ -n "$out" ]
}

_tak_valid_port() {
  case "$1" in ''|*[!0-9]*) return 1 ;; esac
  [ "$1" -ge 1 ] && [ "$1" -le 65535 ]
}

# _tak_ui_port_ok PORT PREV -- 0 usable, else says why (stderr) and 1.
_tak_ui_port_ok() {
  local q
  if ! _tak_valid_port "$1"; then _tak_say "'$1' is not a port number (1-65535)."; return 1; fi
  if tak_is_tak_port "$1"; then _tak_say "Port $1 belongs to TAK Server; pick another."; return 1; fi
  for q in $RAVEN_TAK_CORE_TCP $RAVEN_TAK_MEDIA_TCP 80; do
    if [ "$q" = "$1" ]; then _tak_say "Port $1 is used by Raven itself; pick another."; return 1; fi
  done
  if [ "$1" != "${2:-}" ] && tak_port_listening "$1"; then
    _tak_say "Port $1 is already in use by another program (see: sudo ss -ltnp 'sport = :$1')."; return 1
  fi
  return 0
}

# tak_pick_ui_port [PREVIOUS] -- prints the port. PREVIOUS (the port an
# earlier run chose) counts as free: our own nginx is what holds it.
tak_pick_ui_port() {
  local prev="${1:-}" def="" p reply tries=0

  if [ -n "${RAVEN_UI_PORT:-}" ]; then
    _tak_ui_port_ok "$RAVEN_UI_PORT" "$prev" || return 1
    printf '%s\n' "$RAVEN_UI_PORT"
    return 0
  fi

  if [ -n "$prev" ] && _tak_valid_port "$prev" && ! tak_is_tak_port "$prev"; then
    def=$prev
  else
    for p in 443 9443 $(seq 9444 9499); do
      if ! tak_is_tak_port "$p" && ! tak_port_listening "$p"; then def=$p; break; fi
    done
  fi
  [ -n "$def" ] || { _tak_say "No free port for the web UI among 443, 9443-9499. Set RAVEN_UI_PORT."; return 1; }

  while :; do
    reply=$(_tak_prompt "HTTPS port for the Raven web UI [$def]: ")
    [ -n "$reply" ] || reply=$def
    if _tak_ui_port_ok "$reply" "$prev"; then printf '%s\n' "$reply"; return 0; fi
    tries=$((tries + 1))
    # No terminal (or the default itself went bad): do not loop forever.
    if [ "$reply" = "$def" ] || [ "$tries" -ge 5 ]; then return 1; fi
  done
}

# tak_check_raven_ports [own]
tak_check_raven_ports() {
  local own="${1:-}" p bad=0 busy=""
  for p in $RAVEN_TAK_CORE_TCP $RAVEN_TAK_MEDIA_TCP $RAVEN_TAK_MEDIA_UDP; do
    if tak_is_tak_port "$p"; then
      _tak_say "TAK Server is configured to use port $p, which Raven needs too (CoreConfig.xml). Raven will not take a TAK port; move that TAK input or connector first."
      bad=1
    fi
  done
  [ "$bad" = 0 ] || return 1
  [ "$own" = own ] && return 0
  for p in $RAVEN_TAK_CORE_TCP; do
    if tak_port_listening "$p"; then
      _tak_say "Port $p (needed by Raven on 127.0.0.1) is already in use by another program (see: sudo ss -ltnp 'sport = :$p')."
      bad=1
    fi
  done
  [ "$bad" = 0 ] || return 1
  for p in $RAVEN_TAK_MEDIA_TCP; do tak_port_listening "$p" && busy="$busy $p/tcp"; done
  for p in $RAVEN_TAK_MEDIA_UDP; do tak_port_listening "$p" udp && busy="$busy $p/udp"; done
  if [ -n "$busy" ]; then
    _tak_say "Warning: video/MQTT port(s) already in use:$busy. mediamtx (or Meshtastic's MQTTS) cannot serve those until they are freed."
  fi
  return 0
}

# ---------------------------------------------------------------------------
# Certificates
# ---------------------------------------------------------------------------

# _tak_meta_default VAR -- VAR's default in cert-metadata.sh: the literal of
# VAR=value, or the fallback of VAR=${VAR:-value}. "$OTHER" is printed as is.
_tak_meta_default() {
  local var=$1 line val
  line=$(_tak_priv grep -E "^[[:space:]]*(export[[:space:]]+)?${var}=" "$TAK_HOME/certs/cert-metadata.sh" 2>/dev/null | tail -n 1 || true)
  [ -n "$line" ] || return 1
  val=${line#*=}
  val=${val%\"}; val=${val#\"}; val=${val%\'}; val=${val#\'}
  case "$val" in
    "\${$var:-"*"}") val=${val#"\${$var:-"}; val=${val%\}} ;;
  esac
  printf '%s' "$val"
}

# _tak_key_opens KEYFILE PASSWORD -- the password decrypts KEYFILE. The
# password goes in on stdin, never in argv.
_tak_key_opens() {
  printf '%s\n' "$2" | _tak_priv openssl pkey -in "$1" -passin stdin -noout >/dev/null 2>&1
}

tak_cert_password() {
  local cakey="$TAK_HOME/certs/files/ca-do-not-share.key" ca="" pass="" tries=0
  if ! _tak_priv test -f "$cakey"; then
    _tak_say "TAK's CA key ($cakey) is missing: TAK Server's certificate authority has not been made yet (makeRootCa.sh)."
    return 1
  fi
  ca="${RAVEN_TAK_CA_PASSWORD:-$(_tak_meta_default CAPASS || true)}"
  case "$ca" in ''|*'$'*) ca=atakatak ;; esac
  while ! _tak_key_opens "$cakey" "$ca"; do
    tries=$((tries + 1))
    if [ "$tries" -gt 3 ]; then
      _tak_say "None of the passwords opens TAK's CA key."
      return 1
    fi
    ca=$(_tak_prompt "TAK Server CA password (the CAPASS used with makeRootCa.sh): " silent)
    if [ -z "$ca" ]; then
      _tak_say "TAK's CA key is not protected by the default password 'atakatak'. Set RAVEN_TAK_CA_PASSWORD."
      return 1
    fi
  done
  TAK_CA_PASS=$ca
  # Client/server keys: PASS in cert-metadata.sh, normally ${PASS:-$CAPASS}.
  pass="${RAVEN_TAK_CERT_PASSWORD:-$(_tak_meta_default PASS || true)}"
  case "$pass" in ''|*'$'*) pass=$ca ;; esac
  TAK_CERT_PASS=$pass
  return 0
}

# Subject fields for makeCert.sh: cert-metadata.sh refuses to run unless
# STATE, CITY and ORGANIZATIONAL_UNIT are set, so take them from TAK's CA
# (what an admin who edited cert-metadata.sh used anyway). Prints
# KEY=VALUE lines for `env`.
_tak_subject_env() {
  local subj st l o ou
  subj=$(_tak_priv openssl x509 -noout -subject -nameopt multiline -in "$TAK_HOME/certs/files/ca.pem" 2>/dev/null || true)
  st=$(printf '%s\n' "$subj" | awk -F' = ' '/stateOrProvinceName/ { print $2; exit }')
  l=$(printf '%s\n' "$subj" | awk -F' = ' '/localityName/ { print $2; exit }')
  o=$(printf '%s\n' "$subj" | awk -F' = ' '/organizationName/ && !/organizationalUnitName/ { print $2; exit }')
  ou=$(printf '%s\n' "$subj" | awk -F' = ' '/organizationalUnitName/ { print $2; exit }')
  printf 'STATE=%s\n' "${STATE:-${st:-XX}}"
  printf 'CITY=%s\n' "${CITY:-${l:-XX}}"
  printf 'ORGANIZATION=%s\n' "${ORGANIZATION:-${o:-TAK}}"
  printf 'ORGANIZATIONAL_UNIT=%s\n' "${ORGANIZATIONAL_UNIT:-${ou:-TAK}}"
}

# _tak_makecert client|server NAME -- TAK's own makeCert.sh, as the TAK user,
# in TAK's certs folder. The passwords go in on stdin.
_tak_makecert() {
  local type=$1 name=$2 envs=()
  mapfile -t envs < <(_tak_subject_env)
  printf '%s\n%s\n' "$TAK_CA_PASS" "$TAK_CERT_PASS" | _tak_as_tak env "${envs[@]}" bash -c \
    'IFS= read -r CAPASS; IFS= read -r PASS; export CAPASS PASS; cd "$1" && ./makeCert.sh "$2" "$3" < /dev/null' \
    _ "$TAK_EXEC_HOME/certs" "$type" "$name"
}

# _tak_usermanager ARGS... -- TAK's UserManager.jar, as the TAK user. Online
# (through the running server) when TAK is up; otherwise --offline, which
# edits UserAuthenticationFile.xml for TAK to read when it next starts.
_tak_usermanager() {
  local off=()
  [ "${TAK_SERVICE_ACTIVE:-no}" = yes ] || off=(--offline)
  _tak_as_tak bash -c 'cd "$1" && shift && exec java -jar utils/UserManager.jar "$@"' \
    _ "$TAK_EXEC_HOME" ${off[@]+"${off[@]}"} "$@"
}

# The <User .../> tag for NAME in UserAuthenticationFile.xml, if any.
_tak_user_tag() {
  _tak_priv cat "$TAK_HOME/UserAuthenticationFile.xml" 2>/dev/null | tr '\n' ' ' \
    | grep -oE '<User [^>]*>' | grep -E "identifier=\"$1\"" | head -n 1 || true
}

# _tak_install_file MODE OWNER SRC DEST -- install, owned by OWNER except
# under the tests (IH_ROOT), where nothing is chowned.
_tak_install_file() {
  if [ -n "${IH_ROOT:-}" ]; then
    install -m "$1" "$3" "$4"
  else
    _tak_priv install -m "$1" -o "$2" -g "$2" "$3" "$4"
  fi
}

# _tak_copy_pair SRC_PEM SRC_KEY DEST_PEM DEST_KEY OWNER -- copy a TAK cert
# and its key (decrypted) for the raven user. Skipped when DEST already holds
# that certificate with its key. Key 0600, cert 0644, both owned by OWNER.
_tak_copy_pair() {
  local spem=$1 skey=$2 dpem=$3 dkey=$4 owner=$5 tmp pw
  if _tak_priv cmp -s "$spem" "$dpem" && _tak_priv test -s "$dkey" \
     && [ "$(_tak_priv openssl x509 -noout -pubkey -in "$dpem" 2>/dev/null)" = \
          "$(_tak_priv openssl pkey -pubout -in "$dkey" 2>/dev/null)" ]; then
    return 0
  fi
  if [ -z "${TAK_CERT_PASS:-}" ]; then tak_cert_password || return 1; fi
  pw=$TAK_CERT_PASS
  _tak_key_opens "$skey" "$pw" || pw=${TAK_CA_PASS:-$pw}
  tmp="$dkey.new"
  printf '%s\n' "$pw" | _tak_priv sh -c 'umask 077; rm -f "$2"; openssl pkey -in "$1" -passin stdin -out "$2"' _ "$skey" "$tmp" \
    || { _tak_priv rm -f "$tmp"; _tak_say "Could not decrypt $skey."; return 1; }
  _tak_install_file 600 "$owner" "$tmp" "$dkey" || return 1
  _tak_priv rm -f "$tmp"
  _tak_install_file 644 "$owner" "$spem" "$dpem"
}

tak_make_raven_admin_cert() {
  local dir=$1 owner="${2:-${APP_USER:-raven}}" name="${RAVEN_TAK_ADMIN_NAME:-raven-admin}" files made=0 tag
  [ -n "${3:-}" ] && RAVEN_TAK_CERT_PASSWORD=$3
  files="$TAK_HOME/certs/files"
  case "$name" in *[!A-Za-z0-9._-]*|'') _tak_say "Bad certificate name '$name'."; return 1 ;; esac
  _tak_priv test -s "$files/ca.pem" || { _tak_say "TAK has no CA yet ($files/ca.pem). Run TAK's makeRootCa.sh first."; return 1; }

  if _tak_priv test -s "$files/$name.pem" && _tak_priv test -s "$files/$name.key"; then
    echo "Using TAK's existing certificate '$name'."
  elif [ -n "${RAVEN_TAK_ADMIN_NAME:-}" ] && [ "$name" != raven-admin ]; then
    _tak_say "There is no certificate '$name' in $files (asked for with RAVEN_TAK_ADMIN_NAME)."
    return 1
  else
    tak_cert_password || return 1
    echo "Creating the '$name' client certificate with TAK's makeCert.sh..."
    _tak_makecert client "$name" || { _tak_say "makeCert.sh client $name failed (output above)."; return 1; }
    made=1
  fi

  tag=$(_tak_user_tag "$name")
  if [ "$made" = 1 ] || [[ "$tag" != *ROLE_ADMIN* ]]; then
    echo "Making '$name' a TAK administrator (UserManager.jar certmod -A)..."
    _tak_usermanager certmod -A "$TAK_EXEC_HOME/certs/files/$name.pem" \
      || { _tak_say "UserManager.jar certmod -A failed (output above)."; return 1; }
  else
    echo "'$name' is already a TAK administrator."
  fi

  if [ -n "${IH_ROOT:-}" ]; then
    install -d -m 700 "$dir"
  else
    _tak_priv install -d -m 700 -o "$owner" -g "$owner" "$dir"
  fi
  _tak_copy_pair "$files/$name.pem" "$files/$name.key" "$dir/raven-admin.pem" "$dir/raven-admin.key" "$owner" || return 1
  _tak_install_file 644 "$owner" "$files/ca.pem" "$dir/tak-ca.pem" || return 1
  printf '%s\n' "$name" | _tak_priv tee "$dir/admin-cert-name" >/dev/null
}

# The web UI's (and mediamtx's) TLS certificate. TAK mode has no CA of its own
# (Raven's CA is only for Raven's own CoT server): a self-signed certificate
# for this host's names and addresses, kept across re-runs. A converted Raven
# install keeps the server certificate browsers already know (OLD_CERT/OLD_KEY).
tak_web_cert() {
  local dir=$1 owner="${2:-${APP_USER:-raven}}" host="${3:-}" old_cert="${4:-}" old_key="${5:-}"
  local cert="$dir/web.pem" key="$dir/web.key" tmp san="" cn ip n
  if [ -n "${IH_ROOT:-}" ]; then
    install -d -m 700 "$dir"
  else
    _tak_priv install -d -m 700 -o "$owner" -g "$owner" "$dir"
  fi
  if _tak_priv test -s "$cert" && _tak_priv test -s "$key"; then
    echo "Keeping the existing web UI certificate."
    return 0
  fi
  if [ -n "$old_cert" ] && [ -n "$old_key" ] && _tak_priv test -s "$old_cert" && _tak_priv test -s "$old_key"; then
    echo "Keeping the web UI certificate of the Raven install being converted."
    _tak_install_file 600 "$owner" "$old_key" "$key" && _tak_install_file 644 "$owner" "$old_cert" "$cert"
    return
  fi

  _tak_san_add() {
    case ",$san," in *",$1,"*) return ;; esac
    san="${san:+$san,}$1"
  }
  if [[ "$host" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]]; then
    _tak_san_add "IP:$host"
  elif [ -n "$host" ]; then
    _tak_san_add "DNS:$host"
  fi
  for n in "$(hostname -f 2>/dev/null)" "$(hostname -s 2>/dev/null)" localhost; do
    case "$n" in ''|*[!A-Za-z0-9.-]*) continue ;; esac
    _tak_san_add "DNS:$n"
  done
  for ip in $(hostname -I 2>/dev/null) 127.0.0.1; do
    [[ "$ip" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] && _tak_san_add "IP:$ip"
  done
  unset -f _tak_san_add
  cn="${host:-$(hostname -f 2>/dev/null || echo raven)}"
  cn="${cn//[^A-Za-z0-9.-]/}"

  echo "Creating a self-signed certificate for the web UI ($san)..."
  tmp=$(mktemp -d) || return 1
  if ! openssl req -x509 -newkey rsa:3072 -nodes -sha256 -days 825 \
       -keyout "$tmp/web.key" -out "$tmp/web.pem" -subj "/O=C4 Raven/CN=${cn:-raven}" \
       -addext "subjectAltName=$san" -addext "basicConstraints=critical,CA:FALSE" \
       -addext "keyUsage=critical,digitalSignature,keyEncipherment" \
       -addext "extendedKeyUsage=serverAuth" >/dev/null 2>&1; then
    rm -rf "$tmp"
    _tak_say "openssl could not make the web UI certificate."
    return 1
  fi
  _tak_install_file 600 "$owner" "$tmp/web.key" "$key" && _tak_install_file 644 "$owner" "$tmp/web.pem" "$cert"
  local rc=$?
  rm -rf "$tmp"
  return $rc
}

# Groups for the admin cert. The CoT feed sees only what its groups allow, so
# by default it joins every group the file-based users have. With LDAP the
# LDAP groups are not listed here; RAVEN_TAK_FEED_GROUPS (space or comma
# separated) names the ones Raven must see.
tak_raven_admin_groups() {
  local name="${1:-${RAVEN_TAK_ADMIN_NAME:-raven-admin}}" groups g args=()
  if [ -n "${RAVEN_TAK_FEED_GROUPS:-}" ]; then
    groups=$(printf '%s' "$RAVEN_TAK_FEED_GROUPS" | tr ', ' '\n\n' | sed '/^$/d')
  else
    groups=$({
      _tak_priv cat "$TAK_HOME/UserAuthenticationFile.xml" 2>/dev/null \
        | grep -oE '<groupList(IN|OUT)?>[^<]+</groupList(IN|OUT)?>' \
        | sed -E 's#</?groupList(IN|OUT)?>##g' || true
      echo __ANON__
    } | sort -u)
    case "${TAK_AUTH:-file}" in
      *ldap*) _tak_say "TAK uses LDAP: only the file-based groups were found. To add LDAP groups for the feed, re-run with RAVEN_TAK_FEED_GROUPS=\"group1 group2\"." ;;
    esac
  fi
  [ -n "$groups" ] || return 0
  while IFS= read -r g; do args+=(-g "$g"); done <<< "$groups"
  echo "Adding '$name' to TAK groups: $(printf '%s ' $groups)"
  _tak_usermanager certmod -a "${args[@]}" "$TAK_EXEC_HOME/certs/files/$name.pem"
}

# tak_revoke_help [NAME] -- what to run to take Raven's access to TAK away.
tak_revoke_help() {
  local name="${1:-raven-admin}" home="${TAK_HOME:-/opt/tak}"
  cat <<EOF
Raven's TAK client certificate '$name' is still known to TAK Server (it is
TAK's, made with TAK's own makeCert.sh). To revoke it, as root:

    cd $home/certs && sudo -u ${TAK_USER:-tak} ./revokeCert.sh files/$name files/ca-do-not-share files/ca
    sudo java -jar $home/utils/UserManager.jar certmod -D $home/certs/files/$name.pem

(revokeCert.sh asks for the CA password; TAK reads the new CRL, files/ca.crl,
once it is listed in CoreConfig.xml's <tls crlFile=...>.) Or revoke it in TAK's
web admin: Administrative > Manage Users / Certificates.
EOF
}

# ---------------------------------------------------------------------------
# PostgreSQL: TAK's cluster, used only for Raven's own role and database
# ---------------------------------------------------------------------------

# _tak_psql ARGS... -- psql as the postgres superuser on RAVEN_PG_PORT.
_tak_psql() {
  _tak_as_pg psql -p "${RAVEN_PG_PORT:-5432}" "$@"
}

tak_pg_detect() {
  local port u
  RAVEN_PG_PORT="" RAVEN_PG_SERVICE=""
  command -v psql >/dev/null 2>&1 || return 1
  port=$(_tak_as_pg psql -XtAc 'SHOW port' 2>/dev/null | tr -d '[:space:]' || true)
  case "$port" in ''|*[!0-9]*) return 1 ;; esac
  RAVEN_PG_PORT=$port
  # The unit raven.service should follow: postgresql (Debian, PGDG's
  # postgresql@NN-main instances hang off it), postgresql-NN (PGDG on EL).
  for u in postgresql $(systemctl list-units --type=service --state=active --plain --no-legend 'postgresql*' 2>/dev/null | awk '{print $1}' | sed 's/\.service$//'); do
    if systemctl is-active --quiet "$u" 2>/dev/null; then RAVEN_PG_SERVICE=$u; break; fi
  done
  [ -n "$RAVEN_PG_SERVICE" ] || RAVEN_PG_SERVICE=postgresql
  return 0
}

tak_pg_hba_ensure() {
  local role=$1 pw=$2 port=$3 hba method line tmp
  ih_db_password_works "$role" "$pw" "$port" raven && return 0
  hba=$(_tak_psql -XtAc 'SHOW hba_file' 2>/dev/null | tr -d '[:space:]' || true)
  [ -n "$hba" ] && _tak_priv test -f "$hba" || { _tak_say "Cannot find PostgreSQL's pg_hba.conf."; return 1; }
  method=$(_tak_psql -XtAc 'SHOW password_encryption' 2>/dev/null | tr -d '[:space:]' || true)
  [ "$method" = scram-sha-256 ] || method=md5
  line="host    raven           raven           127.0.0.1/32            $method   # C4 Raven"
  if ! _tak_priv grep -qF "# C4 Raven" "$hba"; then
    echo "Adding one line for Raven's own role to $hba (a copy is kept next to it)..."
    tmp=$(mktemp)
    # First match wins in pg_hba.conf: put it before the first rule line.
    _tak_priv cat "$hba" | awk -v l="$line" '!done && /^[[:space:]]*(local|host|hostssl|hostnossl|hostgssenc|hostnogssenc)[[:space:]]/ { print l; done = 1 } { print } END { if (!done) print l }' > "$tmp"
    _tak_priv cp -p "$hba" "$hba.raven-bak"
    _tak_priv sh -c 'cat "$1" > "$2"' _ "$tmp" "$hba"
    rm -f "$tmp"
  fi
  # A reload (SIGHUP) rereads pg_hba.conf; it restarts nothing.
  _tak_psql -XtAc 'SELECT pg_reload_conf()' >/dev/null || return 1
  sleep 1
  ih_db_password_works "$role" "$pw" "$port" raven
}

# ---------------------------------------------------------------------------
# Config, units, helper
# ---------------------------------------------------------------------------
tak_write_mode_config() {
  local conf=$1 data=$2 host=$3 api enroll stream
  api=$(tak_core_port api 8443)
  enroll=$(tak_core_port enroll 8446)
  stream=$(tak_core_port streaming 8089)
  ih_config_set "$conf" \
    RAVEN_TAK_SERVER_MODE=True \
    "RAVEN_TAK_HOME=$TAK_HOME" \
    "RAVEN_TAK_API_URL=https://127.0.0.1:$api" \
    "RAVEN_TAK_ADMIN_CERT=$data/tak/raven-admin.pem" \
    "RAVEN_TAK_ADMIN_KEY=$data/tak/raven-admin.key" \
    "RAVEN_TAK_CA_CERT=$data/tak/tak-ca.pem" \
    "RAVEN_TAK_PUBLIC_HOST=$host" \
    "RAVEN_TAK_STREAMING_PORT=$stream" \
    "RAVEN_TAK_ENROLLMENT_PORT=$enroll" \
    RAVEN_TAK_FEED_HOST=127.0.0.1 \
    "RAVEN_TAK_FEED_PORT=$stream" \
    "RAVEN_TAK_LOGIN_ENABLE=${RAVEN_TAK_LOGIN_ENABLE:-True}"
}

# raven.service in TAK mode: no eud_handler (TAK owns 8089/8088), and the
# CoT feed comes up with it.
tak_raven_unit_filter() {
  sed -e 's/^Requires=.*/Requires=cot_parser.service/' \
      -e '/^Requires=/a Wants=raven-tak-feed.service'
}

# tak_render_unit SRC DEST APP_HOME [VENV_BIN] -- write SRC (a packaging/debian/*
# unit, which uses /opt/raven and /opt/tak) to DEST for this install.
# VENV_BIN replaces /opt/raven/c4raven-server/.venv/bin (the offline venv).
tak_render_unit() {
  local src=$1 dest=$2 home=$3 venv="${4:-}" tmp
  tmp=$(mktemp)
  if [ -n "$venv" ]; then
    sed -e "s~/opt/raven/c4raven-server/\.venv/bin~$venv~g" "$src" > "$tmp"
  else
    cp "$src" "$tmp"
  fi
  sed -i -e "s~/opt/raven~$home~g" -e "s~/opt/tak~${TAK_HOME:-/opt/tak}~g" \
         -e "s~^Wants=network.target rabbitmq-server.service postgresql.service~Wants=network.target rabbitmq-server.service ${RAVEN_PG_SERVICE:-postgresql}.service~" \
         -e "s~^After=network.target rabbitmq-server.service postgresql.service~After=network.target rabbitmq-server.service ${RAVEN_PG_SERVICE:-postgresql}.service~" \
         "$tmp"
  if [ "$(basename "$src")" = raven.service ]; then
    tak_raven_unit_filter < "$tmp" > "$tmp.2" && mv "$tmp.2" "$tmp"
  fi
  _tak_priv install -m 644 "$tmp" "$dest"
  rm -f "$tmp"
}

# tak_helper_from_package APP_USER APP_HOME PKGDATA OFFLINE OUT -- the
# .deb/.rpm's copy of raven_tak_helper.py, written to OUT, taken from
# nothing the app account can change: OFFLINE=1 reads it from the raven
# wheel in PKGDATA/offline (root's), else from the checkout's HEAD commit,
# which must be the commit the package names (PKGDATA/SERVER_SHA) or, with
# none, GitHub's main, or an ancestor, every object checked
# (PKGDATA/lib/git_verified_blob.py).
tak_helper_from_package() {
  local user=$1 app_home=$2 pkgdata=$3 from_wheel=$4 out=$5 wheel tip
  if [ "$from_wheel" = 1 ]; then
    for wheel in "$pkgdata"/offline/wheelhouse/common/raven-*.whl; do
      [ -f "$wheel" ] && ih_wheel_file "$wheel" raven/tak/helper/raven_tak_helper.py "$out"
      return
    done
  fi
  tip=$(cat "$pkgdata/SERVER_SHA" 2>/dev/null || true)
  [[ "$tip" =~ ^[0-9a-f]{40}$ ]] || tip=$(ih_remote_tip https://github.com/C4-Raven/c4raven-server.git main) || tip=""
  ih_verified_checkout_file "$user" "$app_home/c4raven-server" "$tip" raven/tak/helper/raven_tak_helper.py "$out" "$pkgdata/lib/git_verified_blob.py"
}

# tak_helper_install SRC -- raven-tak-helper runs as the TAK user, which can
# sign certificates, so the code it runs must not be writable by raven: a
# root-owned copy, not the raven-owned checkout.
tak_helper_install() {
  local src=$1 dir="${IH_ROOT:-}$TAK_HELPER_DIR"
  _tak_priv test -f "$src" || { _tak_say "raven_tak_helper.py not found at $src (is this backend version too old for TAK mode?)"; return 1; }
  if [ -n "${IH_ROOT:-}" ]; then
    install -d -m 755 "$dir" && install -m 644 "$src" "$dir/raven_tak_helper.py"
  else
    _tak_priv install -d -m 755 -o root -g root "$dir" \
      && _tak_priv install -m 644 -o root -g root "$src" "$dir/raven_tak_helper.py"
  fi
}

# tak_helper_env -- raven-tak-helper.service reads TAK's CA and certificate
# passwords from TAK_HELPER_ENV (EnvironmentFile, read by systemd as root;
# the file is root's, 0600). Written only when they are not TAK's default
# atakatak; removed again when they are.
tak_helper_env() {
  local f="${IH_ROOT:-}$TAK_HELPER_ENV" ca="${TAK_CA_PASS:-atakatak}" cert="${TAK_CERT_PASS:-${TAK_CA_PASS:-atakatak}}" tmp
  if [ "$ca" = atakatak ] && [ "$cert" = atakatak ]; then
    _tak_priv rm -f "$f"
    return 0
  fi
  if printf '%s' "$ca$cert" | grep -q '["\\]'; then
    _tak_say "TAK's CA password contains a double quote or backslash; put RAVEN_TAK_CA_PASS=... in $TAK_HELPER_ENV by hand."
    return 1
  fi
  tmp=$(mktemp)
  printf 'RAVEN_TAK_CA_PASS="%s"\nRAVEN_TAK_CERT_PASS="%s"\n' "$ca" "$cert" > "$tmp"
  if [ -n "${IH_ROOT:-}" ]; then
    install -d -m 755 "$(dirname "$f")" && install -m 600 "$tmp" "$f"
  else
    _tak_priv install -d -m 755 -o root -g root "$(dirname "$f")" \
      && _tak_priv install -m 600 -o root -g root "$tmp" "$f"
  fi
  rm -f "$tmp"
}

# tak_selinux_fixup UI_PORT -- EL with SELinux on: nginx may proxy to
# 127.0.0.1 and bind the web UI port and Raven's TLS proxies. Unlike
# distro.sh's selinux_fixup, TAK's ports (8443, 8446, ...) are left alone.
tak_selinux_fixup() {
  local p
  declare -F selinux_enforcing >/dev/null && selinux_enforcing || return 0
  _tak_priv setsebool -P httpd_can_network_connect 1 || true
  command -v semanage >/dev/null 2>&1 || return 0
  for p in "$1" 8322 1936 8883; do
    _tak_priv semanage port -a -t http_port_t -p tcp "$p" 2>/dev/null \
      || _tak_priv semanage port -m -t http_port_t -p tcp "$p" 2>/dev/null \
      || true
  done
  return 0
}

# ---------------------------------------------------------------------------
# Converting a normal Raven install
# ---------------------------------------------------------------------------
_tak_nginx_drop() {  # NAME -- remove a site file + its enabled link
  local r="${IH_ROOT:-}" f
  if [ -z "$r" ] && declare -F nginx_remove_site >/dev/null; then
    nginx_remove_site "$1"
    return
  fi
  for f in "$r/etc/nginx/sites-enabled/$1" "$r/etc/nginx/sites-available/$1" "$r/etc/nginx/conf.d/$1.conf"; do
    _tak_priv rm -f "$f"
  done
}

raven_convert_existing_to_tak_mode() {
  local home=$1 data="${2:-$1/data}" r="${IH_ROOT:-}" u s
  echo "Converting the Raven install in $home to TAK Server mode (database and data are kept)..."
  for u in eud_handler eud_handler_ssl; do
    _tak_priv systemctl stop "$u" 2>/dev/null || true
    _tak_priv systemctl disable "$u" 2>/dev/null || true
    # A script install's own unit files; a package's are the package's.
    _tak_priv rm -f "$r/etc/systemd/system/$u.service"
  done
  if _tak_priv test -f "$r/etc/systemd/system/raven.service"; then
    _tak_priv sed -i -e '/^Wants=raven-tak-feed.service$/d' "$r/etc/systemd/system/raven.service"
    _tak_priv sed -i -e 's/^Requires=.*/Requires=cot_parser.service/' \
      -e '/^Requires=/a Wants=raven-tak-feed.service' "$r/etc/systemd/system/raven.service"
  fi
  _tak_priv systemctl daemon-reload 2>/dev/null || true
  # These sites listen on 8080/8443/8446, which belong to TAK Server now.
  for s in raven_http raven_https raven_certificate_enrollment raven_certificate_enrollment_domain; do
    _tak_nginx_drop "$s"
  done
  if _tak_priv test -f "$data/config.yml"; then
    ih_config_set "$data/config.yml" RAVEN_TAK_SERVER_MODE=True || return 1
  fi
  echo "eud_handler and eud_handler_ssl are stopped and disabled; TAK Server serves the devices."
}
