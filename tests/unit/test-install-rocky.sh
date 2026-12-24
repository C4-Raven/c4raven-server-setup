#!/bin/bash
# install-rocky.sh, the Rocky 9 one-liner, and the hand-overs to it from
# install.sh and update.sh. Stubs only: no root, no network, no sudo.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/lib/assert.sh
. "$HERE/../lib/assert.sh"
harness_paths

W=$(mktemp -d "${TMPDIR:-/tmp}/c4raven-rocky.XXXXXX")
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/bin" "$W/run" "$W/home" "$W/rel/v9.9.9"
REAL_CURL=$(command -v curl)

# --- stand-ins for the machine ---
stub() { printf '#!/bin/bash\n%s\n' "$2" > "$W/bin/$1"; chmod +x "$W/bin/$1"; }
stub id 'echo "${T_UID:-1000}"'
stub uname 'echo "${T_ARCH:-x86_64}"'
stub sleep ':'
stub getent '[ -z "${T_HOME:-}" ] || echo "raven:x:990:990::$T_HOME:/bin/bash"'
# rpm -q: T_HAVE (version) and T_HAVE_ARCH (noarch = the online download)
stub rpm 'case "$*" in
  *c4raven-tak*) [ -n "${T_TAK:-}" ] ;;
  *ARCH*) [ -n "${T_HAVE:-}" ] && printf %s "${T_HAVE_ARCH:-noarch}" ;;
  *-q*) [ -n "${T_HAVE:-}" ] && printf %s "$T_HAVE" ;;
esac'
# curl: the releases/latest redirect is T_REDIRECT; anything else is real curl
# (only ever file:// URLs here).
stub curl '[ -z "${T_CURL_FAIL:-}" ] || { echo "CURL-TRY" >&2; exit "$T_CURL_FAIL"; }
case "$*" in
  *redirect_url*) [ -n "${T_REDIRECT:-}" ] || exit 6; printf %s "$T_REDIRECT" ;;
  *per_page*) [ -n "${T_API:-}" ] || exit 22; printf %s "$T_API" ;;
  *) exec '"$REAL_CURL"' "$@" ;;
esac'
# sudo: never the real one. Says it was used, then runs the command.
stub sudo 'case "$1" in -v) exit "${T_SUDO_FAIL:-0}" ;; esac; [ "$1 $2" != "-n true" ] || exit "${T_SUDO_FAIL:-0}"; echo "$*" >> "${T_SUDO_LOG:-/dev/null}"; echo "SUDO${1:+ $1}" | grep -o "SUDO\( -n\)\?"; [ "$1" != -n ] || shift; exec "$@"'
stub git 'echo "GIT $*"; mkdir -p "${*: -1}"; echo "echo SOURCE-UPDATE" > "${*: -1}/update.sh"'
printf 'ID=rocky\nVERSION_ID=9.6\nPRETTY_NAME="Rocky Linux 9.6"\n' > "$W/rocky9"
printf 'ID=ubuntu\nVERSION_ID=24.04\nPRETTY_NAME="Ubuntu 24.04"\n' > "$W/ubuntu"
echo "TTYDATA" > "$W/tty"
printf '#!/bin/sh\necho "C4RAVEN-UPDATE stdin=$(head -c 7)"\n' > "$W/c4raven-update"; chmod +x "$W/c4raven-update"

# A release: the online download for 9.9.9, its .sha256, and a SHA256SUMS.
NAME=c4raven-server-online_9.9.9_el9
mkdir -p "$W/src/$NAME"
cat > "$W/src/$NAME/install.sh" <<'STUB'
echo "INSTALL args=[$*] uid=$(id -u) domain=${RAVEN_DOMAIN-unset} map=${RAVEN_MAP_ENABLE-unset} fh=${RAVEN_FEDHUB_ARTIFACT-unset} ver=${RAVEN_VERSION-unset} stdin=$(head -c 7)"
echo "HINT $RAVEN_RERUN_HINT"
exit "${T_INSTALL_RC:-0}"
STUB
tar -czf "$W/rel/v9.9.9/$NAME.tar.gz" -C "$W/src" "$NAME"
(cd "$W/rel/v9.9.9" && sha256sum "$NAME.tar.gz" > "$NAME.tar.gz.sha256" && sha256sum "$NAME.tar.gz" > SHA256SUMS)
TARBALL="$W/rel/v9.9.9/$NAME.tar.gz"

