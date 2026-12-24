# Rocky / Alma / RHEL 9

How to install CROW, the free, open-source TAK server by C4 Raven, on Rocky
Linux, AlmaLinux or RHEL 9 (x86_64), and what an operator who knows the
Ubuntu install will find different. Each release's online and offline
downloads are installed and checked on a clean Rocky Linux 9 virtual machine.
aarch64 is untested: see
[the support matrix](install-details.md#supported-platforms).

Commands, file names, services and
some screens still say `raven` or **Raven**: that is the same software.

## Install

As a user who can run `sudo` (or as root):

```
curl -fsSL https://raw.githubusercontent.com/C4-Raven/c4raven-server-setup/master/install-rocky.sh | bash
```

`install-rocky.sh` finds the latest release (from the redirect of
`releases/latest`, not the GitHub API), downloads
`c4raven-server-online_<version>_el9.tar.gz`, checks its sha256 against the
release's `SHA256SUMS`, unpacks it in a fresh temporary folder and runs its
`install.sh` with sudo. A Minimal install has no `tar`; it installs that first.
Without questions:

```
curl -fsSL https://raw.githubusercontent.com/C4-Raven/c4raven-server-setup/master/install-rocky.sh | RAVEN_DOMAIN=tak.example.org bash -s -- --yes
```

The answer variables (`RAVEN_DOMAIN`, ..., `RAVEN_FEDHUB_ARTIFACT`,
`RAVEN_FEDHUB_SKIP`) are passed across sudo. For testing, `RAVEN_VERSION=X.Y.Z`
picks a release, `RAVEN_ONLINE_TARBALL=/path/or/url` uses that download (its
`.sha256` or a `SHA256SUMS` beside it) and `RAVEN_RELEASE_BASE` another download
site.

Or by hand: download `c4raven-server-online_<version>_el9.tar.gz` and the
release's `SHA256SUMS`, then:

```
sha256sum -c --ignore-missing SHA256SUMS
tar -xzf c4raven-server-online_<version>_el9.tar.gz
cd c4raven-server-online_<version>_el9
sudo ./install.sh
```

It checks the machine before changing anything, asks up to six questions (the
last: install Federation Hub too?), adds the package repositories, installs the
`c4raven-server` package, sets the server up and checks that it works. Log in as
`Admin` with the password `password` and set your own. If it stops, fix what it
names and run it again. Without questions:
`sudo RAVEN_DOMAIN=tak.example.org ./install.sh --yes` (`--help` lists every
answer).

The server downloads the backend and UI source from the public C4-Raven
repositories on GitHub during setup. No GitHub account or token is needed.

The Ubuntu [one-command installer](../README.md) (`curl ... install.sh | bash`)
hands over to `install-rocky.sh` on Rocky 9, unless it installed CROW on
this machine before. `RAVEN_SOURCE_INSTALL=1` makes it do its own source install
in `/crw/raven` instead of `/opt/raven`; that path is not tested in releases.
Use one or the other, not both.

### Federation Hub

The installer asks whether to install Federation Hub. Put the TAK.gov
Federation Hub `.rpm` (or the Docker `.zip`) in `~/Downloads` first; the
updater's `install-fedhub.sh` finds it there (also in the sudo user's
`~/Downloads`). With `--yes` it is installed when `RAVEN_FEDHUB_ARTIFACT` names
the file or one is found in `~/Downloads`, and skipped otherwise;
`RAVEN_FEDHUB_SKIP=1` skips it. A failure is a warning: the server is not
affected. Later:

```
bash /usr/local/lib/c4raven-updater/install-fedhub.sh
```

Without internet, the offline installer asks the same question. It needs two
more files in `~/Downloads` (or next to the CROW server bundle): the
Federation Hub bundle (`federation-hub-offline_<version>_el9_x86_64.tar`, from
the same release) and the TAK.gov Federation Hub file (the `.rpm` or Docker
`.zip`). The Federation Hub bundle is not Federation Hub: it only installs what
the hub needs. Later, with both files in `~/Downloads`:

```
cd ~/Downloads && tar -xf federation-hub-offline_*_el9_x86_64.tar
cd federation-hub-offline_*_el9_x86_64 && sudo ./install-el9.sh
```

### Updating

