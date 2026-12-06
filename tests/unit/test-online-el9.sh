#!/bin/bash
# The Rocky 9 online download: packaging/online/install-el9.sh's decisions and
# packaging/rpm/configure.sh's source_checkout. Stubs only: no root, no network.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/lib/assert.sh
. "$HERE/../lib/assert.sh"
harness_paths

W=$(mktemp -d "${TMPDIR:-/tmp}/c4raven-online.XXXXXX")
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/bin" "$W/dl" "$W/run"

# --- stand-ins for the machine ---
stub() { printf '#!/bin/bash\n%s\n' "$2" > "$W/bin/$1"; chmod +x "$W/bin/$1"; }
stub id 'echo 0'
stub uname 'echo "${T_ARCH:-x86_64}"'
stub getent '[ -z "${T_HOME:-}" ] || echo "raven:x:990:990::$T_HOME:/bin/bash"'
stub df 'echo header; echo "/dev/x 99999 1 ${T_FREE:-50000} 1% /"'
stub curl 'exit "${T_CURL:-0}"'
stub sleep ':'
# rpm -qp = the download's version; rpm -q = what is installed (T_HAVE, T_HAVE_ARCH)
stub rpm 'case "$*" in
  *-qp*) echo 2.5.24 ;;
  *ARCH*) [ -n "${T_HAVE:-}" ] && printf %s "${T_HAVE_ARCH:-noarch}" ;;
  *) [ -n "${T_HAVE:-}" ] && printf %s "$T_HAVE" ;;
esac'
stub dnf 'echo "dnf $* defer=${RAVEN_SETUP_DEFER:-}"'
printf 'ID=rocky\nVERSION_ID=9.6\nPRETTY_NAME="Rocky Linux 9.6"\n' > "$W/rocky9"
printf 'ID=ubuntu\nVERSION_ID=24.04\nPRETTY_NAME="Ubuntu 24.04"\n' > "$W/ubuntu"
cp "$REPO_DIR/packaging/online/install-el9.sh" "$W/dl/install.sh"
touch "$W/dl/c4raven-server-2.5.24-1.el9.noarch.rpm"
(cd "$W/dl" && sha256sum install.sh > SHA256SUMS)

# in_installer [VAR=VAL ...] -- CODE: run CODE with the installer's functions loaded
in_installer() {
  local env=()
  while [ "$1" != -- ]; do env+=("$1"); shift; done
  env PATH="$W/bin:$PATH" OS_RELEASE="$W/rocky9" UNIT_DIR="$W/run" SYSTEMD_RUN="$W/run" \
      RAVEN_SETUP_CONF="$W/setup.conf" RAVEN_UPDATER_DIR="$W/lib/c4raven-updater" \
      RAVEN_UPDATER_CMD="$W/sbin/c4raven-update" "${env[@]}" \
      timeout 20 bash -c '. "$0/dl/install.sh"; '"$2" "$W" 2>&1
}

echo "== checks before anything changes"
out=$(in_installer -- 'check_machine && echo fine')
t_has "$out" "fine" "a Rocky 9 machine passes"
out=$(in_installer OS_RELEASE="$W/ubuntu" -- 'check_machine && echo fine')
t_has "$out" "this is Ubuntu 24.04" "another system is refused by name"
out=$(in_installer T_ARCH=ppc64le -- 'check_machine && echo fine')
t_has "$out" "this machine is ppc64le" "another processor is refused"
out=$(in_installer SYSTEMD_RUN="$W/none" -- 'check_machine && echo fine')
t_has "$out" "systemd is not running" "a container without systemd is refused"
out=$(in_installer T_FREE=900 -- 'check_machine && echo fine')
t_has "$out" "Only 900 MB free" "a full disk is refused"
out=$(in_installer T_HOME=/crw/raven -- 'check_machine && echo fine')
t_has "$out" "already installed here (in /crw/raven" "an install.sh server is refused"
out=$(in_installer T_HOME=/opt/raven T_HAVE=2.5.23 -- 'check_machine && echo fine')
t_has "$out" "fine" "an older install of this package is accepted"
out=$(in_installer T_HOME=/opt/raven T_HAVE=2.5.23 T_HAVE_ARCH=x86_64 -- 'check_machine && echo fine')
t_has "$out" "installed from the offline download" "an offline install is refused"
out=$(in_installer T_CURL=22 -- 'check_network && echo fine')
t_has "$out" "Can't read https://github.com/C4-Raven/c4raven-server" "no GitHub: says so"
echo damaged >> "$W/dl/README.txt"; echo "0000000000000000000000000000000000000000000000000000000000000000  README.txt" >> "$W/dl/SHA256SUMS"
out=$(in_installer -- 'check_machine && echo fine')
t_has "$out" "download is damaged" "a damaged download is refused"
(cd "$W/dl" && sha256sum install.sh > SHA256SUMS)
out=$(in_installer OS_RELEASE="$W/ubuntu" -- 'main --yes')
t_has "$out" "Nothing on this machine was changed" "a refusal says nothing was changed"