# rocky [VAR=VAL ...] -- ARGS...: install-rocky.sh piped into bash, as the one-liner runs it
rocky() {
  local env=()
  while [ "$1" != -- ]; do env+=("$1"); shift; done
  shift
  env PATH="$W/bin:$PATH" HOME="$W/home" OS_RELEASE="$W/rocky9" UNIT_DIR="$W/run" \
      RAVEN_TTY="$W/tty" RAVEN_UPDATER_CMD="$W/c4raven-update" RETRY_DELAY=0 RAVEN_STATE_DIR="$W/state" \
      TMPDIR="$W" "${env[@]}" \
      timeout 30 bash -s -- "$@" < "$REPO_DIR/install-rocky.sh" 2>&1
}
# in_rocky [VAR=VAL ...] -- CODE: CODE with install-rocky.sh's functions loaded
in_rocky() {
  local env=()
  while [ "$1" != -- ]; do env+=("$1"); shift; done
  env PATH="$W/bin:$PATH" HOME="$W/home" OS_RELEASE="$W/rocky9" UNIT_DIR="$W/run" \
      RETRY_DELAY=0 TMPDIR="$W" "${env[@]}" \
      timeout 30 bash -c '. "$0/install-rocky.sh"; '"$2" "$REPO_DIR" 2>&1
}

echo "== this machine"
t_has "$(rocky OS_RELEASE="$W/ubuntu" --)" "this is Ubuntu 24.04" "another system is refused by name"
t_has "$(rocky T_ARCH=ppc64le --)" "this machine is ppc64le" "another processor is refused"
t_has "$(rocky -- --bogus)" "Unknown option: --bogus" "an unknown option is refused"
t_has "$(bash "$REPO_DIR/install-rocky.sh" --help)" "RAVEN_ONLINE_TARBALL" "--help lists the test overrides"

echo "== the latest release, from the redirect"
t_eq "$(in_rocky -- 'tag_from_url https://github.com/C4-Raven/c4raven-server-setup/releases/tag/v2.5.27')" "2.5.27" "the tag is read from the redirect"
t_eq "$(in_rocky -- 'tag_from_url https://github.com/C4-Raven/c4raven-server-setup/releases || echo none')" "none" "a redirect without a tag is not a version"
t_eq "$(in_rocky T_REDIRECT=https://github.com/C4-Raven/c4raven-server-setup/releases/tag/v2.5.30 -- latest_version)" "2.5.30" "latest_version follows releases/latest"
out=$(in_rocky -- 'latest_version || echo "failed $?"')
t_has "$out" "try 4 of 5" "no answer from GitHub is tried again"
t_has "$out" "failed 1" "  ... and then given up"
t_eq "$(in_rocky RAVEN_VERSION=v2.5.9 -- release_version)" "2.5.9" "RAVEN_VERSION wins"
t_eq "$(in_rocky RAVEN_ONLINE_TARBALL=/x/c4raven-server-online_2.5.31_el9.tar.gz -- release_version)" "2.5.31" "a local download's version comes from its name"
t_has "$(in_rocky RAVEN_ONLINE_TARBALL=/x/repacked.tar.gz -- release_version)" "Set RAVEN_VERSION too" "a renamed download needs RAVEN_VERSION"

