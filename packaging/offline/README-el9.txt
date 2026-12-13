C4 Raven server @VERSION@ -- offline install for Rocky Linux 9 (@ARCH@)
=====================================================================

This is the Raven server bundle (c4raven-server-offline_@VERSION@_el9_@ARCH@.tar).
It installs the C4 Raven server on a machine with no internet. It also
works on AlmaLinux 9 and RHEL 9.

Quick start
-----------

  1. Copy this .tar into ~/Downloads on the server (only one version).
     Want Federation Hub too? Copy its two files there as well (see
     "Federation Hub" below).
  2. Run:

       cd ~/Downloads && tar -xf c4raven-server-offline_*_el9_@ARCH@.tar
       cd c4raven-server-offline_*_el9_@ARCH@ && sudo ./install.sh

  3. Open https://<this machine's IP> and log in as "Admin" with password
     "password". You must set a real password straight away.

The only question is whether to install Federation Hub. Nothing in the
install uses the network.

Which bundle? The name says which system it is for:
noble = Ubuntu 24.04, questing = 25.10, resolute = 26.04,
el9 = Rocky / Alma / RHEL 9.

Settings (web map, Meshtastic radios, the unencrypted device port 8088,
domain name, firewall, SELinux):

  sudo c4raven-setup --edit

Federation Hub (optional)
-------------------------

Federation Hub links this server to other TAK servers. It needs two more
files:

  the Federation Hub bundle        federation-hub-offline_<ver>_el9_@ARCH@.tar
                                   (from the same C4 Raven release page)
  the TAK.gov Federation Hub file  the Federation Hub .rpm or Docker .zip
                                   (from your tak.gov account)

The Federation Hub bundle is NOT Federation Hub. It only installs what the
hub needs (containers and their base images). The hub itself is the TAK.gov
file.

Put both files in ~/Downloads (or next to this bundle). install.sh asks
"Install Federation Hub too?" and, after Raven is installed, finds both
files and sets the hub up. If a file is missing, it tells you which one and
where to put it.

Already installed Raven? Add Federation Hub any time:

  cd ~/Downloads && tar -xf federation-hub-offline_*_el9_@ARCH@.tar
  cd federation-hub-offline_*_el9_@ARCH@ && sudo ./install-el9.sh

Keep only one copy of each file in ~/Downloads, or the commands above
pick up two.

No questions (for scripts): sudo ./install.sh --yes installs Federation
Hub only if both files are found. sudo ./install.sh --help lists the
settings you can give instead (RAVEN_FEDHUB_SKIP=1 and others).

Updating
--------

Copy the newer Raven server bundle into ~/Downloads on the server, then:

  cd ~/Downloads && sudo c4raven-update

It finds the newest Raven server bundle there and asks before installing it.

Your settings, certificates, database and uploads are kept. Running
install.sh of the same version again repairs a damaged or half-finished
install.

What is inside
--------------

  repo/           c4raven-server and every package it needs (PostgreSQL,
                  RabbitMQ, nginx, Python 3.12, ffmpeg-free, ...)
  install.sh      installs from repo/ only
  updater/        the C4 Raven updater, installed as "c4raven-update"
  keys/           public keys of the projects that signed the packages
  MANIFEST        exact versions of everything inside
  SHA256SUMS      checksums install.sh checks before doing anything
  LICENSES/       licence (GPL-3.0), copyright notices and the licences of
                  every bundled third-party package

To check your copy first: the SHA256SUMS file next to this .tar on the
release page covers it. In the folder holding both:

  sha256sum -c --ignore-missing SHA256SUMS

How the packages are trusted
----------------------------
Every package from Rocky Linux, EPEL and RabbitMQ carries its project's
signature. It is checked when the bundle is built and again by install.sh,
against keys/. The keys are not added to your system. c4raven-server itself
is not signed: SHA256SUMS covers it. So get the SHA256SUMS beside the .tar
from the release page, not from the same USB stick as the .tar, if you want to
be sure nobody changed the bundle on the way. Key fingerprints:

@KEYS@

Licence and source code: Raven is free software under the GNU GPL v3 or later
(LICENSES/LICENSE). The complete source code of the Raven backend, web UI and
installer in this bundle is included: after install it is in
/usr/share/c4raven-server/offline/source/. Copyright notices are in
LICENSES/NOTICE-*; bundled third-party packages keep their own licences,
listed with full text in LICENSES/THIRD-PARTY-*.txt. The updater's source is
the updater/ folder itself.
