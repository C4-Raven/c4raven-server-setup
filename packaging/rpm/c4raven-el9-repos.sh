#!/bin/bash
# Adds the package repositories c4raven-server's RPM resolves against on
# Enterprise Linux 9 (Rocky / AlmaLinux / RHEL), x86_64 and aarch64.
#
# This cannot live inside the package: dnf has to be able to resolve
# `Requires: rabbitmq-server` *before* the package is installed. Run it once on
# a fresh box, then `dnf install ./c4raven-server-*.rpm`.
#
# What comes from where, and why (each verified against the live repositories):
#
#   AppStream / BaseOS  nginx, nginx-mod-stream, postgresql, postgresql-server,
#                       python3.12 (+ -devel, -pyyaml), nodejs (module),
#                       gcc, make, openssl, rsync, git-core
#                       -- all present for x86_64 AND aarch64.
#   EPEL 9              certbot 3.1.0, python3-certbot-nginx 3.1.0 (both
#                       noarch), erlang 26.2.5 (x86_64 and aarch64),
#                       ffmpeg-free 7.1.5 (x86_64 and aarch64).
#   rabbitmq.com        rabbitmq-server, published as *noarch* -- so one
#                       repository serves both architectures.
#                       Signed: both its repositories sign their metadata
#                       (repomd.xml.asc) and every package with Cloudsmith's
#                       key for that repository, so gpgcheck and repo_gpgcheck
#                       are on, with the keys below (also in packaging/rpm/keys/).
#
# NOT used, deliberately:
#   PGDG (yum.postgresql.org) -- AppStream already has postgis (3.5.3, both
#       arches) for its PostgreSQL. PGDG would replace the distro PostgreSQL
#       with a versioned `postgresql-16.service` that the setup script does
#       not support.
#   RPM Fusion -- carries a full `ffmpeg` 7.1.5 for el9 aarch64 and x86_64, but
#       the only ffmpeg use in the server is a `-c:v copy -f rtsp` remux, which
#       EPEL's ffmpeg-free does. Add RPM Fusion yourself if you want the
#       patent-encumbered codecs.
#   rabbitmq.com's erlang repo -- x86_64 ONLY (see the warning below).
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
  echo "Run this as root." >&2
  exit 1
fi

. /etc/os-release
case "${ID}:${VERSION_ID}" in
  rhel:9*|rocky:9*|almalinux:9*|centos:9*) ;;
  *) echo "This script is for Enterprise Linux 9; this is ${PRETTY_NAME:-unknown}." >&2; exit 1 ;;
esac

ARCH=$(uname -m)

echo "Enabling EPEL 9 and CRB..."
# dnf-plugins-core provides `dnf config-manager`; minimal images lack it,
# and without it CRB silently stays off.
if [ "$ID" = rhel ]; then
  # RHEL's own repos don't carry epel-release; Fedora publishes it. dnf does
  # not check the signature of an RPM given by URL, so: Fedora's EPEL 9 key,
  # written out here (fingerprint FF8A D134 4597 106E CE81  3B91 8A38 72BF
  # 3228 467C, the same as https://dl.fedoraproject.org/pub/epel/RPM-GPG-KEY-EPEL-9
  # and packaging/rpm/keys/RPM-GPG-KEY-EPEL-9, checked 2026-12-06), imported, and the
  # downloaded epel-release checked against it (rpm -K, and signed by that
  # key's id) before it is installed.
  install -d -m 755 /etc/pki/rpm-gpg
  cat > /etc/pki/rpm-gpg/RPM-GPG-KEY-EPEL-9 << 'EOF'
-----BEGIN PGP PUBLIC KEY BLOCK-----

