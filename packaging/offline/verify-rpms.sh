#!/bin/bash
# verify-rpms.sh REPO_DIR KEYS_DIR
#
# Check that every package in REPO_DIR is signed by one of the keys in KEYS_DIR
# (Rocky Linux, EPEL, RabbitMQ), in a throwaway keyring: nothing is added to the
# machine's own trusted keys. c4raven-server itself is not signed and is exempt;
# install.sh covers it with SHA256SUMS. Run by tools/build-offline-el9.sh on
# what it downloaded, and by install.sh again before it installs anything.
set -euo pipefail

REPO=$1
KEYS=$2
DB=$(mktemp -d)
trap 'rm -rf "$DB"' EXIT

for k in "$KEYS"/RPM-GPG-KEY-*; do
  rpmkeys --define "_dbpath $DB" --import "$k"
done

# One line per package: "<file>: digests signatures OK". An unsigned package
# says only "digests OK", so it is not enough to look for "OK".
OUT=$(find "$REPO" -maxdepth 1 -name '*.rpm' ! -name 'c4raven-server-*' -print0 | sort -z \
  | LC_ALL=C xargs -0 rpmkeys --define "_dbpath $DB" --checksig 2>/dev/null || true)
BAD=$(grep -v ': digests signatures OK$' <<< "$OUT" || true)
# One good line per package, or the check itself failed.
WANT=$(find "$REPO" -maxdepth 1 -name '*.rpm' ! -name 'c4raven-server-*' | wc -l)
GOOD=$(grep -c ': digests signatures OK$' <<< "$OUT" || true)
[ "$GOOD" = "$WANT" ] || BAD="${BAD:-only $GOOD of $WANT packages could be checked}"
if [ -n "$BAD" ]; then
  echo "These packages are not signed by a key in $KEYS:" >&2
  printf '%s\n' "$BAD" | sed 's/^/  /' >&2
  exit 1
fi
