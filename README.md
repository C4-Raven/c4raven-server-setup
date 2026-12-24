<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/logo.png">
    <source media="(prefers-color-scheme: light)" srcset="docs/logo-black.png">
    <img src="docs/logo.png" alt="CROW Network by C4 Raven" width="480">
  </picture>
</p>

# CROW: the free, self-hosted TAK server

**CROW is the free, open-source, self-hosted TAK (Team Awareness Kit) server by
C4 Raven.** It connects ATAK, iTAK, WinTAK and TAKX devices on a server you run
yourself, and includes a web console to manage it. No TAK.gov account is needed.

It installs with one command on Ubuntu or Rocky Linux, or from a `.deb`, a
container or an offline bundle: see [Install](#install).

**New to this? Start here:**
[How to self-host a TAK server](https://c4-raven.github.io/self-host-tak-server.html),
the full guide with a picture of every screen, from an empty computer or a
Proxmox VM to ATAK connected.

**Read more:** [install guide](https://c4-raven.github.io/install.html) ·
[what is a TAK server?](https://c4-raven.github.io/what-is-a-tak-server.html) ·
[free TAK server options](https://c4-raven.github.io/free-tak-server.html) ·
[how CROW compares with other TAK servers](https://c4-raven.github.io/compare.html) ·
[FAQ](https://c4-raven.github.io/faq.html)

The commands, file names, services and some screens still say `raven` or
**Raven**. That is the same software: CROW.

<p align="center">
  <a href="https://c4-raven.github.io"><img src="https://img.shields.io/badge/docs-c4--raven.github.io-0b7285?style=flat-square" alt="Documentation"></a>
  <a href="https://c4raven.net"><img src="https://img.shields.io/badge/website-c4raven.net-1f2937?style=flat-square" alt="Website"></a>
  <a href="https://discord.gg/CxwzMQChP3"><img src="https://img.shields.io/badge/Discord-join%20the%20chat-5865F2?style=flat-square&logo=discord&logoColor=white" alt="Discord"></a>
  <a href="https://www.instagram.com/c4ravenofficial/"><img src="https://img.shields.io/badge/Instagram-c4ravenofficial-E4405F?style=flat-square&logo=instagram&logoColor=white" alt="Instagram"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0--or--later-blue?style=flat-square" alt="License: GPL-3.0-or-later"></a>
  <img src="https://img.shields.io/badge/Ubuntu-24.04%20%7C%2025.10%20%7C%2026.04-E95420?style=flat-square&logo=ubuntu&logoColor=white" alt="Ubuntu 24.04 | 25.10 | 26.04">
  <img src="https://img.shields.io/badge/Rocky%20Linux-9-10B981?style=flat-square&logo=rockylinux&logoColor=white" alt="Rocky Linux 9">
  <img src="https://img.shields.io/badge/install-online%20%7C%20.deb%20%7C%20container%20%7C%20offline-2ea44f?style=flat-square" alt="Install: online, .deb, container, offline">
  <a href="https://github.com/C4-Raven/c4raven-server-setup/releases"><img src="https://img.shields.io/github/downloads/C4-Raven/c4raven-server-setup/total?style=flat-square&label=downloads" alt="Downloads"></a>
</p>

<p align="center">
  <a href="#requirements"><strong>Requirements</strong></a> ·
  <a href="#install"><strong>Install</strong></a> ·
  <a href="https://c4-raven.github.io/self-host-tak-server.html"><strong>Full setup guide</strong></a> ·
  <a href="#connect-devices"><strong>Connect devices</strong></a> ·
  <a href="#update"><strong>Update</strong></a> ·
  <a href="https://c4-raven.github.io/guide/"><strong>User guide</strong></a> ·
  <a href="docs/CHANGELOG.md"><strong>Changelog</strong></a> ·
  <a href="https://discord.gg/CxwzMQChP3"><strong>Discord</strong></a>
</p>

<p align="center">
  <img src="docs/images/screenshots/dashboard.png" alt="Dashboard: EUDs online and an hour of CPU, memory, disk and network history" width="400">
  <img src="docs/images/screenshots/euds.png" alt="EUDs: connected TAK devices with platform, version and last event" width="400">
</p>

<p align="center">
  <img src="docs/images/screenshots/users.png" alt="Users: online dots, roles, active and website access switches, last IP" width="400">
  <img src="docs/images/screenshots/certificate-revocation.png" alt="Certificate revocation: a user's device certificates with Revoke buttons" width="400">
</p>

<p align="center">
  <img src="docs/images/screenshots/federation.png" alt="Federation Hub connection map: this CROW server linked to another CROW server and two TAK Server partners" width="400">
  <img src="docs/images/screenshots/federation-connect.png" alt="Connect a server wizard, step 1: choose Raven or TAK Server" width="400">
</p>

<p align="center">
  <img src="docs/images/screenshots/network.png" alt="Network page: radio networks, a gateway relaying radios, phones and partner servers" width="400">
  <img src="docs/images/screenshots/users-routing.png" alt="Federation Hub Users routing: local users and one card per partner" width="400">
</p>

<p align="center">
  <sub>Dashboard · EUDs · Users · Certificate revocation · Federation Hub · Connect a server · Network · Users routing</sub>
</p>

---

This repo holds CROW's installers. They set up the
[server](https://github.com/C4-Raven/c4raven-server) and its
[web console](https://github.com/C4-Raven/c4raven-ui), with
PostgreSQL, RabbitMQ, nginx and MediaMTX. [More about CROW](#about-crow)

CROW began as a fork of [OpenTAKServer](https://github.com/brian7704/OpenTAKServer)
by Brian Wallen and contributors, and like it is free software under the
GPL-3.0. C4 Raven has since rewritten and extended almost all of the code. See [License](#license).

> [!TIP]
> **Looking for the guides?** The [User Guide](https://c4-raven.github.io/guide/)
> and FAQ are on the [documentation site](https://c4-raven.github.io). The
> Technical Documentation, the other supporting documents and help are in our
> [Discord server](https://discord.gg/CxwzMQChP3).

> [!TIP]
> **Want Federation Hub** (to link this server to other TAK servers)? Do this
> **first**: Federation Hub is licensed software, so the installer can't
> download it for you. Log in to [TAK.gov](https://tak.gov), download
> `takserver-fed-hub_<version>_all.deb` (on Rocky, the Federation Hub `.rpm`;
> or the Federation Hub Docker `.zip`), and put it in **`~/Downloads`** of the user who will run the installer. The
> installer finds it there and sets Federation Hub up as its last step. No
> file? It asks for the path, and you can press Enter to skip it.
> [More on Federation Hub](#federation-hub)

## Requirements

| | |
| --- | --- |
| **System** | A fresh Ubuntu 24.04, 25.10 or 26.04 server (amd64). Or Rocky / Alma / RHEL 9 (x86_64). arm64 is untested. |
| **Disk** | At least **20 GB free**. The install itself takes about 4–5 GB (about 2–2.5 GB from the offline bundle); the rest is room for video recordings, data packages and the database. Allow more if you record video. |
| **Memory** | 4 GB recommended. The web UI build alone needs about 2 GB free. |
| **User** | A normal user with `sudo`, not `root`. |

## Install

> [!IMPORTANT]
> **Default admin login.** After any install, open the address the installer
> prints and sign in with:
>
> | Username | Password |
> | --- | --- |
> | `Admin` | `password` |
>
> CROW makes you set your own password straight away.

> [!WARNING]
> **New users must change their password in the web UI.** When an admin
> creates a user, that user has to sign in to the web UI at the server's
> address and set their own password. Until they do, the web UI shows them
> only the change-password page, and **TAKX and CloudTAK sign-in is refused**.
> ATAK, iTAK and WinTAK still enroll and work as normal.

### Ubuntu (recommended)

First time? [The full guide with pictures](https://c4-raven.github.io/self-host-tak-server.html)
starts from an empty computer or Proxmox and explains every question the
installer asks.

```
curl -fsSL https://raw.githubusercontent.com/C4-Raven/c4raven-server-setup/master/install.sh | bash
```

The installer asks a few questions (a domain name for a Let's Encrypt
certificate, Cloudflare Turnstile, the web map, the unencrypted device port
8088), then prints the address to log in at, with the default admin login
(above).

When a new server's install finishes, the installer downloads one small file
from the latest release, so it shows in the download count at the top of this
page. Set `RAVEN_INSTALL_COUNT=0` to skip that.

### Ubuntu, `.deb` package

Download the latest `c4raven-server_*_all.deb` from
[Releases](https://github.com/C4-Raven/c4raven-server-setup/releases), then:

```
sudo apt install ./c4raven-server_*_all.deb
```

On Ubuntu 24.04, install Node.js 22 first
([how](docs/install-details.md#option-1-deb-package)).

### Rocky / Alma / RHEL 9

As your normal user (it asks for your sudo password):

```
curl -fsSL https://raw.githubusercontent.com/C4-Raven/c4raven-server-setup/master/install-rocky.sh | bash
```

It downloads the latest `c4raven-server-online_*_el9.tar.gz` from
[Releases](https://github.com/C4-Raven/c4raven-server-setup/releases), checks
its sha256 and runs its installer. It asks a few questions, including whether to
install Federation Hub, then prints the address to log in at. Run the same
command again later to update.

Or download a file from
[Releases](https://github.com/C4-Raven/c4raven-server-setup/releases) yourself;
both include the updater:

- **With internet:** `c4raven-server-online_*_el9.tar.gz`
- **Without internet:** `c4raven-server-offline_*_el9_x86_64.tar`

```
tar -xf <the file you downloaded>
cd c4raven-server-*/
sudo ./install.sh
```

More in the [Rocky / RHEL 9 notes](docs/rocky-el9.md). To run CROW in Podman or
Docker instead, see [CROW in containers](docs/containers.md).

### On top of an existing TAK Server

Already running a TAK.gov TAK Server (5.x)? CROW can install beside it on
the same machine and add its web UI and extras (video, Remote Clear,
documents and more). TAK Server keeps its users, groups,
certificates and policy; CROW works through TAK's own interfaces, never
restarts or reconfigures it, and uses none of its ports.

```
curl -fsSL https://raw.githubusercontent.com/C4-Raven/c4raven-server-setup/master/install-tak.sh | bash
```

There is also a `c4raven-tak` package, which replaces `c4raven-server` if that
is installed. It is not on the Releases page: build it with
`tools/build-deb.sh` (`PKG_NAME=c4raven-tak`), or as an offline bundle with
`tools/build-offline.sh` (`PACKAGES=c4raven-tak`).

The installer stops if there is no TAK Server, and offers to convert an
existing CROW server in place (its database and data are kept). It asks the
usual questions plus the web UI port (443 if free, else 9443), whether TAK
accounts may sign in, whether to create a CROW admin account, and TAK's CA
password if it is not the default. It makes a `raven-admin` client
certificate with TAK's own `makeCert.sh`. This build is only the web UI and
CROW's extras: none of CROW's own TAK server parts (device ports, Marti API,
certificate authority, device enrollment and onboarding) are installed, since
TAK Server does all of that. To remove CROW again (TAK Server is left as it is), run
`uninstall-tak.sh` or `sudo apt remove c4raven-tak`. Details:
[CROW on TAK Server](https://github.com/C4-Raven/c4raven-server/blob/main/docs/tak-server-mode.md).

### No internet on the server

Use **the CROW server bundle**
(`c4raven-server-offline_<version>_<system>.tar`) from
[Releases](https://github.com/C4-Raven/c4raven-server-setup/releases). The
name says which system it is for: `noble` = Ubuntu 24.04, `questing` = 25.10,
`resolute` = 26.04, `el9` = Rocky / Alma / RHEL 9.

1. Copy the CROW server bundle into `~/Downloads` on the server. Want
   Federation Hub too? Copy its two files there as well
   ([Federation Hub](#federation-hub)).
2. Run (this is Ubuntu 24.04; use your system's name in place of `noble_amd64`,
   e.g. `el9_x86_64`):

   ```
   cd ~/Downloads && tar -xf c4raven-server-offline_*_noble_amd64.tar
   cd c4raven-server-offline_*_noble_amd64 && sudo ./install.sh
   ```

3. It asks whether to install Federation Hub, then installs everything.

### Podman or Docker

`packaging/docker/build-server-image.sh` and `packaging/docker/run-server.sh` run the whole server
in one container. See [CROW in containers](docs/containers.md).

## Federation Hub

To link this server to other TAK servers, download
`takserver-fed-hub_<version>_all.deb` (on Rocky / RHEL 9, the Federation Hub
`.rpm`; on either, the Federation Hub Docker `.zip` also works) from your
[TAK.gov](https://tak.gov) account and put it in **`~/Downloads`** **before**
running the installer. The installer finds it and sets Federation Hub up as its
last step. On Rocky it asks first. Already installed? On Rocky run
`bash /usr/local/lib/c4raven-updater/install-fedhub.sh`.

**No internet?** You need two more files besides the CROW server bundle:

- **the Federation Hub bundle** (`federation-hub-offline_<version>_<system>.tar`,
  from the same release page)
- **the TAK.gov Federation Hub file** (`takserver-fed-hub_<version>_all.deb` on
  Ubuntu; the `.rpm` or Docker `.zip` on Rocky)

The Federation Hub bundle is **not** Federation Hub. It only installs what the
hub needs; the hub itself is the TAK.gov file. Put both in `~/Downloads` (or
next to the CROW server bundle) and the offline installer asks about
Federation Hub and sets it up. CROW already installed? Add it any time (Ubuntu
24.04 shown; on Rocky use `el9_x86_64` and `./install-el9.sh`):

```
cd ~/Downloads && tar -xf federation-hub-offline_*_noble_amd64.tar
cd federation-hub-offline_*_noble_amd64 && sudo ./install.sh
```

Then see
[Connect CROW to a TAK Server](docs/federation-tak-server.md) or
[Connecting CROW servers](docs/federation.md).

## Connect devices

- **With a domain name:** in ATAK use **Quick Connect** with the domain,
  username and password.
- **Over a VPN or by IP address:** an admin opens **Users** >
  **Enroll device** for that user, and the user scans the **Connect over VPN /
  IP** QR code with ATAK. iTAK and WinTAK import the connection package from
  the same window.

TAKX and CloudTAK users must first sign in to the web UI and change the
password an admin gave them (see the warning under [Install](#install)).

## Update

Use [c4raven-updater](https://github.com/C4-Raven/c4raven-updater). It
backs everything up first:

```
cd ~/c4raven-updater && git pull --ff-only && ./update.sh
```

(`install.sh` already put a copy in `~/c4raven-updater`.)

On Rocky / Alma / RHEL 9, run the install command again:

```
curl -fsSL https://raw.githubusercontent.com/C4-Raven/c4raven-server-setup/master/install-rocky.sh | bash
```

It installs a newer release when there is one, and otherwise runs
`c4raven-update`, which brings the code up to date. A server installed from the
offline download is updated with a newer offline download.

## If something goes wrong

Run the same install command again: it picks up where it stopped. If you
can't log in afterwards, `./diagnose-login.sh` and `./finish-install.sh` in
`~/c4raven-updater` find and fix the problem. Or ask in
[Discord](https://discord.gg/CxwzMQChP3).

## More

[Install details](docs/install-details.md) has everything else: the
support matrix, unattended installs, how each installer works, the
offline bundle, device enrollment, the file layout and what each file in
this repo does. What changed in each release is in
[CHANGELOG.md](docs/CHANGELOG.md).

## FAQ

**Is there a free TAK server I can host myself?**
Yes. CROW is free, open-source (GPL-3.0) TAK server software you install
on your own Ubuntu or Rocky Linux server, virtual machine or mini PC. [Install it](#install)
with one command.

**Do I need a TAK.gov account?**
No. CROW installs from this repo. A TAK.gov account is only needed for
optional extras that TAK.gov licenses, such as Federation Hub and ATAK
plugin downloads.

**Which apps can connect?**
ATAK (Android), iTAK (iPhone/iPad), WinTAK (Windows), TAKX, TAKAware, CloudTAK
and PyTAK. Devices connect over TLS on port 8089. Plain TCP (8088), for radios
that can't use certificates, is off by default.

**Can it run with no internet?**
Yes. The [offline bundle](#no-internet-on-the-server) installs everything on a
closed network.

**Can I run it in Docker?**
Yes. CROW runs in one container under Podman or Docker; see
[CROW in containers](docs/containers.md).

**Does it include WebTAK?**
No. CROW's web console is for running the server (users, devices,
certificates, groups, data packages, missions, video, federation), with an
optional live map. Browser users can sign in with CloudTAK.

**How does it compare with other TAK servers?**
See the [TAK server comparison](https://c4-raven.github.io/compare.html) and the
[free TAK server options](https://c4-raven.github.io/free-tak-server.html).

**Can it work with an existing TAK Server?**
Yes. CROW can [run on top of an existing TAK Server](#on-top-of-an-existing-tak-server),
and it can federate with TAK Servers through Federation Hub.

**How do I get help?**
Read the [online user guide](https://c4-raven.github.io/guide/), join the [Discord](https://discord.gg/CxwzMQChP3), or email
[support@c4raven.net](mailto:support@c4raven.net). Hosting, setup and training
services are available from [c4raven.net](https://c4raven.net).

## About CROW

CROW lets a team run its own Team Awareness Kit (TAK) server for ATAK, iTAK,
WinTAK, TAKX and other TAK clients, managed from a web console, without buying
or building one. C4 Raven, an Australian company, makes it. It is built for
government, defence, emergency services and commercial teams, and anyone who
wants situational awareness on their own hardware, including networks with no
internet at all.

- **Free and open source**: GPL-3.0-or-later, no licence fee, no telemetry (only an [install count](#ubuntu-recommended) you can turn off)
- **One-command install** on Ubuntu 24.04, 25.10 or 26.04 or Rocky / Alma / RHEL 9, as a `.deb` (Ubuntu), in Podman or Docker, or from a fully offline bundle
- **Secure by default**: a built-in certificate authority, certificate revocation, login lockout, an audit trail, and optional two-factor login with an authenticator app
- **One-scan device onboarding**: enroll ATAK and WinTAK with a QR code; iTAK imports a connection package
- **Groups, data packages, missions, live map and video streaming** from the browser
- **Federation**: link to other CROW servers and to TAK.gov TAK Servers through Federation Hub
- **Remote Clear**: wipe ATAK on a lost device from the web console, with the free [CROW Remote Clear plugin](https://c4-raven.github.io/plugins.html)

## Community and support

- **Docs**: user guide, install and FAQ: [c4-raven.github.io](https://c4-raven.github.io)
- **Discord**: questions, help and release news: [discord.gg/CxwzMQChP3](https://discord.gg/CxwzMQChP3)
- **Website**: [c4raven.net](https://c4raven.net)
- **Instagram**: [@c4ravenofficial](https://www.instagram.com/c4ravenofficial/)
- **Email**: [support@c4raven.net](mailto:support@c4raven.net)
- **Security issues**: please email rather than posting in Discord, so a fix
  can ship before the details are public

## License

GPL-3.0-or-later (see [LICENSE](LICENSE)).

CROW began as a fork of [OpenTAKServer](https://github.com/brian7704/OpenTAKServer)
and [OpenTAKServer-UI](https://github.com/brian7704/OpenTAKServer-UI)
by Brian Wallen and contributors (GPL-3.0), and we thank them for the
foundation. Since August 2026, C4 Raven has rewritten and extended almost all
of the code, and added its own Federation Hub support, security features,
onboarding and a redesigned web interface. The Federation Hub integration is
C4 Raven's own work, not part of OpenTAKServer. See each
repo's NOTICE for details.

The nginx, mediamtx and RabbitMQ configuration templates are derived from
[OpenTAKServer-Installer](https://github.com/brian7704/OpenTAKServer-Installer)
(© Brian Wallen and contributors, GPL-3.0); everything else here is C4 Raven's
own work. See [NOTICE](NOTICE).
