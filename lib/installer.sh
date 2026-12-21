# shellcheck shell=bash
# Sourced, never executed.
#
# C4 Raven TAK Server -- install-time helpers shared by install.sh, the .deb
# postinst and the RPM's configure.sh. lib/distro.sh answers "which distro
# is this"; this file answers "can this install work here, and how do we get
# through the flaky parts of it":
#
#   ih_retry          retry a command with exponential backoff (network steps)
#   ih_container_kind is this a container, and which kind
#   ih_systemd_booted is systemd PID 1 (sd_booted(3)'s test)
#   ih_require_systemd  fail early, with the docker/podman flags, if not
#   ih_ensure_hostname_resolves  add the short hostname to /etc/hosts if it
#                     does not resolve (RabbitMQ will not start otherwise)
#   ih_uri_password   the password out of a SQLAlchemy/libpq URI
#   ih_env_value      KEY's value in a KEY=value file (.raven-secrets.env)
#   ih_git_checkout_ok  is DIR a usable git checkout (not a half-done clone)
#   ih_clone_repo     clone, or re-clone over a broken partial clone
#   ih_poetry_install install Poetry from lib/poetry-requirements.txt (hashes)
#   ih_python_ok      is an interpreter in the backend's range (3.11.5 .. <3.15)
#   ih_python_check   stop early, saying why, if the backend's Python is too old
#   ih_own_logs       pre-create/own the service log files (error-log API)
#   ih_heads_match    are the DB's alembic versions exactly the code's heads
#   ih_heads_py       Python that prints the code's alembic heads
#   ih_create_db_sql  CREATE DATABASE that is always UTF8
#   ih_ensure_db      create the database as UTF8; repair an empty non-UTF8 one
#   ih_print_recovery the "what now" text shown when an install stops
#   ih_answers_set    set one KEY=value in $APP_HOME/.install-answers
#   ih_fedhub_step    fetch c4raven-updater and run its install-fedhub.sh
#   ih_fedhub_guide   the "add Federation Hub later" commands
#
# Shared by the TAK Server mode installers (see the end of this file):
#
#   ih_config_set     set KEY=VALUE pairs in config.yml
#   ih_db_password_works  can ROLE log in over TCP with PASSWORD
#   ih_db_ensure_role create or recover Raven's login role; print its password
#   ih_mediamtx_sha256    the pinned mediamtx tarball checksum per arch
#   ih_mediamtx_fill  fill mediamtx.yml's placeholders
#   ih_rabbitmq_setup plugins + rabbitmq.conf, as install.sh does
#
# Meshtastic was removed in 2.5.29; these undo what earlier installs set up:
#
#   ih_rabbitmq_drop_mqtt  switch off the rabbitmq_mqtt plugin
#   ih_meshtastic_off      RAVEN_ENABLE_MESHTASTIC false in config.yml
#   ih_nginx_drop_mqtt_stream  remove the old MQTTS (8883) nginx stream
#   ih_meshtastic_retire   all of the above for an update, plus the firewall
#
# Like lib/distro.sh, nothing here changes the system when sourced, every
# function is safe under `set -euo pipefail`, and none of them prompt --
# except that ih_fedhub_step runs install-fedhub.sh, which may.
#
# Paths can be re-rooted with IH_ROOT (the unit tests point it at a fixture
# tree); leave it unset in real use.

# ---------------------------------------------------------------------------
# ih_retry [-n ATTEMPTS] [-d FIRST_DELAY] [--] CMD...
#
# Runs CMD until it succeeds, up to ATTEMPTS times (default 5, or
# $IH_RETRY_ATTEMPTS), sleeping FIRST_DELAY seconds (default 3, or
# $IH_RETRY_DELAY) after the first failure and doubling each time, capped at
# 60s. Returns CMD's last exit status. For network steps only (apt/dnf
# mirrors, GitHub, PyPI, the npm registry): a deterministic failure just
# costs a minute of retries before it is reported the same way.
#
# CMD may be a shell function. Note that inside it `set -e` is suspended
# (it runs as the left side of `&&`), so a function wrapped here must check
# its own steps -- `run_as_app "a && b"` style, not a multi-line body.
# ---------------------------------------------------------------------------
ih_retry() {
  local attempts="${IH_RETRY_ATTEMPTS:-5}" delay="${IH_RETRY_DELAY:-3}"
  while [ $# -gt 0 ]; do
    case "$1" in
      -n) attempts=$2; shift 2 ;;
      -d) delay=$2; shift 2 ;;
      --) shift; break ;;
      *)  break ;;
    esac
  done
  local i=1 rc=0
  while :; do
    "$@" && return 0
    rc=$?
    if [ "$i" -ge "$attempts" ]; then
      echo "retry: giving up after $attempts attempts (exit $rc): $*" >&2
      return "$rc"
    fi
    echo "retry: attempt $i/$attempts failed (exit $rc); trying again in ${delay}s: $*" >&2
    sleep "$delay"
    i=$((i + 1))
    delay=$((delay * 2))
    [ "$delay" -gt 60 ] && delay=60
  done
}

# ---------------------------------------------------------------------------
# Containers and systemd
# ---------------------------------------------------------------------------

# Prints the container technology (docker, podman, lxc, wsl, container...)
# and returns 0 when running inside one; prints nothing and returns 1 on a
# VM or bare metal.
ih_container_kind() {
  local root="${IH_ROOT:-}" kind=""
  if [ -z "$root" ] && command -v systemd-detect-virt >/dev/null 2>&1; then
    kind=$(systemd-detect-virt --container 2>/dev/null || true)
    if [ -n "$kind" ] && [ "$kind" != none ]; then
      printf '%s\n' "$kind"
      return 0
    fi
  fi
  if [ -f "$root/.dockerenv" ]; then
    echo docker; return 0
  fi
  if [ -f "$root/run/.containerenv" ]; then
    echo podman; return 0
  fi
  # $container is what systemd itself reads; docker images that run systemd
  # (ours included) set it, and podman/lxc set it in PID 1's environment.
  kind="${IH_CONTAINER_ENV-${container:-}}"
  if [ -n "$kind" ]; then
    printf '%s\n' "$kind"; return 0
  fi
  if [ -r "$root/proc/1/cgroup" ] \
     && grep -qaE '/(docker|kubepods|containerd|libpod|lxc)[/.-]' "$root/proc/1/cgroup"; then
    echo container; return 0
  fi
  if [ -r "$root/proc/sys/kernel/osrelease" ] \
     && grep -qiE 'microsoft|wsl' "$root/proc/sys/kernel/osrelease"; then
    echo wsl; return 0
  fi
  return 1
}

# sd_booted(3): systemd is the running init iff /run/systemd/system exists.
# Also look at PID 1's name when we can see it, because a container image
# that ships a stale /run/systemd/system in a layer would otherwise pass.
# (hidepid can hide /proc/1 from a non-root user; then the directory decides.)
ih_systemd_booted() {
  local root="${IH_ROOT:-}" comm=""
  [ -d "$root/run/systemd/system" ] || return 1
  if [ -r "$root/proc/1/comm" ]; then
    comm=$(cat "$root/proc/1/comm" 2>/dev/null || true)
    case "$comm" in
      ""|systemd|init) return 0 ;;
      *) return 1 ;;
    esac
  fi
  return 0
}

# ih_app_account USER HOME -- the app's system account and its home folder,
# for the RPM's setup scripts (run as root). The folder is made here, not by
# `useradd --create-home`: from rpm's %posttrans useradd runs confined by
# SELinux (useradd_t), which may not create a folder in /opt (usr_t), so a
# plain `dnf install` stopped at "useradd: cannot create directory
# /opt/raven". The folder gets /etc/skel's files, as useradd would copy:
# its login profile puts ~/.local/bin (poetry) on PATH. An account an
# earlier run left without its folder gets one too.
ih_app_account() {
  local user=$1 home=$2
  if ! id "$user" >/dev/null 2>&1; then
    useradd --system --no-create-home --home-dir "$home" --shell /bin/bash "$user" || return 1
  fi
  [ -d "$home" ] && return 0
  mkdir -p "$home" || return 1
  if [ -d "${IH_SKEL:-/etc/skel}" ]; then
    cp -RT "${IH_SKEL:-/etc/skel}" "$home" || return 1
  fi
  chown -R "$user:$(id -gn "$user")" "$home" && chmod 750 "$home" || return 1
  if command -v restorecon >/dev/null 2>&1; then
    restorecon -R "$home" 2>/dev/null || true
  fi
  return 0
}

