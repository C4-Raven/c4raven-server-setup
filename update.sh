#!/bin/bash
# C4 Raven TAK Server -- one-command updater.
#
#   curl -fsSL https://raw.githubusercontent.com/C4-Raven/c4raven-server-setup/master/update.sh | bash
#
# Pulls the latest backend + frontend, rebuilds the UI, and restarts every
# Raven service. Safe to run any time -- it only pulls and reapplies, it
# never touches config.yml (except to switch off Meshtastic, removed in
# 2.5.29), .raven-secrets.env, or data.
set -euo pipefail

APP_USER="raven"
# /crw/raven for installs from now on, /opt/raven for older ones;
# RAVEN_HOME overrides both.
if [ -n "${RAVEN_HOME:-}" ]; then
  APP_HOME="$RAVEN_HOME"
elif RAVEN_USER_HOME=$(getent passwd "$APP_USER" | cut -d: -f6) && [ -n "$RAVEN_USER_HOME" ]; then
  APP_HOME="$RAVEN_USER_HOME"   # the existing install, wherever it is
elif [ ! -d /crw/raven ] && [ -d /opt/raven ]; then
  APP_HOME="/opt/raven"
else
  APP_HOME="/crw/raven"
fi
WEBROOT="/var/www/html/raven"

# A private, unpredictable temp dir: a fixed /tmp path could be pre-created
# by another local user, who could then swap the script run below with sudo.
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
# The X-Ssl-Cert patcher below comes from this repo's commit for the release
# the backend is at once it is updated (see setup_raw_for_release), not master.
REPO_RAW_BASE=https://raw.githubusercontent.com/C4-Raven/c4raven-server-setup
REPO_RAW="$REPO_RAW_BASE/master"
# lib/colors.sh's four lines, here rather than downloaded and sourced.
YELLOW=$(tput setaf 3 2>/dev/null || true)
GREEN=$(tput setaf 2 2>/dev/null || true)
RED=$(tput setaf 1 2>/dev/null || true)
NC=$(tput sgr0 2>/dev/null || true)

# The Rocky online download's package (noarch c4raven-server rpm) is updated
# by install-rocky.sh: a newer release's installer, or c4raven-update.
if [ "$(rpm -q --qf '%{ARCH}' c4raven-server 2>/dev/null)" = noarch ]; then
  echo "${GREEN}This server was installed from the Rocky online download; updating it with install-rocky.sh --update.${NC}"
  curl -fsSL --retry 5 --retry-delay 3 --retry-connrefused "$REPO_RAW/install-rocky.sh" -o "$TMP/install-rocky.sh" \
    || { echo "${RED}Could not download $REPO_RAW/install-rocky.sh.${NC}"; exit 1; }
  # Not this script's stdin: under curl | bash that is the rest of this file.
  _rc=0
  bash "$TMP/install-rocky.sh" --update "$@" < /dev/null || _rc=$?
  exit "$_rc"
fi

if [ "$(whoami)" == "root" ] || [ "$(whoami)" == "$APP_USER" ]; then
  echo "${RED}Run this as your own sudo-capable user, not root or '$APP_USER'.${NC}"
  exit 1
fi

# The offline .deb installs a plain venv ($APP_HOME/venv) and no source
# checkout; it's upgraded by installing a newer offline bundle, not by pulling.
if sudo test -L "$APP_HOME/venv"; then
  echo "${RED}This server was installed from the offline package. To update it, run install.sh from a newer c4raven-server-offline bundle (or sudo apt install ./c4raven-server_<version>_<arch>.deb).${NC}"
  exit 1
fi

if ! sudo test -d "$APP_HOME/c4raven-server"; then
  echo "${RED}No existing install found at $APP_HOME/c4raven-server. Run install.sh first.${NC}"
  exit 1
fi

run_as_app() {
  sudo -u "$APP_USER" -H bash -lc "$1"
}

echo "${GREEN}Updating the Raven backend...${NC}"
# raven/__init__.py is an auto-generated version stamp that `poetry install`
# rewrites on every run -- discard that one file's local drift before
# pulling (confirmed live: a dirty _versions.ts blocks the frontend pull
# below the exact same way) rather than let it silently block future pulls.
run_as_app "cd '$APP_HOME/c4raven-server' && git checkout -- raven/__init__.py 2>/dev/null; git fetch --tags --force origin && git pull --ff-only origin main"
run_as_app "cd '$APP_HOME/c4raven-server' && poetry install"
echo "${GREEN}Backend updated.${NC}"

