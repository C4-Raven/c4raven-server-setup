# c4raven-tak.spec -- "Raven on TAK Server" for Enterprise Linux 9 and 10:
# the Raven web UI and Raven's extra functions installed beside an existing
# TAK.gov TAK Server, which keeps its users, certificates, groups and policy
# (docs/tak-server-mode.md).
#
# Built by `FLAVOR=tak packaging/rpm/build-rpm.sh`, which stages the package tree the
# same way it does for c4raven-server.spec and hands it over as Source0.
# Nothing is compiled at package-build time; the backend's venv is built on
# the target by the setup script (%%posttrans -> configure-tak.sh).
#
#   * default            -> noarch
#   * --with offline     -> x86_64 / aarch64 with the backend wheels, the
#                           built UI and mediamtx inside (no internet needed)
#   * --define 'rhel 10' -> EL10 dependencies (build-rpm.sh sets it from DIST)

%bcond_with offline

%{!?_unitdir:%global _unitdir /usr/lib/systemd/system}
%{!?rhel:%global rhel 9}
%global pkgdata    %{_datadir}/c4raven-tak

# Prebuilt binaries in the offline payload: nothing to strip, mangle or
# generate dependencies from (same as c4raven-server.spec).
%global debug_package %{nil}
%global __brp_strip %{nil}
%global __brp_strip_static_archive %{nil}
%global __brp_strip_comment_note %{nil}
%global __brp_mangle_shebangs %{nil}
%global __requires_exclude_from ^%{pkgdata}/offline/.*$
%global __provides_exclude_from ^%{pkgdata}/offline/.*$
%global _binary_payload w6.xzdio

Name:           c4raven-tak
Version:        %{?pkg_version}%{!?pkg_version:0.0.0}
Release:        1%{?dist}
Summary:        C4 Raven web UI and extras on top of an existing TAK Server
License:        GPL-3.0-or-later
URL:            https://github.com/C4-Raven/c4raven-server-setup
Source0:        %{name}-%{version}-stage.tar.gz

%if %{without offline}
BuildArch:      noarch
%endif

# Both own /opt/raven, raven.service and nginx's 443; c4raven-server also runs
# its own CoT listeners on TAK's ports. Switch with
# `dnf swap c4raven-server c4raven-tak` (the data is kept and converted).
Conflicts:      c4raven-server

# TAK Server itself is not a dependency: it may be installed from TAK.gov's
# RPM (takserver), from its tarball or by hand. The setup script checks for
# it and stops, changing nothing, when it is absent. Its PostgreSQL (PGDG
# postgresql-NN) and Java are TAK's, so neither is required here.
Requires:       bash
Requires:       coreutils
Requires:       util-linux
Requires:       curl
Requires:       openssl
Requires:       rsync
Requires:       tar
Requires:       gzip
Requires:       hostname
Requires:       iproute
# The backend needs Python 3.11.5..3.14: python3.12 on EL9, the system python3
# (3.12) on EL10. The setup's small helpers (config.yml edits, the TAK cert
# helper, which runs as user tak) use the system python3 and PyYAML.
%if 0%{?rhel} >= 10
Requires:       python3 >= 3.11.5
Requires:       python3-pyyaml
%else
Requires:       python3.12
Requires:       python3.12-pyyaml
Requires:       python3
Requires:       python3-pyyaml
%endif
%if %{without offline}
Requires:       git-core
Requires:       gcc
Requires:       gcc-c++
Requires:       make
%if 0%{?rhel} >= 10
Requires:       python3-devel
%else
Requires:       python3.12-devel
%endif
Requires:       libpq-devel
Requires:       libffi-devel
Requires:       openssl-devel
Recommends:     nodejs >= 20.19
Recommends:     npm
%endif
Requires:       nginx
Requires:       nginx-mod-stream
# rabbitmq-server: Team RabbitMQ's repo plus erlang (see packaging/rpm/c4raven-el9-repos.sh).
Requires:       rabbitmq-server
# semanage / semodule for the raven-tak module and the port labels.
Requires:       policycoreutils
Requires:       policycoreutils-python-utils
# Only used with RAVEN_DOMAIN (Let's Encrypt). EPEL.
Recommends:     certbot
Recommends:     python3-certbot-nginx
Recommends:     ffmpeg-free
Recommends:     firewalld

Requires(post):   systemd
Requires(preun):  systemd
Requires(postun): systemd

%description
C4 Raven on top of an existing TAK.gov TAK Server on the same machine.

TAK Server is not modified: its users, groups, certificates, CA, CoreConfig
policy, missions and data packages stay where they are, and devices keep
connecting to TAK. Raven adds its web UI (on port 443, or 9443 when 443 is
taken) and its own functions (video streaming, Remote Clear, Meshtastic,
Supporting Documents and more), working through TAK's own interfaces with a
dedicated 'raven-admin' client certificate made by TAK's makeCert.sh.
Raven does not listen on TAK's ports (8089, 8443, 8446, ...).

Raven's database is a separate 'raven' database in TAK's PostgreSQL; TAK's
own database is not touched.

Answers go in /etc/c4raven-tak/setup.conf (or RAVEN_* environment variables)
and are applied on install, or at any later time by `c4raven-tak-setup`.

%if %{with offline}
This is the offline build: the backend wheels, the built UI and mediamtx are
inside the package; installing it needs no internet access and no Node.js.
%endif