# Fails (returns 1) with an explanation when systemd is not PID 1. Every
# install path creates and starts systemd units, enables PostgreSQL,
# RabbitMQ and nginx through systemctl, and waits on them -- without systemd
# it gets a long way in and then dies, leaving a half-installed box. Say so
# before anything is touched.
#
# Set RAVEN_SKIP_SYSTEMD_CHECK=1 to bypass (you get to keep the pieces).
ih_require_systemd() {
  local kind pid1=""
  [ "${RAVEN_SKIP_SYSTEMD_CHECK:-0}" = 1 ] && return 0
  ih_systemd_booted && return 0
  pid1=$(cat "${IH_ROOT:-}/proc/1/comm" 2>/dev/null || echo unknown)
  echo "This installer needs systemd running as PID 1 (PID 1 here is '$pid1')." >&2
  echo "It installs PostgreSQL, RabbitMQ, nginx and the Raven services as systemd" >&2
  echo "units and starts them with systemctl; without systemd it would fail halfway." >&2
  echo >&2
  if kind=$(ih_container_kind); then
    if [ "$kind" = wsl ]; then
      echo "This looks like WSL. Turn systemd on in /etc/wsl.conf:" >&2
      echo "    [boot]" >&2
      echo "    systemd=true" >&2
      echo "then run 'wsl --shutdown' from Windows, reopen the distro and re-run." >&2
    else
      echo "You are inside a container ($kind) that was not started with systemd as" >&2
      echo "its init. Start one that is -- an image with systemd installed, run as:" >&2
      echo >&2
      echo "    docker run -d --name raven --privileged --cgroupns=host \\" >&2
      echo "      --tmpfs /run --tmpfs /run/lock \\" >&2
      echo "      -v /sys/fs/cgroup:/sys/fs/cgroup:rw \\" >&2
      echo "      -p 80:80 -p 443:443 -p 8443:8443 -p 8446:8446 -p 8089:8089 \\" >&2
      echo "      <image-with-systemd> /sbin/init" >&2
      echo >&2
      echo "(podman: add --systemd=always). c4raven-server-setup's" >&2
      echo "tests/images/Dockerfile.ubuntu-24.04 and Dockerfile.rocky-9 are ready-made" >&2
      echo "images. Then 'docker exec -it raven bash', create a sudo-capable user, and" >&2
      echo "run the installer as that user." >&2
    fi
  else
    echo "systemd does not appear to be running on this machine. Boot it with" >&2
    echo "systemd as init (the default on every supported distro) and re-run." >&2
  fi
  echo "(To try anyway: RAVEN_SKIP_SYSTEMD_CHECK=1.)" >&2
  return 1
}

# ---------------------------------------------------------------------------
# ih_ensure_hostname_resolves -- RabbitMQ names its node rabbit@<short
# hostname> (the part before the first dot) and will not start unless that
# name resolves. A VM cloned from a template and renamed, or one whose
# hostname has dots (ubuntu-26.04-Template -> "ubuntu-26"), often has only
# the full name in /etc/hosts, and rabbitmq-server then exits 1 within
# seconds with nothing in `systemctl status` saying why. If the short name
# does not resolve, append "127.0.1.1 <short>" to /etc/hosts (a backup is
# kept next to it) and say so. Run before rabbitmq-server is installed or
# started. Returns 0 when the name resolves (now), 1 when it could not fix
# it (having said why); callers treat that as a warning.
#
# KEEP IN STEP with the copy in packaging/offline/install.sh, which runs before this
# file is on disk.
# Tests: IH_ROOT re-roots /etc/hosts, IH_HOSTNAME and IH_GETENT stand in for
# the hostname and getent.
# ---------------------------------------------------------------------------
ih_ensure_hostname_resolves() {
  local short hosts="${IH_ROOT:-}/etc/hosts" bak
  short=${IH_HOSTNAME:-$(hostname -s 2>/dev/null || uname -n)}
  short=${short%%.*}
  [ -n "$short" ] || return 0
  "${IH_GETENT:-getent}" hosts "$short" >/dev/null 2>&1 && return 0
  case "$short" in
    *[!A-Za-z0-9-]*|-*)
      echo "${YELLOW:-}WARNING: this machine's short hostname '$short' does not resolve, and RabbitMQ needs it to; it is not a plain name, so /etc/hosts was not changed. Add '127.0.1.1 $short' to /etc/hosts, or set a simple hostname (sudo hostnamectl set-hostname raven), and re-run.${NC:-}" >&2
      return 1 ;;
  esac
  bak="$hosts.bak-$(date +%Y%m%d%H%M%S)"
  if _ih_priv test -f "$hosts"; then
    _ih_priv cp -p "$hosts" "$bak" || bak=""
  else
    bak=""
  fi
  if ! printf '127.0.1.1\t%s\t# added by the C4 Raven installer: RabbitMQ needs the short hostname to resolve\n' "$short" \
       | _ih_priv tee -a "$hosts" >/dev/null; then
    echo "${YELLOW:-}WARNING: the short hostname '$short' does not resolve (RabbitMQ needs it to start) and /etc/hosts could not be updated. Add '127.0.1.1 $short' to /etc/hosts and re-run.${NC:-}" >&2
    return 1
  fi
  echo "The short hostname '$short' did not resolve, and RabbitMQ will not start without it:"
  echo "added '127.0.1.1 $short' to /etc/hosts${bak:+ (previous copy: $bak)}."
}

# ---------------------------------------------------------------------------
# Small parsers
# ---------------------------------------------------------------------------

# ih_uri_password URI -- prints the password of
# scheme://user:password@host/db and returns 0; returns 1 when there is none.
# The installers only ever write hex passwords, so no percent-decoding.
ih_uri_password() {
  local u="${1:-}" cred
  case "$u" in *://*@*) ;; *) return 1 ;; esac
  u=${u#*://}
  cred=${u%%@*}
  case "$cred" in
    *:*) printf '%s' "${cred#*:}" ;;
    *) return 1 ;;
  esac
}