mQINBGE3mOsBEACsU+XwJWDJVkItBaugXhXIIkb9oe+7aadELuVo0kBmc3HXt/Yp
CJW9hHEiGZ6z2jwgPqyJjZhCvcAWvgzKcvqE+9i0NItV1rzfxrBe2BtUtZmVcuE6
2b+SPfxQ2Hr8llaawRjt8BCFX/ZzM4/1Qk+EzlfTcEcpkMf6wdO7kD6ulBk/tbsW
DHX2lNcxszTf+XP9HXHWJlA2xBfP+Dk4gl4DnO2Y1xR0OSywE/QtvEbN5cY94ieu
n7CBy29AleMhmbnx9pw3NyxcFIAsEZHJoU4ZW9ulAJ/ogttSyAWeacW7eJGW31/Z
39cS+I4KXJgeGRI20RmpqfH0tuT+X5Da59YpjYxkbhSK3HYBVnNPhoJFUc2j5iKy
XLgkapu1xRnEJhw05kr4LCbud0NTvfecqSqa+59kuVc+zWmfTnGTYc0PXZ6Oa3rK
44UOmE6eAT5zd/ToleDO0VesN+EO7CXfRsm7HWGpABF5wNK3vIEF2uRr2VJMvgqS
9eNwhJyOzoca4xFSwCkc6dACGGkV+CqhufdFBhmcAsUotSxe3zmrBjqA0B/nxIvH
DVgOAMnVCe+Lmv8T0mFgqZSJdIUdKjnOLu/GRFhjDKIak4jeMBMTYpVnU+HhMHLq
uDiZkNEvEEGhBQmZuI8J55F/a6UURnxUwT3piyi3Pmr2IFD7ahBxPzOBCQARAQAB
tCdGZWRvcmEgKGVwZWw5KSA8ZXBlbEBmZWRvcmFwcm9qZWN0Lm9yZz6JAk4EEwEI
ADgWIQT/itE0RZcQbs6BO5GKOHK/MihGfAUCYTeY6wIbDwULCQgHAgYVCgkICwIE
FgIDAQIeAQIXgAAKCRCKOHK/MihGfFX/EACBPWv20+ttYu1A5WvtHJPzwbj0U4yF
3zTQpBglQ2UfkRpYdipTlT3Ih6j5h2VmgRPtINCc/ZE28adrWpBoeFIS2YAKOCLC
nZYtHl2nCoLq1U7FSttUGsZ/t8uGCBgnugTfnIYcmlP1jKKA6RJAclK89evDQX5n
R9ZD+Cq3CBMlttvSTCht0qQVlwycedH8iWyYgP/mF0W35BIn7NuuZwWhgR00n/VG
4nbKPOzTWbsP45awcmivdrS74P6mL84WfkghipdmcoyVb1B8ZP4Y/Ke0RXOnLhNe
CfrXXvuW+Pvg2RTfwRDtehGQPAgXbmLmz2ZkV69RGIr54HJv84NDbqZovRTMr7gL
9k3ciCzXCiYQgM8yAyGHV0KEhFSQ1HV7gMnt9UmxbxBE2pGU7vu3CwjYga5DpwU7
w5wu1TmM5KgZtZvuWOTDnqDLf0cKoIbW8FeeCOn24elcj32bnQDuF9DPey1mqcvT
/yEo/Ushyz6CVYxN8DGgcy2M9JOsnmjDx02h6qgWGWDuKgb9jZrvRedpAQCeemEd
fhEs6ihqVxRFl16HxC4EVijybhAL76SsM2nbtIqW1apBQJQpXWtQwwdvgTVpdEtE
r4ArVJYX5LrswnWEQMOelugUG6S3ZjMfcyOa/O0364iY73vyVgaYK+2XtT2usMux
VL469Kj5m13T6w==
=Mjs/
-----END PGP PUBLIC KEY BLOCK-----
EOF
  chmod 644 /etc/pki/rpm-gpg/RPM-GPG-KEY-EPEL-9
  rpm --import /etc/pki/rpm-gpg/RPM-GPG-KEY-EPEL-9
  EPEL_TMP=$(mktemp -d)
  EPEL_RPM="$EPEL_TMP/epel-release-latest-9.noarch.rpm"
  curl -fsSL --retry 5 --retry-delay 3 -o "$EPEL_RPM" \
    https://dl.fedoraproject.org/pub/epel/epel-release-latest-9.noarch.rpm \
    || { rm -rf "$EPEL_TMP"; echo "Could not download epel-release." >&2; exit 1; }
  if ! rpm -K "$EPEL_RPM" >/dev/null 2>&1 \
     || ! rpm -qp --qf '%{SIGPGP:pgpsig}%{RSAHEADER:pgpsig}\n' "$EPEL_RPM" 2>/dev/null | grep -qi '8a3872bf3228467c'; then
    rm -rf "$EPEL_TMP"
    echo "epel-release-latest-9.noarch.rpm is not signed by Fedora's EPEL 9 key (8A3872BF3228467C); nothing was installed from it." >&2
    exit 1
  fi
  dnf -y install dnf-plugins-core "$EPEL_RPM"
  rm -rf "$EPEL_TMP"