echo "== answers"
cp "$REPO_DIR/packaging/rpm/setup.conf" "$W/setup.conf"; chmod 600 "$W/setup.conf"
in_installer RAVEN_DOMAIN=tak.example.org RAVEN_MAP_ENABLE=false "RAVEN_TURNSTILE_SECRET_KEY=a'b \$c" -- save_answers
t_eq "$(. "$W/setup.conf"; echo "$RAVEN_DOMAIN|$RAVEN_MAP_ENABLE|$RAVEN_ENABLE_MESHTASTIC|$RAVEN_TURNSTILE_SECRET_KEY")" \
     "tak.example.org|false|false|a'b \$c" "given answers are saved, the others keep their value"
t_eq "$(grep -c '^#' "$W/setup.conf")" "$(grep -c '^#' "$REPO_DIR/packaging/rpm/setup.conf")" "the comments stay"
t_eq "$(stat -c %a "$W/setup.conf")" "600" "the file stays private"
in_installer -- save_answers
t_eq "$(. "$W/setup.conf"; echo "$RAVEN_DOMAIN")" "tak.example.org" "a re-run without answers changes nothing"
t_eq "$(in_installer -- 'domain_ok tak.example.org && domain_ok "" && ! domain_ok 10.0.0.1 && ! domain_ok "a b.c" && ! domain_ok localhost && echo right')" \
     "right" "domain names are checked"

printf 'nonsense spaces\ntak.example.org\n\ny\n\nn\n' > "$W/tty"
out=$(in_installer -- 'exec 8< <(cat "$0/tty"); TTY=/dev/fd/8; ask_questions >/dev/null 2>&1; echo "$RAVEN_DOMAIN|$RAVEN_MAP_ENABLE|$RAVEN_ENABLE_MESHTASTIC|$RAVEN_ENABLE_TCP_STREAMING_PORT|$RAVEN_TURNSTILE_ENABLE"')
t_eq "$out" "tak.example.org|true|true|false|false" "questions: a wrong domain is asked again, Enter takes the default"

