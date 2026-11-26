C4 Raven on TAK Server @VERSION@ -- offline install bundle for Ubuntu @SUITE@ (@ARCH@)
=====================================================================================

Everything needed to put the Raven web UI and Raven's extra functions on a
machine that already runs a TAK.gov TAK Server, with no internet access:

  repo/        c4raven-tak_@VERSION@_@ARCH@.deb plus every Ubuntu package it
               needs (RabbitMQ, nginx, ffmpeg, ...). No PostgreSQL: Raven
               keeps its own database in TAK Server's PostgreSQL.
  install.sh   installs from repo/ only
  MANIFEST     target architecture and exact backend / UI / mediamtx /
               plugin versions inside
  SHA256SUMS   checksums install.sh verifies before doing anything
  LICENSES/    licence (GPL-3.0), copyright notices and the licences of every
               bundled third-party package

TAK Server must be installed first (the takserver .deb, TAK in /opt/tak).
TAK Server itself is not changed: it is never restarted or reconfigured,
its database is never touched, and its users, groups, certificates and
policy stay TAK's. Raven listens on none of TAK's ports.

Check the copy first: SHA256SUMS next to this .tar (from the build machine)
covers it. In the directory holding both:

  sha256sum -c --ignore-missing SHA256SUMS

Install:

  tar -xf c4raven-tak-offline_@VERSION@_@SUITE@_@ARCH@.tar
  cd c4raven-tak-offline_@VERSION@_@SUITE@_@ARCH@
  sudo ./install.sh

The questions: the web UI port (blank: 443 if free, else 9443), a domain
name (leave it blank on an offline network), the web map, Meshtastic,
Cloudflare Turnstile (answer "no" offline), whether TAK accounts may sign
in, whether to create a Raven admin account, and TAK's CA password (blank
if it is the default, atakatak). Raven uses it to make its 'raven-admin'
client certificate with TAK's own makeCert.sh.

A Raven server (c4raven-server) already on this machine is converted in
place: its database and data are kept, eud_handler is switched off and TAK
Server serves the devices.

Web UI: https://<this machine's IP> (or :9443). With a Raven admin account,
the first login is username "administrator", password "password", and you
must set a real password straight away. TAK administrators can sign in with
their TAK accounts when TAK sign-in is on.

Removing it: sudo apt remove c4raven-tak. TAK Server is left as it is; the
removal prints how to revoke the raven-admin certificate in TAK.

This bundle only installs on @ARCH@ and only on Ubuntu @SUITE@; install.sh
checks both, and that TAK Server is here, before touching anything.

Upgrading: run install.sh from a newer bundle. Your config, certificates,
database and uploads are kept. Running the same bundle again reinstalls it,
which repairs a half-finished install.

Licence and source code: Raven is free software under the GNU GPL v3 or
later (LICENSES/LICENSE). The complete source code of the Raven backend,
web UI and installer in this bundle is included: after install it is in
/usr/share/c4raven-tak/offline/source/, and it is also inside
repo/c4raven-tak_@VERSION@_@ARCH@.deb. Copyright notices are in
LICENSES/NOTICE-*; bundled third-party packages keep their own licences,
listed with full text in LICENSES/THIRD-PARTY-*.txt.