echo "== what is installed, and what to do"
t_eq "$(in_rocky -- 'installed_kind; echo $KIND')" "none" "nothing installed"
t_eq "$(in_rocky T_HAVE=2.5.26 -- 'installed_kind; echo $KIND $HAVE')" "online 2.5.26" "the online download's package"
t_eq "$(in_rocky T_HAVE=2.5.26 T_HAVE_ARCH=x86_64 -- 'installed_kind; echo $KIND')" "offline" "the offline download's package"
t_eq "$(in_rocky T_HOME=/crw/raven -- 'installed_kind; echo $KIND $RAVEN_SRC_HOME')" "source /crw/raven" "install.sh's install in /crw/raven"
touch "$W/run/raven.service"
t_eq "$(in_rocky T_HOME=/opt/raven -- 'installed_kind; echo $KIND')" "source" "an older install.sh install in /opt/raven (its own raven.service)"
rm "$W/run/raven.service"
t_eq "$(in_rocky T_HOME=/opt/raven -- 'installed_kind; echo $KIND')" "none" "a leftover raven account in /opt/raven alone is not an install"
for row in "none||2.5.27|install:install" "none||2.5.27|update:not-installed" \
           "online|2.5.26|2.5.27|install:upgrade" "online|2.5.9|2.5.27|update:upgrade" \
           "online|2.5.27|2.5.27|install:code-update" "online|2.5.28|2.5.27|update:code-update" \
           "offline|2.5.26|2.5.27|install:offline" "source||2.5.27|update:source" \
           "online|2.5.27|2.5.27|install|1:finish" "online|2.5.27|2.5.27|update|1:finish" \
           "online|2.5.26|2.5.27|install|1:upgrade"; do
  IFS='|' read -r k h w m inc <<< "${row%%:*}"
  t_eq "$(in_rocky -- "decide '$k' '$h' '$w' '$m' '${inc:-0}'")" "${row##*:}" "decide: $k ${h:--} -> $w ($m) = ${row##*:}"
done

echo "== download"
out=$(in_rocky RAVEN_ONLINE_TARBALL="$TARBALL" -- 'download 9.9.9; ls "$DL"')
t_has "$out" "sha256 checked" "a local download with its .sha256 is checked"
t_has "$out" "install.sh" "  ... and unpacked"
mv "$TARBALL.sha256" "$W/sha.keep"
out=$(in_rocky RAVEN_RELEASE_BASE="file://$W/rel" -- 'download 9.9.9; echo "dl=${DL##*/}"')
t_has "$out" "dl=$NAME" "from a release URL, with only SHA256SUMS published (as GitHub has it)"
mv "$W/rel/v9.9.9/SHA256SUMS" "$W/sums.keep"
out=$(in_rocky RAVEN_ONLINE_TARBALL="$TARBALL" -- 'download 9.9.9; echo unpacked')
t_has "$out" "Could not get the sha256" "no checksum: refused"
t_hasnt "$out" "unpacked" "  ... before unpacking"
mv "$W/sha.keep" "$TARBALL.sha256"; mv "$W/sums.keep" "$W/rel/v9.9.9/SHA256SUMS"
cp "$TARBALL" "$W/bad.tar.gz"; echo junk >> "$W/bad.tar.gz"
cp "$TARBALL.sha256" "$W/bad.tar.gz.sha256"
out=$(in_rocky RAVEN_ONLINE_TARBALL="$W/bad.tar.gz" RAVEN_VERSION=9.9.9 -- 'download 9.9.9; echo unpacked')
t_has "$out" "damaged or not the published one" "a sha256 mismatch is refused"
t_hasnt "$out" "unpacked" "  ... and nothing is unpacked or run"
t_has "$(in_rocky RAVEN_RELEASE_BASE="file://$W/rel" -- 'download 1.0.0')" "Could not download" "a missing release says so"
out=$(in_rocky T_CURL_FAIL=7 -- 'fetch https://example.invalid/x "$0/none" || echo "rc=$?"')
t_eq "$(grep -c CURL-TRY <<< "$out")" "5" "a network error is tried 5 times"
t_has "$out" "rc=7" "  ... then given up"
out=$(in_rocky T_CURL_FAIL=22 -- 'fetch https://example.invalid/x "$0/none" || echo "rc=$?"')
t_eq "$(grep -c CURL-TRY <<< "$out")" "1" "not found (HTTP error) is not tried again"

