# shellcheck shell=bash
# Shared by the entrypoints of the c4raven-server and c4raven-tak images.

say() { printf 'c4raven: %s\n' "$*" >&2; }

as_user() {  # USER CMD...
  local user=$1; shift
  if [ "$(id -u)" -eq 0 ]; then
    setpriv --reuid="$user" --regid="$user" --init-groups -- "$@"
  else
    "$@"
  fi
}
as_raven() { as_user raven "$@"; }

wait_for() {  # DESC CMD... -- up to 10 minutes
  local desc=$1 i; shift
  for i in $(seq 1 300); do
    if "$@" >/dev/null 2>&1; then return 0; fi
    [ "$i" = 1 ] && say "waiting for $desc..."
    sleep 2
  done
  say "gave up waiting for $desc"
  return 1
}

raven_up() { curl -fsS -o /dev/null http://127.0.0.1:8081/api/health; }
