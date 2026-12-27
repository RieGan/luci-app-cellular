#!/bin/sh
# Static checks and unit tests. Run from anywhere.
# UCODE: command that runs ucode with this repository mounted at /w (default: the
# OpenWrt rootfs image through podman or docker).
# OPENWRT: version of that image (default: 25.12.0).
set -eu

cd "$(dirname "$0")/.."
PKGS="luci-app-cellular luci-app-cellular-voip"

if command -v podman >/dev/null 2>&1; then
	ENGINE=podman
else
	ENGINE=docker
fi
if [ -z "${UCODE:-}" ]; then
	UCODE="$ENGINE run --rm -v $PWD:/w:Z -w /w docker.io/openwrt/rootfs:x86_64-${OPENWRT:-25.12.0} ucode"
fi
LIBS="-L /w/luci-app-cellular/root/usr/share/ucode -L /w/luci-app-cellular-voip/root/usr/share/ucode"

echo "== ucode unit tests"
# shellcheck disable=SC2086
$UCODE $LIBS tests/run.uc

echo "== ucode syntax (programs)"
# these need modules or a system that the test image does not have, so only compile them
for f in luci-app-cellular/root/usr/sbin/cellulard luci-app-cellular-voip/root/usr/libexec/cellular-voip/render; do
	# shellcheck disable=SC2086
	$UCODE $LIBS -c -o /dev/null "$f"
done

echo "== js syntax"
# LuCI views use a top-level `return`, so wrap each file in a function body.
# shellcheck disable=SC2086
find $PKGS -name '*.js' -print0 | xargs -0 node -e '
for (const f of process.argv.slice(1)) {
	try { new Function(require("fs").readFileSync(f, "utf8")); }
	catch (e) { console.error(f + ": " + e.message); process.exitCode = 1; }
}'

echo "== views use the text-safe E()"
# LuCI's own E() and dom.content() turn strings into HTML; SMS text must never be HTML
for f in luci-app-*/htdocs/luci-static/resources/view/cellular/*.js; do
	grep -q '^var E = cellular\.E;$' "$f" || { echo "$f: missing 'var E = cellular.E;'" >&2; exit 1; }
	! grep -nE 'dom\.content|innerHTML|insertAdjacentHTML' "$f" || { echo "$f: writes HTML" >&2; exit 1; }
done

echo "== json"
jq empty luci-app-*/root/usr/share/luci/menu.d/*.json luci-app-*/root/usr/share/rpcd/acl.d/*.json tests/fixtures/*.json

echo "== shellcheck"
if command -v shellcheck >/dev/null 2>&1; then
	SC=shellcheck
else
	SC="$ENGINE run --rm -v $PWD:/w:Z -w /w docker.io/koalaman/shellcheck:stable"
fi
# busybox ash supports `local`; rc.common reads the unused variables
$SC -s sh -e SC1008,SC2034,SC2154,SC3043 luci-app-*/root/etc/init.d/*
$SC -s sh scripts/*.sh luci-app-cellular-voip/root/usr/libexec/cellular-voip/remove \
	luci-app-cellular-voip/root/etc/uci-defaults/*

echo "== privacy"
# no subscriber, device or phone numbers in a public repository; all zeros is fine
if git ls-files -co --exclude-standard | grep -v '^LICENSE$' | tr '\n' '\0' |
	xargs -0 grep -nP '\b(?!0+\b)[0-9]{14,}\b|\+?62[0-9]{8,}' /dev/null; then
	echo "possible personal data, see above" >&2
	exit 1
fi

echo "all checks passed"