else
  dnf -y install dnf-plugins-core epel-release
fi
# EPEL expects CodeReady Builder / PowerTools to be on. The repo id differs
# between RHEL and the rebuilds.
dnf config-manager --set-enabled crb 2>/dev/null \
  || dnf config-manager --set-enabled codeready-builder-for-rhel-9-"$ARCH"-rpms 2>/dev/null \
  || echo "  (could not enable CRB automatically -- enable it by hand if a dependency is missing)"

echo "Adding the RabbitMQ repository..."
# rabbitmq-server is noarch, so the same directory serves x86_64 and aarch64.
# Erlang is where the architectures diverge:
#
#   yum1/yum2.rabbitmq.com/erlang/el/9/  has x86_64 and noarch -- NO aarch64.
#   EPEL 9                               has erlang 26.2.5 for x86_64 AND aarch64.
#
# RabbitMQ's own packages carry `Requires: erlang >= N, erlang < M`:
#
#   4.3.0-4.3.2  erlang >=26 <29
#   4.3.3-4.3.x  erlang >=27 <29
#   4.4.0        erlang >=27 <30
#
# So on aarch64, EPEL's erlang 26 caps you at RabbitMQ 4.3.2. dnf does NOT
# just backtrack to it: EL9's dnf.conf has best=True, so `dnf install
# rabbitmq-server` and every whole-system `dnf upgrade` fail on "cannot
# install the best candidate". Exclude the versions EPEL's erlang can't
# satisfy so 4.3.2 *is* the best candidate. On x86_64 the erlang repo below
# lifts the cap, so nothing is excluded there.
RABBIT_EXCLUDE=""
if [ "$ARCH" != "x86_64" ]; then
  RABBIT_EXCLUDE="excludepkgs=rabbitmq-server-4.3.[3-9]* rabbitmq-server-4.3.[1-9][0-9]* rabbitmq-server-4.[4-9]* rabbitmq-server-[5-9]*"
fi

# Their signing keys. Team RabbitMQ's yum1/yum2 mirrors are Cloudsmith
# repositories: each signs its repomd.xml and its packages with its own
# Cloudsmith key (checked 2026-12-05: rabbitmq-server 4.2.8-4.4.1 and erlang
# 28-29 for el9, and both repomd.xml.asc). The keys are published at
# https://github.com/rabbitmq/signing-keys/releases/download/3.0/
# (cloudsmith.rabbitmq-server.9F4587F226208342.key and
# cloudsmith.rabbitmq-erlang.E495BB49CC4BBE5B.key); they are written out
# here rather than fetched, so nothing unverified is trusted. Fingerprints:
#   server  C072 C960 4725 BAA2 18E1  F247 9F45 87F2 2620 8342
#   erlang  A16A 4251 6F6A 691B C1FF  5621 E495 BB49 CC4B BE5B
# KEEP IN STEP with packaging/rpm/keys/ (tests/unit/test-packaging.sh compares them).
KEY_DIR=/etc/pki/rpm-gpg
install -d -m 755 "$KEY_DIR"
cat > "$KEY_DIR/RPM-GPG-KEY-rabbitmq-server" << 'EOF'
-----BEGIN PGP PUBLIC KEY BLOCK-----
Version: GnuPG v2

