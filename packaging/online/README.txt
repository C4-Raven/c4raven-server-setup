C4 Raven server @VERSION@: online installer for Rocky Linux 9
(also AlmaLinux 9 and RHEL 9, x86_64 and aarch64)
==============================================================

You need:
  - a Rocky 9 machine with internet access and a user who can run sudo
  - 4 GB of memory and 10 GB of free disk space
No GitHub account is needed. No internet on the server? Use the offline
download instead.

Install with one command, as your normal user (it downloads the latest
release, checks it and runs its install.sh):

  curl -fsSL https://raw.githubusercontent.com/C4-Raven/c4raven-server-setup/master/install-rocky.sh | bash

Or from this download, after checking it against the release's SHA256SUMS:

  sha256sum -c --ignore-missing SHA256SUMS
  tar -xzf c4raven-server-online_@VERSION@_el9.tar.gz
  cd c4raven-server-online_@VERSION@_el9
  sudo ./install.sh

It asks up to six questions first, then needs about 15 minutes. At the end it
checks that the server works and prints the address to open. Log in as "Admin"
with the password "password"; you must set your own straight away.

If it stops, it says why. Fix that and run "sudo ./install.sh" again: it
carries on from what is already done.

Without questions (--help lists every answer):

  sudo RAVEN_DOMAIN=tak.example.org ./install.sh --yes

Update later: run the one command above again. It installs a newer release
when there is one, and otherwise runs c4raven-update. c4raven-update alone, as
your normal user, brings the code up to date between releases:

  c4raven-update

With sudo, write the full path: sudo /usr/local/sbin/c4raven-update

Change the domain name or another answer:

  sudo c4raven-setup --edit

Federation Hub (optional): the installer asks whether to install it. Put the
TAK.gov Federation Hub .rpm (or the Docker .zip) in ~/Downloads first. With
--yes it is installed if RAVEN_FEDHUB_ARTIFACT names the file or one is in
~/Downloads; RAVEN_FEDHUB_SKIP=1 skips it. To add it later:

  bash /usr/local/lib/c4raven-updater/install-fedhub.sh

Licence: GNU GPL v3 or later (LICENSE). Copyright notices are in NOTICE. The
source code is at https://github.com/C4-Raven.

Help: https://discord.gg/CxwzMQChP3
