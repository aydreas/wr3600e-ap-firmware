#!/usr/bin/env bash
# Downloads the pinned Cudy firmware archives into vendor/downloads/ and
# unpacks them with tools/extract.sh into vendor/firmware/<version>/; the GPL
# drop unpacks into vendor/gpl/.
#
# The archives come from the Cudy download-center CDN; the checksums pin the
# exact 2.3.15 (WR3600E) and 2.5.11 (AP3600) builds used by this project.
# The GPL source drop is separate (see docs/hardware.md).
#
# Usage: tools/fetch-firmware.sh [--gpl] [--force]
#   --gpl    also download and extract the GPL source drop (~1.1 GB)
#   --force  re-download and re-extract even when the files already exist
set -euo pipefail

die() { echo "error: $*" >&2; exit 1; }

force=0 gpl=0
for arg in "$@"; do
	case "$arg" in
		--gpl) gpl=1 ;;
		--force) force=1 ;;
		-h|--help) awk 'NR > 1 { if ($0 !~ /^#/) exit; sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
		*) die "unknown argument: $arg" ;;
	esac
done

root=$(dirname "$(realpath "$0")")/..
cd "$root"

for tool in curl unzip dumpimage dtc unsquashfs sha256sum python3 tar gzip; do
	command -v "$tool" >/dev/null || die "$tool is not installed; run ./env-setup.sh"
done

fetch() { # fetch <name> <url> <sha256>
	name=$DOWNLOADS/$1 url=$2 sha=$3
	if [ "$force" != 1 ] && [ -f "$name" ] &&
		printf '%s  %s\n' "$sha" "$name" | sha256sum -c --quiet - 2>/dev/null; then
		echo "have $name"
		return 0
	fi
	if [ -f "$name" ] && [ "$force" != 1 ]; then
		die "$name exists but does not match its pinned checksum; pass --force"
	fi
	echo "downloading $name"
	mkdir -p "$DOWNLOADS"
	curl -fL --retry 3 --connect-timeout 20 --progress-bar -A 'Mozilla/5.0' \
		-o "$name.part" "$url" ||
		{ rm -f "$name.part"; die "download failed: $url"; }
	if ! printf '%s  %s\n' "$sha" "$name.part" | sha256sum -c --quiet -; then
		rm -f "$name.part"
		die "checksum mismatch for $name"
	fi
	mv "$name.part" "$name"
}

extract() { # extract <zip> <outdir>
	zip=$1 out=$2
	if [ "$force" != 1 ] && [ -d "$out" ] &&
		[ -f "$out/bootfs/kernel" ] && [ -f "$out/rootfs/sbin/init" ]; then
		echo "have $out"
		return 0
	fi
	rm -rf "$out"
	tools/extract.sh "$zip" "$out"
}

extract_gpl() {
	if [ "$force" != 1 ] && [ -f vendor/gpl/Readme.txt ] &&
		[ -d vendor/gpl/21.02 ]; then
		echo "have vendor/gpl"
		return 0
	fi
	rm -rf vendor/gpl
	mkdir -p vendor/gpl
	echo "extracting $GPL_NAME"
	tar -xzf "$DOWNLOADS/$GPL_NAME" -C vendor/gpl --strip-components=1
}

DOWNLOADS=vendor/downloads

WR_NAME=m_upgrade_WR3600E-R82-2.3.15-20250905-191956-sysupgrade_84617.zip
WR_URL=https://d1jvyy13vm72kv.cloudfront.net/device/upgrade/$WR_NAME
WR_SHA=a92873d2dfdaf3fa5ccdc45fcd4fea02956ecf7eb6ce8c9a34e5a0739d0c4d61
WR_OUT=vendor/firmware/WR3600E-R82-2.3.15

AP_NAME=m_upgrade_AP3600-R92-2.5.11-20260706-091755-sysupgrade_96555.zip
AP_URL=https://d1jvyy13vm72kv.cloudfront.net/device/upgrade/$AP_NAME
AP_SHA=99590822d9cdf8086c3976c481852ece9133e7f061585bd9ffb17a42d0ce5bec
AP_OUT=vendor/firmware/AP3600-R92-2.5.11

GPL_NAME=GPL_for_BE3600_bcm6764-20250807.tar.gz
GPL_URL='https://drive.usercontent.google.com/download?id=18o_wMz3uRBr3LhtK7jCZOIvT6bwwjewO&export=download&confirm=t'
GPL_SHA=4893000ef01e3c7aeb538540090d762b5c0f32a6ee9ed0e555edff7e09788f16

fetch "$WR_NAME" "$WR_URL" "$WR_SHA"
fetch "$AP_NAME" "$AP_URL" "$AP_SHA"
extract "$DOWNLOADS/$WR_NAME" "$WR_OUT"
extract "$DOWNLOADS/$AP_NAME" "$AP_OUT"

if [ "$gpl" = 1 ]; then
	fetch "$GPL_NAME" "$GPL_URL" "$GPL_SHA"
	extract_gpl
fi
