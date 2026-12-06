C4 Raven server @VERSION@ -- offline install bundle for Ubuntu @SUITE@ (@ARCH@)
=====================================================================

Everything needed to install the server on a machine with no internet access:

  repo/        c4raven-server_@VERSION@_@ARCH@.deb plus every Ubuntu package it
               needs (PostgreSQL, PostGIS, RabbitMQ, nginx, ffmpeg, ...)
  install.sh   installs from repo/ only
  MANIFEST     target architecture and exact backend / UI / mediamtx /
               plugin versions inside
  SHA256SUMS   checksums install.sh verifies before doing anything
  LICENSES/    licence (GPL-3.0), copyright notices and the licences of every
               bundled third-party package

Check the copy first: SHA256SUMS next to this .tar (from the build machine)
covers it. In the directory holding both:

  sha256sum -c --ignore-missing SHA256SUMS

Install:

  tar -xf c4raven-server-offline_@VERSION@_@SUITE@_@ARCH@.tar
  cd c4raven-server-offline_@VERSION@_@SUITE@_@ARCH@
  sudo ./install.sh

You'll be asked five questions. Leave the domain name blank on an offline
network: a Let's Encrypt certificate needs the internet, so the server uses
its own certificate authority instead. Answer "no" to Cloudflare Turnstile
for the same reason. The web map loads its tiles from public servers, so
offline it shows no base map; Meshtastic is only for Meshtastic radios. The
unencrypted device port 8088/tcp is only for some radios and gateways that
can't use certificates: anything that can reach it can send to every map, so
answer "no" unless you need it.
Nothing in the install uses the network.

What you get: the Raven backend, the web UI (https://<this machine's IP>),
the certificate authority, mediamtx video streaming, the ATAK icon sets,
and the CROW Remote Clear ATAK plugin already published in the server's
plugin repository, so devices are offered it when they enrol.

First login: username "Admin", password "password". You must set a
real password straight away.

This bundle only installs on @ARCH@ and only on Ubuntu @SUITE@; install.sh
checks both before touching anything. Other combinations are built as
separate bundles.

Upgrading: run install.sh from a newer bundle. Your config, certificates,
database and uploads are kept. Running the same bundle again reinstalls it,
which repairs a half-finished install.

Licence and source code: Raven is free software under the GNU GPL v3 or
later (LICENSES/LICENSE). The complete source code of the Raven backend,
web UI and installer in this bundle is included: after install it is in
/usr/share/c4raven-server/offline/source/, and it is also inside
repo/c4raven-server_@VERSION@_@ARCH@.deb. Copyright notices are in
LICENSES/NOTICE-*; bundled third-party packages keep their own licences,
listed with full text in LICENSES/THIRD-PARTY-*.txt.
