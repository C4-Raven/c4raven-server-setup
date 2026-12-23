# CROW in containers (Podman or Docker)

CROW is the free, open-source TAK server by C4 Raven. Commands, file names, services and
some screens still say `raven` or **Raven**: that is the same software.

`packaging/docker/` holds two images:

- **c4raven-server**: the whole CROW server in one container. This page.
- **c4raven-tak**: CROW next to an existing TAK Server's containers. See
  [CROW on TAK Server](#crow-on-tak-server) below.

## Start

On a machine with Podman (Rocky, Alma or RHEL 9: `sudo dnf install podman`)
or Docker, from a checkout of this repo:

```
sudo packaging/docker/build-server-image.sh
sudo packaging/docker/run-server.sh
```

The build needs internet access and about 3 GB of memory. Then open the
address the script prints and sign in as `Admin` with the password
`password`; you set your own password first.

With Podman, run both scripts as root (`sudo`): CROW uses ports 80 and 443,
and root's containers can start at boot. Rootless Podman is not supported.

### Ready-made image, also without internet

Download `c4raven-server-container_<version>_x86_64.tar` from
[Releases](https://github.com/C4-Raven/c4raven-server-setup/releases), copy it
to the machine (Podman or Docker must be installed), and there:

```
tar -xf c4raven-server-container_*_x86_64.tar
cd c4raven-server-container_*/
sudo ./run-server.sh c4raven-server-image.tar.gz
```

To build that image yourself, on a machine with internet:

```
sudo packaging/docker/build-server-image.sh --save
```

Copy the folder `build/container/` to the other machine, and there:

```
sudo ./run-server.sh c4raven-server-image.tar.gz
```

An image file saved by Podman loads in Docker and the other way round.

## Ports

| Port | For |
|---|---|
| 80, 443 | Web UI |
| 8089 | ATAK, WinTAK and iTAK devices (SSL) |
| 8443 | Marti API (client certificate) |
| 8446 | Certificate enrollment |
| 8080 | Onboarding over a VPN |
| 8554, 8322, 1935, 1936 | Video: RTSP, RTSPS, RTMP, RTMPS |
| 8189/udp, 8890/udp | Video: WebRTC, SRT |
| 8088 | Unencrypted devices; only with `RAVEN_ENABLE_TCP_STREAMING_PORT=True` |

Podman and Docker open published ports in firewalld themselves. Settings
such as `RAVEN_DOMAIN` are listed at the top of `run-server.sh`.

## Data, backup and upgrades

Everything that must be kept is in the volume `c4raven-data`: the database,
`config.yml`, the certificate authority, uploads and recordings. The image
contains no password or key. The database password, the CA and all keys are
made on the first start, in the volume.

To upgrade, build or copy the new image and run `run-server.sh` again. It
dumps the database to `/data/backup/raven.dump` in the volume, replaces the
container, and keeps the volume. Devices stay enrolled.

To back up the volume, stop the container first:

```
sudo podman stop c4raven
sudo podman volume export c4raven-data -o raven-data.tar
sudo podman start c4raven
```

### PostgreSQL versions

A container whose PostgreSQL is a newer major version than the one that made
the database stops with a message and changes nothing. Start the previous
image (`RAVEN_IMAGE=localhost/c4raven-server:<version>`), which made the dump
above, and copy `/data/backup/raven.dump` out of the volume. Then, in the same
volume, rename the old database folder (`/data/postgres/<old version>`), start
the new image, and restore the dump with `pg_restore`. Keep the volume: it also
holds the certificate authority, and a new volume would mean enrolling every
device again.

## Processor types

CROW's images run on any 64-bit x86 processor, so a VM does **not** need its
processor type set to `host`. They are built on Debian, because Rocky, Alma
and UBI 9 images need x86-64-v2 and stop on `kvm64` or `qemu64` with
`Fatal glibc error: CPU does not support x86-64-v2`.

Rocky 9 itself has the same requirement as a VM's operating system: give a
Rocky 9 VM at least `x86-64-v2-AES` (Proxmox's default). On an Ubuntu or
Debian VM, `kvm64` works too.

## Why one container

The image reuses the stages and scripts of the existing role-based image but
runs all roles in one container, so one file carries the server to an offline
machine and Rocky 9 needs no compose tool. A systemd image that installs the
package would need a privileged container on Docker, and would build its
passwords and CA into the image or spread them over many folders.

## Limits

- No Let's Encrypt inside the container: the web UI uses CROW's own
  certificate. For a public certificate, put a reverse proxy in front.
- Federation Hub is not in this image.
- The VPN onboarding page lists the container's own address; type the
  server's address instead.

## Everyday commands

```
sudo podman logs -f c4raven      # what it is doing
sudo podman restart c4raven
sudo podman stop c4raven
sudo podman exec -it c4raven bash
```

With Docker, replace `podman` with `docker`.

## CROW on TAK Server

`packaging/docker/setup-tak-docker.sh` finds TAK Server's running container on Docker
or Podman and prints the next commands. With Podman you also need
`podman-compose` (`sudo dnf install epel-release`, then
`sudo dnf install podman-compose`), and TAK Server's container must be one of
root's.