mQGNBGAyemoBDADMwGfwPLzN0G0TOoiJdboRZOHUk51mtkBemD+JX2XiTvykjj4p
M5MyRfGKV5YFRw5IkFXqYaNP/dqCAbWkfQG1aNpzPVIqlwwOkNEnNR2dKpiEpiq9
Q53HbAjMa9eHxvWN65MtvDIXGUIoupVMZAbycsYD9+fZWJrQgRlSb/Lk9cCvYKoy
dXsfS1TOmglI3yFRgSvr+CM54gIOKpqWJVE+u2ZFq2rw9yh0GQzcOLXmrMStfbla
akgqe3jpdXKIlI4tSoRaOsIFUjc1DeyZcEJGZyKlo4h1cgVNha8HDiMB9a7bdTCm
W06ZbUrEz1vTmyFN6WFsLuZ4MRiWkuz0RAA9ePGMYz8DsQoMqusaoFAoQkgJQH4d
MF+/3MFnK6CXMtkDYqwstcSDqtzbgvW+sOCzA/WGUzw37nwoh+mxIctVPxYsuipT
aX8O9T449mQ61AOFw9MoTRSnf0XNfFUlkh9fQlUK/BWxM0X7A4UUtdMcZC54LsMF
KHDCC4WHeOpDy1sAEQEAAbRFQ2xvdWRzbWl0aCBQYWNrYWdlIChyYWJiaXRtcS9y
YWJiaXRtcS1zZXJ2ZXIpIDxzdXBwb3J0QGNsb3Vkc21pdGguaW8+iQG3BBMBCAAh
BQJgMnpqAhsvBQsJCAcDBRUKCQgLBRYCAwEAAh4BAheAAAoJEJ9Fh/ImIINCM+4M
AJmb/bXlShUTN4J1XCSOoUk4rBe0jBb6YbvB0YJrD1FZr/nfwV08sqCxfBvXR41W
9PwCCPYKUXo1K4TxehfOR4RpiHou+YxnqMiZjLKB9nSTnGj7kSJ8OLEcqUrgV/Uv
Fk0w2IGQf25u6D6NumKuk6CElFxBG5OzBXtBAxUSLzQ7Xz/3IuqaPuA8KPRD25s8
yDjj2auyZxlfaD+wUNkqaLQ9quXd8IJuUqvz9wNbOItooWypEk2tX48w5i+wd1pP
AW+NjKuwd0G88nO6J+7oFYXcsh7n3nblJZT0bmUZC9M6kL9llt8Vy/FBkHnP3dX3
+6EfEXeXPhVJTI7nkNP64XssO4zHg9vQd3rLd6RCfUnA/NjEXvpR6pjoEsPMlD99
8hsK1c0AhAntSsB2sky7E5p7Rzq8X/SM8aZGDmkitkN2VdnAQsJP0UVq7FnpqBFS
pMxOxGveS5d5sjU3LoHPTg1uOcARcsOH245szVBPtklXOzg7Fazcc+BHmjYmrgeu
QQ==
=CfXb
-----END PGP PUBLIC KEY BLOCK-----
EOF
cat > "$KEY_DIR/RPM-GPG-KEY-rabbitmq-erlang" << 'EOF'
-----BEGIN PGP PUBLIC KEY BLOCK-----
Version: GnuPG v2

mQGNBGBJAVUBDADBhHZA6wqZcmWMALb5Q+H/99kuI1xXGSBTm3/sNU21kMzHL+Tm
AJrZbSVHflkNdwjQM+xi2Z04xRYZlmE8VI9v788gKm3ojZ4l089aoMW85R0RLxnl
My9KyUbpNkayOAVWIHj/AG/OMSrF7G3OcQCcDYLyD9PvIpt2vPgn9TunMkqD1G5o
hMUOdBBBnzGrgWco2zbORwPM8O8ETtkcZioSp4AWCj7oA/SaugzBQ/3RzSby+1PT
3cBRJei8RWGK97C9ILzY34SMYa0jj8x183gRRzGlGycyVQhLrHmhozLZFaqBCc5a
0JtEYJy/yWeVvz+JEbx4VXFENQbWc77Qe9JO9iaPNO43HtOxpuxIOFajFHWnk2e7
QSnYlZGZQ/7JRHtRu/GcCuqVf+M6jAVx+7rwjCdJ9ROhHYaCmXXODABUPwO0bWIr
rnJChjSDnQ+aQJgQpcQfITO8FjvVcrQowjMCeIq58nIqq8aBKOEk7xHckQ6BnQSB
KrHjzkM+6k8ccVMAEQEAAbRFQ2xvdWRzbWl0aCBQYWNrYWdlIChyYWJiaXRtcS9y
YWJiaXRtcS1lcmxhbmcpIDxzdXBwb3J0QGNsb3Vkc21pdGguaW8+iQG3BBMBCAAh
BQJgSQFVAhsvBQsJCAcDBRUKCQgLBRYCAwEAAh4BAheAAAoJEOSVu0nMS75bjV4L
/1lbtAK4qtksPZRoZQJl+s9U7zj7Sqo7Gz9ke90sqt6O96QgKq0/LzACWoeezk9J
lScTwl1bHg+/TVDdar5pTJf3jOoMxNqpdouF4uhCDhbJkOVYFDUysdYwCvavrF7U
4zYa01jKuMcF1FJ21qqy9uFqfQsxVrvniIu1+tONbiDqPEVZUcd7ffcndCLBEpA2
kbFrCj7nD/G3JrO3F6u3/v27lHbpaTbqiL5ovUj5nEA2ACzEgXP69+2MO/2h7mw1
8kS48QiyTVaZaByN4RwbSmPDDtYXM7Mts59XPaxLrzWEH2wKtpAQdKSaUoTGSwDc
bJJ/QOvTdHqaOSaEWR6tZnSrjdGElaHzK3xIdaTpipg+y6WKOEfM8WPpBmYrTJ2F
KGO+mHZY0OdUqdCZohzNtZnbekZUb88UejEvtnOjxmO/22jZxIU7d8ocIV0l7GFf
GMuKc63PqdMzaztmt+CS0uFscE4kfS3ZyMavW7pRDfB8Y4SqZ17zIdnIfnAucCus
Tg==
=gGzU
-----END PGP PUBLIC KEY BLOCK-----
EOF
chmod 644 "$KEY_DIR/RPM-GPG-KEY-rabbitmq-server" "$KEY_DIR/RPM-GPG-KEY-rabbitmq-erlang"
# For the package signatures (gpgcheck); dnf imports them itself for the
# metadata (repo_gpgcheck) on the makecache below.
rpm --import "$KEY_DIR/RPM-GPG-KEY-rabbitmq-server" "$KEY_DIR/RPM-GPG-KEY-rabbitmq-erlang"