%prep
%setup -q -c -T

%build
# Nothing to build -- see the header.

%install
rm -rf %{buildroot}
mkdir -p %{buildroot}
tar -xf %{SOURCE0} -C %{buildroot}
# A placeholder for the %%ghost entry; the setup writes the real file.
touch %{buildroot}%{_libexecdir}/raven-tak-helper/raven_tak_helper.py

%files
%dir %{_sysconfdir}/c4raven-tak
%config(noreplace) %attr(0600,root,root) %{_sysconfdir}/c4raven-tak/setup.conf
%attr(0755,root,root) %{_sbindir}/c4raven-tak-setup
%dir %{_libexecdir}/c4raven-tak
%attr(0755,root,root) %{_libexecdir}/c4raven-tak/configure-tak.sh
# raven-tak-helper runs as user tak; the setup copies its script here from
# the backend, root-owned, on every run.
%dir %{_libexecdir}/raven-tak-helper
%ghost %attr(0644,root,root) %{_libexecdir}/raven-tak-helper/raven_tak_helper.py
%{_unitdir}/raven.service
%{_unitdir}/cot_parser.service
%{_unitdir}/mediamtx.service
%{_unitdir}/raven-tak-feed.service
%{_unitdir}/raven-tak-helper.service
%{_unitdir}/raven-tak-helper.socket
%{pkgdata}

%post
systemctl daemon-reload >/dev/null 2>&1 || true

%posttrans
# After the whole transaction, so Recommends are in (see c4raven-server.spec).
# Install and upgrade alike; a failure is reported, not fatal: the retry is
# `c4raven-tak-setup`, which is idempotent.
if ! /usr/libexec/c4raven-tak/configure-tak.sh; then
    cat >&2 << 'EOF'

c4raven-tak is installed but its setup did not finish. Nothing has been
rolled back and TAK Server was not changed. Fix the problem reported above
(answers: /etc/c4raven-tak/setup.conf) and re-run:

    sudo c4raven-tak-setup

EOF
fi

%preun
# $1 == 0 on erase, 1 on upgrade. TAK Server is never stopped.
if [ $1 -eq 0 ]; then
    systemctl stop raven cot_parser raven-tak-feed mediamtx raven-tak-helper.socket raven-tak-helper >/dev/null 2>&1 || true
    systemctl disable raven cot_parser raven-tak-feed mediamtx raven-tak-helper.socket >/dev/null 2>&1 || true
fi

%postun
systemctl daemon-reload >/dev/null 2>&1 || true
if [ $1 -eq 0 ]; then
    # Data, the database and TAK's certificates are deliberately left alone;
    # this is the one chance to say how to remove them.
    cat << 'EOF'

c4raven-tak has been removed. TAK Server was not touched, and Raven's data
was left in place. The raven-admin certificate is still TAK's (made with
TAK's makeCert.sh) and still a TAK administrator. To revoke it:

    cd /opt/tak/certs && sudo -u tak ./revokeCert.sh files/raven-admin files/ca-do-not-share files/ca
    sudo java -jar /opt/tak/utils/UserManager.jar certmod -D /opt/tak/certs/files/raven-admin.pem

(revokeCert.sh asks for the CA password; TAK reads the new CRL, files/ca.crl,
once it is listed in CoreConfig.xml's <tls crlFile=...>.)

To wipe Raven itself:

    sudo -u postgres psql -c "DROP DATABASE IF EXISTS raven;"
    sudo -u postgres psql -c "DROP ROLE IF EXISTS raven;"
    sudo rm -rf /opt/raven /var/www/html/raven /etc/raven-tak-helper /var/lib/raven-tak-helper
    sudo userdel raven
    sudo rm -rf /etc/systemd/system/raven.service.d /etc/systemd/system/raven-tak-helper.service.d
    sudo rm -f /etc/nginx/conf.d/raven_tak_https.conf /etc/nginx/conf.d/raven_tak_http.conf
    sudo rm -f /etc/nginx/stream.d/rabbitmq.conf /etc/nginx/stream.d/mediamtx.conf
    sudo systemctl reload nginx

SELinux (only what the setup added; ignore "not defined" errors):

    for p in 9443 8322 1936 8883; do sudo semanage port -d -t http_port_t -p tcp $p; done
    sudo semanage fcontext -d '/opt/raven/data/ca(/.*)?'
    sudo semanage fcontext -d '/var/www/html/raven(/.*)?'
    # with RAVEN_SELINUX_NETWORK_CONNECT=false (the raven-tak module):
    for p in 8081 8888 8889 8554 1935 1883; do sudo semanage port -d -t raven_tak_port_t -p tcp $p; done
    sudo semodule -r raven-tak
    # otherwise, if nothing else needs it:
    sudo setsebool -P httpd_can_network_connect 0

The record of the firewall ports the setup opened (the ports themselves are
left open; close them with firewall-cmd --permanent --remove-port=PORT):

    sudo rm -f /var/lib/c4raven-server/firewall-opened

A line the setup added to TAK's pg_hba.conf, if any, ends in "# C4 Raven"
(the file before it was added is next to it as pg_hba.conf.raven-bak).

EOF
fi

%changelog
# Intentionally empty: versions come from PKG_VERSION (see c4raven-server.spec).