# A terminal that goes away mid-question (here: input that ends) must stop it.
out=$(printf 'tak.example.org\n' > "$W/tty"
      in_installer -- 'trap "" PIPE; export -f ask ask_yn ask_questions domain_ok refuse
        TTY=/dev/fd/8 timeout 10 bash -c "ask_questions || true" 8< <(cat "$0/tty") || echo "exit $?"')
t_has "$out" "terminal closed" "input that ends stops the questions"
t_has "$out" "exit 1" "  ... with an error, not a loop"
for f in install.sh install-tak.sh uninstall-tak.sh; do
  fn=$(sed -n '/^ask_yn()/,/^}/p' "$REPO_DIR/$f" | sed 's#/dev/tty#/dev/null#')
  timeout 10 bash -c "GREEN= RED= NC=; $fn"$'\n''if ask_yn "Sure?"; then :; fi' >/dev/null 2>&1
  t_eq "$?" "1" "$f: a question with no terminal left ends, it does not loop"
done

echo "== package"
out=$(in_installer -- 'install_package')
t_has "$out" "defer=1" "setup is left to the installer, where its output shows"
t_has "$out" "-x proj-data-*" "PostGIS's 760 MB of map grids are left out"
out=$(in_installer T_HAVE=2.5.30 -- 'install_package')
t_has "$out" "newer than this download" "a newer server is never downgraded"
out=$(in_installer T_HAVE=2.5.9 -- 'install_package')
t_has "$out" "dnf -y install" "2.5.9 is older than 2.5.24"

echo "== updater"
mkdir -p "$W/dl/updater"; echo 'echo "updating $*"' > "$W/dl/updater/update.sh"; echo "100 a" > "$W/dl/updater/SNAPSHOT"
in_installer -- install_updater
t_eq "$(sh "$W/sbin/c4raven-update" now)" "updating now" "c4raven-update runs the installed copy"
echo "200 b" > "$W/lib/c4raven-updater/SNAPSHOT"
in_installer -- install_updater
t_eq "$(cat "$W/lib/c4raven-updater/SNAPSHOT")" "200 b" "a copy that has updated itself is kept"
echo "300 c" > "$W/dl/updater/SNAPSHOT"
in_installer -- install_updater
t_eq "$(cat "$W/lib/c4raven-updater/SNAPSHOT")" "300 c" "an older copy is replaced"

echo "== configure.sh"
t_eq "$(RAVEN_SETUP_DEFER=1 bash "$REPO_DIR/packaging/rpm/configure.sh" >/dev/null 2>&1; echo $?)" "0" "RAVEN_SETUP_DEFER=1 stops it before anything"

# source_checkout against a local "GitHub": commits 1, 2 and 3.
export GIT_CONFIG_GLOBAL="$W/gitconfig" GIT_CONFIG_NOSYSTEM=1
git config --global user.email t@example.invalid; git config --global user.name t
git config --global init.defaultBranch main
git config --global "url.file://$W/hub/.insteadOf" https://github.com/C4-Raven/
git init -q "$W/hub/c4raven-server.git"
for n in 1 2 3; do
  echo "$n" > "$W/hub/c4raven-server.git/code"; echo "$n" > "$W/hub/c4raven-server.git/stamp"
  git -C "$W/hub/c4raven-server.git" add . && git -C "$W/hub/c4raven-server.git" commit -qm "$n"
done
sha() { git -C "$W/hub/c4raven-server.git" rev-parse "main~$((3 - $1))"; }
fn=$(sed -n '/^source_checkout()/,/^}/p' "$REPO_DIR/packaging/rpm/configure.sh")
setup_with() {  # setup_with COMMIT: what c4raven-setup does with a package built on it
  printf %s "$1" > "$W/SERVER_SHA"
  env APP_HOME="$W/opt" PKGDATA="$W" IH_RETRY_DELAY=0 bash -c '
    set -euo pipefail; . "$0/lib/installer.sh"; run_as_app() { bash -c "$1"; }
    '"$fn"'
    source_checkout c4raven-server SERVER_SHA stamp' "$REPO_DIR" 2>&1
}
code() { cat "$W/opt/c4raven-server/code"; }
mkdir -p "$W/opt"
setup_with "$(sha 2)" >/dev/null; t_eq "$(code)" 2 "first install: exactly the packaged commit, not the newest"
touch "$W/opt/.raven-secrets.env"
echo rebuilt > "$W/opt/c4raven-server/stamp"
setup_with "$(sha 3)" >/dev/null; t_eq "$(code)" 3 "a newer package moves it forward, over a rewritten version stamp"
setup_with "$(sha 2)" >/dev/null; t_eq "$(code)" 3 "code is never moved back past the database"
git -C "$W/opt/c4raven-server" checkout -q "$(sha 1)"
setup_with "$(sha 2)" >/dev/null
git -C "$W/opt/c4raven-server" checkout -q "$(sha 1)"
setup_with "$(sha 2)" >/dev/null; t_eq "$(code)" 1 "re-running setup leaves the checkout where the updater put it"
out=$(setup_with 0123456789012345678901234567890123456789)
t_has "$out" "is no longer on GitHub" "a vanished commit is explained"

t_summary
