#!/bin/sh
# Build the packages and install them on a router.
# Usage: scripts/deploy.sh [--with-voip] [user@host]   (default root@192.168.50.1)
# SSH_OPTS: extra options for ssh and scp.
set -eu

cd "$(dirname "$0")/.."

PKGS=luci-app-cellular
if [ "${1:-}" = "--with-voip" ]; then
	PKGS="$PKGS luci-app-cellular-voip"
	shift
fi
TARGET=${1:-root@192.168.50.1}
SSH_OPTS=${SSH_OPTS:-}

PKGS="$PKGS" scripts/build.sh

# shellcheck disable=SC2086
scp -O $SSH_OPTS dist/*.apk "$TARGET:/tmp/"
FILES=
for f in dist/*.apk; do
	FILES="$FILES /tmp/$(basename "$f")"
done
# shellcheck disable=SC2029,SC2086
ssh $SSH_OPTS "$TARGET" "apk add --allow-untrusted $FILES && rm -f $FILES /tmp/luci-indexcache.* &&
	/etc/init.d/cellular restart && /etc/init.d/rpcd restart"
