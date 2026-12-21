#!/usr/bin/env bash

# Provision a dedicated host for integration tests. Run as root.
# AlmaLinux 8.10 and openSUSE Tumbleweed are the supported test fixtures.
set -eux -o pipefail

. /etc/os-release
printf 'Guest: %s %s\n' "$ID" "$VERSION_ID"
uname -r

packages=(
	gcc pkgconf-pkg-config systemd-devel
	iptables iputils nftables libselinux-utils
	fuse-overlayfs slirp4netns
)

case "$ID" in
almalinux)
	[[ "$VERSION_ID" == 8.10 ]]
	packages+=(git iproute procps-ng shadow-utils nmap-ncat)
	dnf -q -y --disablerepo='*' --enablerepo=baseos,appstream,extras \
		--setopt=baseos.gpgcheck=1 --setopt=appstream.gpgcheck=1 --setopt=extras.gpgcheck=1 \
		install "${packages[@]}"
	;;
opensuse-tumbleweed)
	[[ "$VERSION_ID" =~ ^[0-9]{8}$ ]]
	packages+=(git-core iproute2 procps shadow netcat-openbsd)
	# Use only the signed repository belonging to this guest image.
	# A missing snapshot must fail; never silently switch to another release.
	zypper --non-interactive modifyrepo --disable --all
	zypper --non-interactive addrepo --no-refresh \
		"https://download.opensuse.org/history/$VERSION_ID/tumbleweed/repo/oss/" moby-test-oss
	zypper --non-interactive refresh moby-test-oss
	zypper --non-interactive --no-refresh install --no-recommends --repo moby-test-oss "${packages[@]}"
	;;
*)
	echo "Unsupported test distribution: $ID" >&2
	exit 1
	;;
esac

# Capture the actual fixture package graph in the workflow log, not in source.
rpm -qa --qf '%{NAME}-%{VERSION}-%{RELEASE}.%{ARCH}\n' | LC_ALL=C sort

# The integration test helpers use this account for rootless daemons.
# Lima reserves a large subordinate ID range for its login user.
useradd --create-home \
	--key SUB_UID_MAX=2147483647 --key SUB_GID_MAX=2147483647 \
	unprivilegeduser
mkdir -p /etc/systemd/system/user@.service.d
cat << EOF > /etc/systemd/system/user@.service.d/delegate.conf
[Service]
Delegate=cpu cpuset io memory pids
EOF
systemctl daemon-reload