cat > /etc/yum.repos.d/rabbitmq.repo << EOF
[rabbitmq-server]
name=RabbitMQ server (noarch)
baseurl=https://yum1.rabbitmq.com/rabbitmq/el/9/noarch
        https://yum2.rabbitmq.com/rabbitmq/el/9/noarch
$RABBIT_EXCLUDE
repo_gpgcheck=1
enabled=1
gpgcheck=1
gpgkey=file://$KEY_DIR/RPM-GPG-KEY-rabbitmq-server
sslverify=1
metadata_expire=300
EOF

if [ "$ARCH" = "x86_64" ]; then
  cat >> /etc/yum.repos.d/rabbitmq.repo << 'EOF'

[rabbitmq-erlang]
name=RabbitMQ Erlang (x86_64)
baseurl=https://yum1.rabbitmq.com/erlang/el/9/$basearch
        https://yum2.rabbitmq.com/erlang/el/9/$basearch
repo_gpgcheck=1
enabled=1
gpgcheck=1
gpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-rabbitmq-erlang
sslverify=1
metadata_expire=300
EOF
else
  cat << EOF

NOTE ($ARCH): RabbitMQ publishes no Erlang RPMs for this architecture --
yum1/yum2.rabbitmq.com/erlang/el/9/ has x86_64 and noarch only. Erlang will
come from EPEL 9 (26.2.5), which caps rabbitmq-server at 4.3.2; newer
versions are excluded in /etc/yum.repos.d/rabbitmq.repo so dnf upgrades keep
working. Lift that when EPEL's erlang moves to 27.

EOF
fi

echo "Enabling a Node.js stream new enough to build the UI..."
# EL9's default nodejs module stream is 18; the UI build (vite 8) needs
# 20.19+/22.12+. Harmless if the UI is not built on this box (offline RPM).
dnf -y module reset nodejs 2>/dev/null || true
dnf -y module enable nodejs:22 2>/dev/null || dnf -y module enable nodejs:20 2>/dev/null || true

dnf -y makecache

# The online installer carries on from here by itself.
[ "${RAVEN_SETUP_DEFER:-}" != 1 ] || exit 0

cat << 'EOF'

Repositories configured. Next:

    sudo dnf install ./c4raven-server-*.rpm

Set the install-time answers first if you have them (domain name, Cloudflare
Turnstile) -- either as environment variables:

    sudo RAVEN_DOMAIN=tak.example.org dnf install ./c4raven-server-*.rpm

or by editing /etc/c4raven-server/setup.conf after the install and running
`sudo c4raven-setup`.
EOF
