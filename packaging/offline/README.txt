C4 Raven server @VERSION@ -- offline install for Ubuntu @SUITE@ (@ARCH@)
=====================================================================

This is the Raven server bundle
(c4raven-server-offline_@VERSION@_@SUITE@_@ARCH@.tar). It installs the
C4 Raven server on a machine with no internet.

Quick start
-----------

  1. Copy this .tar into ~/Downloads on the server (only one version).
     Want Federation Hub too? Copy its two files there as well (see
     "Federation Hub" below).
  2. Run:

       cd ~/Downloads && tar -xf c4raven-server-offline_*_@SUITE@_@ARCH@.tar
       cd c4raven-server-offline_*_@SUITE@_@ARCH@ && sudo ./install.sh

  3. Answer the questions. Then open https://<this machine's IP> and log in
     as "Admin" with password "password". You must set a real password
     straight away.

Which bundle? The name says which system it is for:
noble = Ubuntu 24.04, questing = 25.10, resolute = 26.04,
el9 = Rocky / Alma / RHEL 9. This one only installs on Ubuntu @SUITE@ on
@ARCH@; install.sh checks both before it changes anything.

The questions
-------------

Leave the domain name blank on an offline network: a Let's Encrypt
certificate needs the internet, so the server uses its own certificate
authority instead. Answer "no" to Cloudflare Turnstile for the same reason.
The web map loads its tiles from public servers, so offline it shows no
base map. Meshtastic is only for Meshtastic radios. The unencrypted device
port 8088/tcp is only for some radios and gateways that can't use
certificates: anything that can reach it can send to every map, so answer
"no" unless you need it. Nothing in the install uses the network.

Federation Hub (optional)
-------------------------

Federation Hub links this server to other TAK servers. It needs two more
files:

  the Federation Hub bundle        federation-hub-offline_<ver>_@SUITE@_@ARCH@.tar
                                   (from the same C4 Raven release page)
  the TAK.gov Federation Hub file  takserver-fed-hub_<ver>_all.deb
                                   (from your tak.gov account)

The Federation Hub bundle is NOT Federation Hub. It only installs what the
hub needs (database, Java). The hub itself is the TAK.gov file.

Put both files in ~/Downloads (or next to this bundle). install.sh asks
"Install Federation Hub too?" and, after Raven is installed, finds both
files and sets the hub up. If a file is missing, it tells you which one and
where to put it.

Already installed Raven? Add Federation Hub any time:

  cd ~/Downloads && tar -xf federation-hub-offline_*_@SUITE@_@ARCH@.tar
  cd federation-hub-offline_*_@SUITE@_@ARCH@ && sudo ./install.sh

Keep only one copy of each file in ~/Downloads, or the commands above
pick up two.

sudo ./install.sh --yes skips the Federation Hub question: it installs
Federation Hub only if both files are found. (The package's own questions
still come up.) sudo ./install.sh --help lists the settings you can give
instead (RAVEN_FEDHUB_SKIP=1 and others).

What is inside
--------------

  repo/        c4raven-server_@VERSION@_@ARCH@.deb plus every Ubuntu package it
               needs (PostgreSQL, PostGIS, RabbitMQ, nginx, ffmpeg, ...)
  install.sh   installs from repo/ only
  MANIFEST     target architecture and exact backend / UI / mediamtx /
               plugin versions inside
  SHA256SUMS   checksums install.sh checks before doing anything
  LICENSES/    licence (GPL-3.0), copyright notices and the licences of every
               bundled third-party package

To check your copy first: the SHA256SUMS file next to this .tar on the
release page covers it. In the folder holding both:

  sha256sum -c --ignore-missing SHA256SUMS

What you get: the Raven backend, the web UI (https://<this machine's IP>),
the certificate authority, mediamtx video streaming, the ATAK icon sets,
and the CROW Remote Clear ATAK plugin already published in the server's
plugin repository, so devices are offered it when they enrol.

Upgrading: run install.sh from a newer Raven server bundle. Your settings,
certificates, database and uploads are kept. Running the same bundle again
reinstalls it, which repairs a half-finished install.

Licence and source code: Raven is free software under the GNU GPL v3 or
later (LICENSES/LICENSE). The complete source code of the Raven backend,
web UI and installer in this bundle is included: after install it is in
/usr/share/c4raven-server/offline/source/, and it is also inside
repo/c4raven-server_@VERSION@_@ARCH@.deb. Copyright notices are in
LICENSES/NOTICE-*; bundled third-party packages keep their own licences,
listed with full text in LICENSES/THIRD-PARTY-*.txt.
