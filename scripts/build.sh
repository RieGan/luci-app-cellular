#!/bin/sh
# Build the packages with the OpenWrt SDK. Output: dist/*.apk
# SDK_DIR: an unpacked SDK to use instead of the container image.
set -eu

cd "$(dirname "$0")/.."
ROOT=$PWD
IMAGE=docker.io/openwrt/sdk:aarch64_generic-25.12.0
PKGS=${PKGS:-luci-app-cellular luci-app-cellular-voip}

rm -rf dist
mkdir -p dist

# $1: repository path, $2: output path; runs inside the SDK directory
# shellcheck disable=SC2016
STEPS='
	set -e
	[ -f feeds.conf ] || cp feeds.conf.default feeds.conf
	grep -q "^src-link cellular " feeds.conf || echo "src-link cellular $1" >>feeds.conf
	if [ -d feeds/luci ]; then ./scripts/feeds update cellular; else ./scripts/feeds update -a; fi
	make defconfig >/dev/null 2>&1
	for p in $PKGS; do
		./scripts/feeds install -p cellular -f "$p"
	done
	make defconfig >/dev/null 2>&1
	for p in $PKGS; do
		rm -f bin/packages/*/cellular/"$p"-[0-9]*.apk
		make "package/$p/compile" V=s >"$2/build.log" 2>&1 || { tail -n 40 "$2/build.log"; exit 1; }
		cp bin/packages/*/cellular/"$p"-[0-9]*.apk "$2/"
	done
'

if [ -n "${SDK_DIR:-}" ]; then
	(cd "$SDK_DIR" && PKGS="$PKGS" sh -c "$STEPS" sh "$ROOT" "$ROOT/dist")
else
	if command -v podman >/dev/null 2>&1; then
		ENGINE="podman --cgroup-manager=cgroupfs"
	else
		ENGINE=docker
	fi
	chmod 0777 dist
	$ENGINE run --rm -e PKGS="$PKGS" -v "$ROOT:/feed:z" -w /builder "$IMAGE" \
		sh -c "[ -d scripts ] || ./setup.sh; $STEPS" sh /feed /feed/dist
fi
rm -f dist/build.log
ls dist/*.apk
