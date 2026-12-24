# Changelog

Releases of CROW, the TAK server by C4 Raven: the installer and packaging in
this repo, plus the
[c4raven-server](https://github.com/C4-Raven/c4raven-server) backend and
[c4raven-ui](https://github.com/C4-Raven/c4raven-ui) frontend they deploy.

## Unreleased

### Fixed in the installers

- **`install-rocky.sh` works on a Minimal Rocky, Alma or RHEL 9 install.** Those
  have no `tar`, so it stopped with "tar: command not found" after
  downloading. It now installs `tar` first.

## 2.5.29 (21 December 2026)

### Removed: Meshtastic

- **New installs no longer set up Meshtastic.** The installer, the `.deb`,
  the `.rpm`, the TAK Server mode installers and the containers no longer ask
  about it, enable RabbitMQ's MQTT plugin or open port 8883.
- **Existing servers have it turned off on update.** c4raven-updater (and a
  re-run of the installer or a package upgrade) sets
  `RAVEN_ENABLE_MESHTASTIC` to false, turns off the `rabbitmq_mqtt` plugin
  and its listener, removes the nginx MQTTS proxy on 8883, and closes 8883 in
  the firewall if Raven opened it there.

### Changed in the server

- **Users page:** a dot shows who is online, and users from a Federation Hub
  partner get a "Federated from" badge naming the partner.
- **Dashboard redesign:** the resource charts have axes, and the server keeps
  the last hour of history, so leaving the page no longer leaves a gap.
- **TAKX video** gets the full `rtsp://` address, which fixes "Protocol not
  found".

### Fixed in the installers

- **The installers say how to sign in.** Every installer ends with the first
  sign-in on lines of its own (username `Admin`, password `password`, then you
  set your own), also when it could not check the account itself. The README
  and the install page say it too.

### Security

- **nginx no longer logs `/oauth` query strings,** which held TAKX and
  CloudTAK passwords.
- **The video TLS proxies (8322 and 1936) can no longer publish without a
  password.** nginx now connects to MediaMTX from 127.0.0.2, so streams sent
  through them are not taken for Raven's own local publishers.

## 2.5.28 (13 December 2026)

### Added in the server: the Network tab

A new admin page, **Network**, shows every connected device on a live map:
which radio network it's on (by address range, edited on the same page), or
Internet & cellular, with gateways and the devices they relay, and how
recently each was heard. Admins can TAK-ping or ICMP-ping radios (one, or a
whole network), and disconnect a device. Ping is for radios only: a device on
the internet or cellular that's connected is talking to the server. Read-only
admins see the page with IP addresses hidden. A **Federation** switch adds
each Federation Hub partner server as a connection, with the users heard
from it in the last 24 hours. Big networks stay readable: boxes collapse to
counts, cap at 24 cards with a searchable "+N more", and turn into dots when
zoomed out. Details: the
[c4raven-server changelog](https://github.com/C4-Raven/c4raven-server/blob/main/CHANGELOG.md).

### Included

- Everything fixed after the 2.5.27 release (below): Federation Hub 5.9
  (Java 25, certificates), TAK.gov's zipped Federation Hub download, the
  Rocky sudo check.
- The full set of downloads: Rocky online and offline, Ubuntu `.deb` and
  offline (noble, questing, resolute), Federation Hub offline bundles and the
  container image.

## 2.5.27 (13 December 2026)

### Fixed after release (13 December 2026)

These reach servers through c4raven-updater (it updates itself when run) and
the replaced Rocky online download on this release.

- **Federation Hub 5.9 works.** 5.9 is built for Java 25: the installer now
  reads the Java version from the hub's own files, installs that Java and makes
  it the default (5.8 keeps Java 17). 5.9 also refuses a federate certificate
  that isn't marked for server use, and its package installs `config.cfg`
  read-only, which left the hub's server certificate without its address: the
  installer reissues Raven's link certificate (`raven-federate`) for client and
  server use and a server certificate missing its address, both from the same
  hub CA (old files kept), so partners need nothing new. The offline Federation
  Hub bundles carry Java 25 as well as 17.
- **TAK.gov's zipped Federation Hub download is accepted.** A zip holding the
  `.rpm`, `.deb` or Docker release is unpacked; a folder path works; run as
  root (`su -`), every user's `~/Downloads` is searched; a zip holding only the
  Ubuntu `.deb` on Rocky says so (download the `.rpm` instead).
- **The Rocky one-liner checks sudo before downloading** and says how to get
  it (`usermod -aG wheel <user>`, or run it as root).
- **A release without its Rocky download** no longer fails: an online server
  runs `c4raven-update` and a new install uses the newest release that has one.

### Changed in the server: Federation Hub "Users routing" replaces the "Fed group"

**Every server that updates stops federating until an admin routes users on
Federation Hub > Users routing.** An admin picks which local users go to
which partner server; their data goes to those partners only, and a
partner's data reaches only the users routed to it. A partner with no routed
users shares nothing either way. The old "Fed group" is removed once, on
upgrade (kept and renamed "Fed group (removed)" if it was some users' only
group). Plain-TCP (8088) devices and radios have no user, so they are not
federated. Details: the
[c4raven-server changelog](https://github.com/C4-Raven/c4raven-server/blob/main/CHANGELOG.md).

### Added

- **Federation Hub from TAK.gov's `.rpm` on Rocky / Alma / RHEL 9**
  (c4raven-updater's `install-fedhub.sh`): MongoDB 8.0 from its own signed
  repository (key fingerprint pinned), Java 17, then the `.rpm`; the Docker
  `.zip` still works. The offline Rocky Federation Hub bundle now carries
  MongoDB 8.0 and Java 17, so the `.rpm` works offline too.
- **A one-line install and update for Rocky / Alma / RHEL 9.**
  `curl -fsSL https://raw.githubusercontent.com/C4-Raven/c4raven-server-setup/master/install-rocky.sh | bash`
  finds the latest release, downloads the online Rocky download, checks its
  sha256 against the release's `SHA256SUMS` and runs its installer with sudo,
  passing the `RAVEN_*` answers across. The same command updates: a newer
  release upgrades in place, otherwise it runs `c4raven-update`. A server
  installed with `install.sh` is updated with its c4raven-updater instead; one
  from the offline download is told to use a newer offline download. `--yes`
  installs without questions, `--update` never installs from scratch.
- **The online Rocky installer asks whether to install Federation Hub**, and
  installs it at the end with the updater's `install-fedhub.sh`, from the
  TAK.gov Federation Hub `.rpm` (or the Docker `.zip`) in `~/Downloads`.
  Unattended: `RAVEN_FEDHUB_ARTIFACT=/path/to/file`, or `RAVEN_FEDHUB_SKIP=1`;
  with `--yes` and neither, it is installed only if a release is in
  `~/Downloads`. A failure is a warning and never stops the install; the
  summary says what happened.
- **The offline installers ask about and install Federation Hub** (Ubuntu
  and Rocky). Asked early, like the online Rocky installer (`RAVEN_FEDHUB_SKIP`,
  an empty `RAVEN_FEDHUB_ARTIFACT`, a remembered answer, `--yes`, no terminal:
  no question). After Raven is set up the installer finds the Federation Hub
  bundle (`federation-hub-offline_<version>_<system>.tar`) next to the Raven
  server bundle or in `~/Downloads` (or `RAVEN_FEDHUB_BUNDLE`), preferring the
  same version, and runs it; that bundle finds the TAK.gov Federation Hub file
  itself. Missing files are named, with where to put them. A failure is a
  warning; the summary gives the copy-paste commands to add it later.
  `--yes` and `--help` are new; `RAVEN_FEDHUB_ARTIFACT` and
  `RAVEN_FEDHUB_HOST` are passed through.

### Changed

- **`install.sh` on Rocky 9 hands over to `install-rocky.sh`**, the tested
  release download, unless it installed C4 Raven on that machine before
  (`RAVEN_SOURCE_INSTALL=1` keeps its own source install). `update.sh` hands
  over to `install-rocky.sh --update` on a server installed from the online
  Rocky download.
- **Federation Hub messages on Rocky** name the `.rpm` (or the Docker `.zip`)
  and the one command to run. The `.deb` and the Rocky setup no longer print
  their own Federation Hub note when the offline installer handles it.
- **Offline READMEs rewritten** around a numbered quick start, the same three
  names everywhere (the Raven server bundle, the Federation Hub bundle, the
  TAK.gov Federation Hub file) and copy-paste commands without version
  numbers.

## 2.5.26 (6 December 2026)

### Added

- **The installers ask whether to turn on the unencrypted device port
  8088/tcp.** Only some radios and gateways that can't use certificates need
  it: it has no encryption and no authentication, so anything that can reach
  it can send to every map. The default is no. Yes sets
  `RAVEN_ENABLE_TCP_STREAMING_PORT` in `config.yml` and opens 8088/tcp in a
  running firewall, also when it is turned on at a later run. No never closes
  a firewall rule for 8088 that is already there. `install.sh` and the online
  Rocky installer ask it, the `.deb` asks through debconf, the `.rpm` and the
  offline Rocky bundle read it from `setup.conf`; unattended, set
  `RAVEN_ENABLE_TCP_STREAMING_PORT=true` or `false`. A server where it was
  turned on by hand in `config.yml` keeps it on. TAK Server mode does not ask:
  TAK Server owns its streaming ports.
- **One-line installs show in the download count.** When a new server's
  `install.sh` or `install-tak.sh` run finishes, the installer downloads one
  small file (`online-install.txt`) from the latest release, so the README's
  downloads badge counts online installs too. Each server is counted once,
  only when the installer came from GitHub, never on GitHub Actions. Set
  `RAVEN_INSTALL_COUNT=0` to skip it.
- **A downloads badge** at the top of the README: all-time release downloads.

### Changed

- **Fewer files at the top of the repo.** The packaging folders (`debian`,
  `rpm`, `docker`, `offline`, `online`) are now under `packaging/`, and
  `colors.sh` and `rabbitmq.conf` are in `lib/`. The one-line install, update
  and uninstall commands are unchanged.

## 2.5.25 (6 December 2026)

### Security

- **Dependency updates for security advisories.** Server: pillow 13,
  cryptography 51, pyOpenSSL 26.5, soupsieve 4, dnspython 2.9.2, filelock
  4.2.7. Web UI: i18next, minimatch, glob, tar, dompurify and ws.
- **Raven needs Python 3.11.5 or newer** (below 3.15), because the fixed
  libraries do. Every supported system has it (Ubuntu 24.04 and newer, Rocky /
  Alma / RHEL 9 with `python3.12`, the container). **Ubuntu 22.04 and
  Debian 12 are no longer supported**: the installers stop at the start, the
  `.deb` needs `python3 (>= 3.11.5)`, and `c4raven-update` stops before it
  changes anything (before the backup and before the code is updated).
- **No default administrator on a server in use.** If a server has no
  administrator, make one with `flask raven create-admin` (the full command
  is in `seed_admin.py` and the updater's `docs/details.md`).
  `diagnose-login.sh` prints it when no account has the administrator role.
- **TAK Server mode: raven-tak-helper's code no longer comes from files the
  `raven` account can change.** The helper runs as the TAK user, from a copy
  root installs. That copy now comes from the backend's git commit, checked
  object by object against GitHub's `main` (or the commit the package
  names), or from the offline package's own wheel, never from the checkout's
  working tree or the venv.
- **`diagnose-login.sh` no longer puts the test password on a command line**
  (where `ps` shows it to every user).
- **Downloads are pinned and checked:**
  - Poetry is installed with pip from a list of exact versions and SHA-256
    hashes (`lib/poetry-requirements.txt`), not from `install.python-poetry.org`.
    The offline bundle build and the container image install it the same
    way, and the offline build downloads every PyPI package against
    `poetry.lock`'s hashes.
  - NodeSource's repository is written by the installer, with its signing key
    checked against a pinned fingerprint, instead of running NodeSource's
    setup script. On Rocky / RHEL, older NodeSource repository files are
    removed first.
  - On RHEL 9, `epel-release` is installed only after its signature is
    checked against Fedora's EPEL 9 key, which the script carries.
  - `c4raven-update` and `finish-install.sh` fetch their setup files (Poetry
    list, nginx fixes) from this repo's commit tagged for the server's
    release, not from `master`. A release older than 2.5.25 uses `master`
    instead of its old tag. Offline installs do not ask GitHub, and the
    question gives up after 15 seconds.
  - Federation Hub's MongoDB 4.4 image (processors without AVX) is pulled by
    digest.
  - mediamtx's armv7 download has a SHA-256 too, and `finish-install.sh`
    checks mediamtx's SHA-256 on every architecture.
- **Signing keys must be exactly the pinned key.** RabbitMQ's and Erlang's
  keys on Rocky 9, NodeSource's and MongoDB's are refused if the file holds
  another key as well. A MongoDB version with no pinned key is refused.

### Changed

- **The firewall does not reopen ports an admin closed.** The installers keep
  a record of the ports Raven opened (`/var/lib/c4raven-server/firewall-opened`)
  and leave a port closed on later runs if it was found closed. Set
  `RAVEN_FIREWALL_REOPEN=1` to open them again. The record is removed when the
  `.deb` is purged or TAK Server mode is uninstalled.
- **A Federation Hub keeps the MongoDB version of a leftover database.** When
  MongoDB was removed but its database folder is still there, the hub
  installer brings back the MongoDB that made it, or the next major version
  when this system gets only that one (and says to raise
  featureCompatibilityVersion afterwards). When nothing says which version
  made it, the installer warns and installs what this system gets, as
  before. It stops if another MongoDB apt source in use (`.list` or
  `.sources`; commented-out or `Enabled: no` entries do not count) would
  bring a different version. The folder is marked with MongoDB's version
  only once mongod has started on it and answers.

### Fixed

- **TAK Server mode on Rocky 9 opens its ports** on the first run even when
  firewalld was stopped at the time.
- **The firewall notes no longer say Raven opened a port it found closed.**
  A port left closed is reported as "found closed, or closed by an admin",
  with `RAVEN_FIREWALL_REOPEN=1` to open it.
- **The `.rpm` installs with a plain `dnf install`** on Rocky / RHEL 9 with
  SELinux enforcing. Its setup stopped at "useradd: cannot create directory
  /opt/raven" (the online download was not affected); `c4raven-setup` now
  also finishes a server that stopped there.

## 2.5.24 (5 December 2026)

### Security

- **The default admin password only lets you change it.** The first
  administrator must set a new password at the first sign-in, but until then
  a session signed in with the default password could still change things,
  such as adding another administrator. Those requests are now refused before
  they run, and the default password is no longer accepted for device
  enrollment, streaming, MQTT, video or Mumble. If a server was reachable by
  others before its first password was changed, check its list of users.

### Added

- **Rocky / Alma / RHEL 9 downloads**, with and without internet, both with
  the updater (`c4raven-update`). See [Rocky / RHEL 9](rocky-el9.md).
- **Raven in a container**, with Podman or Docker. It runs on any 64-bit x86
  processor, so a VM's processor type does not have to be `host`. See
  [Raven in containers](containers.md).
- **Federation Hub on Podman, and on processors without AVX.** There it uses
  MongoDB 4.4, which no longer gets security updates: it needs a password and
  is not reachable from the network. Setting the VM's processor type to
  `host` is still better where you can.

### Changed

- **The first administrator account is named `Admin`** in every installer.
  Servers that already have `administrator` keep it.

### Fixed

- **Raven's services start on Rocky 9 with SELinux enforcing.** The log folder
  had the wrong label; `c4raven-update` repairs it on servers that have it.
- **A Federation Hub keeps its container engine and MongoDB version** when the
  installer runs again, so a second hub can't open the same database.

## 2.5.23 (27 November 2026)

### Fixed

- **RabbitMQ no longer fails to start on cloned or renamed machines.**
  RabbitMQ names itself after the part of the hostname before the first
  dot (`ubuntu-26.04-Template` -> `rabbit@ubuntu-26`) and will not start
  unless that short name resolves. VMs made from a template often have only
  the full name in `/etc/hosts`, so the install stopped at "Job for
  rabbitmq-server.service failed". The installers (`install.sh`, the
  offline `install.sh`, the `.deb` and `.rpm` setup, and TAK Server mode)
  now check it first and, if needed, add `127.0.1.1 <short name>` to
  `/etc/hosts` (a backup is kept next to it) and say so.

### Added

- **Offline Federation Hub.** The offline bundle still does not ask about
  Federation Hub; add it with the separate offline Federation Hub bundle,
  [federation-hub-setup v1.0.0](https://github.com/C4-Raven/federation-hub-setup/releases/tag/v1.0.0)
  (MongoDB, mongosh, Java 17 and `install-fedhub.sh`; bring the TAK.gov
  `takserver-fed-hub_<version>_all.deb`).
- **TAK Server mode (preview).** `install-tak.sh` and the `c4raven-tak`
  `.deb` / `.rpm` / Docker image install the Raven web UI and its extras on
  top of an existing TAK Server instead of Raven's own CA and Marti
  services (contract: c4raven-server `docs/tak-server-mode.md`). Covered by tests but not
  yet run against a live TAK Server. Normal installs are unchanged.

## 2.5.22 (26 November 2026)

### Added

- **Ubuntu 26.04 (`resolute`) offline bundle and build support.**
  `build-offline.sh` now builds `noble`, `questing` and `resolute` by
  default and needs `python3.14` on the build machine as well. Tested
  on a real 26.04 machine.
- **The offline `install.sh` finishes an in-place Ubuntu upgrade itself.**
  Run over an existing install, it moves the Raven database from the old
  PostgreSQL cluster to the new release's (`pg_upgradecluster`, old cluster
  kept stopped; an empty new cluster left by the release upgrade is removed
  first), and if RabbitMQ will not start on an older release's data it moves
  that data aside and starts fresh. `RAVEN_SKIP_MIGRATION=1` skips this.
- **Docs for upgrading Ubuntu to 26.04 in place**: rebuilding the
  backend venv, moving the PostgreSQL cluster, and resetting RabbitMQ
  when coming from 24.04.

### Changed

**Server**

- **SQLAlchemy 2.0.46**, which has compiled wheels for Python 3.14.

## 2.5.21 (23 November 2026)

### Changed

- **New `install.sh` installs go to `/crw/raven`** instead of
  `/opt/raven`. Existing servers are found through the `raven` account's
  home folder and stay where they are; nothing is moved. The `.deb`,
  `.rpm` and offline packages keep `/opt/raven`. `RAVEN_HOME=/path`
  chooses another folder. c4raven-updater finds either folder the same
  way.

### Security

**Server** (from a review against the ASD ISM, September 2026)

- **Only administrators can install plugins.** A wrong operator in the
  Socket.IO permission check let any signed-in web user reach the plugin
  installer, which runs `pip install` as the service user.
- **Only administrators can set MediaMTX hooks.** The video stream API
  copied every field a user sent into the MediaMTX path config, including
  the `runOn*` commands MediaMTX runs through a shell and `recordPath`.
- **Track exports stay in the upload folder.** The KML file was named after
  the device's own uid, which could contain `../`.
- The CA key password is no longer copied onto every certificate row (and
  existing rows are cleared by a migration); `config.yml` is written
  readable by its owner only and replaced atomically; a failed write no
  longer logs the value; issued private keys are mode 600 and only the
  server's key gets a passphrase-less copy; 9-line patient data is no
  longer written to the log.
- The streaming port (8089) now negotiates only TLS 1.2 with ephemeral key
  exchange and AES-GCM, or TLS 1.3. ATAK on Android 7 and later, WinTAK on
  Windows 10 and iTAK all support these.
- Security audit events are kept for at least a year whatever retention an
  administrator sets; requests larger than 100 MB are refused by the
  server as well as by nginx; the server's own bootstrap `administrator`
  account must change its password at the first sign-in.

**Installer and packages**

- **Plain HTTP no longer serves the web UI or the API.** Port 8080 now
  serves only the VPN onboarding package (`/api/onboard/...`). Everything
  else asked for over plain HTTP, including sign-in and the Marti API, is
  redirected to HTTPS, so passwords and session cookies no longer cross
  the network unencrypted. If you opened the web UI at
  `http://<server>:8080`, use `https://<server>` instead.
- **The plain CoT ports are no longer opened in the firewall.** 8088/tcp
  and 8087/udp authenticate nobody. The server now leaves the 8088
  listener off unless `RAVEN_ENABLE_TCP_STREAMING_PORT` is switched on,
  and the installers open only the SSL port, 8089. A firewall rule an
  earlier install added for 8088 or 8087 is not removed for you.
- **The services are sandboxed.** `raven`, `cot_parser`, `eud_handler`,
  `eud_handler_ssl` and `mediamtx` run with `NoNewPrivileges` and
  systemd's kernel, device and capability restrictions, so a compromised
  service cannot gain root through a setuid program.
- **nginx hardening.** The web UI sends `Strict-Transport-Security`,
  `X-Content-Type-Options`, `X-Frame-Options` and `Referrer-Policy`
  (`strict-origin-when-cross-origin`: the first cut used `same-origin`,
  which left the OpenStreetMap base layer blank with 403 "Access blocked",
  because OSM's tile servers refuse requests without a Referer; the
  updater corrects existing site files),
  nginx no longer reports its version, and credential checks are
  throttled per client address: web sign-in and two-factor to 20 a minute,
  enrollment (`/Marti/api/tls`, `/oauth`) to 2 a second. Throttled
  requests get HTTP 429.
- **RabbitMQ listens on loopback only.** AMQP (5672) and MQTT (1883) were
  bound to every interface and relied on the firewall. Remote MQTT clients
  are unaffected: they use nginx's TLS listener on 8883.

These apply to new installs. An existing server keeps its nginx site
files, unit files and `rabbitmq.conf` across `update.sh`.

### New

**Federation**

- **Connect a server offers two choices: Raven, or TAK Server** (a TAK
  Server always runs its own Federation Hub). The wizard sets up this
  hub's policy for you and saves and activates it in one step.
- **Instructions for the other admin download as a zip** holding short,
  plain steps and our CA file. No certificate fingerprints are shown
  anywhere.
- **New connection map** on the Federation Hub page and in the policy
  editor: this server in the middle, partners around it, arrows showing
  which way data flows and whether each link is up.
- The Groups page's "Who Can See Whom" map has the same new look.

**TAK.gov**

- **Link TAK.gov Account lists only the products the account can use:**
  every CIV product, plus an FMS-case product only when the account really
  has it.

**Installer and packages**

- **`install.sh` installs Federation Hub.** Put the TAK.gov download
  (`takserver-fed-hub_<version>_all.deb`, or the Docker release `.zip`)
  in `~/Downloads` before installing. The last step finds it and runs
  [c4raven-updater](https://github.com/C4-Raven/c4raven-updater)'s
  `install-fedhub.sh`, which sets up MongoDB, certificates, config, the
  systemd service and firewall, and connects Raven to it. If no file is
  found, it asks for the path; Enter skips it. The Docker release also
  works on Rocky/RHEL 9, where Federation Hub was not available before.
- Federation Hub never fails the install. If it is skipped or fails, the
  install finishes and prints how to add it later (README, "If the
  Federation Hub step failed or was skipped").
- `RAVEN_FEDHUB_ARTIFACT` replaces `RAVEN_FEDHUB_DEB`, which still works.
  `RAVEN_FEDHUB_SKIP=1` or `RAVEN_FEDHUB_DEB=` (empty) skips Federation
  Hub on unattended installs.
- Re-running `install.sh` keeps Federation Hub's answers (mode, host,
  version, "never") in `/opt/raven/.install-answers`, and the hub's host.
  It only updates its own `RAVEN_DOMAIN` line there.
- Ctrl-C at a Federation Hub prompt skips that step only. The admin
  account and the health check still run.
- c4raven-updater is kept in `~/c4raven-updater` and never discarded. A
  copy that can't be updated is used with a warning. If it has no
  `install-fedhub.sh`, the installer prints how to replace it. Fetching it
  gives up after about two minutes on a server with no internet instead
  of hanging.
- The offline build takes the ATAK icon sets (`iconsets.sqlite`) from
  the c4raven-server checkout it builds (`raven/data/`) instead of
  downloading them, and still checks their SHA-256. A server revision
  without that file stops the build with an error.

### Fixes

**Installing**

- **The database is always created as UTF8**, also on systems with no
  UTF-8 locale (some Proxmox and Docker images), where the server could
  not start. An empty database left by an earlier failed attempt is
  recreated; one holding data is refused with a message. Applies to
  `install.sh`, the `.deb`, the `.rpm` and the offline bundle.
- c4raven-updater's update of a local c4raven-server-setup checkout can no
  longer hang at a password prompt or leave root-owned files behind.

**Server**

- **Port scans no longer fill the Error Log.** Connections to 8089 that
  hang up or speak the wrong protocol are logged at INFO. A device that
  connects without a valid certificate is still a warning.
- The old built-in Federation Hub address and its start-up migration are
  gone; a server federates only with what `config.yml` sets.

**Updating**

- **The dashboard shows the new version after an update.** Both `update.sh`
  scripts fetched only the branch, so the release tags the server takes its
  version from never arrived on an installed box and the version stayed at
  the last tag the install happened to have. They now fetch tags as well.
- **Browsers no longer keep the old UI after an update.** nginx sent
  `index.html` without a cache rule, so a browser could keep showing the
  previous build (and its version) for days. `index.html` is now served
  uncached and the hashed files under `/assets/` are cached for a year.
  c4raven-updater applies the same rule to existing site files.

## 2.3.0

### New

**Security and monitoring**

- **Security audit trail.** Web and LDAP logins, failed logins and failed
  2FA, logouts, password and 2FA changes, certificate enrollments, and
  changes to users, groups, API tokens, data packages and device profiles
  are recorded in a new `audit_events` table. Admins can browse,
  filter and download it.
- **Live error log.** Admins can read and download the server's recent
  errors from the web UI, without shell access.
- **Server Requests page** (`/server-requests`). One page for scheduled
  jobs, the audit trail and the error log. The old `/jobs` link redirects
  there.

**Scheduler**

- Every job now has a description.
- Admins can set a job's schedule in the web UI: once at a date and time,
  every N minutes, hourly, daily or weekly, in a timezone they pick. They
  can also cancel a scheduled run.
- Schedules an admin sets survive restarts. `config.yml` never overwrites
  them.

**Groups**

- **Group policies.** Each group can have a default access (send &
  receive, send only, receive only), auto-join for new users (existing
  users can be added in one action), a default membership length after
  which members are removed by the new `expire_group_memberships` job, and
  a lock. A locked group cannot be changed by hand, but its auto-join and
  expiry policies keep running. Policy changes are written to the audit
  trail.
- The Groups page is rewritten around these policies. Members can be given
  an expiry date.
- **One-way visibility fix.** Redrawing a two-way connection as one-way in
  the "Who Can See Whom" diagram, or reversing its arrow, now removes the
  reverse direction. If a shared named group still grants that direction,
  the diagram names the group so you can change it there. Every connection
  in the diagram shows which groups carry it.

**Device profiles**

- **Device profiles are redesigned.** A profile is now a named set of ATAK
  settings, aimed at everyone or at specific users, groups or devices, and
  sent on enrollment, on connection or both. Profiles can be previewed per
  user or device, exported, imported, and can carry data packages and
  plugins to install. The enrollment and connection packages ATAK downloads
  are built from these profiles.
- The connection profile endpoint (`/Marti/api/device/profile/connection`,
  `/api/connection`) now requires a verified client certificate or Basic
  credentials. See the upgrade notes.

**Web UI**

- Redesigned dashboard.
- Users page: no nested scrolling, and separate Tx and Rx group pickers.
- The visibility diagram and the device profile pages are redesigned.
- An expired CSRF token is now refreshed and the request retried
  automatically, instead of failing until the page is reloaded.
- The Server Plugin Manager page is removed.

**Fixes**

- Downloading an enrollment package no longer returns a 500 error.
- nginx no longer passes a client-supplied `X-Ssl-Cert` header to the
  backend on ports that do not verify client certificates (80, 8080 and
  the enrollment port 8446). Without this, a client could forge a
  certificate identity there.

**Installer and packages**

- `install.sh` can be re-run after a failure and picks up where it
  stopped. It keeps the database, CA and server certificate,
  `config.yml`, `mediamtx.yml`, source checkouts and secrets. It reuses
  the database password and the domain answer from the previous run
  instead of asking again.
- Network steps (apt/dnf, git, PyPI, npm, downloads) are retried with
  backoff.
- `install.sh` ends with a health check (services, migrations, a live API
  request, the admin account) and a PASS/FAIL summary. It exits non-zero
  if any check fails. When it stops, it prints which step failed and how
  to resume or recover.
- `install.sh`, the `.deb`, the `.rpm` and the offline bundle check that
  systemd is PID 1 before changing anything. In a container they print the
  `docker run` flags needed (`RAVEN_SKIP_SYSTEMD_CHECK=1` skips the
  check). After the first start they wait up to 5 minutes and confirm the
  database reached the latest migration.
- The installers create `raven.log` owned by the `raven` user, so the new
  error log can read it.
- `REPO_RAW=file:///path/to/checkout` installs from a local copy of this
  repo. `RAVEN_DB_PASSWORD` supplies the database password on a re-run.

**Updating**

- This repo's `update.sh` adds the `X-Ssl-Cert` fix to existing nginx
  sites.
- [c4raven-updater](https://github.com/C4-Raven/c4raven-updater) also
  runs and verifies the database migrations, applies the nginx fixes to
  both layouts (`raven_*` sites), fixes log file ownership,
  retries network steps, and can run as root inside a container.
  `finish-install.sh` now repairs any missing piece of an install, and
  `update.sh` runs it by itself when an install never finished.

### Upgrade notes

- **Database migrations run automatically.** Three new migrations
  (`e5a9c3f17b20` audit events, `b8e4d2a6c913` group policies,
  `d3f1a7c95b20` device profile sets) run when `raven` starts. There is
  no separate migration step. They are additive, but the last one copies
  data, so back up the database first (c4raven-updater does this on every
  run). No Python dependencies were added or removed.
- **Old device profile rows are migrated.** Each existing setting moves
  into the new profiles: settings for everyone go into one profile called
  "Default settings", and settings for one device go into a profile called
  "Settings for <callsign>". Inactive settings go into a separate disabled
  "(inactive)" profile, so nothing starts being sent that was not sent
  before. Rows with a blank key are dropped. The old `device_profiles`
  table is kept but no longer used.
- **The connection profile now requires authentication.** ATAK fetches it
  on 8443 with its client certificate, so enrolled devices are not
  affected. Devices that connect over plain TCP and fetch the profile over
  HTTP no longer get it. If you have such devices, add
  `RAVEN_CONNECTION_PROFILE_REQUIRE_AUTH: false` to
  `/opt/raven/data/config.yml` and restart `raven`.
- **nginx `X-Ssl-Cert` hardening.** New installs get it from the updated
  templates. On an existing install, run this repo's `update.sh` or
  c4raven-updater. Either one adds `proxy_set_header X-Ssl-Cert "";` to
  the sites that don't verify client certificates (`raven_http`,
  `raven_certificate_enrollment`, `raven_certificate_enrollment_domain`),
  backs each file up, and restores it if `nginx -t` fails. To patch by
  hand, run `sudo python3 lib/nginx_clear_ssl_cert.py <site files>`, then
  `sudo nginx -t && sudo systemctl reload nginx`. Do not run it on
  `raven_https`.
- **ADS-B and AIS jobs are removed.** `get_adsb_data` and `ais` are
  dropped from `config.yml`'s job list at startup and deleted from the job
  store, so nothing needs editing by hand. `expire_group_memberships` is
  added to existing configs automatically. A schedule an admin set in the
  web UI is kept across restarts; editing `JOBS` in `config.yml` does not
  change an existing job's schedule.
- **New optional settings.** `RAVEN_ERROR_LOG_MAX_BYTES` (default 20 MiB)
  and `RAVEN_ERROR_LOG_DOWNLOAD_MAX_BYTES` (default 100 MiB) cap how much
  of each log the error log view reads and downloads. The error log reads
  `logs/*.log` in the data folder; a file the `raven` user cannot read is
  skipped.