Run the install command again:

```
curl -fsSL https://raw.githubusercontent.com/C4-Raven/c4raven-server-setup/master/install-rocky.sh | bash
```

(or `... | bash -s -- --update`, which never installs from scratch). On a
server installed from the online download it runs the newer release's
installer, which upgrades in place, or, when the latest release is already
installed, `c4raven-update`. A server installed with `install.sh` is updated
with its c4raven-updater (`~/c4raven-updater/update.sh`); one installed from the
offline download needs a newer offline download. The Ubuntu `update.sh`
one-liner hands over to `install-rocky.sh --update` on an online-download server.

`c4raven-update` updates the code between releases. As your normal user:

```
c4raven-update
```

With `sudo`, write the full path (`sudo /usr/local/sbin/c4raven-update`): Rocky's
`sudo` does not look in `/usr/local`. The updater offers to update itself first.
Its other tools are in `/usr/local/lib/c4raven-updater`.

### Package by hand

`dnf` has to be able to resolve `rabbitmq-server` and `certbot` *before* the
package is installed, so repositories come first:

```
sudo ./c4raven-el9-repos.sh
sudo dnf install -x 'proj-data-*' ./c4raven-server-*.el9.noarch.rpm
```

`c4raven-el9-repos.sh` enables EPEL 9 and CRB (`crb` on the rebuilds,
`codeready-builder-for-rhel-9-$arch-rpms` on RHEL), writes
`/etc/yum.repos.d/rabbitmq.repo`, and resets the `nodejs` module stream
to 22. EL9's default `nodejs` stream is 18, and the UI build (vite 8)
needs 20.19+/22.12+. `proj-data-*` is 760 MB of map-projection grids that
PostGIS suggests and nothing here uses.

### Building the download

```
PKG_VERSION=2.5.29 tools/build-online-el9.sh      # build/c4raven-server-online_2.5.29_el9.tar.gz
PKG_VERSION=2.5.29 packaging/rpm/build-rpm.sh               # only the RPM
```

`UPDATER_SRC=/path/to/c4raven-updater` packs that checkout's commit instead of
the newest one on GitHub. The RPM is `noarch` — like the `.deb`, it compiles
nothing at package-build time and builds the backend venv and the UI on the
target machine. Only an offline build (`--with offline`, a staged payload) is
architecture-specific.

### Where each dependency comes from

