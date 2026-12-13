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
      RAVEN_UPDATER_CMD="$W/sbin/c4raven-update" RAVEN_STATE_DIR="$W/state" "${env[@]}" \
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

echo "== Federation Hub"
FH="$W/fh/c4raven-updater"; mkdir -p "$FH"
# A stand-in install-fedhub.sh: says how it was run, exits T_FH_RC (--check: T_FH_CHECK).
cat > "$FH/install-fedhub.sh" <<'STUB'
case " $* " in *" --check "*) exit "${T_FH_CHECK:-3}" ;; esac
[ -t 0 ] && t=tty || t=$(readlink /proc/self/fd/0)
echo "fedhub args=[$*] home=$RAVEN_HOME user=$RAVEN_USER domain=$RAVEN_DOMAIN stdin=$t sudo_user=${SUDO_USER:-}"
exit "${T_FH_RC:-0}"
STUB
fh() { in_installer RAVEN_UPDATER_DIR="$FH" "$@"; }
t_eq "$(fh RAVEN_FEDHUB_SKIP=1 -- 'decide_fedhub; echo "$FEDHUB|$FEDHUB_RESULT"')" \
     "no|skipped (RAVEN_FEDHUB_SKIP or an empty RAVEN_FEDHUB_ARTIFACT)" "RAVEN_FEDHUB_SKIP=1: no hub, no question"
t_eq "$(fh RAVEN_FEDHUB_ARTIFACT= -- 'decide_fedhub; echo "$FEDHUB"')" "no" "an empty RAVEN_FEDHUB_ARTIFACT: no hub"
t_eq "$(fh RAVEN_FEDHUB_ARTIFACT=/x/hub.rpm -- 'decide_fedhub; echo "$FEDHUB"')" "yes" "RAVEN_FEDHUB_ARTIFACT: the hub, no question"
t_eq "$(fh -- 'ASK=0; decide_fedhub; echo "$FEDHUB"')" "yes" "--yes: install-fedhub.sh --yes decides (a release in Downloads, or skip)"
t_eq "$(fh T_FH_CHECK=0 -- 'decide_fedhub; echo "$FEDHUB|$FEDHUB_RESULT"')" "no|installed" "a hub that is already installed is not asked about again"
printf 'RAVEN_FEDHUB_MODE=\nRAVEN_FEDHUB_DECLINED=1\n' > "$W/answers"
t_eq "$(fh RAVEN_FEDHUB_ANSWERS="$W/answers" -- 'decide_fedhub; echo "$FEDHUB|$FEDHUB_RESULT"')" "no|skipped (you chose 'never' earlier)" "'never' given to install-fedhub.sh earlier: not asked again"
t_eq "$(fh RAVEN_FEDHUB_ANSWERS="$W/answers" RAVEN_FEDHUB_ARTIFACT=/x/hub.rpm -- 'decide_fedhub; echo "$FEDHUB"')" "yes" "  ... unless RAVEN_FEDHUB_ARTIFACT names a file"
t_eq "$(fh -- 'TTY=/nonexistent; decide_fedhub; echo "$FEDHUB|$FEDHUB_RESULT"')" "no|skipped (no terminal to ask on)" "no terminal: skipped"
printf 'y\n' > "$W/tty"
out=$(fh -- 'exec 8< <(cat "$0/tty"); TTY=/dev/fd/8; decide_fedhub >/dev/null 2>&1; echo "$FEDHUB"')
t_eq "$out" "yes" "the question: y installs it"
printf '\n' > "$W/tty"
out=$(fh -- 'exec 8< <(cat "$0/tty"); TTY=/dev/fd/8; decide_fedhub >/dev/null 2>&1; echo "$FEDHUB|$FEDHUB_RESULT"')
t_eq "$out" "no|skipped" "the question: Enter skips it"
out=$(fh -- 'exec 8< <(cat "$0/tty"); TTY=/dev/fd/8; decide_fedhub >/dev/null 2>&1; save_fedhub_choice; cat "$0/state/fedhub-choice"')
t_eq "$out" "no" "the answer typed is remembered"
t_eq "$(fh -- 'decide_fedhub; echo "$FEDHUB|$FEDHUB_RESULT"')" "no|skipped (you said no when C4 Raven was installed)" "  ... so an upgrade doesn't ask again"
echo yes > "$W/state/fedhub-choice"
t_eq "$(fh -- 'TTY=/nonexistent; decide_fedhub; echo "$FEDHUB"')" "yes" "  ... a yes whose hub isn't installed yet is tried again"
t_eq "$(fh RAVEN_FEDHUB_SKIP=1 -- 'decide_fedhub; save_fedhub_choice; cat "$0/state/fedhub-choice"')" "yes" "  ... and only a typed answer overwrites it"
rm -f "$W/state/fedhub-choice"
mkdir -p "$W/dl2" && touch "$W/dl2/hub.rpm"
t_eq "$(cd "$W/dl2" && fh RAVEN_FEDHUB_ARTIFACT=hub.rpm -- 'decide_fedhub; echo "$RAVEN_FEDHUB_ARTIFACT"')" "$W/dl2/hub.rpm" "a relative RAVEN_FEDHUB_ARTIFACT is made absolute (the hub installer runs from its own folder)"
# read -p shows its prompt only on a terminal, so look at the source.
t_true "the question names the .rpm and ~/Downloads" -- \
  grep -qF '"Install Federation Hub too? It needs the TAK.gov Federation Hub .rpm (or Docker .zip) in ~/Downloads."' "$REPO_DIR/packaging/online/install-el9.sh"