# ih_uri_user URI -- the user part of scheme://user:password@host/db.
ih_uri_user() {
  local u="${1:-}" cred
  case "$u" in *://*@*) ;; *) return 1 ;; esac
  u=${u#*://}
  cred=${u%%@*}
  printf '%s' "${cred%%:*}"
}

# ih_env_value FILE KEY -- value of the last KEY=... line in FILE (quotes
# stripped); returns 1 when FILE or KEY is missing. Reads FILE directly:
# the caller wraps it in sudo when the file is not readable as itself.
ih_env_value() {
  local file="$1" key="$2" line
  [ -r "$file" ] || return 1
  line=$(grep -E "^[[:space:]]*${key}=" "$file" | tail -n 1) || return 1
  [ -n "$line" ] || return 1
  line=${line#*=}
  line=${line%\"}; line=${line#\"}
  line=${line%\'}; line=${line#\'}
  printf '%s' "$line"
}

# ih_answers_set FILE KEY VALUE -- set KEY=VALUE in the install-answers file
# ($APP_HOME/.install-answers), replacing any earlier KEY= lines and keeping
# every other line: install.sh owns RAVEN_DOMAIN there, c4raven-updater's
# install-fedhub.sh the RAVEN_FEDHUB_* answers, and neither may wipe the
# other's. The file ends up mode 600 and root-owned (written with sudo
# install, as root when already root). Under IH_ROOT (the unit tests) it is
# written as the current user, without sudo. Returns non-zero when it could
# not be written (e.g. FILE's directory does not exist).
ih_answers_set() {
  local file="$1" key="$2" val="$3" tmp rc=0
  local -a su=()
  [ -z "${IH_ROOT:-}" ] && [ "$(id -u)" != 0 ] && su=(sudo)
  tmp=$(mktemp) || return 1
  {
    ${su[@]+"${su[@]}"} cat "$file" 2>/dev/null | grep -v "^${key}=" || true
    printf '%s=%s\n' "$key" "$val"
  } > "$tmp"
  ${su[@]+"${su[@]}"} install -m 600 "$tmp" "$file" || rc=$?
  rm -f "$tmp"
  return "$rc"
}

# ---------------------------------------------------------------------------
# Git checkouts
# ---------------------------------------------------------------------------

# ih_git_checkout_ok RUNNER DIR -- 0 if DIR is a git checkout with a HEAD.
# RUNNER runs one shell string as the owner of DIR (install.sh's
# run_as_app); a clone killed by a network drop leaves a directory with a
# .git that has no commits, which a plain `test -d` would happily accept.
ih_git_checkout_ok() {
  local runner="$1" dir="$2"
  "$runner" "git -C '$dir' rev-parse --verify --quiet HEAD >/dev/null"
}

# ih_clone_repo RUNNER URL DIR -- clone URL into DIR unless a usable
# checkout is already there (kept as-is: never pulled, never reset -- the
# updater owns updates). A broken partial clone is moved aside to
# DIR.broken.<epoch>, not deleted, and the clone retried with backoff.
ih_clone_repo() {
  local runner="$1" url="$2" dir="$3" aside
  if "$runner" "test -e '$dir'"; then
    if ih_git_checkout_ok "$runner" "$dir"; then
      return 0
    fi
    aside="$dir.broken.$(date +%s)"
    echo "$dir exists but is not a complete git checkout (an interrupted clone?);" >&2
    echo "moving it aside to $aside and cloning again." >&2
    "$runner" "mv '$dir' '$aside'" || return 1
  fi
  ih_retry "$runner" "rm -rf '$dir.partial' && git clone --quiet '$url' '$dir.partial' && mv '$dir.partial' '$dir'"
}

# ih_remote_tip URL BRANCH -> the commit URL's BRANCH is at, asked of URL
# itself (not of a checkout's remote, which its owner could point elsewhere).
ih_remote_tip() {
  local tip
  tip=$(GIT_TERMINAL_PROMPT=0 timeout 30 git ls-remote "$1" "refs/heads/$2" </dev/null 2>/dev/null | awk 'NR == 1 {print $1}') || tip=""
  [[ "$tip" =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]] || return 1
  printf '%s' "$tip"
}

# ih_verified_checkout_file APP_USER DIR TIP PATH OUT VERIFIER -- copy PATH
# from the git checkout DIR (owned by APP_USER) to OUT, for root to install
# where another account runs it, without trusting the checkout: PATH is read
# from DIR's HEAD commit, not its working tree, and only if that commit is
# TIP (ih_remote_tip, or a commit the package names) or one of its
# ancestors; VERIFIER (lib/git_verified_blob.py) checks every git object it
# reads against its id. Returns 1, saying why, when refused.
ih_verified_checkout_file() {
  local user=$1 dir=$2 tip=$3 path=$4 out=$5 verifier=$6 head
  head=$(sudo -u "$user" -H git -C "$dir" rev-parse --verify --quiet 'HEAD^{commit}' 2>/dev/null) || head=""
  if ! [[ "$tip" =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]]; then
    echo "No known-good commit to check $dir against; $path was not installed from it." >&2
    return 1
  fi
  if ! [[ "$head" =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]]; then
    echo "$dir has no readable HEAD commit; $path was not installed from it." >&2
    return 1
  fi
  python3 -I "$verifier" --tip "$tip" --commit "$head" --path "$path" --out "$out" -- \
    sudo -u "$user" -H git -C "$dir" cat-file --batch \
    || { echo "$dir's commit $head is not $tip or one of its ancestors, or its objects do not match; $path was not installed from it." >&2; return 1; }
}

# ih_wheel_file WHEEL PATH OUT -- copy PATH out of the wheel WHEEL (a file
# root owns, in the package's offline payload) to OUT, rather than from the
# venv it was installed into, which the app account can change.
ih_wheel_file() {
  python3 -I -c '
import sys, zipfile
whl, path, out = sys.argv[1:4]
with zipfile.ZipFile(whl) as z:
    data = z.read(path)
with open(out, "wb") as fh:
    fh.write(data)
' "$1" "$2" "$3" 2>/dev/null
}

# ---------------------------------------------------------------------------
# ih_python_ok PYTHON -- 0 if PYTHON (a name on PATH or a path) is in
# c4raven-server's range, python = ">=3.11.5, <3.15"; 1 if it is outside it;
# 2 if there is no such interpreter. IH_PYTHON_VERSION: what it reported.
# ---------------------------------------------------------------------------
IH_PYTHON_MIN=3.11.5
IH_PYTHON_VERSION=""
ih_python_ok() {
  IH_PYTHON_VERSION=""
  command -v "$1" >/dev/null 2>&1 || return 2
  IH_PYTHON_VERSION=$("$1" -c 'import sys; print("%d.%d.%d" % sys.version_info[:3])' 2>/dev/null) || return 1
  "$1" -c 'import sys; sys.exit(0 if (3, 11, 5) <= sys.version_info[:3] and sys.version_info[:2] < (3, 15) else 1)' 2>/dev/null
}

# ih_python_check PYTHON -- for install.sh and install-tak.sh, before anything
# is changed: returns 1 with an explanation when PYTHON is there but outside
# the backend's range (Ubuntu 22.04's 3.10, Debian 12's 3.11.2). A missing
# PYTHON passes: the package step installs it (python3.12 on EL9).
ih_python_check() {
  local rc=0
  ih_python_ok "$1" || rc=$?
  [ "$rc" = 1 ] || return 0
  echo "The Raven backend needs Python $IH_PYTHON_MIN or newer (below 3.15), and this system's $1 is ${IH_PYTHON_VERSION:-unreadable}." >&2
  echo "Ubuntu 22.04 (3.10) and Debian 12 (3.11.2) are too old; install on Ubuntu 24.04, 25.10 or 26.04, or Rocky/Alma/RHEL 9. Nothing was changed." >&2
  return 1
}

# ---------------------------------------------------------------------------
# ih_poetry_install RUN PYTHON REQS
#
# Installs Poetry for the app user where install.python-poetry.org used to
# put it (a venv in ~/.local/share/pypoetry/venv, ~/.local/bin/poetry linked
# to it), but from REQS, lib/poetry-requirements.txt: Poetry and every
# package it needs at one version each, with the sha256 of every wheel
# allowed. pip runs with --require-hashes --only-binary=:all: --no-deps, so a
# file that is not listed, or whose hash differs, is refused and nothing is
# built from source. Nothing is piped into a shell.
#
#   RUN     runs one shell string as the app user (run_as_app); stdin passes
#   PYTHON  the interpreter for Poetry's venv (name or path)
#   REQS    the requirements file (any path: it is copied to the app user's
#           ~/.local/share/pypoetry/requirements.txt, since an installer's
#           temp directory is not readable by that user)
#
# Safe to re-run: the venv is rebuilt from scratch each time. Callers only
# call it when ~/.local/bin/poetry is missing, so an existing Poetry stays.
# ---------------------------------------------------------------------------
ih_poetry_install() {
  local run=$1 py=$2 reqs=$3
  if [ ! -s "$reqs" ] || ! grep -q -- '--hash=sha256:' "$reqs"; then
    echo "Poetry's pinned requirements ($reqs) are missing or have no hashes; not installing Poetry." >&2
    return 1
  fi
  "$run" "cd ~ && mkdir -p .local/share/pypoetry .local/bin && cat > .local/share/pypoetry/requirements.txt" < "$reqs" || return 1
  "$run" "set -e; cd ~; d=\$HOME/.local/share/pypoetry; rm -rf \"\$d/venv\"
    '$py' -m venv \"\$d/venv\"
    \"\$d/venv/bin/python\" -m pip install --quiet --disable-pip-version-check --no-cache-dir \\
      --require-hashes --only-binary=:all: --no-deps -r \"\$d/requirements.txt\"
    \"\$d/venv/bin/poetry\" --version >/dev/null
    ln -sfn \"\$d/venv/bin/poetry\" \$HOME/.local/bin/poetry" </dev/null
}

# ---------------------------------------------------------------------------
# Service log files
# ---------------------------------------------------------------------------

# ih_own_logs LOG_DIR APP_USER -- make sure raven.log exists and every log in
# LOG_DIR belongs to APP_USER. The units append their stdout/stderr there
# (StandardOutput=append:), and systemd -- PID 1, i.e. root -- creates a
# missing file itself, root-owned. Since 2.3.0 the server's error-log API
# reads these files as the app user, and skips any it cannot read. Run
# before the services are (re)started. Needs root or sudo.
ih_own_logs() {
  local dir="$1" user="$2" s=""
  [ "$(id -u)" -eq 0 ] || s=sudo
  $s install -d -o "$user" -g "$user" -m 750 "$dir" || return 1
  if ! $s test -e "$dir/raven.log"; then
    $s install -o "$user" -g "$user" -m 640 /dev/null "$dir/raven.log" || return 1
  fi
  $s find "$dir" -maxdepth 1 -type f -name '*.log*' ! -user "$user" \
    -exec chown "$user:$user" {} + || return 1
}

# ---------------------------------------------------------------------------
# First administrator
# ---------------------------------------------------------------------------

# ih_first_login "SEED_ADMIN_OUTPUT" -- the line seed_admin.py prints with the
# account to sign in with first (empty when there is none), to repeat it at
# the end of an install. Never fails.
ih_first_login() {
  printf '%s\n' "$1" | sed -n '/^First login:/p' | tail -n 1
}

# ih_sign_in_block "FIRST_LOGIN_LINE" -- the end-of-install sign-in, laid out
# so it can't be missed: "Sign in with:", then the username and the password
# on lines of their own. A line it can't read is printed as it is; an empty
# one prints nothing. Never fails.
ih_sign_in_block() {
  local u p
  [ -n "$1" ] || return 0
  u=$(printf '%s\n' "$1" | sed -n "s/^First login: username '\([^']*\)'.*/\1/p")
  p=$(printf '%s\n' "$1" | sed -n "s/.*password '\([^']*\)'.*/\1/p")
  if [ -z "$u" ] || [ -z "$p" ]; then printf '%s\n' "$1"; return 0; fi
  printf 'Sign in with:\n  Username: %s\n  Password: %s   (you set your own at the first sign-in)\n' "$u" "$p"
}

# ih_default_login_hint -- what to sign in with on a new install, for when
# seed_admin.py could not confirm it (the server still creates the account
# itself on first start). Never fails.
ih_default_login_hint() {
  echo "On a new install, sign in with username 'Admin' and password 'password'; you then set your own."
}

# ---------------------------------------------------------------------------
# Migrations
# ---------------------------------------------------------------------------

# ih_heads_match "DB_VERSIONS" "CODE_HEADS" -- both whitespace-separated
# alembic revision ids. 0 when they are the same non-empty set (the DB is
# at head), 1 otherwise. Order and duplicates do not matter.
ih_heads_match() {
  local a b
  a=$(printf '%s\n' "$1" | tr -s ' \t' '\n\n' | sed '/^$/d' | sort -u)
  b=$(printf '%s\n' "$2" | tr -s ' \t' '\n\n' | sed '/^$/d' | sort -u)
  [ -n "$a" ] && [ "$a" = "$b" ]
}

# ih_heads_py -- prints a Python program that prints the alembic head(s) of
# the raven package it is run with (space-separated). Pipe it into the
# backend's own interpreter, as the app user:
#     ih_heads_py | run_as_app "cd .../c4raven-server && .venv/bin/python -"
# It finds raven/migrations from the installed package (the same directory
# init_extensions() upgrades from), so it works for the Poetry checkout and
# the offline .deb's plain venv alike, and it never loads env.py or the app.
ih_heads_py() {
  cat <<'PYEOF'
import os
import raven
from alembic.config import Config
from alembic.script import ScriptDirectory
cfg = Config()
cfg.set_main_option("script_location", os.path.join(os.path.dirname(os.path.realpath(raven.__file__)), "migrations"))
print(" ".join(ScriptDirectory.from_config(cfg).get_heads()))
PYEOF
}

# ---------------------------------------------------------------------------
# What to do when an install stops
# ---------------------------------------------------------------------------

# ih_create_db_sql DB TEMPLATE1_ENCODING [LOCALE] -- the CREATE DATABASE
# statement. A PostgreSQL cluster made without a UTF-8 locale (a Proxmox
# container or Docker image with no LANG set) is SQL_ASCII, and psycopg then
# returns text as bytes: the server can't even read PostgreSQL's version
# ("cannot use a string pattern on a bytes-like object"). So the database is
# always UTF8: from template1 when that already is, otherwise from template0
# with LOCALE (default C.UTF-8; callers fall back to C, valid with any
# encoding, if the OS lacks C.UTF-8).
ih_create_db_sql() {
  local db="$1" enc="$2" loc="${3:-C.UTF-8}"
  if [ "$enc" = UTF8 ]; then
    printf 'CREATE DATABASE %s;' "$db"
  else
    printf "CREATE DATABASE %s ENCODING 'UTF8' LC_COLLATE '%s' LC_CTYPE '%s' TEMPLATE template0;" "$db" "$loc" "$loc"
  fi
}

# ih_ensure_db PSQL DB -- make sure database DB exists and is UTF8. PSQL is a
# function or command that runs psql as the PostgreSQL superuser with the
# arguments it is given. A missing database is created (ih_create_db_sql). An
# existing one that isn't UTF8 (left by an earlier attempt on a cluster with
# no UTF-8 locale) is dropped and recreated while it is still empty -- the
# migrations can never have run against it -- and refused, with a message,
# when it holds data. Returns non-zero on any failure.
ih_ensure_db() {
  local psql="$1" db="$2" exists enc tables tenc
  exists=$("$psql" -XtAc "SELECT 1 FROM pg_database WHERE datname='$db'") || return 1
  if [ "$exists" = 1 ]; then
    enc=$("$psql" -XtAc "SELECT pg_encoding_to_char(encoding) FROM pg_database WHERE datname='$db'") || return 1
    if [ "$enc" != UTF8 ]; then
      tables=$("$psql" -d "$db" -XtAc "SELECT count(*) FROM pg_tables WHERE schemaname='public' AND tablename <> 'spatial_ref_sys'") || tables=""
      if [ "$tables" = 0 ]; then
        echo "Database '$db' is $enc, not UTF8, and still empty; recreating it as UTF8."
        # WITH (FORCE) needs PostgreSQL 13+; older servers get the plain form.
        "$psql" -c "DROP DATABASE $db WITH (FORCE);" 2>/dev/null \
          || "$psql" -c "DROP DATABASE $db;" || return 1
        exists=""
      else
        echo "Database '$db' is $enc, not UTF8, and already holds data. Raven needs UTF8: dump it, recreate it as UTF8, restore it, then run this again." >&2
        return 1
      fi
    fi
  fi
  if [ "$exists" != 1 ]; then
    tenc=$("$psql" -XtAc "SELECT pg_encoding_to_char(encoding) FROM pg_database WHERE datname='template1'") || return 1
    "$psql" -c "$(ih_create_db_sql "$db" "$tenc")" \
      || "$psql" -c "$(ih_create_db_sql "$db" "$tenc" C)"
  fi
}

# ih_print_recovery RERUN_HINT -- RERUN_HINT is the command that resumes
# this install path (install.sh: the curl|bash line; .deb: dpkg --configure
# -a; RPM: c4raven-setup).
ih_print_recovery() {
  local rerun="$1"
  cat >&2 <<EOF

Everything done so far has been kept: the database and its users, the
certificate authority, config.yml and the source checkouts are kept on a
re-run (only a database that is still empty and not UTF8 is recreated). Fix the cause shown above, then resume with:

    $rerun

If the web UI comes up but nobody can log in, or raven.service is missing,
the updater's recovery tools diagnose and finish a half-done install:

    git clone https://github.com/C4-Raven/c4raven-updater.git
    cd c4raven-updater
    ./diagnose-login.sh      # says what is wrong
    ./finish-install.sh      # redoes the service setup steps

Backend log: ${APP_HOME:-/opt/raven}/data/logs/raven.log
EOF
}

# ---------------------------------------------------------------------------
# Federation Hub
# ---------------------------------------------------------------------------
# The Federation Hub installer itself is c4raven-updater's install-fedhub.sh
# (deb and Docker modes, MongoDB, certificates, systemd, firewall and the
# Raven wiring); install.sh only fetches it and runs it. Its contract:
#
#   install-fedhub.sh [--artifact PATH] [--host NAME] [--yes] [--check]
#   env: RAVEN_FEDHUB_ARTIFACT (legacy RAVEN_FEDHUB_DEB), RAVEN_DOMAIN,
#        RAVEN_USER, RAVEN_HOME, RAVEN_DATA_DIR, RAVEN_FEDHUB_SKIP=1
#   exit: 0 installed and wired, 2 skipped, anything else a failure
#
# Federation Hub is optional and licensed, so nothing here may fail the
# main install: every function returns its status instead of exiting.

# ih_fedhub_guide -- the "add it later" commands, shown whenever the step is
# skipped or fails. KEEP IN STEP with README.md's Federation Hub section.
ih_fedhub_guide() {
  cat <<'EOF'
To add Federation Hub later, log in as your normal sudo-capable user (not
root, not raven), put the TAK.gov download in ~/Downloads, then:

    git clone https://github.com/C4-Raven/c4raven-updater.git ~/c4raven-updater   # or: cd ~/c4raven-updater && git pull
    cd ~/c4raven-updater && ./install-fedhub.sh            # finds the file in ~/Downloads, or asks for its path
    ./install-fedhub.sh --artifact "/path/to/takserver-fed-hub_X_all.deb"   # or the Rocky .rpm, or the Docker .zip

No internet on this server (e.g. the offline .deb)? Skip the git clone:
copy a c4raven-updater checkout from a connected machine into
~/c4raven-updater, with the TAK.gov file (README.md, "Federation Hub").

c4raven-updater's ./update.sh and ./finish-install.sh also check for it and
offer to install it.
EOF
}

# ih_fedhub_skip_requested -- 0 if the environment says "no Federation Hub"
# without asking: RAVEN_FEDHUB_SKIP=1, or the legacy unattended answer
# RAVEN_FEDHUB_DEB= (set but empty) with no RAVEN_FEDHUB_ARTIFACT, or
# RAVEN_FEDHUB_ARTIFACT= (set but empty).
ih_fedhub_skip_requested() {
  [ "${RAVEN_FEDHUB_SKIP:-}" = 1 ] && return 0
  if [ -n "${RAVEN_FEDHUB_ARTIFACT+x}" ]; then
    [ -z "$RAVEN_FEDHUB_ARTIFACT" ]
    return
  fi
  [ -n "${RAVEN_FEDHUB_DEB+x}" ] && [ -z "$RAVEN_FEDHUB_DEB" ]
}

# _ih_git ARGS... -- git that gives up instead of hanging on a server with no
# (or a black-holed) route to GitHub: no credential prompt, abort a transfer
# slower than 1 KB/s for 20s, and -- where coreutils' timeout exists -- a hard
# cap of $IH_GIT_TIMEOUT seconds (default 60) on the whole command, which
# also covers DNS and the TCP connect.
_ih_git() {
  local -a cap=()
  command -v timeout >/dev/null 2>&1 && cap=(timeout "${IH_GIT_TIMEOUT:-60}")
  GIT_TERMINAL_PROMPT=0 ${cap[@]+"${cap[@]}"} \
    git -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=20 "$@"
}

# _ih_shallow_clone URL DIR -- one clone attempt into DIR.partial, renamed to
# DIR only once complete (so a dropped connection never leaves a DIR that
# looks usable).
_ih_shallow_clone() {
  rm -rf "$2.partial" &&
    _ih_git clone --quiet --depth 1 "$1" "$2.partial" &&
    mv "$2.partial" "$2"
}

# ih_updater_checkout DIR -- make DIR an up-to-date c4raven-updater checkout
# (URL: $UPDATER_REPO, default the GitHub repo). Never discards anything in
# an existing checkout: it is fast-forwarded if possible, and if not (no
# network, local changes, diverged, owned by another user) it is used as it
# is, with a visible warning -- or, when it does not even have
# install-fedhub.sh, an error naming the fix. Returns 0 when DIR now holds
# install-fedhub.sh, non-zero otherwise (having said why).
ih_updater_checkout() {
  local dir="$1" url="${UPDATER_REPO:-https://github.com/C4-Raven/c4raven-updater.git}"
  local err behind="" aside
  if [ -d "$dir/.git" ]; then
    if err=$(_ih_git -C "$dir" pull --ff-only --quiet 2>&1); then
      [ -f "$dir/install-fedhub.sh" ] && return 0
      echo "${RED:-}$dir is up to date with its remote but has no install-fedhub.sh -- it is not a c4raven-updater checkout (or tracks an old branch).${NC:-}" >&2
    else
      # A pull that fetched but could not fast-forward leaves @{u} current.
      behind=$(git -C "$dir" rev-list --count 'HEAD..@{u}' 2>/dev/null || true)
      [ "$behind" = 0 ] && behind=""
      if [ -f "$dir/install-fedhub.sh" ]; then
        echo "${YELLOW:-}WARNING: could not update $dir${behind:+ (it is $behind commit(s) behind its remote)}; using the copy that is there, which may be out of date.${NC:-}"
        echo "  git said: $(printf '%s\n' "$err" | sed '/^[[:space:]]*$/d' | tail -n 2 | tr '\n' ' ')"
        echo "  To update it yourself later: cd $dir && git status && git pull --ff-only"
        return 0
      fi
      echo "${RED:-}Could not update $dir, and the copy there has no install-fedhub.sh (an old or diverged c4raven-updater).${NC:-}" >&2
      echo "  git said: $(printf '%s\n' "$err" | sed '/^[[:space:]]*$/d' | tail -n 2 | tr '\n' ' ')" >&2
    fi
    aside="$dir.old.$(date +%s)"
    echo "  Fix: move it aside (nothing is deleted) and clone a fresh one, then run install-fedhub.sh:" >&2
    echo "    mv $dir $aside && git clone $url $dir" >&2
    return 1
  fi
  if [ -e "$dir" ]; then
    echo "${RED:-}$dir exists but is not a git checkout; not cloning over it.${NC:-}" >&2
    return 1
  fi
  if ! ih_retry -n 2 _ih_shallow_clone "$url" "$dir"; then
    echo "Could not download c4raven-updater ($url)." >&2
    return 1
  fi
}

# ih_fedhub_find_script UPDATER_DIR -- prints the install-fedhub.sh to use:
# the fresh checkout's, else an existing copy ($RAVEN_UPDATER_DIR, then
# ~/c4raven-updater -- the clone the README's backup guide makes, and what an
# offline or air-gapped site carries over by hand). Non-zero if none.
ih_fedhub_find_script() {
  local d
  for d in "$1" "${RAVEN_UPDATER_DIR:-}" "${HOME:-}/c4raven-updater"; do
    [ -n "$d" ] || continue
    if [ -f "$d/install-fedhub.sh" ]; then
      printf '%s\n' "$d/install-fedhub.sh"
      return 0
    fi
  done
  return 1
}

# ih_fedhub_step APP_USER APP_HOME DATA_DIR DOMAIN UPDATER_DIR
#
# The whole optional Federation Hub step: honour an unattended skip, fetch
# c4raven-updater into UPDATER_DIR, run its install-fedhub.sh with the Raven
# layout in the environment, and say what happened. Run as the installing
# (sudo-capable) user, after the Raven services are up. Returns 0 installed,
# 2 skipped, 1 failed (including "could not get the installer"); never exits,
# and is safe to call as `ih_fedhub_step ... || rc=$?` under set -e.
#
# The domain goes in as RAVEN_DOMAIN only, never --host: install-fedhub.sh
# prefers the host it remembered (RAVEN_FEDHUB_HOST in .install-answers) over
# RAVEN_DOMAIN and treats --host as "change the hub's host", so a re-run of
# install.sh never re-certifies a hub that was set up under another name.
#
# Ctrl-C while it runs (at one of its prompts, say) ends only this step,
# reported as skipped (2): install.sh carries on with the admin account and
# the health check. The caller's INT trap is put back afterwards.
#
# The script prompts (the artifact path, confirmations), so its stdin is the
# terminal when there is one. Never the inherited stdin: under `curl | bash`
# that is the rest of install.sh itself, which the child would swallow. No
# terminal -> /dev/null, and install-fedhub.sh skips non-interactively.
# IH_ROOT re-roots /dev/tty for the unit tests.
ih_fedhub_step() {
  local app_user="$1" app_home="$2" data_dir="$3" domain="$4" updater_dir="$5"
  local artifact="${RAVEN_FEDHUB_ARTIFACT:-${RAVEN_FEDHUB_DEB:-}}"
  local tty="${IH_ROOT:-}/dev/tty" script rc=0 old_int
  local -a cmd

  if ih_fedhub_skip_requested; then
    echo "Federation Hub skipped (RAVEN_FEDHUB_SKIP=1, or RAVEN_FEDHUB_DEB/RAVEN_FEDHUB_ARTIFACT set to empty)."
    ih_fedhub_guide
    return 2
  fi

  echo "Federation Hub is optional and needs a licensed download from TAK.gov,"
  echo "which this installer cannot fetch for you: takserver-fed-hub_<version>_all.deb"
  echo "(Debian/Ubuntu), takserver-fed-hub-<version>.noarch.rpm (Rocky/RHEL 9) or the"
  echo "Federation Hub Docker release .zip (either). Put it in ~/Downloads and it is picked up; otherwise"
  echo "you are asked for its path, and Enter skips it."

  # On failure it has said why; an existing copy may still be found below.
  ih_updater_checkout "$updater_dir" || true
  if ! script=$(ih_fedhub_find_script "$updater_dir"); then
    echo "${RED:-}Federation Hub was not installed: c4raven-updater's install-fedhub.sh is not available. The rest of the install is unaffected.${NC:-}"
    ih_fedhub_guide
    return 1
  fi

  cmd=(env "RAVEN_USER=$app_user" "RAVEN_HOME=$app_home" "RAVEN_DATA_DIR=$data_dir"
       "RAVEN_DOMAIN=$domain" bash ./install-fedhub.sh)
  [ -n "$artifact" ] && cmd+=(--artifact "$artifact")

  # Ctrl-C reaches the whole foreground process group. With INT trapped
  # here, this shell only notes it (once the child has exited) instead of
  # dying; the subshell below starts with INT back at its default (a
  # subshell resets trapped signals), so the child is interrupted as usual.
  # Not `trap '' INT`: an ignored signal is inherited, and Ctrl-C would then
  # not stop install-fedhub.sh at all.
  old_int=$(trap -p INT)
  _IH_FEDHUB_INT=0
  trap '_IH_FEDHUB_INT=1' INT
  # From its own checkout: install.sh's cwd is its private 0700 temp
  # directory, where anything the script runs as another user (sudo -u
  # raven) could not even start.
  if (: < "$tty") 2>/dev/null; then
    (cd "$(dirname "$script")" && "${cmd[@]}") < "$tty" || rc=$?
  else
    (cd "$(dirname "$script")" && "${cmd[@]}") < /dev/null || rc=$?
  fi
  if [ -n "$old_int" ]; then eval "$old_int"; else trap - INT; fi
  if [ "$_IH_FEDHUB_INT" = 1 ] || [ "$rc" = 130 ]; then
    echo
    echo "${YELLOW:-}Federation Hub step interrupted (Ctrl-C); treating it as skipped. The rest of the install continues.${NC:-}"
    rc=2
  fi

  case "$rc" in
    0)
      echo "${GREEN:-}Federation Hub installed and connected to Raven.${NC:-}"
      return 0 ;;
    2)
      echo "Federation Hub skipped."
      ih_fedhub_guide
      return 2 ;;
    *)
      echo "${RED:-}Federation Hub setup failed (install-fedhub.sh exit $rc). The rest of the install is unaffected; fix the cause shown above and run it again.${NC:-}"
      ih_fedhub_guide
      return 1 ;;
  esac
}

# ---------------------------------------------------------------------------
# Steps shared by the TAK Server mode installers (install-tak.sh, the
# c4raven-tak .deb, the RPM). install.sh and c4raven-server.postinst still
# have their own copies of the RabbitMQ and database steps.
# ---------------------------------------------------------------------------

# Run as root: directly when already root or under IH_ROOT (tests).
_ih_priv() {
  if [ -n "${IH_ROOT:-}" ] || [ "$(id -u)" -eq 0 ]; then
    "$@"
  else
    sudo "$@"
  fi
}

# ih_config_set CONFIG_YML KEY=VALUE... -- set keys in config.yml, keeping
# the rest. True/False (any case) become booleans, whole numbers integers,
# everything else a string. The file keeps its owner and mode (rewritten in
# place). Values travel in argv, as install.sh's own config.yml edits do.
ih_config_set() {
  local conf="$1"; shift
  [ $# -gt 0 ] || return 0
  _ih_priv "${PYTHON_BIN:-python3}" -I - "$conf" "$@" <<'PYEOF'
import re, sys, yaml
path, pairs = sys.argv[1], sys.argv[2:]
with open(path) as f:
    conf = yaml.safe_load(f) or {}
for pair in pairs:
    key, sep, val = pair.partition("=")
    if not sep or not key:
        sys.exit(f"ih_config_set: expected KEY=VALUE, got {pair!r}")
    if val.lower() in ("true", "false"):
        val = val.lower() == "true"
    elif re.fullmatch(r"-?[0-9]+", val):
        val = int(val)
    conf[key] = val
with open(path, "w") as f:
    yaml.safe_dump(conf, f)
PYEOF
}

# ih_db_password_works DB_USER PASSWORD [PORT] [DB] -- libpq can log in over
# TCP to 127.0.0.1 with it, exactly the way the app does. PORT defaults to
# IH_DB_PORT (5432), DB to IH_DB_TEST_DB (postgres).
ih_db_password_works() {
  [ -n "$2" ] && PGPASSWORD="$2" PGCONNECT_TIMEOUT=5 \
    psql -h 127.0.0.1 -p "${3:-${IH_DB_PORT:-5432}}" -U "$1" -d "${4:-${IH_DB_TEST_DB:-postgres}}" -XtAc 'SELECT 1' >/dev/null 2>&1
}

# ih_db_ensure_role PSQL ROLE [URI...] -- make sure login role ROLE exists
# with a password that works, and print that password. PSQL runs psql as the
# PostgreSQL superuser (ih_ensure_db's contract). An existing role keeps its
# password if one of the URIs (config.yml / .raven-secrets.env from an
# earlier run) logs in with it; otherwise it gets a fresh one (the role
# belongs to Raven alone; nothing else uses it). Hex passwords only: they go
# raw into a URI. Touches no other role or database.
ih_db_ensure_role() {
  local psql="$1" role="$2" exists pw="" u; shift 2
  exists=$("$psql" -XtAc "SELECT 1 FROM pg_roles WHERE rolname='$role'") || return 1
  if [ "$exists" = 1 ]; then
    for u in "$@"; do
      [ "$(ih_uri_user "$u" 2>/dev/null || true)" = "$role" ] || continue
      pw=$(ih_uri_password "$u" 2>/dev/null || true)
      if ih_db_password_works "$role" "$pw"; then
        echo "PostgreSQL role '$role' already exists; reusing its password from the previous install." >&2
        printf '%s' "$pw"
        return 0
      fi
    done
    echo "PostgreSQL role '$role' exists but no saved password works for it; setting a new one (database contents are untouched)." >&2
    pw=$(openssl rand -hex 16)
    "$psql" -qc "ALTER ROLE $role WITH LOGIN PASSWORD '$pw';" >/dev/null || return 1
  else
    pw=$(openssl rand -hex 16)
    "$psql" -qc "CREATE ROLE $role WITH LOGIN PASSWORD '$pw';" >/dev/null || return 1
  fi
  printf '%s' "$pw"
}

# ih_mediamtx_sha256 ARCH -- the pinned SHA-256 of the mediamtx release
# tarball (MEDIAMTX_VERSION 1.13.0) for ARCH; empty for an arch with none.
# KEEP IN STEP with install.sh and build-offline.sh.
ih_mediamtx_sha256() {
  case "$1" in
    amd64) echo a5d54f97265f2caf5822877b31f5ea86afedf17f489566dab5a8dd6c43f5acda ;;
    arm64) echo c8d62a28bb0a9a94b41e1e6df930c02b24c57f0f0c0005ef841e84071058cf22 ;;
    armv7) echo 9e06c4b9c0f58c56670fe98846bbdb1b72e0cafae721c3afeeb073ca6b21386b ;;
    *)     echo "" ;;
  esac
}

