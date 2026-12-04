#!/bin/bash
# Run by tests/offline-el9.sh inside a Rocky 9 container image: turn it into a
# minimal install of the release whose repositories are in /repos.
set -euo pipefail
# sssd and filesystem cannot be installed or replaced inside the sandbox.
DNF=(dnf -y --releasever=9 --setopt=reposdir=/repos --setopt=plugins=0 --setopt=install_weak_deps=0
     --setopt=keepcache=0 --exclude='kernel*,*-firmware,microcode_ctl,sssd*,filesystem')
# 9.4 and older have the FIPS provider inside openssl-libs.
case "$("${DNF[@]}" -q repoquery --latest-limit=1 --qf '%{version}' openssl-libs)" in
  3.0.*) rpm -q openssl-fips-provider && rpm -e --nodeps openssl-fips-provider ;;
esac
if "${DNF[@]}" list --available centos-stream-release >/dev/null 2>&1; then
  "${DNF[@]}" --allowerasing swap rocky-release centos-stream-release
fi
"${DNF[@]}" --allowerasing distro-sync
"${DNF[@]}" --setopt=strict=0 install @core glibc-langpack-en
# distro-sync again: what @core added must not mix releases.
"${DNF[@]}" --allowerasing distro-sync
# This image's extras, which a minimal install does not have.
rm -rf /etc/yum.repos.d/*.repo /var/cache/dnf
rpm -qa 'gpg-pubkey*' | xargs -r rpm -e
cat /etc/os-release
rpm -qa | sort