# setup_raw_for_release -- point REPO_RAW at the commit this repo tagged for
# the backend's release (its latest v* tag), so the files fetched below match
# the code just installed and cannot change between downloads. A release
# with no tag here, or no answer from GitHub, keeps master and says so. So
# does a release older than SETUP_PIN_FLOOR (the tag comes from the
# raven-owned checkout, so it may not choose files from before the downloads
# were pinned), and RAVEN_OFFLINE_INSTALL=1 does not ask GitHub at all.
SETUP_PIN_FLOOR=2.5.25
setup_raw_for_release() {
  local tag refs sha
  [ "${RAVEN_OFFLINE_INSTALL:-0}" = 1 ] && return 0
  tag=$(run_as_app "git -C '$APP_HOME/c4raven-server' describe --tags --abbrev=0 --match 'v[0-9]*'" 2>/dev/null) || tag=""
  case "$tag" in v[0-9]*.[0-9]*.[0-9]*) ;; *) echo "${YELLOW}Could not tell the backend's release; using this repo's master branch.${NC}"; return 0 ;; esac
  tag=$(printf '%s' "$tag" | grep -oE '^v[0-9]+\.[0-9]+\.[0-9]+')
  if [ "$(printf '%s\n%s\n' "${tag#v}" "$SETUP_PIN_FLOOR" | sort -V | head -n 1)" != "$SETUP_PIN_FLOOR" ]; then
    echo "${YELLOW}The backend reports $tag, older than v$SETUP_PIN_FLOOR; using this repo's master branch.${NC}"
    return 0
  fi
  refs=$(GIT_TERMINAL_PROMPT=0 timeout 15 git -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=10 \
    ls-remote https://github.com/C4-Raven/c4raven-server-setup.git \
    "refs/tags/$tag" "refs/tags/$tag^{}" </dev/null 2>/dev/null) || refs=""
  sha=$(awk -v t="refs/tags/$tag^{}" '$2 == t {print $1}' <<< "$refs")
  [ -n "$sha" ] || sha=$(awk -v t="refs/tags/$tag" '$2 == t {print $1}' <<< "$refs")
  if [[ "$sha" =~ ^[0-9a-f]{40}$ ]]; then
    REPO_RAW="$REPO_RAW_BASE/$sha"
  else
    echo "${YELLOW}c4raven-server-setup has no $tag tag (or GitHub did not answer); using its master branch.${NC}"
  fi
}
setup_raw_for_release

# helper_from_commit OUT -- raven_tak_helper.py from the backend's HEAD
# commit, which must be GitHub's main or one of its ancestors, with every git
# object checked against its id.
SERVER_REPO_URL=https://github.com/C4-Raven/c4raven-server.git
helper_from_commit() {
  local tip head
  curl -fsSL --retry 5 --retry-delay 3 "$REPO_RAW/lib/git_verified_blob.py" -o "$TMP/git_verified_blob.py" \
    && grep -q '^def main' "$TMP/git_verified_blob.py" \
    || { echo "${YELLOW}Could not download git_verified_blob.py.${NC}"; return 1; }
  tip=$(GIT_TERMINAL_PROMPT=0 timeout 30 git ls-remote "$SERVER_REPO_URL" refs/heads/main </dev/null 2>/dev/null | awk 'NR == 1 {print $1}') || tip=""
  head=$(sudo -u "$APP_USER" -H git -C "$APP_HOME/c4raven-server" rev-parse --verify --quiet 'HEAD^{commit}' 2>/dev/null) || head=""
  [[ "$tip" =~ ^[0-9a-f]{40}$ ]] || { echo "${YELLOW}GitHub did not say which commit c4raven-server's main is at.${NC}"; return 1; }
  [[ "$head" =~ ^[0-9a-f]{40}$ ]] || { echo "${YELLOW}The backend checkout has no readable HEAD.${NC}"; return 1; }
  python3 -I "$TMP/git_verified_blob.py" --tip "$tip" --commit "$head" \
    --path raven/tak/helper/raven_tak_helper.py --out "$1" -- \
    sudo -u "$APP_USER" -H git -C "$APP_HOME/c4raven-server" cat-file --batch \
    || { echo "${YELLOW}The backend's commit $head is not c4raven-server's main ($tip) or an ancestor of it, or its objects do not match.${NC}"; return 1; }
}
# Migrations run automatically inside the app on every startup (see
# init_extensions() in raven/app.py), applied when services restart below --
# no separate `flask db upgrade` step here.

if sudo test -d "$APP_HOME/c4raven-ui"; then
  echo "${GREEN}Updating the C4 Raven UI frontend...${NC}"
  # src/_versions.ts is an auto-generated build stamp that `yarn build`
  # rewrites every time -- confirmed live: without discarding it first, the
  # very next pull fails outright ("local changes would be overwritten").
  run_as_app "cd '$APP_HOME/c4raven-ui' && git checkout -- src/_versions.ts 2>/dev/null; git fetch --tags --force origin && git pull --ff-only origin main"
  # c4raven-ui pins yarn 4 (packageManager in package.json) -- npm doesn't
  # understand its lockfile and will silently downgrade/corrupt it if used
  # here instead. `corepack yarn` runs the pinned version directly without
  # needing `corepack enable` (which needs root to symlink into /usr/bin).
  run_as_app "cd '$APP_HOME/c4raven-ui' && COREPACK_ENABLE_DOWNLOAD_PROMPT=0 corepack yarn install --immutable"
  run_as_app "cd '$APP_HOME/c4raven-ui' && COREPACK_ENABLE_DOWNLOAD_PROMPT=0 corepack yarn build"
  # Deploy as root, not as $APP_USER: whatever previously owned files are in
  # the webroot might not be deletable by $APP_USER even though the
  # directory itself is world-writable -- confirmed live against a server
  # whose webroot had www-data-owned files, where `--delete` failed outright
  # with Permission denied under the app user. Root can always write/delete
  # regardless of prior ownership. --no-perms/--no-owner/--no-group/
  # --omit-dir-times: skip metadata rsync -a would otherwise try to set on
  # the destination directory entry itself, which fails even as root once
  # anything has left it non-writable by its own uid/gid.
  sudo rsync -a --no-links --no-perms --no-owner --no-group --omit-dir-times --delete "$APP_HOME/c4raven-ui/dist/" "$WEBROOT/"
  sudo chown -R "$APP_USER:$APP_USER" "$WEBROOT"
  # Relabel for SELinux: rsync creates every file fresh, and a file born under
  # /var/www inherits var_t rather than the httpd_sys_content_t the policy maps
  # it to, so nginx 403s the whole UI after an otherwise clean update. install.sh
  # and the RPM's configure.sh both relabel right after this same rsync; without
  # it here, updating an EL box breaks the UI every single time. No-op on
  # Debian/Ubuntu, where restorecon doesn't exist.
  command -v restorecon >/dev/null 2>&1 && sudo restorecon -RF "$WEBROOT" >/dev/null 2>&1
  echo "${GREEN}Frontend updated and deployed.${NC}"
else
  echo "${YELLOW}No $APP_HOME/c4raven-ui checkout found -- skipping frontend update.${NC}"
fi

# nginx: blocks that do not verify client certificates must not pass on a
# client-supplied X-Ssl-Cert header (Raven would take it as a verified cert).
# Patched in place, since certbot may have edited these files; backed up,
# checked with nginx -t, and restored if nginx rejects the result.
NGINX_FILES=()
for f in raven_http raven_certificate_enrollment raven_certificate_enrollment_domain; do
  for cand in "/etc/nginx/sites-available/$f" "/etc/nginx/conf.d/$f.conf"; do
    sudo test -f "$cand" && NGINX_FILES+=("$cand")
  done
done
# ...and the MediaMTX TLS front ends (8322/1936) get proxy_bind 127.0.0.2
for cand in /etc/nginx/streams-available/mediamtx /etc/nginx/stream.d/mediamtx.conf; do
  sudo test -f "$cand" && NGINX_FILES+=("$cand")
done
if [ "${#NGINX_FILES[@]}" -gt 0 ] \
   && curl -fsSL --retry 5 --retry-delay 3 "$REPO_RAW/lib/nginx_clear_ssl_cert.py" -o "$TMP/nginx_clear_ssl_cert.py" \
   && grep -q '^def patch' "$TMP/nginx_clear_ssl_cert.py"; then
  echo "${GREEN}Checking nginx's X-Ssl-Cert handling...${NC}"
  TS=$(date +%Y%m%d-%H%M%S)
  for f in "${NGINX_FILES[@]}"; do sudo cp -a "$f" "$f.bak-$TS"; done
  sudo python3 "$TMP/nginx_clear_ssl_cert.py" "${NGINX_FILES[@]}"
  if sudo nginx -t >/dev/null 2>&1; then
    sudo systemctl reload nginx
    for f in "${NGINX_FILES[@]}"; do
      if sudo cmp -s "$f" "$f.bak-$TS"; then sudo rm -f "$f.bak-$TS"; fi
    done
  else
    echo "${RED}nginx rejected the X-Ssl-Cert change; restoring the previous files.${NC}"
    for f in "${NGINX_FILES[@]}"; do sudo cp -a "$f.bak-$TS" "$f"; done
  fi
fi

# Meshtastic was removed in 2.5.29: an install from before then gets it
# switched off (config.yml, RabbitMQ's MQTT plugin, the nginx MQTTS stream on
# 8883 and its firewall rule). ih_meshtastic_retire in lib/installer.sh; each
# step does nothing when its item is already gone.
if curl -fsSL --retry 5 --retry-delay 3 "$REPO_RAW/lib/installer.sh" -o "$TMP/installer.sh" \
   && curl -fsSL --retry 5 --retry-delay 3 "$REPO_RAW/lib/distro.sh" -o "$TMP/distro.sh" \
   && grep -q '^ih_meshtastic_retire()' "$TMP/installer.sh" && grep -q '^firewall_close_retired()' "$TMP/distro.sh"; then
  MESH_PY=python3
  if sudo test -x "$APP_HOME/c4raven-server/.venv/bin/python"; then MESH_PY="$APP_HOME/c4raven-server/.venv/bin/python"; fi
  # shellcheck source=/dev/null
  ( . "$TMP/distro.sh"; detect_distro >/dev/null 2>&1 || true; . "$TMP/installer.sh"
    PYTHON_BIN="$MESH_PY" ih_meshtastic_retire "$APP_HOME/data/config.yml" ) \
    || echo "${YELLOW}Some of the Meshtastic clean-up did not work (above); c4raven-updater's update.sh repeats it.${NC}"
else
  echo "${YELLOW}Could not download lib/installer.sh and lib/distro.sh, so Meshtastic (removed in 2.5.29) was not switched off here.${NC}"
fi

# The services append stdout/stderr to raven.log; systemd (root) creates it
# if missing, root-owned. The 2.3.0 error-log API reads the logs as the app
# user, so make sure it owns them.
sudo install -d -o "$APP_USER" -g "$APP_USER" -m 750 "$APP_HOME/data/logs"
sudo test -e "$APP_HOME/data/logs/raven.log" \
  || sudo install -o "$APP_USER" -g "$APP_USER" -m 640 /dev/null "$APP_HOME/data/logs/raven.log"
sudo find "$APP_HOME/data/logs" -maxdepth 1 -type f -name '*.log*' ! -user "$APP_USER" \
  -exec chown "$APP_USER:$APP_USER" {} +

echo "${GREEN}Restarting services...${NC}"
if sudo grep -qiE '^RAVEN_TAK_SERVER_MODE:[[:space:]]*(true|yes|1)' "$APP_HOME/data/config.yml" 2>/dev/null; then
  # Raven on TAK Server (install-tak.sh): no eud_handler, TAK serves the
  # devices. raven-tak-helper runs a root-owned copy of its script (it acts
  # as the tak user), so refresh that copy from the updated checkout.
  # The copy comes from the commit just pulled, checked object by object
  # against GitHub's main (lib/git_verified_blob.py), never from the working
  # tree: the raven account can change that, and the helper runs as tak.
  if sudo test -f "$APP_HOME/c4raven-server/raven/tak/helper/raven_tak_helper.py"; then
    if helper_from_commit "$TMP/raven_tak_helper.py"; then
      sudo install -d -m 755 -o root -g root /usr/libexec/raven-tak-helper
      sudo install -m 644 -o root -g root "$TMP/raven_tak_helper.py" /usr/libexec/raven-tak-helper/raven_tak_helper.py
      sudo systemctl try-restart raven-tak-helper.service || true
    else
      echo "${YELLOW}raven-tak-helper was not refreshed (see above); it keeps its current copy.${NC}"
    fi
  fi
  sudo systemctl restart raven cot_parser raven-tak-feed mediamtx
else
  sudo systemctl restart raven cot_parser eud_handler eud_handler_ssl mediamtx
fi

if systemctl is-active --quiet federation-hub 2>/dev/null; then
  sudo systemctl restart federation-hub
fi

rm -rf "$TMP"

echo "${GREEN}Update complete.${NC}"