# ih_mediamtx_fill MEDIAMTX_YML DATA_DIR CERT KEY PUBLIC_HOST CONFIG_YML --
# fill mediamtx.yml's placeholders: data folder, TLS pair, the public host
# for WebRTC ICE candidates and the webhook token from config.yml (filled
# now, so the first Raven start does not rewrite the file under a running
# mediamtx). A file filled in earlier has no placeholders left: no-op.
ih_mediamtx_fill() {
  local yml="$1" data="$2" cert="$3" key="$4" host="$5" conf="$6" token
  _ih_priv sed -i \
    -e "s~RAVEN_DATA_PLACEHOLDER~$data~g" \
    -e "s~SERVER_CERT_FILE~$cert~g" \
    -e "s~SERVER_KEY_FILE~$key~g" \
    -e "s~^webrtcAdditionalHosts: \[\]~webrtcAdditionalHosts: [$host]~" \
    "$yml" || return 1
  token=$(_ih_priv sed -n "s/^RAVEN_MEDIAMTX_TOKEN: *//p" "$conf" 2>/dev/null | tr -d "'\"")
  if [ -n "$token" ]; then
    _ih_priv sed -i "s~MTX_TOKEN~$token~g" "$yml"
  fi
}

# ih_rabbitmq_setup RABBITMQ_CONF -- RabbitMQ the way install.sh sets it up:
# drop stale plugin-dir lines from rabbitmq-env.conf, enable
# rabbitmq_auth_backend_http (--offline, before the config mentions it),
# switch off rabbitmq_mqtt (ih_rabbitmq_drop_mqtt), install RABBITMQ_CONF, re-permit transient non-exclusive queues on 4.x.
# Does not restart the broker. Returns non-zero (with diagnostics) on failure.
# The same steps as install.sh's "Configuring RabbitMQ" section.
ih_rabbit_pkg_version() {
  if command -v dpkg-query >/dev/null 2>&1 && dpkg-query -W rabbitmq-server >/dev/null 2>&1; then
    dpkg-query -W -f='${Version}' rabbitmq-server 2>/dev/null || true
  else
    rpm -q --qf '%{VERSION}' rabbitmq-server 2>/dev/null || true
  fi
}
ih_rabbit_plugins_dir() {
  local v d
  v=$(ih_rabbit_pkg_version); v=${v#*:}; v=${v%%-*}; v=${v%%~*}
  # shellcheck disable=SC2045,SC2012
  for d in "/usr/lib/rabbitmq/lib/rabbitmq_server-$v/plugins" \
           $(ls -d /usr/lib/rabbitmq/lib/rabbitmq_server-*/plugins 2>/dev/null | sort -rV); do
    if compgen -G "$d/rabbitmq_auth_backend_http-*" >/dev/null; then
      printf '%s' "$d"; return 0
    fi
  done
  return 0
}

# ih_rabbitmq_drop_mqtt [PLUGINS_DIR] -- switch off the rabbitmq_mqtt plugin
# an install before 2.5.29 enabled for Meshtastic (--offline: takes effect at
# the broker's next start). Run it before the new rabbitmq.conf goes in: that
# no longer pins the MQTT listener to 127.0.0.1, so a plugin left on would
# listen on every interface (1883, no TLS). Plugins that need it
# (rabbitmq_web_mqtt) go off with it; nothing in Raven uses them. No-op when
# it is not enabled.
ih_rabbitmq_drop_mqtt() {
  local dir="${1:-}"
  _ih_priv grep -qsw rabbitmq_mqtt "${IH_ROOT:-}/etc/rabbitmq/enabled_plugins" || return 0
  _ih_priv env ${dir:+RABBITMQ_PLUGINS_DIR="$dir"} rabbitmq-plugins disable --offline rabbitmq_mqtt || {
    echo "rabbitmq-plugins could not switch off rabbitmq_mqtt (output above)." >&2
    return 1
  }
  echo "Switched off RabbitMQ's MQTT plugin (Meshtastic is no longer part of Raven)."
}

# ih_meshtastic_off CONFIG_YML -- RAVEN_ENABLE_MESHTASTIC false in a config.yml
# an earlier install turned it on in. A config.yml without the key, or with it
# off, is left as it is (no rewrite).
ih_meshtastic_off() {
  local conf="$1"
  _ih_priv test -f "$conf" || return 0
  _ih_priv grep -qsiE '^RAVEN_ENABLE_MESHTASTIC:[[:space:]]*(true|yes|on|1)[[:space:]]*$' "$conf" || return 0
  ih_config_set "$conf" RAVEN_ENABLE_MESHTASTIC=False || return 1
  echo "Meshtastic radio integration switched off in $conf (removed in 2.5.29)."
}

# ih_nginx_drop_mqtt_stream STREAMS_DIR [STREAMS_ENABLED_DIR [BACKUP_DIR]] --
# remove the MQTTS front end (8883 -> 127.0.0.1:1883) an install before 2.5.29
# put in STREAMS_DIR as "rabbitmq" (Debian) or "rabbitmq.conf" (EL), and its
# link in STREAMS_ENABLED_DIR. A file that does not proxy to 127.0.0.1:1883 is
# not Raven's and stays. With BACKUP_DIR, the file is copied there first. The
# caller tests and reloads nginx.
ih_nginx_drop_mqtt_stream() {
  local dir="$1" en="${2:-}" bdir="${3:-}" f
  for f in "$dir/rabbitmq" "$dir/rabbitmq.conf"; do
    _ih_priv test -f "$f" || continue
    _ih_priv grep -qs 'proxy_pass[[:space:]]*127\.0\.0\.1:1883' "$f" || continue
    if [ -n "$bdir" ]; then
      _ih_priv mkdir -p "$bdir" && _ih_priv cp -a "$f" "$bdir/" || return 1
    fi
    if [ -n "$en" ]; then _ih_priv rm -f "$en/$(basename "$f")"; fi
    _ih_priv rm -f "$f"
    echo "Removed the nginx MQTTS stream $f (port 8883; Meshtastic is no longer part of Raven)."
  done
  # A link left pointing at nothing would stop nginx loading its config.
  if [ -n "$en" ] && _ih_priv test -L "$en/rabbitmq" && ! _ih_priv test -e "$en/rabbitmq"; then
    _ih_priv rm -f "$en/rabbitmq"
  fi
  return 0
}

# ih_meshtastic_retire CONFIG_YML -- what an update (update.sh, which does not
# re-run the installer) does to an install from before 2.5.29:
#   * RAVEN_ENABLE_MESHTASTIC false in CONFIG_YML (ih_meshtastic_off)
#   * the rabbitmq_mqtt plugin off and the mqtt.* lines out of rabbitmq.conf,
#     together: RabbitMQ will not start on mqtt.* settings without the plugin,
#     and the plugin without them would listen on every interface. Switched
#     off in the running broker (no restart), --offline when it is down; on
#     failure rabbitmq.conf is put back.
#   * the nginx MQTTS stream on 8883 removed (backup in
#     /etc/nginx/raven-backups/<time>/), nginx -t, reload; put back if nginx
#     rejects the result
#   * 8883/tcp closed if Raven opened it (firewall_close_retired, when
#     lib/distro.sh is loaded)
# Each step does nothing when its item is already gone. Returns non-zero if a
# step failed (after the others ran).
ih_meshtastic_retire() {
  local conf="$1" rc=0 rconf="${IH_ROOT:-}/etc/rabbitmq/rabbitmq.conf" bak="" dir ts bdir f had="" gone conf_ok
  ts=$(date +%Y%m%d-%H%M%S)
  ih_meshtastic_off "$conf" || rc=1
  if _ih_priv grep -qsw rabbitmq_mqtt "${IH_ROOT:-}/etc/rabbitmq/enabled_plugins"; then
    conf_ok=1
    if _ih_priv grep -qsE '^[[:space:]]*mqtt\.' "$rconf"; then
      bak="$rconf.bak-$ts"
      if ! { _ih_priv cp -a "$rconf" "$bak" && _ih_priv sed -i '/^[[:space:]]*mqtt\./d' "$rconf"; }; then
        _ih_priv cp -a "$bak" "$rconf" 2>/dev/null || true
        echo "Could not edit $rconf; RabbitMQ's MQTT plugin left on." >&2
        bak=""; conf_ok=0; rc=1
      fi
    fi
    if [ "$conf_ok" = 1 ]; then
      dir=$(ih_rabbit_plugins_dir)
      if _ih_priv env ${dir:+RABBITMQ_PLUGINS_DIR="$dir"} rabbitmq-plugins disable rabbitmq_mqtt >/dev/null 2>&1 \
         || _ih_priv env ${dir:+RABBITMQ_PLUGINS_DIR="$dir"} rabbitmq-plugins disable --offline rabbitmq_mqtt; then
        echo "Switched off RabbitMQ's MQTT plugin (Meshtastic is no longer part of Raven)."
      else
        if [ -n "$bak" ]; then _ih_priv cp -a "$bak" "$rconf"; fi
        echo "rabbitmq-plugins could not switch off rabbitmq_mqtt (above); $rconf left as it was." >&2
        rc=1
      fi
    fi
  fi
  bdir="${IH_ROOT:-}/etc/nginx/raven-backups/$ts"
  for f in "${IH_ROOT:-}/etc/nginx/streams-available/rabbitmq" "${IH_ROOT:-}/etc/nginx/stream.d/rabbitmq.conf"; do
    _ih_priv test -f "$f" && had="$had $f"
  done
  ih_nginx_drop_mqtt_stream "${IH_ROOT:-}/etc/nginx/streams-available" "${IH_ROOT:-}/etc/nginx/streams-enabled" "$bdir" || rc=1
  ih_nginx_drop_mqtt_stream "${IH_ROOT:-}/etc/nginx/stream.d" "" "$bdir" || rc=1
  gone=""
  for f in $had; do _ih_priv test -e "$f" || gone="$gone $f"; done
  if [ -n "$gone" ]; then
    if _ih_priv nginx -t >/dev/null 2>&1; then
      _ih_priv systemctl reload nginx 2>/dev/null || _ih_priv nginx -s reload 2>/dev/null || true
    else
      _ih_priv nginx -t || true
      for f in $gone; do
        _ih_priv cp -a "$bdir/$(basename "$f")" "$f" || true
        case "$f" in */streams-available/*)
          _ih_priv ln -sf "$f" "${IH_ROOT:-}/etc/nginx/streams-enabled/$(basename "$f")" || true ;;
        esac
      done
      echo "nginx rejected its configuration without the MQTTS stream (above), so it was put back (copy in $bdir)." >&2
      rc=1
    fi
  fi
  if declare -F firewall_close_retired >/dev/null; then firewall_close_retired 8883/tcp || rc=1; fi
  return "$rc"
}

ih_rabbitmq_setup() {
  local conf="$1" envf=/etc/rabbitmq/rabbitmq-env.conf new dropped=0 line val drop p dir major
  local -a parts
  ih_ensure_hostname_resolves || true
  if _ih_priv test -f "$envf"; then
    new=$(mktemp)
    while IFS= read -r line || [ -n "$line" ]; do
      if [[ "$line" =~ ^[[:space:]]*(export[[:space:]]+)?(RABBITMQ_)?PLUGINS_DIR=(.*)$ ]]; then
        val=${BASH_REMATCH[3]}; val=${val//\"/}; val=${val//\'/}
        drop=1
        case "$val" in
          */usr/lib/rabbitmq/lib/rabbitmq_server-*) ;;
          *) IFS=: read -ra parts <<< "$val"
             for p in "${parts[@]}"; do if [ -n "$p" ] && [ -d "$p" ]; then drop=0; fi; done ;;
        esac
        if [ "$drop" = 1 ]; then
          echo "dropping from $envf: $line"
          dropped=1
          continue
        fi
      fi
      printf '%s\n' "$line" >> "$new"
    done < <(_ih_priv cat "$envf")
    if [ "$dropped" = 1 ]; then
      _ih_priv cp -p "$envf" "$envf.bak-$(date +%Y%m%d%H%M%S)"
      _ih_priv cp "$new" "$envf"
    fi
    rm -f "$new"
  fi
  unset PLUGINS_DIR RABBITMQ_PLUGINS_DIR
  dir=$(ih_rabbit_plugins_dir)
  if [ -z "$dir" ]; then
    echo "RabbitMQ's plugin files are missing: no /usr/lib/rabbitmq/lib/rabbitmq_server-*/plugins holds rabbitmq_auth_backend_http. Reinstall rabbitmq-server and re-run." >&2
    return 1
  fi
  _ih_priv env RABBITMQ_PLUGINS_DIR="$dir" rabbitmq-plugins enable --offline rabbitmq_auth_backend_http || {
    echo "rabbitmq-plugins could not enable rabbitmq_auth_backend_http (output above)." >&2
    return 1
  }
  ih_rabbitmq_drop_mqtt "$dir" || return 1
  _ih_priv install -D -m 644 "$conf" /etc/rabbitmq/rabbitmq.conf || return 1
  major=$(ih_rabbit_pkg_version); major=${major#*:}; major=${major%%.*}
  case "$major" in ''|*[!0-9]*) major=0 ;; esac
  if [ "$major" -ge 4 ]; then
    echo "deprecated_features.permit.transient_nonexcl_queues = true" | _ih_priv tee -a /etc/rabbitmq/rabbitmq.conf >/dev/null
  fi
}

# ih_count_install FIRST REPO_RAW -- count a finished one-line install in the
# setup repo's release downloads (the "downloads" badge in the README): it
# downloads one small file from the latest release and throws it away. Only
# when FIRST is 1 (a new server, not a re-run), REPO_RAW is GitHub's own copy
# of this repo (not a local checkout or a fork), and RAVEN_INSTALL_COUNT is not
# 0. Skipped on GitHub Actions. GitHub sees the server's address, as for every
# other download the installer makes. Never fails, gives up after 10 seconds.
IH_COUNT_URL="https://github.com/C4-Raven/c4raven-server-setup/releases/latest/download/online-install.txt"
ih_count_install() {
  [ "${1:-0}" = 1 ] || return 0
  [ "${2:-}" = "https://raw.githubusercontent.com/C4-Raven/c4raven-server-setup/master" ] || return 0
  [ "${RAVEN_INSTALL_COUNT:-1}" != 0 ] || return 0
  [ "${GITHUB_ACTIONS:-}" != true ] || return 0
  curl -fsL --max-time 10 -o /dev/null "$IH_COUNT_URL" >/dev/null 2>&1 || true
  return 0
}
