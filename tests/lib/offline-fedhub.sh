#!/bin/bash
# Shared unit tests for the Federation Hub step of the offline installers
# (packaging/offline/install.sh and install-el9.sh). Sourced by a test file
# that has already sourced assert.sh:
#
#   offline_fedhub_tests SCRIPT SUITE ARCH INSTALLER TAKGOV_FILE OLDER_TAKGOV_FILE
#
# The script is copied with its @...@ fields filled in, sourced (it returns
# before doing anything when sourced) and its fh_* functions are run against
# stand-ins: a fake Federation Hub bundle whose installer reports how it was
# run, a fake install-fedhub.sh --check, and a fake getent for ~/Downloads.
# No root, no network, nothing installed.

offline_fedhub_tests() {
  local src=$1 suite=$2 arch=$3 inst=$4 takgov=$5 takgov_old=$6 ver=2.5.27
  local W raven here out dl
  W=$(mktemp -d "${TMPDIR:-/tmp}/c4raven-fh.XXXXXX")
  raven="$W/usb"
  here="$raven/c4raven-server-offline_${ver}_${suite}_${arch}"
  dl="$W/home/Downloads"
  mkdir -p "$W/bin" "$here" "$dl" "$W/chk" "$W/tmp" "$W/state" "$W/roothome" "$W/other"
  sed -e "s/@VERSION@/$ver/g" -e "s/@SUITE@/$suite/g" -e "s/@ARCH@/$arch/g" -e "s/@PKG@/c4raven-server/g" \
    "$src" > "$here/install.sh"
  printf '#!/bin/bash\n[ "$1 $2" = "passwd tester" ] && echo "tester:x:1000:1000::%s:/bin/bash"\nexit 0\n' "$W/home" > "$W/bin/getent"
  printf '#!/bin/bash\nexit "${T_FH_CHECK:-3}"\n' > "$W/chk/install-fedhub.sh"
  chmod +x "$W/bin/getent"

  # mkbundle DIR VERSION [SUITE] [tar|dir]: a fake Federation Hub bundle.
  mkbundle() {
    local d=$1 v=$2 s=${3:-$suite} kind=${4:-tar} n
    n="federation-hub-offline_${v}_${s}_${arch}"
    mkdir -p "$W/b/$n"
    printf '%s\n' '#!/bin/bash' \
      't=no; (: < /dev/tty) 2>/dev/null && t=yes' \
      'in=$(readlink /proc/self/fd/0 2>/dev/null)' \
      'echo "fedhub ran ${0##*/} from ${PWD##*/} args=[$*] stdin=$in tty=$t sudo_user=${SUDO_USER:-} proxy=${https_proxy:-none}"' \
      'exit "${T_RC:-0}"' > "$W/b/$n/$inst"
    if [ "$kind" = tar ]; then
      tar -C "$W/b" -cf "$d/$n.tar" "$n"
    else
      cp -r "$W/b/$n" "$d/"
    fi
    rm -rf "${W:?}/b"
  }
  clean() { rm -rf "${raven:?}"/federation-hub-offline_* "${here:?}"/federation-hub-offline_* "${dl:?}"/* "${W:?}"/other/* "${W:?}"/state/* "${W:?}"/answers; }

  # fh [VAR=VAL ...] -- CODE: run CODE with the installer's functions loaded.
  fh() {
    local env=()
    while [ "$1" != -- ]; do env+=("$1"); shift; done
    env -u RAVEN_FEDHUB_SKIP -u RAVEN_FEDHUB_ARTIFACT -u RAVEN_FEDHUB_BUNDLE -u RAVEN_FEDHUB_HOST \
        PATH="$W/bin:$PATH" HOME="$W/roothome" SUDO_USER=tester \
        RAVEN_STATE_DIR="$W/state" RAVEN_FEDHUB_ANSWERS="$W/answers" \
        RAVEN_FEDHUB_CHECK_DIRS="$W/chk" RAVEN_FEDHUB_TMP="$W/tmp" "${env[@]}" \
        timeout 20 bash -c '. "$1"; '"$2" fh-test "$here/install.sh" 2>&1
  }
  local name="${inst} bundle (${suite})"

  # --- the decision, before anything changes ---------------------------------
  t_eq "$(fh RAVEN_FEDHUB_SKIP=1 -- 'fh_decide; echo "$FEDHUB|$FEDHUB_RESULT"')" \
       "no|skipped (RAVEN_FEDHUB_SKIP or an empty RAVEN_FEDHUB_ARTIFACT)" "$name: RAVEN_FEDHUB_SKIP=1: no hub, no question"
  t_eq "$(fh RAVEN_FEDHUB_ARTIFACT= -- 'fh_decide; echo "$FEDHUB"')" "no" "$name: an empty RAVEN_FEDHUB_ARTIFACT: no hub"
  t_eq "$(fh RAVEN_FEDHUB_ARTIFACT=/x/hub -- 'fh_decide; echo "$FEDHUB"')" "yes" "$name: RAVEN_FEDHUB_ARTIFACT: the hub, no question"
  t_eq "$(fh RAVEN_FEDHUB_BUNDLE=/x/b.tar -- 'TTY=/nonexistent; fh_decide; echo "$FEDHUB"')" "yes" "$name: RAVEN_FEDHUB_BUNDLE: the hub, no question"
  t_eq "$(fh -- 'ASK=0; fh_decide; echo "$FEDHUB"')" "yes" "$name: --yes: tried, installed only if both files are found"
  t_eq "$(fh T_FH_CHECK=0 -- 'fh_decide; echo "$FEDHUB|$FEDHUB_RESULT"')" "no|installed already" "$name: a hub already installed is not asked about"
  printf 'RAVEN_FEDHUB_DECLINED=1\n' > "$W/answers"
  t_eq "$(fh -- 'fh_decide; echo "$FEDHUB|$FEDHUB_RESULT"')" "no|skipped (you chose 'never' earlier)" "$name: 'never' earlier: not asked"
  t_eq "$(fh RAVEN_FEDHUB_ARTIFACT=/x/hub -- 'fh_decide; echo "$FEDHUB"')" "yes" "$name:   ... unless RAVEN_FEDHUB_ARTIFACT names a file"
  rm -f "$W/answers"
  t_eq "$(fh -- 'TTY=/nonexistent; fh_decide; echo "$FEDHUB|$FEDHUB_RESULT"')" "no|skipped (no terminal to ask on)" "$name: no terminal: skipped"
  printf 'y\n' > "$W/tty"
  out=$(fh -- 'exec 8< "$HOME/../tty"; TTY=/dev/fd/8; fh_decide; fh_save_choice; echo "=$FEDHUB"; cat "$RAVEN_STATE_DIR/fedhub-choice"')
  t_has "$out" "federation-hub-offline_*_${suite}_${arch}.tar" "$name: the question names the Federation Hub bundle"
  t_has "$out" "is not Federation Hub" "$name:   ... says it is not Federation Hub"
  t_has "$out" "TAK.gov Federation Hub file" "$name:   ... and the TAK.gov Federation Hub file"
  t_has "$out" "=yes" "$name: 'y' at the question: yes"
  t_eq "$(printf '%s\n' "$out" | tail -n 1)" "yes" "$name:   ... remembered"
  t_eq "$(fh -- 'fh_decide; echo "$FEDHUB"')" "yes" "$name: a remembered yes whose hub is not installed yet is tried again"
  printf '\n' > "$W/tty"
  out=$(fh -- 'exec 8< "$HOME/../tty"; TTY=/dev/fd/8; rm -f "$RAVEN_STATE_DIR/fedhub-choice"; fh_decide >/dev/null; fh_save_choice; echo "$FEDHUB|$FEDHUB_RESULT"; cat "$RAVEN_STATE_DIR/fedhub-choice"')
  t_eq "$out" $'no|skipped\nno' "$name: Enter at the question: no, remembered"
  t_eq "$(fh -- 'fh_decide; echo "$FEDHUB|$FEDHUB_RESULT"')" "no|skipped (you said no when C4 Raven was installed)" "$name:   ... so an upgrade doesn't ask again"
  t_eq "$(fh RAVEN_FEDHUB_SKIP=1 -- 'echo yes > "$RAVEN_STATE_DIR/fedhub-choice"; fh_decide; fh_save_choice; cat "$RAVEN_STATE_DIR/fedhub-choice"')" "yes" \
       "$name: only a typed answer overwrites the remembered one"
  rm -f "$W/state/fedhub-choice"
  touch "$W/other/hub.deb"
  t_eq "$(cd "$W/other" && fh RAVEN_FEDHUB_ARTIFACT=hub.deb RAVEN_FEDHUB_BUNDLE=./b.tar -- 'fh_decide; echo "$RAVEN_FEDHUB_ARTIFACT|$RAVEN_FEDHUB_BUNDLE"')" \
       "$W/other/hub.deb|$W/other/b.tar" "$name: relative RAVEN_FEDHUB_ARTIFACT and RAVEN_FEDHUB_BUNDLE are made absolute"
  clean

  # --- finding the Federation Hub bundle ------------------------------------
  mkbundle "$raven" "$ver"
  t_eq "$(fh -- 'fh_find')" "$raven/federation-hub-offline_${ver}_${suite}_${arch}.tar" "$name: found beside the Raven server bundle"
  clean; mkbundle "$here" "$ver"
  t_eq "$(fh -- 'fh_find')" "$here/federation-hub-offline_${ver}_${suite}_${arch}.tar" "$name: found inside the Raven server bundle's folder"
  clean; mkbundle "$dl" "$ver"
  t_eq "$(fh -- 'fh_find')" "$dl/federation-hub-offline_${ver}_${suite}_${arch}.tar" "$name: found in the sudo user's ~/Downloads"
  clean; mkbundle "$dl" "$ver" "$suite" dir
  t_eq "$(fh -- 'fh_find')" "$dl/federation-hub-offline_${ver}_${suite}_${arch}" "$name: an unpacked bundle folder is found"
  mkbundle "$dl" "$ver"
  t_eq "$(fh -- 'fh_find')" "$dl/federation-hub-offline_${ver}_${suite}_${arch}.tar" "$name:   ... but the .tar of the same version is preferred"
  clean; mkbundle "$dl" "$ver" othersuite
  t_eq "$(fh -- 'fh_find || echo none')" "none" "$name: a bundle for another system is ignored"
  clean; mkbundle "$dl" 2.5.30; mkbundle "$raven" "$ver"; mkbundle "$dl" 2.5.9
  t_eq "$(fh -- 'fh_find')" "$raven/federation-hub-offline_${ver}_${suite}_${arch}.tar" "$name: the Raven version is preferred over a newer one"
  rm -f "$raven"/federation-hub-offline_*
  t_eq "$(fh -- 'fh_find')" "$dl/federation-hub-offline_2.5.30_${suite}_${arch}.tar" "$name: otherwise the newest (2.5.30 over 2.5.9)"
  mkbundle "$W/other" 2.5.1
  t_eq "$(fh RAVEN_FEDHUB_BUNDLE="$W/other/federation-hub-offline_2.5.1_${suite}_${arch}.tar" -- 'fh_locate >/dev/null; echo "$FH_FOUND"')" \
       "$W/other/federation-hub-offline_2.5.1_${suite}_${arch}.tar" "$name: RAVEN_FEDHUB_BUNDLE wins over the search"
  clean
  out=$(fh -- 'ASK=0; rc=0; fh_locate || rc=$?; echo "rc=$rc"')
  t_has "$out" "rc=1" "$name: not found with --yes: skipped"
  t_has "$out" "federation-hub-offline_*_${suite}_${arch}.tar) is not next to" "$name:   ... saying which file is missing"
  out=$(fh -- 'TTY=/nonexistent; rc=0; fh_locate || rc=$?; echo "rc=$rc"')
  t_has "$out" "rc=1" "$name: not found and no terminal: skipped"
  mkbundle "$W/other" "$ver" othersuite
  mkbundle "$W/other" "$ver"
  printf '%s\n' "$W/other/federation-hub-offline_${ver}_othersuite_${arch}.tar" "'$W/other/federation-hub-offline_${ver}_${suite}_${arch}.tar'" > "$W/tty"
  out=$(fh -- 'exec 8< "$HOME/../tty"; TTY=/dev/fd/8; rc=0; fh_locate || rc=$?; echo "rc=$rc found=$FH_FOUND"')
  t_has "$out" "Copy federation-hub-offline_${ver}_${suite}_${arch}.tar" "$name: the prompt names the exact file to copy"
  t_has "$out" "into $dl" "$name:   ... and where to put it"
  t_has "$out" "is not the Federation Hub bundle for this system" "$name: a typed path for another system is refused"
  t_has "$out" "rc=0 found=$W/other/federation-hub-offline_${ver}_${suite}_${arch}.tar" "$name: a typed (quoted) path is used"
  printf '\nskip\n' > "$W/tty"
  out=$(fh -- 'exec 8< "$HOME/../tty"; TTY=/dev/fd/8; rc=0; fh_locate || rc=$?; echo "rc=$rc"')
  t_has "$out" "Not in $dl yet" "$name: Enter looks again"
  t_has "$out" "rc=1" "$name: 'skip' skips"
  clean

  # --- running it ----------------------------------------------------------
  mkbundle "$raven" "$ver"
  out=$(fh T_RC=0 RAVEN_FEDHUB_ARTIFACT="$W/other/hub.deb" RAVEN_FEDHUB_HOST=hub.example.org -- \
        'FEDHUB=yes; ASK=0; fh_step; echo "result=$FEDHUB_RESULT"; fh_summary')
  t_has "$out" "fedhub ran $inst from federation-hub-offline_${ver}_${suite}_${arch} args=[--yes --artifact $W/other/hub.deb --host hub.example.org]" \
        "$name: --yes runs the bundle's installer with --yes, --artifact and --host"
  t_has "$out" "stdin=/dev/null tty=no" "$name:   ... with no terminal at all"
  t_has "$out" "sudo_user=tester" "$name:   ... keeping SUDO_USER (for ~/Downloads)"
  t_has "$out" "result=installed" "$name: exit 0: installed"
  t_has "$out" "Federation Hub: installed." "$name:   ... and the summary says so"
  t_eq "$(ls -A "$W/tmp")" "" "$name: the unpacked copy is removed"
  out=$(fh T_RC=0 https_proxy=http://127.0.0.1:9 -- 'FEDHUB=yes; ASK=0; fh_step')
  t_has "$out" "proxy=none" "$name: the bundle runs without this installer's network guard"
  touch "$raven/$takgov_old" "$raven/$takgov"
  out=$(fh T_RC=0 -- 'FEDHUB=yes; ASK=0; fh_step')
  t_has "$out" "args=[--yes --artifact $raven/$takgov]" "$name: the newest TAK.gov Federation Hub file beside the Raven server bundle is passed on"
  out=$(fh T_RC=0 RAVEN_FEDHUB_ARTIFACT=/x/given -- 'FEDHUB=yes; ASK=0; fh_step')
  t_has "$out" "args=[--yes --artifact /x/given]" "$name:   ... RAVEN_FEDHUB_ARTIFACT wins"
  rm -f "$raven/$takgov_old" "$raven/$takgov"
  out=$(fh T_RC=0 -- 'exec 8< /dev/null; TTY=/dev/fd/8; FEDHUB=yes; fh_step')
  t_has "$out" "args=[]" "$name: interactive: no --yes, the terminal attached"
  out=$(fh T_RC=2 -- 'FEDHUB=yes; ASK=0; fh_step; echo "result=$FEDHUB_RESULT"; fh_summary')
  t_has "$out" "result=skipped" "$name: exit 2: skipped"
  t_has "$out" "cd ~/Downloads && tar -xf federation-hub-offline_*_${suite}_${arch}.tar" "$name:   ... the summary gives the commands to add it later"
  t_has "$out" "sudo ./$inst" "$name:   ... ending in the bundle's installer"
  out=$(fh T_RC=1 -- 'FEDHUB=yes; ASK=0; fh_step; echo "after rc=$? result=$FEDHUB_RESULT"; fh_summary')
  t_has "$out" "after rc=0 result=failed" "$name: a failure is a warning, never fatal"
  t_has "$out" "Federation Hub: not installed (see above)." "$name:   ... the summary says so"
  t_has "$out" "cd federation-hub-offline_*_${suite}_${arch} && sudo ./$inst" "$name:   ... with the commands"
  t_eq "$(ls -A "$W/tmp")" "" "$name:   ... and the unpacked copy is removed"
  clean; mkbundle "$dl" "$ver" "$suite" dir
  out=$(fh T_RC=0 -- 'FEDHUB=yes; ASK=0; fh_step')
  t_has "$out" "fedhub ran $inst from federation-hub-offline_${ver}_${suite}_${arch} args=[--yes]" "$name: an unpacked folder is run in place"
  clean
  out=$(fh -- 'FEDHUB=yes; ASK=0; fh_step; echo "result=$FEDHUB_RESULT"')
  t_has "$out" "result=skipped (the Federation Hub bundle was not found)" "$name: no bundle: skipped"
  out=$(fh -- 'FEDHUB=no; fh_step; echo "ran nothing"')
  t_eq "$out" "ran nothing" "$name: FEDHUB=no: nothing runs"

  out=$(bash "$here/install.sh" --help)
  for v in RAVEN_FEDHUB_SKIP RAVEN_FEDHUB_ARTIFACT RAVEN_FEDHUB_BUNDLE RAVEN_FEDHUB_HOST; do
    t_has "$out" "$v" "$name: --help lists $v"
  done
  t_hasnt "$out" "set -euo" "$name: --help prints only the help"
  rm -rf "$W"
}
