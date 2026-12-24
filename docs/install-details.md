# Install details

The [README](../README.md) has the short version. This page has
everything else: the support matrix, every install option in full,
unattended installs, Docker, Federation Hub, how device enrollment works,
updating, and what each file in this repo does.

Setting up a server for the first time? Follow
[How to self-host a TAK server](https://c4-raven.github.io/self-host-tak-server.html),
which shows every screen on Ubuntu, from an empty computer to ATAK connected.

CROW is the free, open-source TAK server by C4 Raven. Commands,
file names, services and some screens still say `raven` or **Raven**: that is
the same software. The installers call the CROW server bundle the "Raven
server bundle".

## Supported platforms

What each combination is today:

| Target | `curl \| bash` | `.deb` | `.rpm` | offline bundle |
| --- | --- | --- | --- | --- |
| Ubuntu 24.04 / 25.10 / 26.04, amd64 | supported | supported | n/a | supported |
| Ubuntu 24.04 / 25.10 / 26.04, arm64 | untested | untested | n/a | untested, arm64-built only |
| Rocky / Alma / RHEL 9, x86_64 | supported | n/a | supported (inside the online download) | supported |
| Rocky / Alma / RHEL 9, aarch64 | untested | n/a | untested | untested, arm64-built only |

Ubuntu 22.04 and Debian 12 are not supported: the backend needs Python
3.11.5 or newer, and their `python3` is 3.10 and 3.11.2. `install.sh` and
`install-tak.sh` stop before changing anything there, and the `.deb`
depends on `python3 (>= 3.11.5)`.

Rocky / Alma / RHEL 9 is a supported platform: every release's online and
offline downloads are installed and checked on a clean Rocky Linux 9 virtual
machine, with SELinux on. What differs from Ubuntu is in
[`docs/rocky-el9.md`](rocky-el9.md).

**"Untested" (arm64) means exactly that.** The package names, repo URLs and
architectures have been checked against the live archives, but no arm64
install has been run on real hardware. Treat the first one you do as a
trial, and read [`docs/architectures.md`](architectures.md) first.

Three limits that are structural rather than a to-do list:

- **Offline bundles are best built on their own architecture.**
  `build-offline.sh` refuses a cross-build unless `ALLOW_CROSS_BUILD=1`.
  One locked dependency (`mutf8` 1.0.6) publishes no wheel for Python
  3.12 to 3.14 on any architecture, so every build compiles it from
  source. A native build installs and imports the result; a cross-build
  compiles it with zig for the target and checks each `.so` is the right
  architecture, but cannot import it. See
  [`docs/architectures.md`](architectures.md).
- **An EL9 offline payload must be compiled on EL9** for the same
  reason in the other direction: Rocky 9 is glibc 2.34, Ubuntu 24.04 is
  2.39, 25.10 is 2.42 and 26.04 is 2.43, so wheels compiled on Ubuntu
  fail at *import* on Rocky. `packaging/rpm/build-rpm.sh` refuses it.
  `tools/build-offline-el9.sh` runs on any Linux machine but compiles in a
  Rocky 9 root filesystem; see [`docs/rocky-el9.md`](rocky-el9.md#offline).
- **Federation Hub needs a TAK.gov download.** On Ubuntu/Debian either
  the `.deb` or the Docker release works; on Rocky/RHEL 9 the TAK.gov
  `.rpm` or the Docker release. Offline, the installer also needs the
  Federation Hub bundle from the same release. See [Federation Hub](#federation-hub).

## Install

Pick one:

| Path | Use it when | Updates with |
| --- | --- | --- |
| [`install.sh`](#option-2-installsh) | a box with internet; tracks `main` | [c4raven-updater](#update) |
| [`.deb`](#option-1-deb-package) | Ubuntu with internet; pinned release | a newer `.deb` (or [c4raven-updater](#update)) |
| [`install-rocky.sh`](rocky-el9.md#install) | Rocky / Alma / RHEL 9 with internet | the same command again |
| [`.rpm`](#option-3-rpm-package-rocky--alma--rhel-9) | Rocky / Alma / RHEL 9, package by hand | a newer `.rpm` |
| [offline bundle](#offline-no-internet-on-the-server) | no internet on the server at all | a newer bundle |

What changed in each release is in [`CHANGELOG.md`](CHANGELOG.md).

### Offline (no internet on the server)

`build-offline.sh` produces one archive per Ubuntu release and
architecture, `c4raven-server-offline_<version>_<release>_<arch>.tar`.
Pick the one matching the machine, both halves of it: `noble` is Ubuntu
24.04, `questing` is 25.10 and `resolute` is 26.04, and the architecture suffix is the dpkg
name (`amd64`, `arm64`). A bundle only exists for an architecture
somebody built it for — see [Supported platforms](#supported-platforms).

**What's inside.** One top-level directory with:

- `repo/` — a local apt repository: `c4raven-server_<version>_<arch>.deb`
  plus every Ubuntu package it needs (PostgreSQL, PostGIS, RabbitMQ,
  nginx, ffmpeg, ...), resolved from an empty system so nothing is
  assumed to be installed already.
- `install.sh` — installs from `repo/` only.
- `MANIFEST` — target architecture, build time, and the exact backend and
  UI commits, mediamtx version, plugin file and its SHA-256, Python
  versions and the ATAK icon set inside.
- `SHA256SUMS` — a checksum for every other file in the directory.
- `README.txt` — these instructions, for whoever carries the disk.

The server `.deb` holds the whole application, pinned at build time: the
backend and all its Python dependencies as prebuilt wheels, the built web
UI, mediamtx, the ATAK icon sets (which an online install downloads from
GitHub on first start), and the tak.gov-signed CROW Remote Clear ATAK
plugin. The
plugin is published into the server's plugin repository on install, set to
install on enrollment, so devices get it with no upload through the web
UI. A newer APK uploaded later is never downgraded by a package upgrade.

**Verifying it.** The build writes a `SHA256SUMS` next to the archives
and the `.deb`, covering each of them. Copy it across with them and, in the
directory holding them, check the archive before extracting it:

```
sha256sum -c --ignore-missing SHA256SUMS
```

(`--ignore-missing` skips the archives for other releases you did not
copy.) Inside the archive, `install.sh` runs `sha256sum -c SHA256SUMS` over
its own contents and stops before touching the system if anything is
missing or altered. To check that by hand, or to see what you are about to
install:

```
tar -xf c4raven-server-offline_2.5.29_noble_amd64.tar
cd c4raven-server-offline_2.5.29_noble_amd64
sha256sum -c SHA256SUMS
cat MANIFEST
```

Checksums prove the copy is intact, not who made it: there is no
signature, so get `SHA256SUMS` from the build machine over a channel you
trust.

**Installing with no internet.** Copy the archive across (USB disk,
`scp` on the local network), then on the server:

```
tar -xf c4raven-server-offline_2.5.29_noble_amd64.tar
cd c4raven-server-offline_2.5.29_noble_amd64
sudo ./install.sh
```

`install.sh` refuses to run on the wrong Ubuntu release or architecture.
It then installs through apt with the bundled repository as the only
source for that run, so it never reaches for a mirror and never
downgrades anything already installed. Leave the domain prompt blank and
answer "no" to Turnstile: without internet there is no Let's Encrypt or
Cloudflare, and the server's own CA is used instead. (A domain entered
anyway is used for WebRTC, but no Let's Encrypt request is made; run
`sudo dpkg-reconfigure c4raven-server` once the machine is online.)

Nothing in the install touches the network: apt reads only `repo/`, and
the package installs the backend, UI, mediamtx, icon sets and plugin from
inside itself. As a guard, `install.sh` points HTTP(S) proxies at a closed
local port for the run, so anything that unexpectedly tries to download
fails at once with a message saying so, rather than hanging
(`RAVEN_OFFLINE_GUARD=0` turns that off). CI installs the bundle in a
container started with `--network none`, upgrading from the previous
release's bundle, and runs `tests/verify.sh` (`tests/offline-e2e.sh`).

To upgrade, run `install.sh` from a newer bundle; config, certificates,
database and uploads are kept, the database is migrated to the new schema
on restart (install.sh checks it reached head), and nginx site files
certbot or an admin edited get the X-Ssl-Cert fix patched in place.
Re-running the same bundle reinstalls it, re-running its setup. There is no source checkout to pull, so
this repo's `update.sh` refuses an offline install, and c4raven-updater
applies only its `config.yml` and nginx fixes to one, not new code.

Building it (on a machine with internet):

```
PKG_VERSION=2.5.29 ./tools/build-offline.sh
```

It builds for the machine it runs on. To get an arm64 bundle, run the
same command unchanged on arm64 hardware, an arm64 cloud VM, or
`docker run --platform linux/arm64`; or, on amd64, add
`TARGET_ARCH=arm64 ALLOW_CROSS_BUILD=1`, which cross-compiles the C
extension but can only resolve-check, not import-check, the result (see
[Supported platforms](#supported-platforms)). The apt dependencies
come from `archive.ubuntu.com` for amd64 and from `ports.ubuntu.com` for
everything else, which the script picks automatically;
`archive.ubuntu.com` has no `binary-arm64` at all and 404s if you point
it there by hand.

It needs Node.js 20.19+ and a `python3.12`, `python3.13` and `python3.14`
(on `PATH`, or via `uv python install 3.12 3.13 3.14`). It builds from
each repo's `main` tip unless `SERVER_SHA`/`UI_SHA`/`PLUGIN_APK` say
otherwise, refuses a plugin that isn't signed by the TAK Product Center, and before packaging proves
that the Python wheels install with no index and that each release's
repository resolves `c4raven-server` on its own. Output goes to `build/`
(`BUILD_DIR=...` to put it, and the ~10 GB of scratch, elsewhere). The
server `.deb` it also leaves there (`c4raven-server_<version>_amd64.deb`)
installs
offline on its own too, on a machine that already has the apt
dependencies. See the header of `build-offline.sh` for every option.

### Option 1: `.deb` package

Download the latest `c4raven-server_*_all.deb` from
[Releases](https://github.com/C4-Raven/c4raven-server-setup/releases) and:

```
sudo apt install ./c4raven-server_*_all.deb
```

apt pulls in PostgreSQL, RabbitMQ, nginx, and everything else this needs as
real dependencies, then asks the same questions as install.sh below (a public
domain, Cloudflare Turnstile, the web map, the unencrypted device port 8088)
via the standard Debian config-file prompt, and does the rest of the setup
(backend venv, frontend build, certificate authority, systemd services) in its
postinst script. `sudo apt install ./c4raven-server_*_all.deb` again on a
newer `.deb` to upgrade. Each release is pinned to a specific, reproducible
commit of `c4raven-server`/`c4raven-ui` rather than always floating to `main`.

One prerequisite apt can't satisfy for you: building the frontend needs
Node.js 20.19 or newer, and Ubuntu 24.04's own `nodejs` package is 18.x.
On such a system install Node 22 first (`install.sh` does this itself):

```
curl -fsSL https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key -o nodesource.asc
gpg --show-keys nodesource.asc   # must be 6F71 F525 2828 41EE DAF8  51B4 2F59 B5F9 9B1B E0B4, one key only
sudo gpg --dearmor -o /usr/share/keyrings/nodesource.gpg nodesource.asc
printf 'Types: deb\nURIs: https://deb.nodesource.com/node_22.x\nSuites: nodistro\nComponents: main\nArchitectures: %s\nSigned-By: /usr/share/keyrings/nodesource.gpg\n' \
  "$(dpkg --print-architecture)" | sudo tee /etc/apt/sources.list.d/nodesource.sources
sudo apt update && sudo apt install -y nodejs
```

This is what `install.sh` writes (and what NodeSource's `setup_22.x` script
writes), with the signing key checked first instead of piping a script into
a root shell.

The package is `Architecture: all` and builds everything on the target,
so the same `.deb` installs on arm64 as on amd64 — every dependency it
declares exists on both in Ubuntu, and NodeSource's 22.x repository
publishes both. Untested on arm64 all the same. The offline `.deb` is
the exception: it carries prebuilt binaries, so it is
`Architecture: amd64` or `arm64` and built once per architecture.

`apt remove` stops the services but leaves your data in place; `apt purge`
prints exactly what a full wipe (database, `/opt/raven`, the `raven`
system user) requires rather than doing it automatically — that's too
high-stakes to run unattended.

### Option 2: `install.sh`

One command, on a fresh Ubuntu box:

```
curl -fsSL https://raw.githubusercontent.com/C4-Raven/c4raven-server-setup/master/install.sh | bash
```

This installs everything in one pass: system packages, PostgreSQL, RabbitMQ,
the backend and frontend, nginx, mediamtx, and the systemd services. It asks
whether to:

- turn on Cloudflare Turnstile, the login-page bot check (you'll need a site
  key and secret key from your Cloudflare dashboard's Turnstile section)
- set up a public domain, which gets you a real Let's Encrypt certificate
  instead of a self-signed one
- turn on the web map
- turn on port 8088, the unencrypted device port

At the end it installs Federation Hub if you have its TAK.gov download (see
[Federation Hub](#federation-hub)). Run it as your own sudo-capable user, not
root and not `raven`. It uses `sudo` itself where needed and prompts for your
password on the terminal even when piped into `bash`. Update later with
[c4raven-updater](#update), which always pulls the latest `main` rather than a
pinned version.

To run it unattended (cloud-init, Ansible, no terminal at all), answer the
questions in the environment instead. A question whose variable is set is
never asked; set one to empty to answer "no":

| Variable | Answers |
| --- | --- |
| `RAVEN_TURNSTILE_ENABLE` | Turnstile on (`true`/`yes`/`1`) or off (anything else) |
| `RAVEN_MAP_ENABLE` | Web map on (`true`) or off (`false`). Off: no Map page and browsers fetch no tiles from public map servers (OpenStreetMap, Google, Esri, CARTO). Asked by `install.sh`, the `.deb` asks through debconf, `rpm` reads it from `setup.conf` |
| `RAVEN_ENABLE_TCP_STREAMING_PORT` | The unencrypted device port 8088/tcp on (`true`) or off (`false`, the default). On: devices send CoT over plain TCP on 8088, and 8088/tcp is opened in a running firewall. It has no encryption and no authentication (anything that can reach it can send to every map), so only for some radios and gateways that can't use certificates. Off leaves any firewall rule for 8088 alone. A server already set to `true` in `config.yml` keeps it. Asked by `install.sh`, the `.deb` asks through debconf, `rpm` reads it from `setup.conf` |
| `RAVEN_TURNSTILE_SITE_KEY`, `RAVEN_TURNSTILE_SECRET_KEY` | the Turnstile keys (asked for if Turnstile is on and they are unset) |
| `RAVEN_DOMAIN` | the public domain; empty for none |
| `RAVEN_FEDHUB_ARTIFACT` | path to the Federation Hub `.deb`, `.rpm` or Docker `.zip`; empty to skip Federation Hub. Unset: looked for in `~/Downloads` |
| `RAVEN_FEDHUB_DEB` | older name for `RAVEN_FEDHUB_ARTIFACT`; `RAVEN_FEDHUB_DEB=` (empty) still skips Federation Hub |
| `RAVEN_FEDHUB_SKIP` | `1` skips Federation Hub without looking for it |
| `RAVEN_DB_PASSWORD` | the existing `raven` PostgreSQL password, on a re-run that can't find it in `config.yml` or the secrets file |
| `RAVEN_SKIP_SYSTEMD_CHECK` | `1` skips the systemd-as-PID-1 check (see [Running in Docker](#running-in-docker)) |
| `REPO_RAW` | where to fetch the templates and helpers from; `file:///path/to/c4raven-server-setup` uses a local checkout |

```
curl -fsSL https://raw.githubusercontent.com/C4-Raven/c4raven-server-setup/master/install.sh \
  | RAVEN_TURNSTILE_ENABLE=false RAVEN_DOMAIN=tak.example.org RAVEN_FEDHUB_SKIP=1 bash
```

The names match the `.rpm`'s (below). The installer still needs
passwordless `sudo` when there is no terminal to type a password into.

Everything that differs between distributions (package manager and
package names, the nginx layout, PostgreSQL's initdb, firewalld, SELinux)
goes through `lib/distro.sh`. On Rocky / Alma / RHEL 9, `install.sh` hands
over to [`install-rocky.sh`](rocky-el9.md#install), which installs the
release's tested online download. `RAVEN_SOURCE_INSTALL=1` makes it do its own
source install there instead; that path is not tested in releases.

### Option 3: `.rpm` package (Rocky / Alma / RHEL 9)

Most servers should use the one command in
[Rocky / Alma / RHEL 9](rocky-el9.md#install), which does all of this. The
`.rpm` is inside that release download, not a separate file on the Releases
page.

By hand, EL9 needs its repositories set up first: `dnf` has to be able to
resolve `rabbitmq-server` and `certbot` *before* the package is installed, so
this cannot live inside the package:

```
sudo ./c4raven-el9-repos.sh
sudo dnf install ./c4raven-server-*.el9.*.rpm
```

That enables EPEL 9 and CRB, adds the RabbitMQ repository, and switches
the `nodejs` module stream to 22 (EL9's default is 18, which cannot
build the UI). Build the RPM itself with `PKG_VERSION=2.5.29
./packaging/rpm/build-rpm.sh`; it is `noarch` like the `.deb`, builds nothing at
package-build time, and does the whole setup on the target machine from
`/usr/libexec/c4raven-server/configure.sh`.

There is no debconf on RPM, so the questions the `.deb` asks are
answered in a file instead. Either set them in the environment for an
unattended install:

```
sudo RAVEN_DOMAIN=tak.example.org dnf install ./c4raven-server-*.rpm
```

or install first, then edit `/etc/c4raven-server/setup.conf` and apply
it with `sudo c4raven-setup` — the same code path, idempotent, as many
times as you like. `setup.conf` is `%config(noreplace)` and mode 0600
(the Turnstile secret passes through it, and is blanked out of the file
once it has been consumed).

The practical differences from Ubuntu, all of them things an operator will
notice, are in [`docs/rocky-el9.md`](rocky-el9.md): SELinux and firewalld are
on by default, the nginx layout has no `sites-available`/`sites-enabled`,
PostgreSQL ships uninitialised, the venv is built with `python3.12` rather
than `python3`, the full `ffmpeg` is not packaged for EL9 (`ffmpeg-free` is
used), and on aarch64 RabbitMQ is capped at 4.3.2. Federation Hub on EL uses
the TAK.gov `.rpm` or its Docker release (see [Federation
Hub](#federation-hub)).

At the end, every option makes sure the first administrator account has
to set a real password on first login (see [`seed_admin.py`](#files)
below) and prints the URL to log in at, followed by the first sign-in on
lines of their own: username `Admin`, password `password`. Sign in with
those straight away; CROW only lets you set your own password (at least
9 characters) before anything else.

### If the install fails the first time

`install.sh` stops at the first step that fails, prints which step it
was, and says how to resume. Fix the cause it printed (most often a
network blip, or a machine short of the roughly 2 GB of memory the UI
build needs) and **run the same command again**. A re-run resumes: it
keeps the database and its users, the certificate authority and server
certificate, `config.yml`, `mediamtx.yml`, the source checkouts and the
secrets file. It reuses the database password from the previous run
(from `config.yml` or `/crw/raven/.raven-secrets.env`; `RAVEN_DB_PASSWORD`
supplies it if neither has one) and the domain answer it saved in
`/crw/raven/.install-answers`. Network steps are retried with backoff
before they count as a failure.

At the end, `install.sh` checks the services, the database migrations and
a live API request, prints a PASS/FAIL summary, and exits non-zero if
anything failed.

If the web UI comes up but nobody can log in, or `raven.service` is
missing, use the recovery tools in
[c4raven-updater](https://github.com/C4-Raven/c4raven-updater), as your
own sudo-capable user:

```
git clone https://github.com/C4-Raven/c4raven-updater.git
cd c4raven-updater
./diagnose-login.sh      # says what is wrong; changes nothing
./finish-install.sh      # repairs what is missing
```

`diagnose-login.sh` prints service states, code versions, whether the
schema is at the latest migration, the login settings (no secrets), each
account's flags, a scripted login straight to the backend and through
nginx, the nginx sites and certificates, and recent errors. It tests
the first administrator (`Admin`, or `administrator` on older servers) with
the default password unless you set `LOGIN_USER` and `LOGIN_PASS`.

`finish-install.sh` walks the install in order and repairs only what is
missing or broken: backend, `config.yml`, the PostgreSQL role and
database, migrations, the CA, mediamtx, the nginx sites, the web UI,
RabbitMQ, the secrets file, the systemd units, and finally a login test
of the first administrator. It never drops the database and never
regenerates an existing CA, `config.yml` or nginx site. The updater's
`update.sh` runs it by itself when it finds an install that never
finished.

### Running in Docker

To run CROW in a container, use the images in
[CROW in containers](containers.md). The rest of this section is for running
one of the normal installers inside a container, as the tests do.

The stack is a set of systemd services (PostgreSQL, RabbitMQ, nginx,
mediamtx and the five CROW units), so the container has to run systemd
as PID 1. Start from an image whose
`CMD` is `/sbin/init` and give it what systemd needs. The test matrix
uses these images, in [`tests/images/`](../tests/images):

- `Dockerfile.ubuntu-24.04` — `ubuntu:24.04` plus `systemd`, `dbus`,
  `sudo`, `curl`, `tzdata`; removes `/usr/sbin/policy-rc.d` (otherwise
  package installs never start their services); masks the udev, getty and
  kernel-mount units a container cannot run; `STOPSIGNAL SIGRTMIN+3`.
- `Dockerfile.rocky-9` — `rockylinux:9-ubi-init` with the same masks.

Both add an ordinary sudo-capable user, `tester`, because `install.sh`
refuses to run as root. Build and start one the way
[`tests/lib/common.sh`](../tests/lib/common.sh) does:

```
docker build -t c4raven-ubuntu -f tests/images/Dockerfile.ubuntu-24.04 tests/images
docker run --detach --name raven \
  --privileged --cgroupns=host \
  --tmpfs /run --tmpfs /run/lock \
  --volume /sys/fs/cgroup:/sys/fs/cgroup:rw \
  --hostname raven \
  -p 80:80 -p 443:443 -p 8080:8080 -p 8443:8443 -p 8446:8446 \
  -p 8089:8089 \
  c4raven-ubuntu
docker exec -it -u tester raven bash -lc \
  'curl -fsSL https://raw.githubusercontent.com/C4-Raven/c4raven-server-setup/master/install.sh | bash'
```

All of `--privileged --cgroupns=host --tmpfs /run --tmpfs /run/lock
--volume /sys/fs/cgroup:/sys/fs/cgroup:rw` are needed. Leaving one out
does not fail loudly: systemd boots degraded and half the units never
start, which looks like an install bug. With podman, add
`--systemd=always`. Inside such a container every install path runs
unchanged; `tests/run-matrix.sh` installs and verifies each one this way.
To try an offline install, `docker cp` the bundle in and run it with no
network.

The `-p` list covers the web UI (80/443), VPN onboarding (8080), the
EUD port (8089 SSL), the Marti API (8443) and
enrollment (8446). For video add 8322 (RTSPS), 1936 (RTMPS), 8554 (RTSP),
1935 (RTMP), 8189/udp (WebRTC) and 8890/udp (SRT): the same list `install.sh` opens in the firewall. Data lives in the
container, so `docker rm` deletes it: back it up (c4raven-updater's
`update.sh` writes a backup on each run) or keep the container.

`install.sh`, the `.deb`, the `.rpm` and the offline `install.sh` all
check for systemd as PID 1 before changing anything, and stop with the
flags above if it is missing; `RAVEN_SKIP_SYSTEMD_CHECK=1` skips the
check. c4raven-updater can run as root in a container (which often has no
other account); without systemd it still updates code, migrations, config
and nginx files, skips the restarts and lists what to restart yourself.

### Federation Hub

TAK Federation Hub connects this server to other TAK servers. It is
licensed software, so no installer here can download it for you. Get it
from your TAK.gov account in one of these forms:

- **`takserver-fed-hub_<version>_all.deb`**: Ubuntu/Debian only.
- **`takserver-fed-hub-<version>.noarch.rpm`**: Rocky/Alma/RHEL 9 only.
- **the Federation Hub Docker release** (a `.zip` with `fed`, `hub` and
  `docker` in its name) — Ubuntu/Debian or Rocky/Alma/RHEL 9.

Put the file in `~/Downloads` (a subfolder is fine) of the user who runs
the installer **before** running `install.sh`. Its last step finds the
file and installs Federation Hub with
[c4raven-updater](https://github.com/C4-Raven/c4raven-updater)'s
`install-fedhub.sh`: MongoDB, its certificates and config,
the systemd service, the firewall ports, and the CROW side
(`config.yml`, certificates and `fedhub_bridge.service`). If no file is
found, it asks for the path. Press Enter to skip, or type `never` to stop
being asked. Unattended runs use `RAVEN_FEDHUB_ARTIFACT=/path/to/file`, or
`RAVEN_FEDHUB_SKIP=1` to skip it (see the variables table above).

Federation Hub never fails the main install. If its step fails or is
skipped, the install carries on, says so at the end, and prints the
commands below. Ctrl-C at one of its prompts skips just that step; the
rest of the install still runs.

`install.sh` keeps c4raven-updater in `~/c4raven-updater` and updates it
with `git pull --ff-only`. It never discards anything there. If the pull
fails (no network, local changes, a diverged branch), it warns and uses the
copy as it is, or, if that copy has no `install-fedhub.sh`, prints how to
move it aside and clone a fresh one. If `~/c4raven-updater` is not a git
checkout at all, it is left alone and the clone goes to
`~/c4raven-updater.clone` instead.

If you installed CROW without a domain name, the step asks one question:
`Host name or IP clients and Raven will use for Federation Hub [192.168.x.x]`.
The hub's certificate is issued for exactly that name, and CROW and every
partner TAK server must connect using it. If partners are only on your own
network, press Enter to accept the LAN IP shown, and make sure that IP
won't change (static IP or DHCP reservation). If partners connect over the
internet, type the public DNS name that points at this server. With a
domain set, the domain is used and nothing is asked.

Re-running `install.sh` keeps the host name Federation Hub was set up with,
even if you give a different domain this time. To change the hub's host,
run `./install-fedhub.sh --host NEW_NAME` from c4raven-updater.

The full walk-through is in
[c4raven-updater's Federation Hub guide](https://github.com/C4-Raven/c4raven-updater/blob/master/docs/details.md#federation-hub):
every question it asks, what it prints at the end, logging in to the admin
console, and what to do when it didn't install.

To connect this server to another CROW server, or to a TAK Server that runs
its own TAK Federation Hub, see
[Connecting CROW servers with Federation Hub](federation.md).
New to federation and linking to a TAK Server? Start with the short guide,
[Connect CROW to a TAK Server](federation-tak-server.md).

#### If the Federation Hub step failed or was skipped

Download the file from TAK.gov into `~/Downloads`, then, as your own
sudo-capable user (not root, not `raven`):

```
git clone https://github.com/C4-Raven/c4raven-updater.git ~/c4raven-updater   # already have it? cd ~/c4raven-updater && git pull --ff-only
cd ~/c4raven-updater && ./install-fedhub.sh            # finds the file in ~/Downloads, or asks for its path
./install-fedhub.sh --artifact "/path/to/takserver-fed-hub_X_all.deb"   # or the Rocky .rpm, or the Docker .zip
```

It is safe to run again. `./install-fedhub.sh --check` changes nothing; it
exits 0 when Federation Hub is installed and wired into CROW, 3 when it
is not installed and 4 when it is installed but CROW is not wired to it.
c4raven-updater's `./update.sh` and `./finish-install.sh` also check for
Federation Hub and offer to install it.

The `.deb` and the `.rpm` do not install Federation Hub. They point at these
same steps. The offline bundles' `install.sh` asks about it and runs the
Federation Hub bundle (`federation-hub-offline_<version>_<system>.tar`) for
you when it and the TAK.gov file are in `~/Downloads`. Their package scripts run as root,
but run the steps as your normal sudo-capable user. When `install.sh`
cannot download c4raven-updater, it uses an existing checkout in
`~/c4raven-updater` if there is one. On a server with no internet
(including the offline `.deb`), skip the `git clone`: copy a
c4raven-updater checkout from a connected machine into `~/c4raven-updater`
along with the TAK.gov file. Its dependencies, such as MongoDB, may still
need a package mirror.

## Connecting ATAK, iTAK and WinTAK

Clients enroll for their certificate on port **8446**. That port serves two
certificates, depending on how the client reaches the server:

- **Users who can reach the public domain** (only when you gave the installer
  a domain and certbot succeeded): in ATAK use **Quick Connect** and type the
  domain, e.g. `tak.example.org`, plus their username and password. 8446 shows
  them the Let's Encrypt certificate for that domain, which ATAK already
  trusts. Quick Connect only works with the domain name. It does not work with
  an IP address.
- **VPN and bare-IP users** (no domain, or the server is reached by its IP
  address over a VPN): an admin opens **Users** > **Enroll device** for the
  user, who scans the **Connect over VPN / IP** QR code with ATAK. It
  downloads a small connection package over plain HTTP on port 8080. The
  package contains the server's own CA certificate and enrolls with that CA as
  the only one ATAK trusts for this server, so the IP address needs no
  publicly trusted certificate. On iTAK, download the connection package from
  the same window and import it with **Upload Server Package**. On WinTAK,
  import it as a data package.

Behind the scenes, 8446's default server (`raven_certificate_enrollment`)
always presents CROW's internal-CA certificate, and that is what any
client that doesn't ask for the domain by name gets. An IP-address TLS
connection sends no SNI. When a Let's Encrypt certificate exists, the
installers add a second block, `raven_certificate_enrollment_domain`
(`server_name <your domain>`), that presents it. They re-create it on
every run, after certbot. Renewals are picked up by an nginx reload from
certbot's nginx installer and from
`/etc/letsencrypt/renewal-hooks/deploy/raven-nginx-reload`. Keep ports 8080
and 8446 open. All three install paths open both.

## Update

Update with **[c4raven-updater](https://github.com/C4-Raven/c4raven-updater)**.
It is the supported way to update every online install (`install.sh`, the
online `.deb`, or the older single-user layout). Run it as your own
sudo-capable user (not root, not `raven`):

```
git clone https://github.com/C4-Raven/c4raven-updater.git ~/c4raven-updater   # first time only
cd ~/c4raven-updater && git pull --ff-only && ./update.sh
```

`install.sh` already leaves a copy in `~/c4raven-updater`, so on most
servers you can skip the `git clone`.

Before changing anything it writes a timestamped backup under `~/backups/`
(database dump, data directory, deployed UI, `/etc/nginx`) and refuses to run
over local changes in either checkout. It then fast-forwards both repos,
rebuilds, runs and verifies the database migrations, applies the current nginx
fixes to the existing site files (including the `X-Ssl-Cert` hardening, on the
`raven_*` site files of either layout, restoring them if `nginx -t` fails),
restarts the services and waits for the health check. It picks the layout
itself, including the older single-user one (`~/.raven_venv`, `~/raven`,
`raven.service`, `/var/www/html/raven`). Its [details
page](https://github.com/C4-Raven/c4raven-updater/blob/master/docs/details.md#rolling-back)
has the rollback steps. The same repo carries `finish-install.sh` and
`diagnose-login.sh`; see [If the install fails the first
time](#if-the-install-fails-the-first-time).

A `.deb` or `.rpm` install that should stay on pinned releases is upgraded
by installing the newer package instead (`sudo apt install ./c4raven-server_<newer>_all.deb`
or `sudo dnf install ./c4raven-server-<newer>.rpm`), which re-runs its
configure step and checks out the commit that version pins. An offline
install is upgraded with a newer offline bundle.

### Upgrading Ubuntu to 26.04 in place

After `do-release-upgrade` to 26.04 (Python 3.14, PostgreSQL 18):

- **Offline install:** run the `resolute` bundle's `sudo ./install.sh`.
  Over an existing install it does the rest itself: it builds a fresh
  backend venv for Python 3.14, moves the CROW database from the old
  PostgreSQL cluster (16 on 24.04, 17 on 25.10) to 18 with
  `pg_upgradecluster` (removing an empty `18 main` the upgrade may have
  created first), and if RabbitMQ will not start on 24.04's 3.12 data it
  moves `/var/lib/rabbitmq/mnesia` aside and starts fresh (CROW's broker
  state is transient). The old cluster is kept, stopped; once CROW
  checks out, free it with `sudo pg_dropcluster <old> main`. Set
  `RAVEN_SKIP_MIGRATION=1` to skip these steps.
- **Online install:** as the `raven` account, remove the app venv and
  Poetry's cache in its home folder (`/crw/raven` or `/opt/raven`):
  `c4raven-server/.venv` and `.local/share/pypoetry`, then re-run
  c4raven-updater (or `install.sh`). Move PostgreSQL by hand: if the
  upgrade created an empty `18 main`, `sudo pg_dropcluster --stop 18
  main`, then `sudo pg_upgradecluster <old> main`, check CROW, and only
  then `sudo pg_dropcluster <old> main`. From 24.04, also `sudo systemctl
  stop rabbitmq-server`, clear `/var/lib/rabbitmq/mnesia`, and start it
  again (3.12 to 4.0.5 is not a supported direct upgrade; 25.10 is
  already 4.0.5).

### Quick alternative: `update.sh`

This repo also has a one-line `update.sh`. It does **not** take a backup,
and it only knows the `raven` layout (it stops on the older single-user
one with "No existing install found"), so prefer c4raven-updater:

```
curl -fsSL https://raw.githubusercontent.com/C4-Raven/c4raven-server-setup/master/update.sh | bash
```

Pulls the latest `main` of `c4raven-server` and `c4raven-ui`, reinstalls
the backend (`poetry install`), rebuilds the frontend with `yarn` and
deploys it to the webroot, then restarts the services (`raven`,
`cot_parser`, `eud_handler`, `eud_handler_ssl`, `mediamtx`, and
`federation-hub` if it's running) — you'll be asked for your `sudo`
password on the terminal as needed. Database migrations happen
automatically when `raven` restarts — there's no separate migration step
to run. It also adds `proxy_set_header X-Ssl-Cert "";` to the existing
nginx sites that don't verify client certificates (backing each file up
first and restoring it if `nginx -t` fails). Never touches your
`config.yml` or data — safe to run any time.

On a server installed from the Rocky online download, `update.sh` hands over
to `install-rocky.sh --update`. Like c4raven-updater, it always pulls the
latest `main`.

## Files

- **`install.sh`** / **`update.sh`** — see above.
- **`lib/distro.sh`** — the distro/architecture shim everything else is
  meant to go through, sourced by `install.sh` (which fetches it
  alongside `lib/colors.sh`, since `curl | bash` has no repo on disk) and by
  the RPM's setup script. `detect_distro` sets the family, the
  architecture in dpkg's and mediamtx's spellings, the nginx paths, the
  service names and the interpreter to build the venv with; the rest of
  the file is package names, `firewall_open`, the SELinux fixups and
  PostgreSQL's initdb. Nothing in it changes the system until you call
  one of the doers, and every function is safe to run twice.
- **`packaging/rpm/`** — the EL9 counterpart of `packaging/debian/`:
  `c4raven-server.spec` mirrors `packaging/debian/control` and the maintainer
  scripts, `build-rpm.sh` mirrors `build-deb.sh` (stage a tree, hand it
  to `rpmbuild`), `configure.sh` mirrors `postinst` step for step, and
  `setup.conf` + `c4raven-setup` stand in for debconf and
  `dpkg-reconfigure`. `c4raven-el9-repos.sh` is the source of truth for
  which repository each EL dependency comes from, and the one file to
  read before arguing about RabbitMQ versions on aarch64.
- **`tests/`**, **`.github/workflows/install-matrix.yml`**,
  **`.github/workflows/lint.yml`** — the verification matrix.
  `run-matrix.sh` installs each {distro, arch, method} cell end to end
  in a systemd container and then runs `verify.sh` against it, which
  asserts the stack is actually serving rather than that the installer
  exited 0. A cell whose inputs don't exist is skipped with a reason,
  never failed. CI runs amd64 on every push and the full cross product —
  arm64 included, on native runners — nightly; QEMU is deliberately not
  used, because Node and the Erlang JIT don't survive it reliably enough
  for a red/green signal.
- **`packaging/debian/`**, **`tools/build-deb.sh`** — the `.deb` package source.
  `build-deb.sh` stages a package tree and calls `dpkg-deb --build`
  directly (not `dpkg-buildpackage`/debhelper — there's no compilation at
  package-build time, the venv is built by postinst on the target
  machine). `.github/workflows/release.yml` runs it on every `v*` tag push
  and attaches the result to a GitHub Release. Tags are `vX.Y.Z` (e.g.
  `v2.1.3`); keep the same scheme so `dpkg` orders upgrades correctly.
- **`tools/build-offline.sh`**, **`packaging/offline/`** — the offline build (see
  [Offline](#offline-no-internet-on-the-server)). It stages the wheels,
  UI, mediamtx and plugin, then calls `build-deb.sh` with
  `OFFLINE_PAYLOAD` set; the payload lands in
  `/usr/share/c4raven-server/offline`, and its presence is what switches
  the same postinst to installing from local files. Offline installs run
  from a plain venv at `/opt/raven/venv` (a symlink into
  `/opt/raven/venvs/`, swapped on upgrade) instead of the git checkout.
  `packaging/offline/` holds the `install.sh` and `README.txt` templates each
  archive ships with.
- **`lib/seed_icons.py`** — used by the offline package: loads the bundled
  `iconsets.sqlite` into an empty `icons` table (exit 3 when it already
  has rows).
- **`lib/seed_plugin.py`** — used by the offline package: copies a bundled
  APK into the data folder's `packages/`, writes its `packages` row and
  regenerates the `product.infz` indexes. Never downgrades; exit 3 when
  the same or a newer revision is already published.
- **`nginx_configs/`**, **`mediamtx.yml`**, **`lib/rabbitmq.conf`** — templates
  `install.sh` fetches and fills in (`SERVER_CERT_FILE`, `RAVEN_DATA_PLACEHOLDER`, ...)
  at install time. `build-deb.sh` runs the same substitution over the same
  files at build time for the `.deb` (every path they reference is a fixed
  `/opt/raven/...` constant), so there is only one copy of each to
  maintain. Not meant to be used standalone.
- **`seed_admin.py`** — run automatically at the end of both installs.
  The server creates its own first administrator the first time it starts
  on an empty database (`Admin` / `password`; `administrator` before v2.5.24,
  and existing servers keep that name). This script makes sure an account
  still on that default password must set a real one on first login (or
  creates it that way if the server hasn't yet), and prints which account to
  sign in with. Leaves the database alone — exit 3 — once the password was
  changed, so it's safe to keep around. Can also be
  run by hand as the `raven` user:
  `cd /crw/raven/c4raven-server && FLASK_APP=raven.app RAVEN_DATA_FOLDER=/crw/raven/data poetry run python /crw/raven/seed_admin.py`
  (`/opt/raven` on a server installed before the move, or from a package)
  (the `.deb` keeps its copy at `/usr/share/c4raven-server/seed_admin.py`).

One dependency has gone away: **`pgloader`**. It used to be declared but
is not invoked anywhere in any CROW repo. It belonged to a
sqlite-to-postgres migration path this server does not have. It is out
of `packaging/debian/control` and was never carried
into the RPM. Existing servers are unaffected; `sudo apt remove
pgloader` if you want the disk back.

## Layout

Everything runs under a dedicated, non-login `raven` system account (not
whoever ran `install.sh`) at `/crw/raven`:

- `/crw/raven/c4raven-server`, `/crw/raven/c4raven-ui` — the two repos.
  The backend's dependencies come from Poetry (`poetry.lock`), with its
  virtualenv kept in-project at `c4raven-server/.venv`.
- `/crw/raven/data` — `config.yml`, the certificate authority, mediamtx
  recordings, logs, uploads. Equivalent to `RAVEN_DATA_FOLDER`.
- `/crw/raven/.raven-secrets.env` — a locked-down (600) file read via
  systemd's `EnvironmentFile=`, supplying `RAVEN_DATA_FOLDER` (so the app
  can find `config.yml` in the first place) plus the database/RabbitMQ
  credentials.
- PostgreSQL role and database are both named `raven`.
- nginx configs and the webroot are named to match:
  `/etc/nginx/sites-available/raven_*`, `/var/www/html/raven`.

`/crw/raven` is where `install.sh` puts new installs. Servers installed
before that, and every `.deb`, `.rpm` and offline install, use
`/opt/raven` with the same layout underneath. A re-run of `install.sh`
or `update.sh` finds an existing install through the `raven` account's
home folder and stays where it is; nothing is moved. `RAVEN_HOME=/path`
picks another folder for a new install. On Rocky/RHEL with SELinux,
`install.sh` labels `/crw` the same as `/opt`.

On Rocky/RHEL the `/crw/raven` layout, the `raven` user, the database
names and the webroot are all identical — the paths that move are the
ones the distribution owns: nginx sites are
`/etc/nginx/conf.d/raven_*.conf` and streams
`/etc/nginx/stream.d/*.conf` (there is no available/enabled split to
symlink across), PostgreSQL's cluster is `/var/lib/pgsql/data`, and
nginx runs as `nginx` rather than `www-data`. The offline layout differs
more: no source checkout, and a plain venv at `/opt/raven/venv`
symlinked into `/opt/raven/venvs/`. See
[`docs/rocky-el9.md`](rocky-el9.md) for the full list and for what
to check first when something is broken.
