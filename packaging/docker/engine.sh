# shellcheck shell=bash
# Which container engine to use: sourced by the scripts in this folder.

# Prints docker or podman: the first that works here, or RAVEN_ENGINE.
container_engine() {
  local e
  for e in ${RAVEN_ENGINE:-docker podman}; do
    if command -v "$e" >/dev/null 2>&1 && "$e" info >/dev/null 2>&1; then
      echo "$e"; return 0
    fi
  done
  echo "error: no working container engine (tried: ${RAVEN_ENGINE:-docker podman}). Install podman or docker," >&2
  echo "or, if one is installed, run this as a user who may use it (sudo)." >&2
  return 1
}

# 0 when ENGINE is podman, also behind podman-docker's "docker" command.
engine_is_podman() { "$1" --version 2>/dev/null | grep -qi podman; }