out=$(fh T_FH_RC=0 SUDO_USER=admin -- 'FEDHUB=yes; ASK=0; fedhub_step tak.example.org; echo "result=$FEDHUB_RESULT"')
t_has "$out" "args=[--yes]" "--yes is passed on"
t_has "$out" "home=/opt/raven user=raven domain=tak.example.org" "  ... with the package's layout and the domain"
t_has "$out" "stdin=/dev/null" "  ... and no terminal"
t_has "$out" "sudo_user=admin" "  ... and SUDO_USER, whose ~/Downloads it searches"
t_has "$out" "PASS  Federation Hub installed" "exit 0: a PASS line"
t_has "$out" "result=installed" "  ... and the summary says installed"
out=$(fh T_FH_RC=0 -- 'exec 8< /dev/null; TTY=/dev/fd/8; FEDHUB=yes; fedhub_step ""')
t_has "$out" "args=[]" "asked: no --yes, it may ask for the file itself"
out=$(fh T_FH_RC=2 -- 'FEDHUB=yes; ASK=0; fedhub_step ""; echo "result=$FEDHUB_RESULT"')
t_has "$out" "result=skipped" "exit 2: skipped"
out=$(fh T_FH_RC=1 -- 'FEDHUB=yes; ASK=0; fedhub_step ""; echo "after rc=$? result=$FEDHUB_RESULT"')
t_has "$out" "Federation Hub was not installed (exit 1" "a failure is a warning"
t_has "$out" "bash $FH/install-fedhub.sh --artifact" "  ... with the add-it-later guide"
t_has "$out" "after rc=0 result=failed" "  ... and never stops the install"
out=$(fh T_FH_RC=0 -- 'FEDHUB=no; fedhub_step ""; echo "ran nothing"')
t_eq "$out" "ran nothing" "not wanted: not run"
t_has "$(bash "$REPO_DIR/packaging/online/install-el9.sh" --help)" "RAVEN_FEDHUB_ARTIFACT" "--help lists RAVEN_FEDHUB_ARTIFACT"
t_has "$(bash "$REPO_DIR/packaging/online/install-el9.sh" --help)" "RAVEN_FEDHUB_SKIP" "--help lists RAVEN_FEDHUB_SKIP"
t_true "setup is told not to print its own Federation Hub note" -- \
  grep -q 'RAVEN_FEDHUB_HANDLED=1 c4raven-setup' "$REPO_DIR/packaging/online/install-el9.sh"
t_true "configure.sh stays quiet about Federation Hub when RAVEN_FEDHUB_HANDLED=1" -- \
  grep -q 'RAVEN_FEDHUB_HANDLED:-0' "$REPO_DIR/packaging/rpm/configure.sh"
out=$(in_installer OS_RELEASE="$W/ubuntu" "RAVEN_RERUN_HINT=curl one-liner | bash" -- 'CHANGED=1; trap on_exit EXIT; false')
t_has "$out" "curl one-liner | bash" "a stopped install names the one-liner to re-run, when it came from there"

t_summary
