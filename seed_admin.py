"""
Raven server -- first-admin check.

The server creates its own first administrator the first time it starts on
an empty database (see ensure_first_admin() in raven/app.py): username
`Admin`, password `password`, to be changed at the first sign-in. Only then:
from 2.5.25 a server that already has users never makes a default
administrator again, even when nobody has the administrator role any more
(and neither does this script, see below). Servers before v2.5.24 named
it `administrator`, and older ones did not force the password change. The
installers start the server before this script runs, because the database
tables are only created by the migrations the server itself applies on
startup -- so by the time this runs, that account normally already exists.

  * no users yet (server not started, or migrations ran without main()):
      create `Admin` / `password` with force_password_change=True
  * a first administrator (under either name) is still on the default
    password: make sure it must be changed at the first sign-in. The account
    keeps the name it has.
  * anything else (the default password was changed, real accounts exist):
      leave the database alone and exit 3

A server with users but no administrator (locked out): add one with the
server's own command, as the raven user, which prints a one-time password:
    cd <app home>/c4raven-server
    FLASK_APP=raven.app RAVEN_DATA_FOLDER=<app home>/data poetry run flask raven create-admin
(<app home> is /crw/raven, or /opt/raven for older installs and the
packages; c4raven-updater's diagnose-login.sh prints the exact command.)

force_password_change locks the account out of everything except changing
its own password until a real one is set.

Whenever somebody can sign in with the default password, the last line
printed is "First login: username '...', password '...' ...". The installers
repeat that line at their end, so it always names the account that exists.

The server also creates a disabled system account for Federation Hub
(RAVEN_FEDHUB_FEDERATE_USERNAME, `Server` by default) on every start. Nobody
logs in as it, so it does not count as a user here.

With --disable-default (TAK Server mode, when the installer was told not
to create a Raven admin account: TAK administrators sign in with their TAK
accounts instead) a default account that is the only user is switched off
(inactive, still holding its role so the server does not make a new one),
and an empty user table gets that same inactive account.

Exit codes: 0 done, 2 database tables not ready (server not up yet),
3 nothing to do.

Usage (from the server checkout, with the app's virtualenv):
    RAVEN_DATA_FOLDER=/opt/raven/data poetry run python seed_admin.py [--disable-default]
"""

import sys
import time

from raven.app import create_app

app = create_app(cli=True)

from flask_security import SQLAlchemyUserDatastore, hash_password, verify_password  # noqa: E402
from sqlalchemy.exc import OperationalError, ProgrammingError  # noqa: E402

from raven.extensions import db  # noqa: E402
from raven.models.role import Role  # noqa: E402
from raven.models.user import User  # noqa: E402

ADMIN_USERNAME = "Admin"
# Every name the server gives its first administrator: FIRST_ADMIN_USERNAMES in raven/app.py
DEFAULT_USERNAMES = (ADMIN_USERNAME, "administrator", "RavenAdmin")
ADMIN_PASSWORD = "password"
WAIT_SECONDS = 120
DISABLE_DEFAULT = "--disable-default" in sys.argv[1:]


def is_system_account(user):
    """The disabled Federation Hub account the server creates alongside ours."""
    return not user.active and user.username == app.config.get("RAVEN_FEDHUB_FEDERATE_USERNAME")


def wait_for_tables():
    """The migrations run inside the server on startup; poll until `user` exists."""
    deadline = time.monotonic() + WAIT_SECONDS
    while True:
        try:
            return [u for u in User.query.all() if not is_system_account(u)]
        except (ProgrammingError, OperationalError):
            db.session.rollback()
            if time.monotonic() > deadline:
                print(
                    f"Database tables still not present after {WAIT_SECONDS}s -- is the "
                    "raven service running? Re-run this script once it is."
                )
                sys.exit(2)
            time.sleep(2)


def first_login(username):
    print(
        f"First login: username '{username}', password '{ADMIN_PASSWORD}' -- you'll be required "
        "to set a real password immediately."
    )
    sys.exit(0)


with app.app_context():
    users = wait_for_tables()

    if not users:
        datastore = SQLAlchemyUserDatastore(db, User, Role, None)
        admin_role = datastore.find_role("administrator")
        if not admin_role:
            admin_role = datastore.create_role(name="administrator", permissions={"administrator"})
        datastore.create_user(
            username=ADMIN_USERNAME,
            email=None,
            password=hash_password(ADMIN_PASSWORD),
            active=not DISABLE_DEFAULT,
            roles=[admin_role],
            force_password_change=True,
        )
        db.session.commit()
        if DISABLE_DEFAULT:
            print(f"Created the default account '{ADMIN_USERNAME}' switched off; nobody can sign in with it.")
            sys.exit(0)
        print(f"Created admin account '{ADMIN_USERNAME}'.")
        first_login(ADMIN_USERNAME)

    defaults = [
        u
        for u in users
        if u.username in DEFAULT_USERNAMES
        and u.has_role("administrator")
        and u.password
        and verify_password(ADMIN_PASSWORD, u.password)
    ]
    for user in defaults:
        user.force_password_change = True
    if DISABLE_DEFAULT and len(users) == 1 and defaults and defaults[0].active:
        defaults[0].active = False
        db.session.commit()
        print(f"Switched off the default account '{defaults[0].username}' (password '{ADMIN_PASSWORD}').")
        sys.exit(0)
    db.session.commit()

    for user in defaults:
        if user.active:
            first_login(user.username)

    print(
        f"Nothing to do: {len(users)} account(s) already exist and nobody can sign in as an "
        "administrator with the default password -- leaving the database alone."
    )
    sys.exit(3)