| Component | Repository |
| --- | --- |
| nginx, nginx-mod-stream, postgresql(-server), python3.12, gcc, make, git-core | AppStream / BaseOS, both arches |
| certbot, python3-certbot-nginx (noarch), erlang 26.2.5, ffmpeg-free 7.1.5 | EPEL 9, both arches |
| rabbitmq-server (noarch) | `yum1`/`yum2.rabbitmq.com` |
| erlang (newer than EPEL's) | `yum1`/`yum2.rabbitmq.com`, **x86_64 only** |
| full `ffmpeg` (patent-encumbered codecs) | RPM Fusion only — not configured |

### Answering the install-time questions

RPM has no debconf and no equivalent: `%post` runs unattended, often
with no controlling terminal at all (dnf under Ansible, kickstart, a
container build). So the questions the `.deb` asks interactively are
read from `/etc/c4raven-server/setup.conf` instead, with the
environment taking precedence over the file:

```
sudo RAVEN_DOMAIN=tak.example.org dnf install ./c4raven-server-*.rpm
```

or install first, fill in the file, and apply it:

```
sudo c4raven-setup          # same code path %post runs, idempotent
sudo c4raven-setup --edit   # open it in $EDITOR first
sudo c4raven-setup --show   # print the answers, secret masked
```

`setup.conf` is `%config(noreplace)` (an upgrade never clobbers your
answers) and mode 0600, because `RAVEN_TURNSTILE_SECRET_KEY` passes
through it — it is consumed on the first successful run and blanked out
of the file afterwards, living only in `config.yml` from then on.

Beyond the domain, Turnstile, web map and port 8088 answers, `setup.conf`
carries three EL-only knobs with no Debian counterpart:

- `RAVEN_PYTHON` (default `python3.12`) — the interpreter the venv is
  built with.
- `RAVEN_OPEN_FIREWALL` (default `true`) — open the ports in firewalld.
- `RAVEN_SELINUX_FIXUP` (default `true`) — apply the SELinux policy.

If `%post` fails, the package stays installed and nothing is rolled
back: rpm has no `dpkg --configure -a` to resume with, so `c4raven-setup`
is the retry, and it is safe to run as many times as you need.

## What differs from Ubuntu

| | Ubuntu | EL9 |
| --- | --- | --- |
| nginx sites | `sites-available` + a `sites-enabled` symlink | `/etc/nginx/conf.d/*.conf` — writing the file *is* enabling it |
| nginx streams | `streams-available`/`streams-enabled` | `/etc/nginx/stream.d/*.conf`, and the `stream{}` block is added to `nginx.conf` |
| nginx user | `www-data` | `nginx` |
| `proxy_params` | shipped by the distro | not shipped; the package installs its own copy |
| default site | a file in `sites-enabled` nobody enables | a `server{}` block inline in `nginx.conf`, commented out on install |
| PostgreSQL | cluster created and started by the package | `postgresql-setup --initdb` first, service disabled until then |
| `pg_hba.conf` | host connections already scram/md5 | `ident` by default; the two loopback lines are switched to `md5` (PG 13 stores md5 passwords, which `scram-sha-256` cannot verify) |
| Python | `python3` is new enough | `python3` is 3.9, below the backend's `>=3.11.5`; the venv uses `python3.12` |
| webroot | `/var/www` exists | `/var/www` does not exist at all and is created |
| MAC | AppArmor, no nginx profile enforced | SELinux targeted, **Enforcing** |
| Firewall | ufw installed but inactive | firewalld running, default-deny |
| PostGIS | `postgresql-postgis` | AppStream `postgis`, a Recommends; extension creation is best-effort |
| ffmpeg | `ffmpeg` | `ffmpeg-free` from EPEL, and only `Recommends:` |
| Federation Hub | optional, `.deb` or Docker release | optional, TAK.gov `.rpm` or Docker release |

The things that are identical and worth saying so: the install folder
(`/crw/raven` from `install.sh`, `/opt/raven` from the `.rpm`; `install.sh`
labels `/crw` like `/opt` for SELinux), the
`raven` system user, its `data` folder, `.raven-secrets.env`, the
`raven` role and database, `/var/www/html/raven`, and all five systemd
units.

## SELinux

This is the one most likely to cost you an afternoon. EL9 is Enforcing
out of the box and four separate things bite:

1. **`httpd_can_network_connect` is off by default.** nginx (`httpd_t`)
   may not open outbound sockets at all, so every `proxy_pass` to
   `127.0.0.1:8081` / `:8888` / `:8889` and every stream proxy returns
   **502 while the backend tests perfectly healthy on localhost**. If
   you take one thing from this page, take this: a 502 from nginx with a
   `curl http://127.0.0.1:8081/api/health` that answers fine is this
   boolean, not the app.
2. **nginx may only bind ports the policy already grants it.** 80, 443
   and 8443 are `http_port_t`, and 8080 is `http_cache_port_t` — the
   stock targeted policy lets `httpd_t` bind all four, so none of them
   need relabelling. 8446 and the TLS media proxies (8322 rtsps, 1936
   rtmps) are *not* labelled for httpd, and nginx fails to
   start on them until `semanage port` says otherwise. (Relabelling a
   port the base policy already owns, such as 8080, simply fails and is
   ignored — harmless, but it is not what makes nginx work.)
3. **File labels.** A webroot created under `/var/www` inherits `var_t`
   from its parent rather than the `httpd_sys_content_t` the policy maps
   it to, so nginx 403s every asset — and that is true again after every
   rsync of a new UI build. The CA's cert and key live under `/opt`,
   which `httpd_t` cannot read either; they are labelled `cert_t`.
4. **The log folder.** systemd opens the services' log file itself and may
   not write files labelled like the rest of `/opt`, so every CROW service
   would stop with `status=209/STDOUT`. The folder is labelled `var_log_t`.

The setup script does all four (`setsebool -P`, `semanage port`,
`semanage fcontext` + `restorecon`) when `RAVEN_SELINUX_FIXUP=true`,
which is the default. Checking by hand:

```
getenforce
getsebool httpd_can_network_connect
semanage port -l | grep http_port_t
ls -Z /var/www/html/raven /opt/raven/data/ca   # /crw/raven/data/ca for an install.sh install
ausearch -m AVC -ts recent
```

If you redeploy the UI yourself, `restorecon -RF /var/www/html/raven`
afterwards.

## firewalld

firewalld is running and default-deny for everything but ssh, so with
`RAVEN_OPEN_FIREWALL=false` the server installs successfully and is
unreachable from anywhere but localhost. What the setup opens:

- tcp 80, 443, 8080, 8089 (devices), 8443, 8446, 8322, 1936
- tcp 8554 (rtsp), 1935 (rtmp)
- udp 8189 (WebRTC ICE), 8890 (SRT)
- tcp 8088 (unencrypted devices), only with
  `RAVEN_ENABLE_TCP_STREAMING_PORT=true` in `setup.conf`. Setting it back
  to `false` turns the listener off but leaves the firewall rule alone.

It only ever *adds* allow rules, and it will not enable a firewall that
is switched off — turning one on mid-install would drop the SSH session
the installer is running in.

Nor does it reopen a port you closed. The ports it opened are listed in
`/var/lib/c4raven-server/firewall-opened` (ufw on Ubuntu works the same
way), and a later run (`dnf upgrade`, `c4raven-setup`, `install.sh` again,
`finish-install.sh`) only opens ports that are not in that list yet. A
server installed before 2.5.25 starts the list on its next run and opens
nothing then. To open every port again, run that step with
`RAVEN_FIREWALL_REOPEN=1`, for example `sudo RAVEN_FIREWALL_REOPEN=1
c4raven-setup`.

## PostGIS and ffmpeg

Neither is a hard dependency on EL, for different reasons.

**PostGIS** is in EL9 AppStream (`postgis` 3.5.3, x86_64 and aarch64, checked
against Rocky 9 repodata on 2026-10-26). Nothing in the current schema uses
it, so the RPM only Recommends it and the setup script creates the extension
if it can and carries on if it can't. PGDG's PostgreSQL
(`postgresql-16.service`) is not supported by the setup script.

**ffmpeg** is used in `mediamtx_api.py` for stream and recording thumbnails,
YouTube sources, and a browser copy of streams that some Android video apps
send. Missing it costs those features; other video still works. EPEL 9 ships
`ffmpeg-free` 7.1.5 for x86_64 and aarch64, which covers the remux this needs
(`-c:v copy -f rtsp`, no encoders), so that is what the package `Recommends:`.
RPM Fusion's full `ffmpeg` is an alternative if you want the patent-encumbered
codecs; it is not configured by default, because degrading one feature beats
making the whole install depend on a third-party multimedia repository.

## aarch64

Everything above applies, plus one hard limit: **RabbitMQ is capped at
4.3.2.** rabbitmq.com publishes `rabbitmq-server` as noarch, so one
repository serves both architectures, but its *erlang* repository has
x86_64 and noarch only — `yum1.rabbitmq.com/erlang/el/9/aarch64` 404s.
Erlang therefore comes from EPEL 9 (26.2.5), and RabbitMQ's packages
carry `Requires: erlang >= N, erlang < M`:

- 4.3.0–4.3.2: erlang >=26 <29
- 4.3.3 and later 4.3.x: erlang >=27 <29
- 4.4.0: erlang >=27 <30

dnf does not settle on 4.3.2 by itself: EL9's `best=True` makes
`dnf install rabbitmq-server` and every whole-system `dnf upgrade` fail
on the newer candidate. So on non-x86_64 `c4raven-el9-repos.sh` adds an
`excludepkgs=` for every version EPEL's erlang can't satisfy, and prints
a note saying so. Lift it once EPEL's erlang reaches 27.

## Offline

`c4raven-server-offline_<version>_el9_x86_64.tar` installs the server, and
everything it needs, on a machine that has no internet access:

```
sha256sum -c --ignore-missing SHA256SUMS
tar -xf c4raven-server-offline_<version>_el9_x86_64.tar
cd c4raven-server-offline_<version>_el9_x86_64
sudo ./install.sh
```

It asks one thing: whether to install [Federation Hub](#federation-hub) too
(`--yes` skips the question). Log in at `https://<this machine's IP>` as
`Admin` with the password `password`, which you must change straight away.
Settings (domain name, web map, the unencrypted device port 8088, firewall,
SELinux) are changed with `sudo c4raven-setup --edit`.

**Updating** needs no internet either. Copy the newer `.tar` to the server and run

```
sudo c4raven-update c4raven-server-offline_<version>_el9_x86_64.tar
```

With no file name it looks for the newest bundle in the current folder, your home
folder and on USB drives. Running the same version again repairs an install.
`sudo c4raven-update --check-config` applies only config and nginx fixes.

### How it installs

- dnf sees only the bundle: the machine's own repositories, plugins, excludes and
  proxy are ignored, so a missing mirror cannot hang it.
- A package the machine already has at a newer version is kept (`best=0`), so a
  newer 9.x than the one the bundle was built on works. On an older 9.x, some of
  the machine's packages are upgraded along with the dependency that needs it.
- An enabled module stream (`postgresql:16`, `nginx:1.24`) does not hide the
  bundled packages (`module_hotfixes=1`). `postgis`, `ffmpeg-free`
  and certbot are optional: if one cannot be installed, the install goes on
  without it.
- **Trust:** every Rocky, EPEL and RabbitMQ package is checked against its
  project's signing key when the bundle is built and again before installing. The
  keys are in `keys/` and are not added to the system. `c4raven-server` itself is
  not signed; `SHA256SUMS` covers it.
- A server that was installed online is refused: update that one online.

### Building the bundle

```
PKG_VERSION=2.5.29 ./tools/build-offline-el9.sh
```

The wheels must be compiled **on EL9**: it has glibc 2.34, and one locked
dependency (`mutf8`) has no wheel on PyPI for Python 3.12, so one compiled on
Ubuntu fails at import on the target. The script therefore works in a Rocky 9
root filesystem under `bwrap`, as a normal user, on any Linux machine; as root
on an EL9 machine or container it builds there directly. The payload comes
from `build-offline.sh`, the same as Ubuntu's. `tests/offline-el9.sh
BUNDLE.tar` installs the result into minimal systems of the same, an older and
a newer 9.x with the network cut off.

## Uninstall

`dnf remove c4raven-server` stops and disables the services and leaves
your data alone — deliberately. RPM has no purge/remove distinction, so
unlike the `.deb` the `%postun` has one chance to tell you what a full
wipe takes, and it prints the exact commands: dropping the database and
role, `/opt/raven`, the webroot, the `raven` user, the nginx files
(written by the setup script, not shipped by the package, so rpm does
not remove them), and the `semanage`/`firewall-cmd` changes. The stock
`nginx.conf` and `pg_hba.conf` were backed up in place as
`*.c4raven.bak`.

## When something is broken

In rough order of likelihood on a fresh EL9 box:

1. nginx 502s everything, backend healthy on localhost →
   `getsebool httpd_can_network_connect`.
2. nginx won't start, "bind() to 0.0.0.0:8446 failed" →
   `semanage port -l | grep http_port_t`.
3. 403 on every static asset → `ls -Z /var/www/html/raven`, then
   `restorecon -RF`.
4. Unreachable from the network, fine from the box → `firewall-cmd
   --list-ports`.
5. Backend won't start, database connection refused → `pg_hba.conf`
   still on `ident`, or the cluster was never initdb'd.
6. CA creation or device enrollment fails on PKCS12 → almost
   certainly FIPS mode (`fips-mode-setup --check`), not crypto-policies.
   Tested 2026-10-26 in a Rocky 9.8 rootfs (OpenSSL 3.5.5): the exact
   `openssl pkcs12 -legacy -export` calls in
   `raven/certificate_authority.py` succeed under DEFAULT, LEGACY and
   FUTURE and emit RC2-40 cert bags plus a 3DES key bag. Under FIPS the
   RC2 fetch is refused, openssl exits 1 and the server raises "Failed
   to export truststore / p12 key"; ATAK enrollment cannot work on a
   FIPS host. The setup script also preflights this and warns loudly.
7. UI build fails → the `nodejs` module stream is still 18.

`sudo tests/verify.sh` runs the full set of post-install assertions
against a live machine and is a reasonable first move on any of these.