echo "== a Minimal install: no tar"
# Every system program except tar and dnf, then the stand-ins. dnf "installs" tar.
no_tar() {
  rm -rf "$W/notar"; mkdir "$W/notar"
  local f
  for f in /usr/bin/* "$W"/bin/*; do
    case "${f##*/}" in tar|dnf) ;; *) ln -sf "$f" "$W/notar/${f##*/}" ;; esac
  done
  printf '#!/bin/bash\necho "DNF $*"\n%s\n' "$1" > "$W/notar/dnf"; chmod +x "$W/notar/dnf"
}
no_tar "ln -s '$(command -v tar)' '$W/notar/tar'"
out=$(rocky PATH="$W/notar" RAVEN_ONLINE_TARBALL="$TARBALL" --)
t_has "$out" "DNF install -y tar" "no tar: it is installed"
t_has "$out" "SUDO" "  ... through sudo"
t_has "$out" "INSTALL args=[]" "  ... and the install goes on"
no_tar "ln -s '$(command -v tar)' '$W/notar/tar'"
t_has "$(rocky PATH="$W/notar" RAVEN_ONLINE_TARBALL="$TARBALL" RAVEN_TTY=/nonexistent -- --yes)" "INSTALL args=[--yes]" "  ... also with --yes and no terminal"
no_tar "exit 1"
out=$(rocky PATH="$W/notar" RAVEN_ONLINE_TARBALL="$TARBALL" --)
t_has "$out" "Could not install tar" "tar can't be installed: says so"
t_hasnt "$out" "Downloading" "  ... before downloading anything"
t_hasnt "$out" "INSTALL" "  ... and runs nothing"
t_hasnt "$(rocky RAVEN_ONLINE_TARBALL="$TARBALL" --)" "Installing tar" "with tar there already: left alone"

