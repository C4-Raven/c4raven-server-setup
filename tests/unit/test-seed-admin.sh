#!/bin/bash
# seed_admin.py against a real c4raven-server, on a throwaway sqlite database.
#
#   RAVEN_TEST_PYTHON=/path/to/venv/bin/python \
#   RAVEN_TEST_SERVER=/path/to/c4raven-server tests/unit/run.sh seed-admin
#
# Skipped unless both are set: CI has no server checkout here. Run it with an
# older server checkout too; seed_admin.py must cope with either.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/lib/assert.sh
. "$HERE/../lib/assert.sh"
harness_paths

if [ -z "${RAVEN_TEST_PYTHON:-}" ] || [ -z "${RAVEN_TEST_SERVER:-}" ]; then
  t_skip_all "set RAVEN_TEST_PYTHON and RAVEN_TEST_SERVER to run it"
fi

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

cat > "$WORK/db.py" << 'PYEOF'
"""db.py add USER:PASSWORD:FORCED:ROLE... | db.py show"""
import sys

from raven.app import create_app

app = create_app(cli=True)

from flask_security import hash_password  # noqa: E402

from raven.extensions import db  # noqa: E402
from raven.models import import_all_models  # noqa: E402
from raven.models.user import User  # noqa: E402

import_all_models()
with app.app_context():
    db.create_all()
    datastore = app.security.datastore
    datastore.find_or_create_role("administrator")
    datastore.find_or_create_role("user")
    for spec in sys.argv[2:]:
        name, password, forced, role = spec.split(":")
        datastore.create_user(
            username=name, password=hash_password(password), roles=[role],
            force_password_change=forced == "forced",
        )
    db.session.commit()
    if sys.argv[1] == "show":
        for u in User.query.order_by(User.id):
            print(u.username, "active" if u.active else "off", "forced" if u.force_password_change else "free")
PYEOF

run() {  # run DB_NAME COMMAND... -- in that server's data folder
  local data="$WORK/$1"; shift
  mkdir -p "$data/logs" "$data/ca"
  [ -f "$data/config.yml" ] || printf '%s\n' "SECRET_KEY: test" "SECURITY_PASSWORD_SALT: '1234567890'" \
    "SQLALCHEMY_DATABASE_URI: sqlite:///$data/t.db" "RAVEN_DATA_FOLDER: $data" > "$data/config.yml"
  ( cd "$data" && PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$RAVEN_TEST_SERVER" RAVEN_DATA_FOLDER="$data" \
      "$RAVEN_TEST_PYTHON" "$@" 2>> "$data/stderr" )
}

check() {  # check DESC WANT_RC WANT_LOGIN WANT_USERS SEED_ARGS [USER_SPEC...]
  local desc=$1 rc=$2 login=$3 users=$4 args=$5 db out got=0; shift 5
  db=$(printf '%s' "$desc" | tr -c 'a-zA-Z0-9' _)
  run "$db" "$WORK/db.py" add "$@" > /dev/null
  # shellcheck disable=SC2086  # no argument at all when empty
  out=$(run "$db" "$REPO_DIR/seed_admin.py" $args) || got=$?
  t_eq "$got" "$rc" "$desc: exit code"
  t_eq "$(printf '%s\n' "$out" | sed -n "s/^First login: username '\([^']*\)'.*/\1/p")" "$login" "$desc: First login line"
  t_eq "$(run "$db" "$WORK/db.py" show | paste -sd, -)" "$users" "$desc: accounts"
}

echo "== seed_admin.py with $RAVEN_TEST_SERVER"
check "empty database" 0 Admin "Admin active forced" ""
check "new server" 0 Admin "Admin active forced" "" Admin:password:forced:administrator
check "older server" 0 administrator "administrator active forced" "" administrator:password:free:administrator
check "older server with users" 0 administrator "administrator active forced,bob active free" "" \
  administrator:password:free:administrator bob:bobs-own-pass:free:user
check "password changed" 3 "" "administrator active free" "" administrator:changed-it:free:administrator
check "somebody else's Admin" 3 "" "Admin active free,boss active free" "" \
  Admin:own-password:free:user boss:own-password:free:administrator
check "no Raven admin, empty database" 0 "" "Admin off forced" --disable-default
check "no Raven admin, new server" 0 "" "Admin off forced" --disable-default Admin:password:forced:administrator
check "no Raven admin, older server" 0 "" "administrator off forced" --disable-default administrator:password:free:administrator
check "no Raven admin, in use" 3 "" "administrator active free" --disable-default administrator:changed-it:free:administrator

t_summary
