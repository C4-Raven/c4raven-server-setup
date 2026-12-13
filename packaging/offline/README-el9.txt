C4 Raven server @VERSION@ -- offline install bundle for Rocky Linux 9 (@ARCH@)
=====================================================================

Also installs on AlmaLinux 9 and RHEL 9. Everything needed to install the
server on a machine with no internet access:

  repo/           c4raven-server and every package it needs (PostgreSQL,
                  RabbitMQ, nginx, Python 3.12, ffmpeg-free, ...)
  install.sh      installs from repo/ only
  updater/        the C4 Raven updater, installed as "c4raven-update"
  keys/           public keys of the projects that signed the packages
  MANIFEST        exact versions of everything inside
  SHA256SUMS      checksums install.sh verifies before doing anything
  LICENSES/       licence (GPL-3.0), copyright notices and the licences of
                  every bundled third-party package

Check the copy first: SHA256SUMS next to this .tar covers it. In the folder
holding both:

  sha256sum -c --ignore-missing SHA256SUMS

Install:

  tar -xf c4raven-server-offline_@VERSION@_el9_@ARCH@.tar
  cd c4raven-server-offline_@VERSION@_el9_@ARCH@
  sudo ./install.sh

There are no questions. Nothing in the install uses the network.

First login: https://<this machine's IP>, username "Admin", password
"password". You must set a real password straight away.

Settings (web map, Meshtastic radios, the unencrypted device port 8088,
domain name, firewall, SELinux):

  sudo c4raven-setup --edit

Updating: copy the .tar of a newer version to the server, then

  sudo c4raven-update c4raven-server-offline_<version>_el9_@ARCH@.tar

Your config, certificates, database and uploads are kept. Running install.sh
of the same version again repairs a damaged or half-finished install.

Federation Hub (optional, to link this server to other TAK servers) is not in
this bundle: it needs the internet, or its own offline download. Bring the
Federation Hub Docker release (.zip) from TAK.gov and
federation-hub-offline_@VERSION@_el9_@ARCH@.tar from the same release as this
bundle, unpack that, and in its folder run:

  sudo ./install-el9.sh --artifact /path/to/the-federation-hub-docker-release.zip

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