echo "== the one-liner: install"
rm -rf "$W"/c4raven-online.*   # left by download above, which has no EXIT trap
out=$(rocky RAVEN_ONLINE_TARBALL="$TARBALL" RAVEN_DOMAIN= RAVEN_FEDHUB_ARTIFACT=/d/hub.rpm --)
t_has "$out" "Installing C4 Raven 9.9.9" "a new machine: installs"
t_has "$out" "SUDO" "  ... through sudo"
t_has "$out" "INSTALL args=[] uid=1000" "  ... with no options of its own"
t_has "$out" "domain= map=unset fh=/d/hub.rpm" "  ... the answers cross sudo, set-but-empty ones too, unset ones stay unset"
t_has "$out" "ver=unset" "  ... but not its own settings"
t_has "$out" "stdin=TTYDATA" "  ... with the terminal as stdin, not the piped script"
t_has "$out" "HINT curl -fsSL https://raw.githubusercontent.com/C4-Raven/c4raven-server-setup/master/install-rocky.sh | bash" "  ... and the one-liner as the re-run hint"
t_eq "$(find "$W" -maxdepth 1 -name 'c4raven-online.*' | wc -l)" "0" "  ... and the download is cleaned up"
out=$(rocky RAVEN_ONLINE_TARBALL="$TARBALL" -- --yes --update)
t_has "$out" "nothing to update" "--update on a new machine installs nothing"
out=$(rocky RAVEN_ONLINE_TARBALL="$TARBALL" T_UID=0 -- --yes)
t_hasnt "$out" "SUDO" "as root: no sudo"
t_has "$out" "INSTALL args=[--yes] uid=0" "  ... and --yes goes on to install.sh"
out=$(rocky RAVEN_ONLINE_TARBALL="$TARBALL" RAVEN_TTY=/nonexistent --)
t_has "$out" "No terminal to ask questions on. Use --yes" "no terminal and no --yes: says how"
t_hasnt "$out" "INSTALL" "  ... and runs nothing"
out=$(rocky RAVEN_ONLINE_TARBALL="$TARBALL" RAVEN_TTY=/nonexistent -- --yes)
t_has "$out" "SUDO -n" "no terminal with --yes: sudo must not ask for a password"
t_has "$out" "stdin=" "  ... and stdin is empty"
out=$(rocky RAVEN_ONLINE_TARBALL="$TARBALL" T_INSTALL_RC=1 --)
t_has "$out" "The download is kept in" "a failed install keeps the download"
out=$(rocky RAVEN_ONLINE_TARBALL="$TARBALL" T_SUDO_LOG="$W/sudo.log" RAVEN_TURNSTILE_SECRET_KEY=s3cr3t-key https_proxy=http://px:3128 --)
t_has "$out" "INSTALL" "answers in a private file: the install still runs"
t_hasnt "$(cat "$W/sudo.log")" "s3cr3t-key" "  ... and the Turnstile secret is not on sudo's command line (logged, and seen in ps)"
t_eq "$(find "$W" -maxdepth 1 -name 'c4raven-answers.*' | wc -l)" "0" "  ... and the answers file is removed"
rm -f "$W/sudo.log"
t_has "$(rocky T_TAK=1 RAVEN_ONLINE_TARBALL="$TARBALL" --)" "Raven on top of TAK Server" "a Raven-on-TAK-Server machine is refused, with install-tak.sh"
mkdir -p "$W/home/dl" && touch "$W/home/dl/hub.rpm"
out=$(cd "$W/home/dl" && rocky RAVEN_ONLINE_TARBALL="$TARBALL" RAVEN_FEDHUB_ARTIFACT=hub.rpm --)
t_has "$out" "fh=$W/home/dl/hub.rpm" "a relative RAVEN_FEDHUB_ARTIFACT is made absolute before the installer runs elsewhere"
mkdir -p "$W/state" && : > "$W/state/install-incomplete"
out=$(rocky T_HAVE=9.9.9 RAVEN_ONLINE_TARBALL="$TARBALL" --)
t_has "$out" "stopped before it finished" "same version but the last install stopped: the installer runs again"
t_has "$out" "INSTALL" "  ... (not just c4raven-update)"
rm -f "$W/state/install-incomplete"
out=$(rocky T_SUDO_FAIL=1 RAVEN_ONLINE_TARBALL="$TARBALL" --)
t_has "$out" "can't use sudo" "a user without sudo is told before anything is downloaded"
t_has "$out" "usermod -aG wheel" "  ... with how to fix it"
t_hasnt "$out" "Downloading" "  ... and nothing is downloaded"
echo "== a release without its Rocky download yet"
out=$(rocky T_HAVE=9.9.8 T_REDIRECT=https://github.com/C4-Raven/c4raven-server-setup/releases/tag/v9.9.10 RAVEN_RELEASE_BASE="file://$W/rel" --)
t_has "$out" "has no Rocky download yet; updating this server's code with c4raven-update" "an installed server: c4raven-update instead of failing"
t_has "$out" "C4RAVEN-UPDATE" "  ... and it runs"
t_hasnt "$out" "ERROR" "  ... with no error"
out=$(rocky T_REDIRECT=https://github.com/C4-Raven/c4raven-server-setup/releases/tag/v9.9.10 RAVEN_RELEASE_BASE="file://$W/rel" T_API='"browser_download_url": "https://github.com/C4-Raven/c4raven-server-setup/releases/download/v9.9.9/c4raven-server-online_9.9.9_el9.tar.gz"' --)
t_has "$out" "using 9.9.9, the newest release that has one" "a new machine: the newest release that has the download"
t_has "$out" "INSTALL" "  ... is installed"
t_has "$(rocky T_REDIRECT=https://github.com/C4-Raven/c4raven-server-setup/releases/tag/v9.9.10 RAVEN_RELEASE_BASE="file://$W/rel" --)" "no earlier release with one was found" "  ... or it says none was found"
t_has "$(rocky T_REDIRECT=https://github.com/C4-Raven/c4raven-server-setup/releases/tag/v9.9.9 RAVEN_RELEASE_BASE="file://$W/rel" --)" \
  "INSTALL" "the latest release found from the redirect is downloaded and run"

echo "== the one-liner: update"
out=$(rocky RAVEN_ONLINE_TARBALL="$TARBALL" T_HAVE=9.9.8 --)
t_has "$out" "Updating C4 Raven 9.9.8 to 9.9.9" "an older online install: the new release's installer upgrades it"
t_has "$out" "INSTALL" "  ... it runs"
out=$(rocky RAVEN_ONLINE_TARBALL="$TARBALL" T_HAVE=9.9.9 -- --update)
t_has "$out" "C4RAVEN-UPDATE stdin=TTYDATA" "the same version: c4raven-update, on the terminal"
t_hasnt "$out" "INSTALL" "  ... and the installer is not run"
out=$(rocky RAVEN_ONLINE_TARBALL="$TARBALL" T_HAVE=9.9.9 RAVEN_UPDATER_CMD="$W/none" --)
t_has "$out" "c4raven-update is missing" "no c4raven-update: the release's installer puts it back"
t_has "$out" "INSTALL" "  ... by running"
out=$(rocky T_HAVE=9.9.9 T_HAVE_ARCH=x86_64 --)
t_has "$out" "installed from the offline download" "an offline install: use a newer offline download"
out=$(rocky T_HOME=/crw/raven -- --update)
t_has "$out" "installed here with install.sh (in /crw/raven" "a source install: says so"
t_has "$out" "GIT clone --quiet --depth 1" "  ... fetches c4raven-updater when it is not there"
t_has "$out" "SOURCE-UPDATE" "  ... and runs its update.sh"

echo "== install.sh and update.sh hand over"
mkdir -p "$W/repo"
printf 'echo "ROCKY args=[$*] domain=${RAVEN_DOMAIN-unset}"\n' > "$W/repo/install-rocky.sh"
# install.sh with a fake repo: when it does not hand over it stops at its first
# download (the fake repo has no lib/), long before it could change anything.
ins() {
  local env=()
  while [ "$1" != -- ]; do env+=("$1"); shift; done
  env PATH="$W/bin:$PATH" HOME="$W/home" OS_RELEASE="$W/rocky9" UNIT_DIR="$W/run" \
      REPO_RAW="file://$W/repo" "${env[@]}" timeout 30 bash "$REPO_DIR/install.sh" 2>&1 < /dev/null
}
t_has "$(ins RAVEN_DOMAIN=tak.example.org --)" "ROCKY args=[] domain=tak.example.org" "install.sh on Rocky 9 hands over, answers and all"
t_has "$(ins T_HAVE=2.5.26 --)" "ROCKY" "  ... also with the online package installed (it updates)"
t_hasnt "$(ins T_HOME=/crw/raven --)" "ROCKY" "  ... not when install.sh installed C4 Raven here"
touch "$W/run/raven.service"
t_hasnt "$(ins T_HOME=/opt/raven --)" "ROCKY" "  ... nor an older install.sh install in /opt/raven"
rm "$W/run/raven.service"
t_hasnt "$(ins RAVEN_SOURCE_INSTALL=1 --)" "ROCKY" "  ... nor with RAVEN_SOURCE_INSTALL=1"
t_hasnt "$(ins OS_RELEASE="$W/ubuntu" --)" "ROCKY" "  ... nor on Ubuntu"

# update.sh's URL is fixed: a curl that serves the fake install-rocky.sh.
stub curl 'out=""; prev=""; for a in "$@"; do [ "$prev" = -o ] && out=$a; prev=$a; done
case "$*" in *install-rocky.sh*) cp "'"$W"'/repo/install-rocky.sh" "$out" ;; *) exit 22 ;; esac'
upd() {
  env PATH="$W/bin:$PATH" HOME="$W/home" RAVEN_HOME="$W/nohome" "$@" timeout 30 bash "$REPO_DIR/update.sh" 2>&1 < /dev/null
}
t_has "$(upd T_HAVE=2.5.26)" "ROCKY args=[--update]" "update.sh on an online-download server runs install-rocky.sh --update"
out=$(upd T_HAVE=2.5.26 T_HAVE_ARCH=x86_64)
t_hasnt "$out" "ROCKY" "  ... not on the offline package"
out=$(upd)
t_hasnt "$out" "ROCKY" "  ... nor on a source install"

t_summary
